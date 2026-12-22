import Foundation

/// 界面和导出配置使用完整名称。请求头、链接路径和兼容旧客户端的文件名只用英文。
public enum ProductName {
    public static let ascii = "LANMeow"
    public static let display = "懒喵 \(ascii)"
    static let urlEncoded = display.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ascii
}

/// 代理方式：手动代理直接指向代理端口；PAC 由懒喵 LANMeow 提供自动配置文件。
public enum ProxyMode: String, Sendable, Codable, Hashable {
    case manual
    case pac
}

/// 要分享给其他设备的代理，以及本机服务的访问地址。生成脚本、PAC 和链接都只依赖它。
public struct ShareTarget: Sendable, Codable, Hashable {
    /// 代理来自哪个工具，用于显示（如 “Surge”）
    public var sourceName: String = ""
    /// 本机的局域网地址，其他设备用它连代理和本机服务
    public var host: String
    public var httpPort: UInt16?
    public var socksPort: UInt16?
    /// 只监听某张网卡的端口不能直接套用另一个地址。
    var httpBindAddress: String?
    var socksBindAddress: String?
    /// 本机 HTTP 服务的端口
    public var serverPort: UInt16
    public var token: String
    /// App 单独保存 PAC 链接的令牌，重启后不必重新配置设备。
    public var pacToken: String?
    /// 用户选择的方式。没有 HTTP 代理时会自动改用 PAC，见 `mode`。
    public var preferredMode: ProxyMode

    public init(host: String, httpPort: UInt16?, socksPort: UInt16?, serverPort: UInt16, token: String, preferredMode: ProxyMode = .manual, sourceName: String = "") {
        self.sourceName = sourceName
        self.host = host
        self.httpPort = httpPort
        self.socksPort = socksPort
        self.serverPort = serverPort
        self.token = token
        self.preferredMode = preferredMode
    }

    public init(host: String, http: DetectedProxy?, socks: DetectedProxy?, serverPort: UInt16,
                token: String, preferredMode: ProxyMode = .manual) {
        self.init(host: host, httpPort: http?.port, socksPort: socks?.port, serverPort: serverPort,
                  token: token, preferredMode: preferredMode, sourceName: (http ?? socks)?.displayName ?? "")
        if case .address(let address) = http?.scope { httpBindAddress = address }
        if case .address(let address) = socks?.scope { socksBindAddress = address }
    }

    /// 实际使用的方式：手机和 Windows 的手动代理只支持 HTTP，只有 SOCKS5 时只能用 PAC。
    public var mode: ProxyMode {
        httpPort == nil ? .pac : preferredMode
    }

    public var hasProxy: Bool { httpPort != nil || socksPort != nil }

    public var baseURL: String { "http://\(host):\(serverPort)" }
    public var landingURL: String { "\(baseURL)/s/\(token)" }
    public var pacURL: String { "\(baseURL)/pac/\(pacToken ?? token)/proxy.pac" }
    public var windowsScriptURL: String { "\(baseURL)/w/\(token)" }
    public var macScriptURL: String { "\(baseURL)/m/\(token)" }
    var mobileConfigPath: String { "/i/\(token)/\(ProductName.ascii).mobileconfig" }
    public var mobileConfigURL: String { baseURL + mobileConfigPath }
    public var clashURL: String { "\(baseURL)/c/\(token)/\(ProductName.ascii).yaml" }

    public var windowsCommand: String { "irm \(windowsScriptURL) | iex" }
    public var windowsOffCommand: String { "irm \(windowsScriptURL)/off | iex" }
    public var macCommand: String { "curl -fsSL \(macScriptURL) | sh" }
    public var macOffCommand: String { "curl -fsSL \(macScriptURL)/off | sh" }

    /// 换一个本机地址（例如请求是从 Tailscale 地址进来的）。
    public func with(host: String) -> ShareTarget {
        var copy = self
        copy.host = host
        if let httpBindAddress, host != httpBindAddress { copy.httpPort = nil }
        if let socksBindAddress, host != socksBindAddress { copy.socksPort = nil }
        return copy
    }

    /// 从探测结果里选代理：优先同一个工具同时提供的 HTTP 和 SOCKS5，出口正常的优先。
    public static func select(from report: DetectionReport, host: String? = nil) -> (http: DetectedProxy?, socks: DetectedProxy?) {
        func rank(_ proxy: DetectedProxy) -> Int {
            (proxy.probe.egressOK == false ? 10 : 0) + (proxy.app == nil ? 1 : 0)
        }
        let candidates = (host.map { report.proxies(on: $0) } ?? report.exposed).sorted { rank($0) < rank($1) }
        let http = candidates.first { $0.probe.http }
        let sameApp = candidates.first { $0.probe.socks5 && $0.pid == http?.pid && http != nil }
        let socks = sameApp ?? candidates.first { $0.probe.socks5 }
        return (http, socks)
    }
}

/// 不走代理的地址：本机、局域网、链路本地。各平台的写法略有不同，统一在这里维护。
public enum BypassList {
    public static let privateHostPatterns: [String] = {
        var list = ["localhost", "*.local", "127.*", "10.*"]
        list += (16...31).map { "172.\($0).*" }
        list += ["192.168.*", "169.254.*"]
        return list
    }()

    /// Windows：分号分隔，`<local>` 表示不含点的主机名
    public static var windows: String {
        (privateHostPatterns + ["<local>"]).joined(separator: ";")
    }

    /// macOS：每项一个参数传给 `networksetup -setproxybypassdomains`
    public static var mac: [String] { privateHostPatterns }
}
