import Foundation
import HTTPTypes
import Hummingbird
import Logging
import NIOCore
import Synchronization

/// 请求上下文：在 Hummingbird 自带的基础上记下对方地址，节点共享的读取记录要用。
public struct ShareRequestContext: RequestContext, RemoteAddressRequestContext {
    public var coreContext: CoreRequestContextStorage
    public let remoteAddress: SocketAddress?

    public init(source: ApplicationRequestContextSource) {
        coreContext = .init(source: source)
        remoteAddress = source.channel.remoteAddress
    }
}

/// 服务运行期间可以随时更换的分享内容（切换代理、地址、方式、Wi-Fi）。
public final class ShareContext: Sendable {
    private struct State {
        var target: ShareTarget?
        var localAddresses: Set<String>
        var wifi: WiFiConfig?
        var version = 0
    }
    private let state: Mutex<State>
    private let activity = Mutex<Date>(Date())
    public let relay: DownloadRelay?
    /// 节点共享，默认关闭，见 `NodeShare`
    public let nodeShare = NodeShare()

    public init(target: ShareTarget? = nil, localAddresses: Set<String> = [], relay: DownloadRelay? = nil) {
        self.state = Mutex(State(target: target, localAddresses: localAddresses))
        self.relay = relay
    }

    public var target: ShareTarget? { state.withLock { $0.target } }
    public func update(_ target: ShareTarget?) {
        state.withLock {
            guard $0.target != target else { return }
            $0.target = target
            $0.version += 1
        }
    }

    public var wifi: WiFiConfig? { state.withLock { $0.wifi } }
    public func updateWiFi(_ wifi: WiFiConfig?) {
        state.withLock {
            guard $0.wifi != wifi else { return }
            $0.wifi = wifi
            $0.version += 1
        }
    }

    public func updateLocalAddresses(_ addresses: Set<String>) {
        state.withLock { $0.localAddresses = addresses }
    }

    /// 最后一次收到有效请求的时间（用于闲置自动停止）。
    public var lastActivity: Date { activity.withLock { $0 } }
    public func touch() { activity.withLock { $0 = Date() } }

    enum Access { case configuration, pac, undo, status }
    typealias Snapshot = (target: ShareTarget, wifi: WiFiConfig?, version: Int)

    /// 页面、版本号和描述文件读取同一份配置。撤销代理只需要共享服务本身。
    func snapshot(for token: String, requestHost: String?, access: Access = .configuration) -> Snapshot? {
        state.withLock { state in
            guard var target = state.target else { return nil }
            let expected = access == .pac ? (target.pacToken ?? target.token) : target.token
            guard Token.matches(token, expected) else { return nil }
            if let requestHost, state.localAddresses.contains(requestHost) {
                target = target.with(host: requestHost)
            }
            guard target.hasProxy || access == .undo else { return nil }
            return (target, state.wifi, state.version)
        }
    }
}

public enum Token {
    /// 默认 12 位小写字母和数字（约 60 位随机性），放进二维码也不会太长。节点共享用 16 位。
    public static func generate(length: Int = 12) -> String {
        let alphabet = Array("abcdefghijkmnpqrstuvwxyz23456789")
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in alphabet[Int(generator.next(upperBound: UInt32(alphabet.count)))] })
    }

    /// 定长比较，避免按响应时间猜 token。
    static func matches(_ given: String, _ expected: String) -> Bool {
        let a = Array(given.utf8)
        let b = Array(expected.utf8)
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for index in a.indices {
            difference |= a[index] ^ b[index]
        }
        return difference == 0
    }
}

public enum ShareServer {
    public static let defaultPort: UInt16 = 7788

