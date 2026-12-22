import ProxyBeamCore
import SwiftUI

enum SidebarItem: String, CaseIterable, Identifiable, Hashable {
    case overview, proxies, iphone, android, computer, downloads, nodes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "概览"
        case .proxies: "代理"
        case .iphone: "iPhone"
        case .android: "安卓"
        case .computer: "电脑"
        case .downloads: "客户端下载"
        case .nodes: "节点转换"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "qrcode"
        case .proxies: "antenna.radiowaves.left.and.right"
        case .iphone: "iphone"
        case .android: "smartphone"
        case .computer: "laptopcomputer"
        case .downloads: "arrow.down.circle"
        case .nodes: "arrow.left.arrow.right.square"
        }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: SidebarItem? = .overview

    var body: some View {
        NavigationSplitView {
            List(SidebarItem.allCases, selection: $selection) { item in
                Label(item.title, systemImage: item.symbol).tag(item)
            }
            // 统一单色线条图标：多色 / 分层渲染的符号（如 desktopcomputer）在侧边栏里会深浅不一
            .symbolRenderingMode(.monochrome)
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
        } detail: {
            Group {
                switch selection ?? .overview {
                case .overview: OverviewView(selection: $selection)
                case .proxies: ProxiesView()
                case .iphone: IPhoneView()
                case .android: AndroidView()
                case .computer: ComputerView()
                case .downloads: DownloadsView()
                case .nodes: NodesView()
                }
            }
            .navigationTitle((selection ?? .overview).title)
        }
        .toolbar { MainToolbar() }
        .frame(minWidth: 760, minHeight: 520)
        .alert("出错了", isPresented: Binding(get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } })) {
            Button("好") { model.lastError = nil }
        } message: {
            Text(model.lastError ?? "")
        }
    }
}

