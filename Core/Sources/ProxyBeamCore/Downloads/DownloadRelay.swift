import AsyncHTTPClient
import CryptoKit
import Foundation
import HTTPTypes
import Hummingbird
import NIOCore
import Synchronization

public enum DownloadError: Error, CustomStringConvertible {
    case unknownClient
    case notInRelease
    case upstream(Int)
    case checksumMismatch

    public var description: String {
        switch self {
        case .unknownClient: "清单里没有这个客户端"
        case .notInRelease: "最新版本里没有这个文件"
        case .upstream(let status): "GitHub 返回 \(status)"
        case .checksumMismatch: "下载的文件和 GitHub 提供的 SHA-256 不一致"
        }
    }
}

/// 客户端下载中转：Mac 经本机代理从 GitHub 拉取最新正式版，转发给局域网里的设备，同时缓存到本机。
///
/// - 只转发清单里客户端的最新版文件，不接受任意网址。
/// - 缓存在 `~/Library/Caches/proxy-beam/downloads/<owner>_<repo>/<tag>/`，下载完和 GitHub 的 SHA-256 一致才保留。
/// - 超过上限时删掉最久没用的文件。
public final class DownloadRelay: Sendable {
    public struct Settings: Sendable {
        public var cacheEnabled = true
        public var cacheLimitBytes: Int64 = 2 * 1024 * 1024 * 1024
        /// 版本信息缓存多久（秒）
        public var releaseTTL: TimeInterval = 3600
        public var cacheDirectory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("proxy-beam/downloads", isDirectory: true)
        /// GitHub API 地址（测试时换成本地假服务器）
        public var apiBase = "https://api.github.com"
        /// 可选，提高 GitHub API 的请求上限
        public var githubToken: String? = ProcessInfo.processInfo.environment["GITHUB_TOKEN"]

        public init() {}
    }

    public struct Status: Sendable {
        public var activeDownloads: Int
        public var cacheBytes: Int64
        public var cachedFiles: Int

        public init(activeDownloads: Int, cacheBytes: Int64, cachedFiles: Int) {
            self.activeDownloads = activeDownloads
            self.cacheBytes = cacheBytes
            self.cachedFiles = cachedFiles
        }
    }

    public let catalog: ClientCatalog
    private let settings: Mutex<Settings>
    private let client: Mutex<HTTPClient>
    private let releases = Mutex<[String: (ClientRelease, Date)]>([:])
    private let active = Mutex<Int>(0)
    /// 正在写入缓存的文件，避免两个请求同时写同一个文件
    private let writing = Mutex<Set<String>>([])

    public init(catalog: ClientCatalog = .builtIn, settings: Settings = .init(), proxy: HTTPClient.Configuration.Proxy? = nil) {
        self.catalog = catalog
        self.settings = Mutex(settings)
        self.client = Mutex(Self.makeClient(proxy: proxy))
    }

    deinit {
        let old = client.withLock { $0 }
        Task { try? await old.shutdown() }
    }

    /// 更换出站代理（例如用户切换了要分享的代理）。
    public func updateProxy(_ proxy: HTTPClient.Configuration.Proxy?) {
        let old = client.withLock { current in
            let previous = current
            current = Self.makeClient(proxy: proxy)
            return previous
        }
        Task { try? await old.shutdown() }
    }

    public func updateSettings(_ change: (inout Settings) -> Void) {
        settings.withLock { change(&$0) }
    }

    public var currentSettings: Settings { settings.withLock { $0 } }

    /// 用本机已探测到的代理作为出站：优先 HTTP，其次 SOCKS5。
    public static func proxy(for target: ShareTarget?) -> HTTPClient.Configuration.Proxy? {
        guard let target else { return nil }
        if let port = target.httpPort { return .server(host: target.httpBindAddress ?? "127.0.0.1", port: Int(port)) }
        if let port = target.socksPort { return .socksServer(host: target.socksBindAddress ?? "127.0.0.1", port: Int(port)) }
        return nil
    }

