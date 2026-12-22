import ProxyBeamCore
import SwiftUI

// MARK: - 代理

struct ProxiesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            NoProxyNotice()

            Section("要分享的代理") {
                Picker("HTTP 代理", selection: $model.selectedHTTPPort) {
                    Text("不使用").tag(UInt16?.none)
                    ForEach(model.httpProxies, id: \.port) { proxy in
                        Text("\(proxy.displayName) · \(String(proxy.port))").tag(UInt16?.some(proxy.port))
                    }
                }
                Picker("SOCKS5 代理", selection: $model.selectedSOCKSPort) {
                    Text("不使用").tag(UInt16?.none)
                    ForEach(model.socksProxies, id: \.port) { proxy in
                        Text("\(proxy.displayName) · \(String(proxy.port))").tag(UInt16?.some(proxy.port))
                    }
                }
                Picker("代理方式", selection: $model.mode) {
                    Text("手动代理").tag(ProxyMode.manual)
                    Text("自动代理（PAC）").tag(ProxyMode.pac)
                }
                .pickerStyle(.segmented)
                Text(model.target?.mode == .pac
                     ? "设备从\(ProductName.display) 读取 PAC 文件，局域网地址直连。请保持应用运行。"
                     : "设备直接连 \(model.sourceName.isEmpty ? "代理工具" : model.sourceName) 的端口，配好后关掉\(ProductName.display) 也能用。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if model.mode == .manual, model.selectedHTTPPort == nil, model.selectedSOCKSPort != nil {
                    StatusLabel(text: "只有 SOCKS5，手机和 Windows 的手动代理用不了，已自动改用 PAC", tone: .warning)
                }
            }

            Section("对局域网开放的代理") {
                if let report = model.report, !report.exposed.isEmpty {
                    ForEach(report.exposed, id: \.port) { proxy in
                        ProxyRow(proxy: proxy)
                    }
                } else if model.isDetecting {
                    ProgressView("正在探测…")
                } else {
                    Text("没有找到").foregroundStyle(.secondary)
                }
            }

            if let report = model.report, !report.loopbackOnly.isEmpty {
                Section("只监听本机、其他设备连不上") {
                    ForEach(report.loopbackOnly, id: \.port) { proxy in
                        VStack(alignment: .leading, spacing: 4) {
                            ProxyRow(proxy: proxy)
                            Text(proxy.lanHint).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if let date = model.report?.date {
                Section {
                    LabeledContent("上次探测", value: date.formatted(date: .omitted, time: .standard))
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct ProxyRow: View {
    let proxy: DetectedProxy

    var body: some View {
        LabeledContent {
            switch proxy.probe.egressOK {
            case .some(true): StatusLabel(text: "出口正常 · \(proxy.probe.latencyMs ?? 0) ms", tone: .ok)
            case .some(false): StatusLabel(text: "出口不通", tone: .error)
            case .none: StatusLabel(text: needsAuth ? "需要认证，无法分享" : "未测试", tone: needsAuth ? .warning : .idle)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(proxy.displayName).font(.headline)
                Text("\(protocols) · \(proxy.scope.displayHost):\(String(proxy.port))")
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var needsAuth: Bool { proxy.probe.httpNeedsAuth || proxy.probe.socks5NeedsAuth }

    private var protocols: String {
        var parts = proxy.probe.usableProtocols.map(\.displayName)
        if proxy.probe.httpNeedsAuth { parts.append("HTTP（需认证）") }
        if proxy.probe.socks5NeedsAuth { parts.append("SOCKS5（需认证）") }
        return parts.joined(separator: " + ")
    }
}

// MARK: - iPhone

struct IPhoneView: View {
    @Environment(AppModel.self) private var model
    @State private var showPassword = false

    var body: some View {
        @Bindable var model = model
        Form {
            NoProxyNotice()
            ServiceNotice()

            Section {
                HStack {
                    TextField("Wi-Fi 名称", text: $model.wifiSSID, prompt: Text("iPhone 连接的 Wi-Fi"))
                    if !model.savedNetworks.isEmpty {
                        Menu {
                            ForEach(model.savedNetworks, id: \.self) { name in
                                Button(name) { model.wifiSSID = name }
                            }
                        } label: {
                            Image(systemName: "chevron.up.chevron.down")
                        }
                        .menuStyle(.button)
                        .buttonStyle(.borderless)
                        .fixedSize()
                        .help("从这台 Mac 保存过的 Wi-Fi 里选")
                    }
                }
                Toggle("开放网络（无密码）", isOn: $model.isOpenNetwork)
                HStack {
                    Group {
                        if showPassword {
                            TextField("Wi-Fi 密码", text: $model.wifiPassword)
                        } else {
                            SecureField("Wi-Fi 密码", text: $model.wifiPassword)
                        }
                    }
                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(showPassword ? "隐藏密码" : "显示密码")
                }
                .disabled(model.isOpenNetwork)
                HStack {
                    Button(model.readingPassword ? "正在读取…" : "从钥匙串读取密码") { Task { await model.readPasswordFromKeychain() } }
                        .buttonStyle(.glass)
                        .disabled(model.isOpenNetwork || model.readingPassword || model.wifiSSID.trimmingCharacters(in: .whitespaces).isEmpty)
                    Spacer()
                    if let problem = model.wifiProblem {
                        StatusLabel(text: problem, tone: .warning)
                    } else if model.canDownloadProfile {
                        StatusLabel(text: "描述文件可下载", tone: .ok)
                    }
                }
            } header: {
                Text("Wi-Fi")
            } footer: {
                Text("请选择或填写 iPhone 连接的 Wi-Fi。密码仅保存在内存中，下载的描述文件会包含密码。")
            }

            Section("iPhone 上怎么做") {
                Label("用相机扫「概览」里的二维码，打开网页后点「下载 Wi-Fi 代理描述文件」", systemImage: "1.circle")
                Label("打开「设置」，点顶部的「已下载描述文件」，再点「安装」", systemImage: "2.circle")
                Label("连上这个 Wi-Fi 后，网络流量就会走 Mac 上的代理", systemImage: "3.circle")
                Text("取消：设置 → 通用 → VPN 与设备管理 → 移除「\(ProductName.display)」描述文件（旧版可能显示为「光桥」或「proxy-beam」）。也可以不装描述文件，在网页上按“手动设置”的步骤填服务器和端口。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if let target = model.target, target.mode == .manual || model.serverState.isRunning {
                Section("手动设置时填写") {
                    if target.mode == .pac {
                        CopyField(title: "自动代理 URL", value: target.pacURL)
                    } else {
                        CopyField(title: "服务器", value: target.host, large: true)
                        CopyField(title: "端口", value: target.httpPort.map(String.init) ?? "", large: true)
                    }
                }
            }

            if let app = model.relay.catalog.ios.first(where: { $0.usStoreSlug != nil }),
               let url = URL(string: app.url) {
                Section("iPhone 客户端") {
                    HStack(spacing: 12) {
                        ClientBadge(id: app.iconID)
                        Text(app.name).font(.headline)
                        Spacer()
                        Link("美区 App Store", destination: url)
                        CopyButton(text: app.url, label: "复制链接")
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 安卓

struct AndroidView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            NoProxyNotice()
            ServiceNotice()
            if let target = model.target, target.mode == .manual || model.serverState.isRunning {
                Section {
                    if target.mode == .pac {
                        CopyField(title: "PAC 网址", value: target.pacURL)
                    } else {
                        CopyField(title: "主机名", value: target.host, large: true)
                        CopyField(title: "端口", value: target.httpPort.map(String.init) ?? "", large: true)
                    }
                } header: {
                    Text("照着填（不用装 App）")
                } footer: {
                    Text("在手机的 WLAN 设置里，点当前网络 → 代理 → \(target.mode == .pac ? "自动配置" : "手动")。手机扫码打开的网页里有小米、华为、OPPO、vivo、三星、Pixel 的具体路径。")
                }

            }
            if let target = model.target, model.serverState.isRunning {
                Section {
                    CopyField(title: "配置地址", value: target.clashURL)
                    LabeledContent("导入链接") {
                        CopyButton(text: ClashRenderer.importURL(target), label: "复制导入链接")
                    }
                } header: {
                    Text("一键导入 Clash 类 App")
                } footer: {
                    Text("手机上装了 FlClash 或 Clash Meta for Android 时，在网页里点「导入到 Clash 类 App」即可。所有 App 的流量都会经 Mac 转发，SOCKS5 和 UDP 也能用。没装的话，网页里可以直接下载。")
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 电脑

struct ComputerView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            NoProxyNotice()
            ServiceNotice()
            if let target = model.serviceTarget, model.serverState.isRunning {
                Section {
                    if target.hasProxy { CommandRow(title: "设置代理", command: target.windowsCommand, prominent: true) }
                    CommandRow(title: "取消代理", command: target.windowsOffCommand)
                } header: {
                    Label("Windows（PowerShell）", systemImage: "pc")
                } footer: {
                    Text("在 Windows 上按 Win + X，打开「终端」或「Windows PowerShell」，粘贴后回车。只改当前用户的系统代理，不需要管理员权限，会先备份原设置。")
                }

                Section {
                    if target.hasProxy { CommandRow(title: "设置代理", command: target.macCommand, prominent: true) }
                    CommandRow(title: "取消代理", command: target.macOffCommand)
                } header: {
                    Label("Mac（终端）", systemImage: "laptopcomputer")
                } footer: {
                    Text("在另一台 Mac 的「终端」里粘贴后回车。会设置所有网络服务的 HTTP、HTTPS 和 SOCKS 代理，并备份原设置。提示权限不足时，把末尾的 sh 改成 sudo sh。不要在运行\(ProductName.display) 的这台 Mac 上执行。")
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct CommandRow: View {
    let title: String
    let command: String
    var prominent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            HStack(alignment: .center, spacing: 12) {
                Text(command)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
                CopyButton(text: command, label: "复制", prominent: prominent)
            }
        }
        .padding(.vertical, 4)
    }
}
