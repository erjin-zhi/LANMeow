import AppKit
import Foundation
import Observation
import ProxyBeamCore
import ServiceManagement

/// App 的全部状态：探测结果、当前分享的代理、服务状态、Wi-Fi、下载缓存和设置。
@MainActor
@Observable
final class AppModel {
    enum ServerState: Equatable {
        case stopped(reason: String?)
        case starting
        case running(port: Int)
        case failed(String)

        var isRunning: Bool { if case .running = self { true } else { false } }
    }

    // MARK: 设置（UserDefaults）

    private(set) var port: Int = UserDefaults.standard.object(forKey: "port") as? Int ?? Int(ShareServer.defaultPort) {
        didSet { UserDefaults.standard.set(port, forKey: "port") }
    }
    /// 0 表示不自动停止
    var idleMinutes: Int = UserDefaults.standard.object(forKey: "idleMinutes") as? Int ?? 30 {
        didSet { UserDefaults.standard.set(idleMinutes, forKey: "idleMinutes") }
    }
    var mode: ProxyMode = ProxyMode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .manual {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "mode"); applyTarget() }
    }
    var cacheEnabled: Bool = UserDefaults.standard.object(forKey: "cacheEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(cacheEnabled, forKey: "cacheEnabled"); applyRelaySettings() }
    }
    var cacheLimitGB: Int = UserDefaults.standard.object(forKey: "cacheLimitGB") as? Int ?? 2 {
        didSet { UserDefaults.standard.set(cacheLimitGB, forKey: "cacheLimitGB"); applyRelaySettings() }
    }

    // MARK: 探测与分享

    private(set) var report: DetectionReport?
    private(set) var isDetecting = false
    var selectedAddress: String? { didSet { refreshPorts() } }

    // 自动探测时没有找到端口和用户明确选了“不使用”需要分开记录。
    private struct PortChoice {
        var port: UInt16?
        var disabled = false

        mutating func refresh(_ available: [DetectedProxy], suggested: DetectedProxy?) {
            if !disabled, !available.contains(where: { $0.port == port }) { port = suggested?.port }
        }
    }
    private var http = PortChoice()
    private var socks = PortChoice()
    var selectedHTTPPort: UInt16? {
        get { http.port }
        set { http = PortChoice(port: newValue, disabled: newValue == nil); applyTarget() }
    }
    var selectedSOCKSPort: UInt16? {
        get { socks.port }
        set { socks = PortChoice(port: newValue, disabled: newValue == nil); applyTarget() }
    }

    private(set) var serverState: ServerState = .stopped(reason: nil)
    private var hasLaunched = false
    private(set) var changingPort = false
    var serverBusy: Bool { changingPort || serverState == .starting }
    let token = Token.generate()
    private let pacToken: String = {
        if let saved = UserDefaults.standard.string(forKey: "pacToken") { return saved }
        let value = Token.generate(length: 16)
        UserDefaults.standard.set(value, forKey: "pacToken")
        return value
    }()

    // MARK: Wi-Fi（只在内存里）

    var wifiSSID = "" {
        didSet {
            guard wifiSSID != oldValue else { return }
            isOpenNetwork = false
            wifiPassword = ""
        }
    }
    var isOpenNetwork = false {
        didSet { if isOpenNetwork != oldValue { wifiPassword = "" } }
    }
    var wifiPassword = "" {
        didSet {
            passwordRequest = nil
            context.updateWiFi(wifiConfig)
        }
    }
    private var passwordRequest: UUID?
    var readingPassword: Bool { passwordRequest != nil }
    private(set) var savedNetworks: [String] = []

    // MARK: 下载

    let relay = DownloadRelay()
    private(set) var listings: [ClientPlatform: DownloadRelay.Listing] = [:]
    private(set) var loadingPlatforms: Set<ClientPlatform> = []
    private(set) var prefetching: Set<String> = []
    private(set) var cacheStatus = DownloadRelay.Status(activeDownloads: 0, cacheBytes: 0, cachedFiles: 0)
    var lastError: String?

    private let context: ShareContext
    private var controller = ServerController()
    private var idleTask: Task<Void, Never>?

    // MARK: 节点转换

    let nodes: NodesModel

    init() {
        context = ShareContext(relay: relay)
        nodes = NodesModel(share: context.nodeShare)
        applyRelaySettings()
        nodes.lanTarget = { [weak self] in self?.target }
        nodes.serverBaseURL = { [weak self] in self?.serverBaseURL }
    }

    // MARK: 计算属性

    /// 撤销脚本只依赖本机服务。即使上游代理已经退出，也能恢复电脑之前的设置。
    var serviceTarget: ShareTarget? {
        guard let host = selectedAddress else { return nil }
        let http = httpProxies.first { $0.port == selectedHTTPPort }
        let socks = socksProxies.first { $0.port == selectedSOCKSPort }
        var target = ShareTarget(host: host, http: http, socks: socks, serverPort: UInt16(clamping: serverPort),
                                 token: token, preferredMode: mode)
        target.pacToken = pacToken
        return target
    }

    var target: ShareTarget? {
        guard let current = serviceTarget, current.hasProxy else { return nil }
        return current
    }

    var canDownloadProfile: Bool { serverState.isRunning && target != nil && wifiConfig != nil }

    /// 服务正在用的端口（运行中以实际端口为准）
    var serverPort: Int {
        if case .running(let actual) = serverState { return actual }
        return port
    }

    /// 本机共享服务的地址，服务没在运行时为 nil
    var serverBaseURL: String? {
        guard serverState.isRunning, let host = selectedAddress else { return nil }
        return "http://\(host):\(serverPort)"
    }

    var reachableAddresses: [InterfaceAddress] {
        report?.interfaces.filter(\.isReachableFromOtherDevices) ?? []
    }

    var availableProxies: [DetectedProxy] {
        guard let selectedAddress else { return [] }
        return report?.proxies(on: selectedAddress) ?? []
    }
    var httpProxies: [DetectedProxy] { availableProxies.filter(\.probe.http) }
    var socksProxies: [DetectedProxy] { availableProxies.filter(\.probe.socks5) }

    var wifiConfig: WiFiConfig? {
        guard isOpenNetwork || !wifiPassword.isEmpty else { return nil }
        let config = WiFiConfig(ssid: wifiSSID.trimmingCharacters(in: .whitespaces), password: isOpenNetwork ? "" : wifiPassword)
        return config.isValid ? config : nil
    }

    var wifiProblem: String? {
        let ssid = wifiSSID.trimmingCharacters(in: .whitespaces)
        if ssid.isEmpty { return nil }
        if ssid.utf8.count > 32 { return "Wi-Fi 名称太长（最多 32 字节）" }
        if !wifiPassword.isEmpty && !(8...63).contains(wifiPassword.count) { return "Wi-Fi 密码应为 8–63 位" }
        return nil
    }

    var sourceName: String { target?.sourceName ?? "" }

    var proxyHint: String {
        if selectedAddress == nil { return "请选择本机地址，或连接局域网后重新探测。" }
        if !httpProxies.isEmpty || !socksProxies.isEmpty { return "请在「代理」页选择要使用的 HTTP 或 SOCKS5 端口。" }
        if let report, !report.exposed.isEmpty { return "当前地址没有可用的代理端口，请切换本机地址或检查代理的监听范围。" }
        return "请在代理工具里打开「允许局域网连接」，然后点「刷新探测」。"
    }

    var menuBarSymbol: String {
        // 节点共享期间换成实心图标，提醒用户还开着
        if nodes.isSharing && serverState.isRunning { return "antenna.radiowaves.left.and.right.circle.fill" }
        if let report, report.exposed.isEmpty { return "exclamationmark.triangle" }
        return serverState.isRunning ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash"
    }

    var statusText: String {
        switch serverState {
        case .running: target == nil ? "运行中 · 没有可分享的代理" : "运行中"
        case .starting: "正在启动…"
        case .stopped(let reason): reason ?? "已停止"
        case .failed(let message): message
        }
    }

    // MARK: 生命周期

    func launch() async {
        guard !hasLaunched else { return }
        hasLaunched = true
        savedNetworks = WiFiInfo.preferredNetworks()
        if wifiSSID.isEmpty {
            wifiSSID = WiFiInfo.currentSSID() ?? ""
        }
        await detect()
        await startServer()
        startIdleWatch()
        nodes.refreshFiles()
    }

    func detect() async {
        guard !isDetecting else { return }
        isDetecting = true
        defer { isDetecting = false }
        let excluded: Set<UInt16> = [UInt16(clamping: serverPort)]
        applyReport(await ProxyDetector(excludedPorts: excluded).run())
    }

    func applyReport(_ result: DetectionReport) {
        report = result
        let addresses = Set(reachableAddresses.map(\.address))
        context.updateLocalAddresses(addresses)
        if let selectedAddress, addresses.contains(selectedAddress) {
            refreshPorts()
        } else {
            selectedAddress = result.sharingAddress
        }
    }

    private func refreshPorts() {
        guard let report else { return }
        let selection = ShareTarget.select(from: report, host: selectedAddress)
        http.refresh(httpProxies, suggested: selection.http)
        socks.refresh(socksProxies, suggested: selection.socks)
        applyTarget()
    }

    func startServer() async {
        guard !serverState.isRunning, !serverBusy else { return }
        serverState = .starting
        applyTarget()
        do {
            let actual = try await controller.start(context: context, port: UInt16(clamping: port))
            context.touch()
            serverState = .running(port: actual)
            applyTarget()
        } catch {
            serverState = .failed(String(describing: error))
        }
    }

    func stopServer(reason: String? = nil) async {
        guard !serverBusy else { return }
        // 服务停了节点链接也就打不开了；顺便关掉共享，免得下次启动时还在共享
        nodes.setSharing(false)
        await controller.stop()
        serverState = .stopped(reason: reason)
    }

    func toggleServer() async {
        if serverState.isRunning { await stopServer() } else { await startServer() }
    }

    func changePort(to value: UInt16) async throws {
        guard value > 0, Int(value) != port, !serverBusy else { return }
        guard serverState.isRunning else {
            port = Int(value)
            serverState = .stopped(reason: nil)
            return
        }

        // 新端口绑定成功后再交接，失败时原服务和节点共享不受影响。
        changingPort = true
        defer { changingPort = false }
        let replacement = ServerController()
        let actual = try await replacement.start(context: context, port: value)
        let previous = controller
        controller = replacement
        port = Int(value)
        serverState = .running(port: actual)
        context.touch()
        applyTarget()
        await previous.stop()
    }

    var idleStopEnabled: Bool { idleMinutes > 0 && target?.mode != .pac }

    private func startIdleWatch() {
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self else { return }
                self.refreshCacheStatus()
                guard self.serverState.isRunning, self.idleStopEnabled, self.relay.activeDownloads == 0, !self.nodes.isSharing else { continue }
                let idle = Date().timeIntervalSince(self.context.lastActivity)
                if idle > Double(self.idleMinutes * 60) {
                    await self.stopServer(reason: "闲置 \(self.idleMinutes) 分钟，已自动停止")
                }
            }
        }
    }

    // MARK: 同步到服务

    private func applyTarget() {
        let current = serviceTarget
        context.update(current)
        relay.updateProxy(DownloadRelay.proxy(for: current))
        nodes.updateLANNode()
    }

    private func applyRelaySettings() {
        let enabled = cacheEnabled
        let limit = Int64(cacheLimitGB) * 1024 * 1024 * 1024
        relay.updateSettings { settings in
            settings.cacheEnabled = enabled
            settings.cacheLimitBytes = limit
        }
    }

    // MARK: Wi-Fi

    func readPasswordFromKeychain(using lookup: @escaping @Sendable (String) -> String? = WiFiInfo.passwordFromKeychain) async {
        let ssid = wifiSSID.trimmingCharacters(in: .whitespaces)
        guard !ssid.isEmpty, !isOpenNetwork, !readingPassword else { return }
        let request = UUID()
        passwordRequest = request
        let password = await Task.detached { lookup(ssid) }.value
        guard passwordRequest == request else { return }
        passwordRequest = nil
        if let password {
            wifiPassword = password
        } else {
            lastError = "钥匙串里没有找到「\(ssid)」的密码，或者你拒绝了授权。"
        }
    }

    // MARK: 下载

    func loadListing(_ platform: ClientPlatform, refreshVersions: Bool = false) async {
        guard !loadingPlatforms.contains(platform) else { return }
        loadingPlatforms.insert(platform)
        defer { loadingPlatforms.remove(platform) }
        listings[platform] = await relay.listing(for: platform, linkPrefix: "/dl/\(token)", forceRefresh: refreshVersions)
        refreshCacheStatus()
    }

    func prefetch(client: String, file: String, platform: ClientPlatform) async {
        let key = "\(client)/\(file)"
        prefetching.insert(key)
        defer { prefetching.remove(key) }
        do {
            try await relay.prefetch(clientID: client, assetName: file)
        } catch {
            lastError = "预下载 \(file) 失败：\(error)"
        }
        await loadListing(platform)
    }

    func clearCache() async {
        relay.clearCache()
        refreshCacheStatus()
        for platform in listings.keys { await loadListing(platform) }
    }

    func refreshCacheStatus() {
        cacheStatus = relay.status
    }

    // MARK: 其他

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                lastError = "开机启动设置失败：\(error.localizedDescription)"
            }
        }
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
