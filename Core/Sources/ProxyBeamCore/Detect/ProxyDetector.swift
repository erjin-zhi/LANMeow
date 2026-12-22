import Foundation

/// 探测到的一个代理端口。
public struct DetectedProxy: Sendable, Codable, Hashable {
    public var port: UInt16
    public var scope: BindScope
    public var pid: Int32
    public var processName: String
    public var app: KnownApp?
    public var probe: ProbeResult

    public var displayName: String { app?.displayName ?? processName }
    public var isExposed: Bool { scope.isExposed }
    public var lanHint: String { app?.lanHint ?? "在这个代理工具里开启局域网访问，让它监听 0.0.0.0" }
}

public struct DetectionReport: Sendable, Codable {
    public var date: Date
    public var interfaces: [InterfaceAddress]
    public var preferredAddress: InterfaceAddress?
    /// 已对局域网开放、可以直接分享的代理
    public var exposed: [DetectedProxy]
    /// 只监听在 127.0.0.1 上的代理端口：已知代理工具的（该工具没有任何对外开放的代理时才列出），
    /// 以及常见端口兜底探测发现的
    public var loopbackOnly: [DetectedProxy]

    public func proxies(on address: String) -> [DetectedProxy] {
        exposed.filter { $0.scope == .any || $0.scope == .address(address) }
    }

    /// 默认网卡上没有可用端口时，优先选实际监听代理的网卡。
    public var sharingAddress: String? {
        if let preferred = preferredAddress?.address, !proxies(on: preferred).isEmpty { return preferred }
        return interfaces.first { $0.isReachableFromOtherDevices && !proxies(on: $0.address).isEmpty }?.address
            ?? preferredAddress?.address
    }
}

public struct ProxyDetector: Sendable {
    public var options: ProbeOptions
    /// 不参与探测的端口（例如本机提供的 HTTP 服务）
    public var excludedPorts: Set<UInt16>

    /// 常见代理软件的默认端口。lsof 看不到的进程（例如以 root 运行的代理内核）靠它兜底。
    public static let wellKnownPorts: [UInt16] = [
        1080, 1086, 1087, 2080, 6152, 6153, 7890, 7891, 7892, 7893, 7897, 7898, 7899,
        8888, 9050, 10808, 10809, 20170, 20171, 20172,
    ]

    public init(options: ProbeOptions = .init(), excludedPorts: Set<UInt16> = []) {
        self.options = options
        self.excludedPorts = excludedPorts
    }

    public func run() async -> DetectionReport {
        let interfaces = NetworkInterfaces.current()
        let preferred = NetworkInterfaces.preferred(from: interfaces)
        let candidates = Self.candidates(from: ListenerScanner.scan(), excluding: excludedPorts)
        let options = self.options

        let probed = await withTaskGroup(of: DetectedProxy?.self) { group in
            for candidate in candidates {
                group.addTask {
                    let result = await ProxyProbe.probe(host: candidate.probeHost, port: candidate.port, options: options)
                    guard result.isProxy else { return nil }
                    var scope = candidate.scope
                    if candidate.isFallback, let lan = preferred?.address {
                        // 不知道它监听在哪：能从局域网地址连上，就当作已对外开放。
                        let reachable = await ProxyProbe.canConnect(host: lan, port: candidate.port, timeout: options.handshakeTimeout)
                        scope = reachable ? .address(lan) : .loopback
                    }
                    return DetectedProxy(
                        port: candidate.port,
                        scope: scope,
                        pid: candidate.pid,
                        processName: candidate.process,
                        app: candidate.app,
                        probe: result
                    )
                }
            }
            var found: [DetectedProxy] = []
            for await item in group {
                if let item { found.append(item) }
            }
            return found
        }

        let exposed = Self.sorted(probed.filter(\.isExposed))
        let appsWithExposedProxy = Set(exposed.compactMap { $0.app?.id })
        let loopbackOnly = Self.sorted(probed.filter { proxy in
            guard !proxy.isExposed else { return false }
            guard let app = proxy.app else { return true }
            return !appsWithExposedProxy.contains(app.id)
        })

        return DetectionReport(
            date: Date(),
            interfaces: interfaces,
            preferredAddress: preferred,
            exposed: exposed,
            loopbackOnly: loopbackOnly
        )
    }

    struct Candidate: Sendable, Hashable {
        var port: UInt16
        var scope: BindScope
        var pid: Int32
        var process: String
        var app: KnownApp?
        var probeHost: String
        /// 来自常见端口兜底，不知道进程和监听地址
        var isFallback = false
    }

    /// 同一端口可能有多条监听（IPv4、IPv6、多个 fd），合并成一个候选。
    /// 对外开放的端口全部探测；只监听回环的端口，只探测已知代理工具的（用来给出“未开放局域网”的提示）。
    static func candidates(from listeners: [Listener], excluding excluded: Set<UInt16>) -> [Candidate] {
        let byPort = Dictionary(grouping: listeners.filter { !excluded.contains($0.port) }, by: \.port)
        // 已经有对外端口的进程，它的回环端口多半是内部用的（如 Surge 的控制接口），不去探测，
        // 既省时间，也避免往别人的内部接口发无关数据。
        let pidsWithExposedPorts = Set(listeners.filter { $0.scope.isExposed && !$0.isIPv6Only }.map(\.pid))
        var result: [Candidate] = []
        for (port, group) in byPort {
            // IPv4 能连上的监听才有意义：tcp6 且只绑 IPv6 的跳过。
            let usable = group.filter { !$0.isIPv6Only }
            guard !usable.isEmpty else { continue }

            let chosen = usable.first { $0.scope == .any }
                ?? usable.first { if case .address(let ip) = $0.scope { InterfaceAddress.octets(ip) != nil } else { false } }
                ?? usable.first { $0.scope == .loopback }
            guard let listener = chosen else { continue }

            let scope = listener.scope
            let app = KnownApp.match(processName: listener.process)
            if scope == .loopback && (app == nil || pidsWithExposedPorts.contains(listener.pid)) { continue }

            let probeHost: String
            switch scope {
            case .any, .loopback: probeHost = "127.0.0.1"
            case .address(let ip): probeHost = ip
            }
            result.append(Candidate(port: port, scope: scope, pid: listener.pid, process: listener.process, app: app, probeHost: probeHost))
        }
        // 只要端口出现在列表里（哪怕只是 IPv6 或被排除），就不再兜底探测。
        let listed = Set(listeners.map(\.port)).union(excluded)
        for port in wellKnownPorts where !listed.contains(port) {
            result.append(Candidate(port: port, scope: .loopback, pid: 0, process: "未知进程", app: nil, probeHost: "127.0.0.1", isFallback: true))
        }
        return result.sorted { $0.port < $1.port }
    }

    /// 已知工具排前面，同一工具内 HTTP 在前，其余按端口排序。
    static func sorted(_ list: [DetectedProxy]) -> [DetectedProxy] {
        list.sorted { a, b in
            if (a.app == nil) != (b.app == nil) { return a.app != nil }
            if a.displayName != b.displayName { return a.displayName < b.displayName }
            if a.probe.http != b.probe.http { return a.probe.http }
            return a.port < b.port
        }
    }
}