    /// 所有路由。除 `/health` 外都要带 token；token 不对一律返回 404，不透露任何信息。
    public static func makeRouter(context share: ShareContext) -> Router<ShareRequestContext> {
        let router = Router(context: ShareRequestContext.self)

        router.get("health") { _, _ in
            text("ok")
        }

        router.get("s/:token") { request, context in
            guard let page = resolve(share, request, context) else { return notFound() }
            return text(LandingRenderer.render(page.target, wifi: page.wifi, version: page.version), type: "text/html; charset=utf-8")
        }

        // 页面检查配置是否变化，不计入用户活动，避免仅打开网页就阻止闲置停服。
        router.get("api/:token/status") { request, context in
            guard let page = resolve(share, request, context, access: .status) else { return notFound() }
            return text(String(page.version))
        }

        router.get("pac/:token/proxy.pac") { request, context in
            guard let target = resolve(share, request, context, access: .pac)?.target else { return notFound() }
            return text(PACRenderer.render(target), type: "application/x-ns-proxy-autoconfig")
        }

        router.get("m/:token") { request, context in
            guard let target = resolve(share, request, context)?.target else { return notFound() }
            return text(ScriptRenderer.macOn(target))
        }

        router.get("m/:token/off") { request, context in
            guard let target = resolve(share, request, context, access: .undo)?.target else { return notFound() }
            return text(ScriptRenderer.macOff(target))
        }

        router.get("w/:token") { request, context in
            guard let target = resolve(share, request, context)?.target else { return notFound() }
            return text(ScriptRenderer.windowsOn(target))
        }

        router.get("w/:token/off") { request, context in
            guard let target = resolve(share, request, context, access: .undo)?.target else { return notFound() }
            return text(ScriptRenderer.windowsOff(target))
        }

        // iPhone：Wi-Fi 描述文件
        router.get("i/:token/:file") { request, context in
            guard let page = resolve(share, request, context) else { return notFound() }
            if let version = request.uri.queryParameters["v"], Int(version) != page.version {
                return text("配置已变更，请返回并刷新页面后重新下载。", status: .conflict)
            }
            guard let wifi = page.wifi, wifi.isValid else {
                return text("Mac 上还没有设置好 Wi-Fi。", status: .conflict)
            }
            let data = try MobileConfigRenderer.render(page.target, wifi: wifi)
            var fields = headers(MobileConfigRenderer.contentType)
            fields[.contentDisposition] = MobileConfigRenderer.contentDisposition(for: wifi)
            return Response(status: .ok, headers: fields, body: .init(byteBuffer: ByteBuffer(bytes: data)))
        }

        // 安卓：Clash 配置
        router.get("c/:token/:file") { request, context in
            guard let target = resolve(share, request, context)?.target else { return notFound() }
            let name = target.sourceName.isEmpty ? "Mac 代理" : "Mac · \(target.sourceName)"
            var fields = headers(ClashRenderer.contentType)
            fields[.contentDisposition] = "attachment; filename=\"\(ProductName.ascii).yaml\"; filename*=UTF-8''\(ProductName.urlEncoded).yaml"
            // Clash 类客户端读取这个头作为配置名称
            fields[HTTPField.Name("profile-title")!] = ProductName.ascii
            return Response(status: .ok, headers: fields,
                            body: .init(byteBuffer: ByteBuffer(string: ClashRenderer.render(target, nodeName: name))))
        }

        // 节点共享：只有在 Mac 上打开开关后才能读，token 和落地页的不同。关闭时与 token 错误一样返回 404。
        router.get("n/:token/:file") { request, context in
            guard let token = context.parameters.get("token"),
                  let file = context.parameters.get("file"),
                  let format = NodeShare.format(forFile: file),
                  let result = share.nodeShare.read(token: token, format: format, remote: context.remoteAddress?.ipAddress)
            else { return notFound() }
            share.touch()
            var fields = headers(format.contentType)
            fields[.contentDisposition] = "attachment; filename=\"\(format.fileName)\""
            if format == .mihomo || format == .mihomoProvider {
                fields[HTTPField.Name("profile-title")!] = "\(ProductName.ascii)-nodes"
            }
            return Response(status: .ok, headers: fields, body: .init(byteBuffer: ByteBuffer(string: result.text)))
        }

        // 客户端列表（落地页用）
        router.get("api/:token/clients/:platform") { request, context in
            guard let target = resolve(share, request, context)?.target, let relay = share.relay else { return notFound() }
            guard let platform = context.parameters.get("platform").flatMap(ClientPlatform.init(rawValue:)) else { return notFound() }
            let listing = await relay.listing(for: platform, linkPrefix: "/dl/\(target.token)")
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.withoutEscapingSlashes]
            let data = try encoder.encode(listing)
            return Response(status: .ok, headers: headers("application/json; charset=utf-8"), body: .init(byteBuffer: ByteBuffer(bytes: data)))
        }

        // 客户端下载中转
        router.get("dl/:token/:client/:file") { request, context in
            guard resolve(share, request, context) != nil, let relay = share.relay,
                  let clientID = context.parameters.get("client"),
                  let file = context.parameters.get("file")?.removingPercentEncoding else { return notFound() }
            return try await relay.respond(clientID: clientID, assetName: file, request: request, context: context)
        }

        return router
    }

    /// 监听所有网卡。返回的 Application 用 `runService()` 启动，取消所在的 Task 即可停止。
    public static func makeApplication(
        context: ShareContext,
        port: UInt16 = defaultPort,
        onRunning: @escaping @Sendable (Int) async -> Void = { _ in }
    ) -> some ApplicationProtocol {
        var logger = Logger(label: ProductName.ascii)
        logger.logLevel = .warning
        return Application(
            router: makeRouter(context: context),
            configuration: .init(address: .hostname("0.0.0.0", port: Int(port)), serverName: ProductName.ascii),
            onServerRunning: { channel in await onRunning(channel.localAddress?.port ?? Int(port)) },
            logger: logger
        )
    }

    // MARK: - 工具

    static func resolve(_ share: ShareContext, _ request: Request, _ context: ShareRequestContext,
                        access: ShareContext.Access = .configuration) -> ShareContext.Snapshot? {
        guard let token = context.parameters.get("token") else { return nil }
        let snapshot = share.snapshot(for: token, requestHost: hostWithoutPort(request.head.authority), access: access)
        if snapshot != nil, access != .status { share.touch() }
        return snapshot
    }

    /// `192.168.50.100:7788` → `192.168.50.100`
    static func hostWithoutPort(_ authority: String?) -> String? {
        guard let authority, !authority.isEmpty else { return nil }
        if authority.hasPrefix("[") { return nil } // IPv6 字面量不处理
        return authority.split(separator: ":", maxSplits: 1).first.map(String.init)
    }

    static func headers(_ contentType: String) -> HTTPFields {
        [.contentType: contentType, .cacheControl: "no-store"]
    }

    static func text(_ body: String, type: String = "text/plain; charset=utf-8", status: HTTPResponse.Status = .ok) -> Response {
        Response(status: status, headers: headers(type), body: .init(byteBuffer: ByteBuffer(string: body)))
    }

    static func notFound() -> Response {
        Response(status: .notFound, headers: headers("text/plain; charset=utf-8"), body: .init(byteBuffer: ByteBuffer(string: "not found")))
    }
}
