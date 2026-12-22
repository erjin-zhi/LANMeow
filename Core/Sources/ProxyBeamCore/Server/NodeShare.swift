import Foundation
import Synchronization

/// 节点共享开关。节点里有服务器地址和密码，所以和落地页分开控制：
/// - 默认关闭；关闭时 `/n/...` 一律 404，和 token 错误时一样
/// - 每次打开都换一个新 token，关掉再打开，旧链接全部作废
/// - 共享打开时勾选的节点快照，只有自动生成的 Mac 节点跟随本机代理变化
/// - 到时间自动关闭，也可以设成被读取一次后关闭
public final class NodeShare: Sendable {
    public struct Access: Sendable, Hashable, Identifiable {
        public let id = UUID()
        public let date: Date
        /// 来源 IP，拿不到时为「未知」
        public let remote: String
        public let format: NodeFormat
    }

    public struct Status: Sendable, Hashable {
        public var token: String
        public var nodeCount: Int
        public var openedAt: Date
        /// nil 表示不自动关闭
        public var expiresAt: Date?
        public var closeAfterRead: Bool
    }

    private struct State {
        var token: String
        var nodes: [ProxyNode]
        let includesLAN: Bool
        var lanNode: ProxyNode?
        var openedAt: Date
        var expiresAt: Date?
        var closeAfterRead: Bool
    }

    private let state = Mutex<State?>(nil)
    private let log = Mutex<[Access]>([])
    /// 状态变化时通知 App（读取、自动关闭），在任意线程调用
    private let onChange = Mutex<(@Sendable () -> Void)?>(nil)

    public init() {}

    public func setOnChange(_ handler: (@Sendable () -> Void)?) {
        onChange.withLock { $0 = handler }
    }

    /// 打开共享，返回新的 token。`autoCloseMinutes` 为 0 表示不自动关闭。
    @discardableResult
    public func open(nodes: [ProxyNode], lanNode: ProxyNode? = nil, autoCloseMinutes: Int, closeAfterRead: Bool, now: Date = Date()) -> String {
        let token = Token.generate(length: 16)
        let expires = autoCloseMinutes > 0 ? now.addingTimeInterval(Double(autoCloseMinutes * 60)) : nil
        state.withLock {
            $0 = State(token: token, nodes: nodes, includesLAN: lanNode != nil, lanNode: lanNode,
                       openedAt: now, expiresAt: expires, closeAfterRead: closeAfterRead)
        }
        log.withLock { $0 = [] }
        notify()
        return token
    }

    /// 只更新开启时选中的 Mac 节点，不替换配置中的同名节点，也不重新计时。
    public func updateLANNode(_ node: ProxyNode?) {
        let changed = state.withLock { current in
            guard let value = current, value.includesLAN else { return false }
            let next = value.nodes.contains(where: { $0.name == node?.name }) ? nil : node
            guard next != value.lanNode else { return false }
            if next == nil && value.nodes.isEmpty {
                current = nil
            } else {
                current?.lanNode = next
            }
            return true
        }
        if changed { notify() }
    }

    public func close() {
        let wasOpen = state.withLock { current in
            defer { current = nil }
            return current != nil
        }
        if wasOpen { notify() }
    }

    /// 当前状态；已过期的顺便关掉。
    public func status(now: Date = Date()) -> Status? {
        expireIfNeeded(now: now)
        return state.withLock { current in
            current.map {
                Status(token: $0.token, nodeCount: $0.nodes.count + ($0.lanNode == nil ? 0 : 1),
                       openedAt: $0.openedAt, expiresAt: $0.expiresAt, closeAfterRead: $0.closeAfterRead)
            }
        }
    }

    public var isOpen: Bool { status() != nil }

    /// 读取记录，最新的在前
    public var accesses: [Access] { log.withLock { $0.reversed() } }

    /// 服务端用：校验 token，返回转换结果。关闭、过期、token 不对都返回 nil。
    func read(token: String, format: NodeFormat, remote: String?, now: Date = Date()) -> ConversionResult? {
        expireIfNeeded(now: now)
        let nodes: [ProxyNode]? = state.withLock { current in
            guard let value = current, Token.matches(token, value.token) else { return nil }
            if value.closeAfterRead { current = nil }
            if let lanNode = value.lanNode { return [lanNode] + value.nodes }
            return value.nodes
        }
        guard let nodes else { return nil }
        log.withLock { $0.append(Access(date: now, remote: remote ?? "未知", format: format)) }
        notify()
        return NodeConverter.convert(nodes, to: format)
    }

    private func expireIfNeeded(now: Date) {
        let expired = state.withLock { current -> Bool in
            guard let expires = current?.expiresAt, now >= expires else { return false }
            current = nil
            return true
        }
        if expired { notify() }
    }

    private func notify() {
        onChange.withLock { $0 }?()
    }

    // MARK: - 链接

    /// 网址里的文件名 → 格式。`sub` 是 Base64 订阅的简写。
    static func format(forFile file: String) -> NodeFormat? {
        if file == "sub" { return .uriBase64 }
        return NodeFormat.allCases.first { $0.fileName == file }
    }

    public static func url(baseURL: String, token: String, format: NodeFormat) -> String {
        "\(baseURL)/n/\(token)/\(format == .uriBase64 ? "sub" : format.fileName)"
    }

    /// 各客户端的一键导入链接
    public enum ImportApp: String, CaseIterable, Sendable, Identifiable {
        case clash, stash, singBox, shadowrocket, v2ray

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .clash: "FlClash / Clash Verge / Clash Party"
            case .stash: "Stash"
            case .singBox: "sing-box"
            case .shadowrocket: "Shadowrocket"
            case .v2ray: "v2rayN / v2rayNG / Hiddify"
            }
        }

        public var format: NodeFormat {
            switch self {
            case .clash, .stash: .mihomo
            case .singBox: .singBox
            case .shadowrocket, .v2ray: .uriBase64
            }
        }

        /// 扫码或点击后的内容。Shadowrocket、v2ray 系直接认订阅网址。
        public func link(baseURL: String, token: String) -> String {
            let url = NodeShare.url(baseURL: baseURL, token: token, format: format)
            let encoded = url.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? url
            switch self {
            case .clash: return "clash://install-config?url=\(encoded)&name=\(ProductName.urlEncoded)-nodes"
            case .stash: return "stash://install-config?url=\(encoded)"
            case .singBox: return "sing-box://import-remote-profile?url=\(encoded)#\(ProductName.urlEncoded)"
            case .shadowrocket, .v2ray: return url
            }
        }
    }
}
