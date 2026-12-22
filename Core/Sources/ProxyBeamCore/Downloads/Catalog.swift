import Foundation

public enum ClientPlatform: String, Sendable, Codable, CaseIterable, Hashable {
    case android
    case windows
    case macos

    public var displayName: String {
        switch self {
        case .android: "安卓"
        case .windows: "Windows"
        case .macos: "Mac"
        }
    }
}

/// 可下载的代理客户端清单。图标按清单 ID 存放在 Resources/icons 下。
public struct ClientCatalog: Sendable, Codable {
    public struct AssetRule: Sendable, Codable, Hashable {
        /// 默认推荐的安装包（文件名正则）
        public var primary: String
        /// 其他架构或格式（文件名正则）
        public var others: String?
    }

    public struct Client: Sendable, Codable, Hashable, Identifiable {
        public var id: String
        public var name: String
        /// GitHub 仓库，`owner/name`
        public var repo: String
        public var summary: String
        public var platforms: [String: AssetRule]

        public func rule(for platform: ClientPlatform) -> AssetRule? {
            platforms[platform.rawValue]
        }

        public var homepage: String { "https://github.com/\(repo)" }
    }

    /// 由设备直接打开的官网安装包，不经 GitHub 中转或本机缓存。
    public struct DirectDownload: Sendable, Codable, Hashable, Identifiable {
        public var id: String
        public var name: String
        public var summary: String
        public var platform: ClientPlatform
        public var url: URL
    }

    /// iPhone 只提供 App Store 链接。
    public struct AppStoreApp: Sendable, Codable, Hashable {
        public var name: String
        public var id: Int
        public var price: String
        public var summary: String

        public var usStoreSlug: String?

        public var iconID: String { "ios-\(id)" }
        public var url: String {
            if let usStoreSlug { return "https://apps.apple.com/us/app/\(usStoreSlug)/id\(id)" }
            return "https://apps.apple.com/app/id\(id)"
        }
    }

    public var clients: [Client]
    public var directDownloads: [DirectDownload]
    public var ios: [AppStoreApp]

    public static let builtIn: ClientCatalog = {
        guard let url = Bundle.module.url(forResource: "catalog", withExtension: "json", subdirectory: "Resources/catalog"),
              let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(ClientCatalog.self, from: data) else {
            preconditionFailure("缺少客户端清单 catalog.json")
        }
        return catalog
    }()

    /// 原生列表和设备页面共用。只从应用包读取，缺图时不发起网络请求。
    public static let icons: [String: Data] = {
        let ids = builtIn.clients.map(\.id) + builtIn.directDownloads.map(\.id) + builtIn.ios.map(\.iconID)
        var icons: [String: Data] = [:]
        for id in ids {
            if let url = Bundle.module.url(forResource: id, withExtension: "webp", subdirectory: "Resources/icons") {
                icons[id] = try? Data(contentsOf: url)
            }
        }
        return icons
    }()

    public func clients(for platform: ClientPlatform) -> [Client] {
        clients.filter { $0.rule(for: platform) != nil }
    }

    public func client(id: String) -> Client? {
        clients.first { $0.id == id }
    }
}

/// GitHub 最新正式版。
public struct ClientRelease: Sendable, Codable, Hashable {
    public struct Asset: Sendable, Codable, Hashable {
        public var name: String
        public var size: Int
        public var downloadURL: String
        /// 十六进制 SHA-256；GitHub 没给时为 nil
        public var sha256: String?
    }

    public var tag: String
    public var publishedAt: Date?
    public var assets: [Asset]

    /// 按清单规则挑出某个平台的安装包：第一个是默认推荐，其余按文件名排序。
    public func assets(for rule: ClientCatalog.AssetRule) -> (primary: Asset?, others: [Asset]) {
        let primary = assets.first { Self.matches($0.name, rule.primary) }
        let others = assets
            .filter { asset in
                guard asset.name != primary?.name, let pattern = rule.others else { return false }
                return Self.matches(asset.name, pattern)
            }
            .sorted { $0.name < $1.name }
        return (primary, others)
    }

    /// 文件名是否属于这个客户端在任一平台上的安装包（下载接口只放行这些文件）。
    public func isListed(_ name: String, in client: ClientCatalog.Client) -> Bool {
        client.platforms.values.contains { rule in
            Self.matches(name, rule.primary) || rule.others.map { Self.matches(name, $0) } == true
        }
    }

    static func matches(_ name: String, _ pattern: String) -> Bool {
        name.range(of: pattern, options: .regularExpression) != nil
    }
}
