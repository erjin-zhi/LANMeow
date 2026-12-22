import Foundation

/// 从一个配置文件里读出来的节点。Surge 配置和 Clash / mihomo 配置都解析成它。
///
/// 节点里有密码和私钥：只放在内存里，不打日志、不落盘。
public struct NodeProfile: Sendable {
    public enum Source: String, Sendable, Hashable {
        case surge
        case clash

        public var title: String {
            switch self {
            case .surge: "Surge"
            case .clash: "Clash"
            }
        }
    }

    public var nodes: [ProxyNode]
    /// 解析时遇到的问题（某行格式不对、引入的文件找不到等），不含任何节点参数的值
    public var warnings: [String]
    public var source: Source

    public init(nodes: [ProxyNode] = [], warnings: [String] = [], source: Source) {
        self.nodes = nodes
        self.warnings = warnings
        self.source = source
    }

    /// 按文件类型选解析器：`.yaml` / `.yml` 是 Clash，`.conf` / `.list` 是 Surge；
    /// 其他扩展名看内容里有没有 `proxies:`。`extraFiles` 只对 Surge 有用（额外的 `.list` 节点文件）。
    public static func load(_ url: URL, extraFiles: [URL] = []) throws -> NodeProfile {
        switch try source(of: url) {
        case .clash: try ClashProfile.load(url)
        case .surge: try SurgeProfile.load(url, extraFiles: extraFiles)
        }
    }

    public static func source(of url: URL) throws -> Source {
        switch url.pathExtension.lowercased() {
        case "yaml", "yml": return .clash
        case "conf", "list": return .surge
        default:
            let text = try String(contentsOf: url, encoding: .utf8)
            return ClashProfile.looksLikeClash(text) ? .clash : .surge
        }
    }

    // MARK: - 找配置文件

    public struct ProfileFile: Sendable, Hashable, Identifiable {
        public var url: URL
        public var modified: Date
        /// 哪个软件的配置（Surge、FlClash、Clash Party 等）
        public var app: String
        /// 软件里给这个配置起的名字（Clash 类客户端的文件名多是一串编号）
        public var title: String?

        public init(url: URL, modified: Date, app: String, title: String? = nil) {
            self.url = url
            self.modified = modified
            self.app = app
            self.title = title
        }

        public var id: String { url.path }
        public var name: String { title ?? url.lastPathComponent }
        /// `.list` 文件只当作额外的节点文件
        public var isList: Bool { url.pathExtension.lowercased() == "list" }
        public var source: Source { ["yaml", "yml"].contains(url.pathExtension.lowercased()) ? .clash : .surge }
    }

    /// 本机所有代理软件的配置：Surge 的 `.conf` / `.list`，加上各 Clash 客户端的 YAML。最近修改的在前。
    public static func profileFiles() -> [ProfileFile] {
        (SurgeProfile.profileFiles() + ClashProfile.profileFiles()).sorted { $0.modified > $1.modified }
    }

    // MARK: - 共用

    /// 名称去重：其他格式都用名称当 id
    static func makeNamesUnique(_ nodes: inout [ProxyNode]) {
        var used = Set<String>()
        for index in nodes.indices {
            var name = nodes[index].name
            var counter = 2
            while used.contains(name) {
                name = "\(nodes[index].name) \(counter)"
                counter += 1
            }
            used.insert(name)
            nodes[index].name = name
        }
    }

    static func existingDirectories(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.filter { url in
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
            return seen.insert(url.standardizedFileURL.path).inserted
        }
    }

    static func modificationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }
}