struct MainToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        // 服务开关放在右侧工具栏组的最前面，带文字；不放在标题前面，避免一个没有说明的大开关挤着侧边栏
        ToolbarItem(placement: .primaryAction) {
            Button {
                Task { await model.toggleServer() }
            } label: {
                if model.serverState == .starting {
                    Label("正在启动", systemImage: "hourglass")
                } else if model.serverState.isRunning {
                    Label("停止服务", systemImage: "stop.fill")
                } else {
                    Label("启动服务", systemImage: "play.fill")
                }
            }
            .labelStyle(.titleAndIcon)
            .disabled(model.serverBusy)
            .help(model.statusText)
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItem(placement: .primaryAction) {
            Menu {
                Picker("本机地址", selection: Binding(
                    get: { model.selectedAddress ?? "" },
                    set: { model.selectedAddress = $0 }
                )) {
                    ForEach(model.reachableAddresses, id: \.address) { item in
                        Text("\(item.address)（\(item.kindTitle) · \(item.name)）").tag(item.address)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label(model.selectedAddress ?? "没有局域网地址", systemImage: "network")
                    .labelStyle(.titleAndIcon)
            }
            .help("其他设备通过这个地址连接这台 Mac")
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItem(placement: .primaryAction) {
            Button {
                Task { await model.detect() }
            } label: {
                if model.isDetecting {
                    ProgressView().controlSize(.small)
                } else {
                    Label("刷新探测", systemImage: "arrow.clockwise")
                }
            }
            .disabled(model.isDetecting)
            .help("重新探测本机代理")
        }
    }
}

extension InterfaceAddress {
    var kindTitle: String {
        switch kind {
        case .lan: "局域网"
        case .tailscale: "Tailscale"
        case .vpn: "VPN"
        case .virtualTUN: "虚拟网卡"
        case .loopback: "本机"
        case .linkLocal: "链路本地"
        case .other: "其他"
        }
    }
}

// MARK: - 概览

struct OverviewView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: SidebarItem?

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                if let target = model.target, model.serverState.isRunning {
                    HStack(alignment: .top, spacing: 20) {
                        PhoneAccessView(url: target.landingURL)
                        Divider()
                        ComputerAccessView(target: target)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                    .background(.quinary, in: .rect(cornerRadius: 24, style: .continuous))
                } else {
                    ContentUnavailableView {
                        Label(model.target == nil ? "没有可分享的代理" : "服务没有运行",
                              systemImage: model.target == nil ? "exclamationmark.triangle" : "pause.circle")
                    } description: {
                        Text(model.target == nil
                             ? model.proxyHint
                             : model.statusText)
                    } actions: {
                        if model.target != nil {
                            Button("启动服务") { Task { await model.startServer() } }.buttonStyle(.glassProminent)
                                .disabled(model.serverBusy)
                        } else {
                            Button("重新探测") { Task { await model.detect() } }.buttonStyle(.glassProminent)
                        }
                    }
                    .frame(minHeight: 300)
                }

                Grid(horizontalSpacing: 16, verticalSpacing: 16) {
                    GridRow {
                        summaryCard(title: "代理", symbol: SidebarItem.proxies.symbol, item: .proxies) {
                            if let target = model.target {
                                Text(target.sourceName.isEmpty ? "已选择代理" : target.sourceName).font(.headline)
                                Text([target.httpPort.map { "HTTP \(String($0))" }, target.socksPort.map { "SOCKS5 \(String($0))" }]
                                    .compactMap { $0 }.joined(separator: " · "))
                                    .foregroundStyle(.secondary)
                                Text(target.mode == .pac ? "方式：自动代理（PAC）" : "方式：手动代理").foregroundStyle(.secondary)
                            } else {
                                StatusLabel(text: "没有可用代理", tone: .warning)
                            }
                        }
                        summaryCard(title: "iPhone", symbol: SidebarItem.iphone.symbol, item: .iphone) {
                            if let wifi = model.wifiConfig {
                                StatusLabel(text: model.canDownloadProfile ? "描述文件可下载" : "Wi-Fi 已填写",
                                            tone: model.canDownloadProfile ? .ok : .idle)
                                Text("Wi-Fi：\(wifi.ssid)").foregroundStyle(.secondary).lineLimit(1)
                            } else {
                                StatusLabel(text: "需要填写 Wi-Fi", tone: .warning)
                                Text("填好后 iPhone 才能一键安装").foregroundStyle(.secondary)
                            }
                        }
                    }
                    GridRow {
                        summaryCard(title: "服务", symbol: "server.rack", item: nil) {
                            StatusLabel(text: model.statusText, tone: model.serverState.tone)
                            Text("端口 \(String(model.serverPort))").foregroundStyle(.secondary)
                            Text(model.idleStopEnabled ? "闲置 \(model.idleMinutes) 分钟后自动停止" : "不会自动停止")
                                .foregroundStyle(.secondary)
                        }
                        summaryCard(title: "客户端下载", symbol: SidebarItem.downloads.symbol, item: .downloads) {
                            Text("已缓存 \(model.cacheStatus.cachedFiles) 个文件").font(.headline)
                            Text("\(formatBytes(model.cacheStatus.cacheBytes)) / \(model.cacheLimitGB) GB").foregroundStyle(.secondary)
                            if model.cacheStatus.activeDownloads > 0 {
                                Text("\(model.cacheStatus.activeDownloads) 个下载进行中").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .onAppear { model.refreshCacheStatus() }
    }

    @ViewBuilder
    private func summaryCard(title: String, symbol: String, item: SidebarItem?, @ViewBuilder content: () -> some View) -> some View {
        let card = VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(title, systemImage: symbol)
                    .symbolRenderingMode(.monochrome)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if item != nil {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            content()
        }
        .frame(maxWidth: .infinity, minHeight: 82, alignment: .topLeading)
        .padding(16)
        .background(.quinary, in: .rect(cornerRadius: 18, style: .continuous))
        .contentShape(.rect(cornerRadius: 18, style: .continuous))

        if let item {
            // 整张卡片都可以点，跳到对应页面
            Button { selection = item } label: { card }
                .buttonStyle(.plain)
                .accessibilityLabel("打开\(title)")
        } else {
            card
        }
    }
}

private struct PhoneAccessView: View {
    let url: String

    var body: some View {
        VStack(spacing: 8) {
            Label("手机扫码", systemImage: "iphone")
                .font(.title2.weight(.semibold))
            Text("用相机扫码，按提示设置")
                .foregroundStyle(.secondary)
            QRCodeView(text: url, size: 160)
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

private struct ComputerAccessView: View {
    let target: ShareTarget

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("电脑接入", systemImage: "laptopcomputer")
                .font(.title2.weight(.semibold))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("在另一台电脑上打开")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    CopyButton(text: target.landingURL, label: "复制网址")
                        .controlSize(.small)
                        .fixedSize()
                        .help("复制网址，在另一台电脑的浏览器中打开")
                }
                Text(target.landingURL)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(.background, in: .rect(cornerRadius: 12))
            }

            Divider()
            Text("或把代理命令复制到那台电脑")
                .foregroundStyle(.secondary)
            GlassEffectContainer(spacing: 10) {
                let windows = VStack(spacing: 6) {
                    CopyButton(text: target.windowsCommand, label: "复制 Windows 命令")
                    Text("在 PowerShell 中运行").font(.caption).foregroundStyle(.secondary)
                }
                let mac = VStack(spacing: 6) {
                    CopyButton(text: target.macCommand, label: "复制 Mac 命令")
                    Text("在「终端」中运行").font(.caption).foregroundStyle(.secondary)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        windows.frame(maxWidth: .infinity)
                        mac.frame(maxWidth: .infinity)
                    }
                    VStack(spacing: 12) {
                        windows
                        mac
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