    static func makeClient(proxy: HTTPClient.Configuration.Proxy?) -> HTTPClient {
        var configuration = HTTPClient.Configuration()
        configuration.proxy = proxy
        configuration.redirectConfiguration = .follow(max: 8, allowCycles: false)
        configuration.timeout = .init(connect: .seconds(15), read: .seconds(60))
        configuration.decompression = .disabled
        return HTTPClient(eventLoopGroupProvider: .singleton, configuration: configuration)
    }

    // MARK: - 版本信息

    public func latestRelease(for item: ClientCatalog.Client, forceRefresh: Bool = false) async throws -> ClientRelease {
        let ttl = settings.withLock { $0.releaseTTL }
        if !forceRefresh, let (release, date) = releases.withLock({ $0[item.repo] }), Date().timeIntervalSince(date) < ttl {
            return release
        }
        let (apiBase, token) = settings.withLock { ($0.apiBase, $0.githubToken) }
        var request = HTTPClientRequest(url: "\(apiBase)/repos/\(item.repo)/releases/latest")
        request.headers.add(name: "User-Agent", value: ProductName.ascii)
        request.headers.add(name: "Accept", value: "application/vnd.github+json")
        if let token, !token.isEmpty { request.headers.add(name: "Authorization", value: "Bearer \(token)") }

        let http = client.withLock { $0 }
        let response = try await http.execute(request, timeout: .seconds(30))
        guard response.status == .ok else { throw DownloadError.upstream(Int(response.status.code)) }
        let body = try await response.body.collect(upTo: 8 * 1024 * 1024)
        let release = try Self.parseRelease(Data(buffer: body))
        releases.withLock { $0[item.repo] = (release, Date()) }
        return release
    }

    static func parseRelease(_ data: Data) throws -> ClientRelease {
        struct Raw: Decodable {
            struct Asset: Decodable {
                var name: String
                var size: Int
                var browser_download_url: String
                var digest: String?
            }
            var tag_name: String
            var published_at: String?
            var assets: [Asset]
        }
        let raw = try JSONDecoder().decode(Raw.self, from: data)
        let formatter = ISO8601DateFormatter()
        return ClientRelease(
            tag: raw.tag_name,
            publishedAt: raw.published_at.flatMap { formatter.date(from: $0) },
            assets: raw.assets.map { asset in
                var sha: String?
                if let digest = asset.digest, digest.hasPrefix("sha256:") {
                    sha = String(digest.dropFirst("sha256:".count)).lowercased()
                }
                return .init(name: asset.name, size: asset.size, downloadURL: asset.browser_download_url, sha256: sha)
            }
        )
    }

    // MARK: - 给落地页的列表

    public struct Listing: Sendable, Codable {
        public struct Item: Sendable, Codable {
            public struct File: Sendable, Codable {
                public var name: String
                public var size: Int
                public var sha256: String?
                public var url: String
                public var cached: Bool
            }
            public var id: String
            public var name: String
            public var summary: String
            public var homepage: String
            public var version: String?
            public var publishedAt: Date?
            public var primary: File?
            public var others: [File]
            public var error: String?
        }
        public var platform: String
        public var clients: [Item]
    }

