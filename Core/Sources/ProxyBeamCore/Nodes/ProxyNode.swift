import Foundation

/// 统一的代理节点模型。Surge 和 Clash 配置都解析成它，各种导出格式都只读它。
public struct ProxyNode: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable, CaseIterable {
        case http, socks5, shadowsocks, vmess, vless, trojan, snell, wireguard, ssh, hysteria2, tuic, anytls
        /// 解析得出、但其他客户端都不支持或没有意义的类型（direct、tailscale 等），只用于报告
        case unsupported
    }

    public struct TLS: Sendable, Hashable {
        public var enabled = false
        public var sni: String?
        public var skipCertVerify = false
        public var alpn: [String] = []
        /// reality
        public var realityPublicKey: String?
        public var realityShortID: String?
        /// uTLS 指纹，reality 必须有；Surge 里不写，导出时默认 chrome
        public var fingerprint: String?

        public var isReality: Bool { realityPublicKey != nil }
    }

    public struct WebSocket: Sendable, Hashable {
        public var path = "/"
        /// 只保留 Host，其他请求头各客户端支持不一
        public var host: String?
    }

    /// simple-obfs（ss、snell 共用）
    public struct Obfs: Sendable, Hashable {
        public var mode: String // http / tls
        public var host: String?
    }

    public struct WireGuard: Sendable, Hashable {
        public var privateKey: String
        public var selfIP: String?
        public var selfIPv6: String?
        public var dnsServers: [String] = []
        public var mtu: Int?
        public var peerPublicKey: String
        public var presharedKey: String?
        public var allowedIPs: [String] = ["0.0.0.0/0", "::/0"]
        public var keepalive: Int?
        /// Surge 的 client-id（如 `83/12/235`），即其他客户端里的 reserved
        public var reserved: [Int] = []
        /// 段里有不止一个 peer 时为 true，只用第一个
        public var extraPeers = false
    }

    public var name: String
    public var kind: Kind
    /// 配置里的原始类型名（Surge 的 `custom`、`https`，Clash 的 `ssr` 等），报告用
    public var surgeType: String
    public var server: String = ""
    public var port: Int = 0

    public var username: String?
    public var password: String?
    /// vmess / vless / tuic
    public var uuid: String?
    /// shadowsocks
    public var cipher: String?
    /// snell
    public var snellVersion: Int?
    public var obfs: Obfs?
    public var tls = TLS()
    public var ws: WebSocket?
    /// vless
    public var flow: String?
    /// vless 加密（Xray 的 `mlkem768x25519plus...`），none 时为 nil
    public var vlessEncryption: String?
    public var tfo = false
    public var wireguard: WireGuard?
    /// ssh：Surge 里是密钥名称，内容读不到；Clash 里写的路径读不到时也记在这里。`sshPrivateKey` 由用户选的文件填入
    public var sshKeyName: String?
    public var sshPrivateKey: String?
    /// hysteria2 端口跳跃，如 `20000-30000`
    public var portHopping: String?
    public var udp = true

    /// 目标格式都不支持、导出时丢掉的参数（如 tfo、reuse）
    public var droppedParameters: [String] = []
    /// Surge 写法的配置行（`名称 = 类型, ...`），Shadowrocket 直接沿用。Surge 来源是原文，Clash 来源由 `SurgeLineWriter` 生成
    public var surgeLine: String = ""
    /// wireguard 节点引用的 `[WireGuard xxx]` 段原文，Shadowrocket 直接沿用
    public var surgeSection: String?

    /// 不支持的原因（kind == .unsupported 时）
    public var unsupportedReason: String?

    /// 名称在一次解析里唯一，直接当 id
    public var id: String { name }

    public init(name: String, kind: Kind, surgeType: String) {
        self.name = name
        self.kind = kind
        self.surgeType = surgeType
    }

    /// 地址的显示形式：`example.com:443`
    public var endpoint: String {
        server.contains(":") ? "[\(server)]:\(port)" : "\(server):\(port)"
    }

    /// 由懒喵 LANMeow 探测到的 Mac 局域网代理。优先 SOCKS5（支持 UDP），否则 HTTP。
    public static func lan(_ target: ShareTarget, name: String? = nil) -> ProxyNode? {
        let title = name ?? (target.sourceName.isEmpty ? "Mac 代理" : "Mac · \(target.sourceName)")
        if let port = target.socksPort {
            var node = ProxyNode(name: title, kind: .socks5, surgeType: "socks5")
            node.server = target.host
            node.port = Int(port)
            node.surgeLine = "\(title) = socks5, \(target.host), \(port)"
            return node
        }
        if let port = target.httpPort {
            var node = ProxyNode(name: title, kind: .http, surgeType: "http")
            node.server = target.host
            node.port = Int(port)
            node.udp = false
            node.surgeLine = "\(title) = http, \(target.host), \(port)"
            return node
        }
        return nil
    }
}

extension ProxyNode.Kind {
    public var title: String {
        switch self {
        case .http: "HTTP"
        case .socks5: "SOCKS5"
        case .shadowsocks: "Shadowsocks"
        case .vmess: "VMess"
        case .vless: "VLESS"
        case .trojan: "Trojan"
        case .snell: "Snell"
        case .wireguard: "WireGuard"
        case .ssh: "SSH"
        case .hysteria2: "Hysteria2"
        case .tuic: "TUIC"
        case .anytls: "AnyTLS"
        case .unsupported: "不支持"
        }
    }
}

public enum SSHKeyError: Error, CustomStringConvertible {
    case unreadable(String)
    case notPrivateKey(String)

    public var description: String {
        switch self {
        case .unreadable(let path): "读不到私钥文件 \(path)"
        case .notPrivateKey(let path): "\(path) 看起来不是私钥文件（应以 -----BEGIN 开头）"
        }
    }
}

extension ProxyNode {
    /// 读一个本机私钥文件，用于 ssh 节点。
    public static func readSSHKey(at url: URL) throws -> String {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw SSHKeyError.unreadable(url.path) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("-----BEGIN"), trimmed.contains("PRIVATE KEY") else { throw SSHKeyError.notPrivateKey(url.path) }
        return trimmed + "\n"
    }
}