    /// 并发获取某个平台所有客户端的最新版本。`linkPrefix` 例如 `/dl/<token>`。
    public func listing(for platform: ClientPlatform, linkPrefix: String, forceRefresh: Bool = false) async -> Listing {
        let clients = catalog.clients(for: platform)
        let items = await withTaskGroup(of: (Int, Listing.Item).self) { group in
            for (index, item) in clients.enumerated() {
                group.addTask {
                    var entry = Listing.Item(id: item.id, name: item.name, summary: item.summary, homepage: item.homepage,
                                             version: nil, publishedAt: nil, primary: nil, others: [], error: nil)
                    do {
                        let release = try await self.latestRelease(for: item, forceRefresh: forceRefresh)
                        guard let rule = item.rule(for: platform) else { return (index, entry) }
                        let picked = release.assets(for: rule)
                        func file(_ asset: ClientRelease.Asset) -> Listing.Item.File {
                            let encoded = asset.name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? asset.name
                            return .init(name: asset.name, size: asset.size, sha256: asset.sha256,
                                         url: "\(linkPrefix)/\(item.id)/\(encoded)",
                                         cached: self.isCached(item: item, release: release, asset: asset))
                        }
                        entry.version = release.tag
                        entry.publishedAt = release.publishedAt
                        entry.primary = picked.primary.map(file)
                        entry.others = picked.others.map(file)
                        if picked.primary == nil { entry.error = "最新版本里没有适合这个平台的安装包" }
                    } catch {
                        entry.error = "获取版本信息失败：\(error)"
                    }
                    return (index, entry)
                }
            }
            var result: [(Int, Listing.Item)] = []
            for await pair in group { result.append(pair) }
            return result.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return Listing(platform: platform.rawValue, clients: items)
    }

    // MARK: - 下载

    /// 处理 `/dl/<token>/<client>/<file>`。
    public func respond(clientID: String, assetName: String, request: Request, context: some RequestContext) async throws -> Response {
        guard let item = catalog.client(id: clientID) else { throw HTTPError(.notFound, message: DownloadError.unknownClient.description) }
        let release: ClientRelease
        do {
            release = try await latestRelease(for: item)
        } catch {
            throw HTTPError(.badGateway, message: "获取版本信息失败：\(error)")
        }
        guard release.isListed(assetName, in: item), let asset = release.assets.first(where: { $0.name == assetName }) else {
            throw HTTPError(.notFound, message: DownloadError.notInRelease.description)
        }

        let path = cachePath(item: item, release: release, asset: asset)
        let range = request.headers[.range].flatMap { Self.parseRange($0, size: asset.size) }
        var headers = Self.downloadHeaders(for: asset)

        if FileManager.default.fileExists(atPath: path.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: path.path)
            let fileIO = FileIO()
            if let range {
                headers[.contentRange] = "bytes \(range.lowerBound)-\(range.upperBound)/\(asset.size)"
                headers[.contentLength] = String(range.count)
                let body = try await fileIO.loadFile(path: path.path, range: range, context: context)
                return Response(status: .partialContent, headers: headers, body: body)
            }
            headers[.contentLength] = String(asset.size)
            return Response(status: .ok, headers: headers, body: try await fileIO.loadFile(path: path.path, context: context))
        }

        var upstreamRequest = HTTPClientRequest(url: asset.downloadURL)
        upstreamRequest.headers.add(name: "User-Agent", value: ProductName.ascii)
        upstreamRequest.headers.add(name: "Accept", value: "application/octet-stream")
        if let range {
            upstreamRequest.headers.add(name: "Range", value: "bytes=\(range.lowerBound)-\(range.upperBound)")
        }

        let http = client.withLock { $0 }
        let upstream: HTTPClientResponse
        do {
            upstream = try await http.execute(upstreamRequest, timeout: .hours(2))
        } catch {
            throw HTTPError(.badGateway, message: "连接 GitHub 失败：\(error)")
        }

        if range != nil {
            // 断点续传：直接转发，不写缓存。
            guard upstream.status == .partialContent || upstream.status == .ok else {
                throw HTTPError(.badGateway, message: DownloadError.upstream(Int(upstream.status.code)).description)
            }
            if let contentRange = upstream.headers.first(name: "Content-Range") { headers[.contentRange] = contentRange }
            if let length = upstream.headers.first(name: "Content-Length") { headers[.contentLength] = length }
            let status: HTTPResponse.Status = upstream.status == .partialContent ? .partialContent : .ok
            return Response(status: status, headers: headers, body: ResponseBody { [self] writer in
                self.begin()
                defer { self.end() }
                for try await buffer in upstream.body { try await writer.write(buffer) }
                try await writer.finish(nil)
            })
        }

        guard upstream.status == .ok else {
            throw HTTPError(.badGateway, message: DownloadError.upstream(Int(upstream.status.code)).description)
        }
        headers[.contentLength] = String(asset.size)
        let cacheEnabled = settings.withLock { $0.cacheEnabled }
        return Response(status: .ok, headers: headers, body: ResponseBody(contentLength: asset.size) { [self] writer in
            self.begin()
            defer { self.end() }
            let sink = cacheEnabled ? self.openCacheSink(path: path, asset: asset) : nil
            do {
                for try await buffer in upstream.body {
                    sink?.append(buffer)
                    try await writer.write(buffer)
                }
                try await writer.finish(nil)
                sink?.commit()
            } catch {
                sink?.discard()
                throw error
            }
            self.evictIfNeeded()
        })
    }

    /// 提前把某个文件下载到缓存（App 里的“预下载”）。
    public func prefetch(clientID: String, assetName: String) async throws {
        guard let item = catalog.client(id: clientID) else { throw DownloadError.unknownClient }
        let release = try await latestRelease(for: item)
        guard release.isListed(assetName, in: item), let asset = release.assets.first(where: { $0.name == assetName }) else {
            throw DownloadError.notInRelease
        }
        let path = cachePath(item: item, release: release, asset: asset)
        if FileManager.default.fileExists(atPath: path.path) { return }
        guard let sink = openCacheSink(path: path, asset: asset) else { return }
        begin()
        defer { end() }
        var request = HTTPClientRequest(url: asset.downloadURL)
        request.headers.add(name: "User-Agent", value: ProductName.ascii)
        do {
            let response = try await client.withLock { $0 }.execute(request, timeout: .hours(2))
            guard response.status == .ok else { throw DownloadError.upstream(Int(response.status.code)) }
            for try await buffer in response.body { sink.append(buffer) }
        } catch {
            sink.discard()
            throw error
        }
        guard sink.commit() else { throw DownloadError.checksumMismatch }
        evictIfNeeded()
    }

    // MARK: - 状态

    public var status: Status {
        let files = cachedFiles()
        return Status(activeDownloads: active.withLock { $0 },
                      cacheBytes: files.reduce(0) { $0 + $1.size },
                      cachedFiles: files.count)
    }

    public var activeDownloads: Int { active.withLock { $0 } }

    public func clearCache() {
        let directory = settings.withLock { $0.cacheDirectory }
        try? FileManager.default.removeItem(at: directory)
    }

    private func begin() { active.withLock { $0 += 1 } }
    private func end() { active.withLock { $0 -= 1 } }

    // MARK: - 缓存

    func cachePath(item: ClientCatalog.Client, release: ClientRelease, asset: ClientRelease.Asset) -> URL {
        let directory = settings.withLock { $0.cacheDirectory }
        return directory
            .appendingPathComponent(Self.safeComponent(item.repo.replacingOccurrences(of: "/", with: "_")), isDirectory: true)
            .appendingPathComponent(Self.safeComponent(release.tag), isDirectory: true)
            .appendingPathComponent(Self.safeComponent(asset.name))
    }

    func isCached(item: ClientCatalog.Client, release: ClientRelease, asset: ClientRelease.Asset) -> Bool {
        FileManager.default.fileExists(atPath: cachePath(item: item, release: release, asset: asset).path)
    }

    static func safeComponent(_ value: String) -> String {
        let cleaned = value.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "\\", with: "_")
        return cleaned.hasPrefix(".") ? "_" + cleaned : cleaned
    }

    private func openCacheSink(path: URL, asset: ClientRelease.Asset) -> CacheSink? {
        let key = path.path
        guard writing.withLock({ $0.insert(key).inserted }) else { return nil }
        guard let sink = CacheSink(destination: path, expectedSize: asset.size, expectedSHA256: asset.sha256, onClose: { [weak self] in
            _ = self?.writing.withLock { $0.remove(key) }
        }) else {
            _ = writing.withLock { $0.remove(key) }
            return nil
        }
        return sink
    }

    struct CachedFile {
        var url: URL
        var size: Int64
        var used: Date
    }

    func cachedFiles() -> [CachedFile] {
        let directory = settings.withLock { $0.cacheDirectory }
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        ) else { return [] }
        var files: [CachedFile] = []
        for case let url as URL in enumerator where !url.lastPathComponent.hasSuffix(".part") {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            files.append(CachedFile(url: url, size: Int64(values.fileSize ?? 0), used: values.contentModificationDate ?? .distantPast))
        }
        return files
    }

    func evictIfNeeded() {
        let limit = settings.withLock { $0.cacheLimitBytes }
        var files = cachedFiles().sorted { $0.used < $1.used }
        var total = files.reduce(0) { $0 + $1.size }
        while total > limit, !files.isEmpty {
            let oldest = files.removeFirst()
            try? FileManager.default.removeItem(at: oldest.url)
            total -= oldest.size
        }
    }

    // MARK: - HTTP 细节

    static func downloadHeaders(for asset: ClientRelease.Asset) -> HTTPFields {
        let encoded = asset.name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? asset.name
        let ascii = asset.name.unicodeScalars.allSatisfy { $0.isASCII && $0 != "\"" } ? asset.name : "download"
        var headers: HTTPFields = [
            .contentType: contentType(for: asset.name),
            .contentDisposition: "attachment; filename=\"\(ascii)\"; filename*=UTF-8''\(encoded)",
            .acceptRanges: "bytes",
            .cacheControl: "no-store",
        ]
        if let sha = asset.sha256 { headers[HTTPField.Name("X-Checksum-SHA256")!] = sha }
        return headers
    }

    static func contentType(for name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "apk": "application/vnd.android.package-archive"
        case "exe": "application/vnd.microsoft.portable-executable"
        case "msix": "application/msix"
        case "dmg": "application/x-apple-diskimage"
        case "pkg": "application/octet-stream"
        case "zip": "application/zip"
        case "7z": "application/x-7z-compressed"
        default: "application/octet-stream"
        }
    }

    /// 只支持单个范围：`bytes=100-199`、`bytes=100-`、`bytes=-500`。
    static func parseRange(_ header: String, size: Int) -> ClosedRange<Int>? {
        guard size > 0, header.hasPrefix("bytes="), !header.contains(",") else { return nil }
        let spec = header.dropFirst("bytes=".count)
        let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let start = Int(parts[0].trimmingCharacters(in: .whitespaces))
        let end = Int(parts[1].trimmingCharacters(in: .whitespaces))
        switch (start, end) {
        case let (start?, end?) where start <= end && start < size: return start...min(end, size - 1)
        case let (start?, nil) where start < size: return start...(size - 1)
        case let (nil, suffix?) where suffix > 0: return max(0, size - suffix)...(size - 1)
        default: return nil
        }
    }
}

/// 把下载的数据写进 `.part` 文件，结束时校验大小和 SHA-256，一致才改名为正式文件。
final class CacheSink: @unchecked Sendable {
    private let destination: URL
    private let temporary: URL
    private let handle: FileHandle
    private let expectedSize: Int
    private let expectedSHA256: String?
    private let onClose: @Sendable () -> Void
    private var hasher = SHA256()
    private var written = 0
    private var failed = false
    private var closed = false

    init?(destination: URL, expectedSize: Int, expectedSHA256: String?, onClose: @escaping @Sendable () -> Void) {
        self.destination = destination
        self.temporary = destination.appendingPathExtension("part")
        self.expectedSize = expectedSize
        self.expectedSHA256 = expectedSHA256
        self.onClose = onClose
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: temporary.path, contents: nil)
            handle = try FileHandle(forWritingTo: temporary)
        } catch {
            onClose()
            return nil
        }
    }

    func append(_ buffer: ByteBuffer) {
        guard !failed else { return }
        buffer.withUnsafeReadableBytes { bytes in
            hasher.update(bufferPointer: bytes)
            do {
                try handle.write(contentsOf: bytes)
            } catch {
                failed = true
            }
        }
        written += buffer.readableBytes
    }

    /// 返回是否校验通过并保存。
    @discardableResult
    func commit() -> Bool {
        guard !closed else { return false }
        closed = true
        defer { onClose() }
        try? handle.close()
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        let ok = !failed && written == expectedSize && (expectedSHA256 == nil || expectedSHA256 == digest)
        if ok {
            try? FileManager.default.removeItem(at: destination)
            if (try? FileManager.default.moveItem(at: temporary, to: destination)) != nil { return true }
        }
        try? FileManager.default.removeItem(at: temporary)
        return false
    }

    func discard() {
        guard !closed else { return }
        closed = true
        try? handle.close()
        try? FileManager.default.removeItem(at: temporary)
        onClose()
    }
}
