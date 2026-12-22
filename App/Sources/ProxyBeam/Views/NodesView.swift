import AppKit
import ProxyBeamCore
import SwiftUI

/// 节点转换：读 Surge 或 Clash 配置里的节点，导出成其他客户端的格式，或者临时共享给局域网里的设备。
struct NodesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var nodes = model.nodes
        Form {
            SourceSection()
            NodeListSection()
            ExportSection()
            ShareSection()
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem {
                Button {
                    nodes.refreshFiles()
                } label: {
                    Label("重新读取配置", systemImage: "arrow.triangle.2.circlepath")
                }
                .help("重新查找并读取本机的 Surge / Clash 配置")
            }
        }
        .onAppear { if nodes.profileFiles.isEmpty { nodes.refreshFiles() } }
        .alert("出错了", isPresented: Binding(get: { nodes.lastError != nil }, set: { if !$0 { nodes.lastError = nil } })) {
            Button("好") { nodes.lastError = nil }
        } message: {
            Text(nodes.lastError ?? "")
        }
    }
}

// MARK: - 来源

private struct SourceSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var nodes = model.nodes
        Section {
            LabeledContent("配置") {
                HStack {
                    Picker("配置", selection: $nodes.profileURL) {
                        if nodes.confFiles.isEmpty, nodes.profileURL == nil {
                            Text("没有找到配置").tag(URL?.none)
                        }
                        ForEach(nodes.confGroups, id: \.app) { group in
                            Section(group.app) {
                                ForEach(group.files) { file in
                                    Text(file.name).tag(URL?.some(file.url))
                                }
                            }
                        }
                        if let url = nodes.profileURL, !nodes.confFiles.contains(where: { $0.url == url }) {
                            Text(url.lastPathComponent).tag(URL?.some(url))
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Button("选择文件…") { nodes.chooseProfile() }
                        .buttonStyle(.glass)
                }
            }
            ForEach(nodes.listFiles) { file in
                Toggle(isOn: Binding(
                    get: { nodes.extraLists.contains(file.url.path) },
                    set: { on in
                        if on { nodes.extraLists.insert(file.url.path) } else { nodes.extraLists.remove(file.url.path) }
                    }
                )) {
                    Text("同时读取 \(file.name)")
                }
            }
            Toggle(isOn: $nodes.includeLAN) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("加入 Mac 局域网代理")
                    Text(model.target.map { "\(ProxyNode.lan($0)?.name ?? "")：\($0.host)" } ?? "没有探测到对局域网开放的代理")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(model.target == nil)
            if let error = nodes.loadError {
                StatusLabel(text: error, tone: .error)
            }
            ForEach(nodes.profile?.warnings ?? [], id: \.self) { warning in
                StatusLabel(text: warning, tone: .warning)
            }
        } header: {
            Text("来源")
        } footer: {
            Text("自动查找本机 Surge、FlClash、Clash Party、Clash Verge、ClashX 等的配置。只读取节点，不转换策略组和规则；Clash 的在线节点集只读已经下载到本机的。转换全部在这台 Mac 上完成，不经过任何在线服务。")
        }
    }
}

// MARK: - 节点列表

private struct NodeListSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let nodes = model.nodes
        let all = nodes.nodes
        Section {
            if all.isEmpty {
                Text(nodes.profileURL == nil ? "先选一个配置文件" : "这个配置里没有节点")
                    .foregroundStyle(.secondary)
            }
            ForEach(all) { node in
                NodeRow(node: node)
            }
        } header: {
            HStack {
                Text("节点（已选 \(nodes.selectedNodes.count) / \(all.filter { $0.kind != .unsupported }.count)）")
                Spacer()
                if !all.isEmpty {
                    Button("全选") { nodes.setAll(true) }.buttonStyle(.borderless)
                    Button("全不选") { nodes.setAll(false) }.buttonStyle(.borderless)
                }
            }
        }
    }
}

private struct NodeRow: View {
    @Environment(AppModel.self) private var model
    let node: ProxyNode

    private static let columns: [(NodeFormat, String)] = [(.mihomo, "mihomo"), (.singBox, "sing-box"), (.shadowrocket, "小火箭"), (.uri, "链接")]

    var body: some View {
        let nodes = model.nodes
        let supported = node.kind != .unsupported
        HStack(alignment: .center, spacing: 12) {
            Toggle(isOn: Binding(
                get: { supported && !nodes.excluded.contains(node.name) },
                set: { on in
                    if on { nodes.excluded.remove(node.name) } else { nodes.excluded.insert(node.name) }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(node.name).lineLimit(1)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .toggleStyle(.checkbox)
            .disabled(!supported)

            Spacer(minLength: 8)

            if node.kind == .ssh {
                if let file = nodes.sshKeyFiles[node.name] {
                    Button {
                        nodes.removeSSHKey(for: node.name)
                    } label: {
                        Label(file, systemImage: "key")
                    }
                    .buttonStyle(.borderless)
                    .help("点一下取消这个私钥")
                } else if node.sshPrivateKey != nil {
                    Button {
                        nodes.chooseSSHKey(for: node.name)
                    } label: {
                        Label("配置里的私钥", systemImage: "key")
                    }
                    .buttonStyle(.borderless)
                    .help("Clash 配置里已经带了私钥；点一下换一个")
                } else {
                    Button("选择私钥…") { nodes.chooseSSHKey(for: node.name) }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                }
            }

            if supported {
                HStack(spacing: 4) {
                    ForEach(Self.columns, id: \.0) { format, title in
                        FormatBadge(title: title, reason: NodeConverter.unsupportedReason(node, for: format))
                    }
                }
            }
        }
    }

    private var subtitle: String {
        if node.kind == .unsupported { return node.unsupportedReason ?? "不支持" }
        let address = node.server.isEmpty ? "" : " · \(node.endpoint)"
        return node.kind.title + address
    }
}

/// 某个节点在某种格式里能不能用：能用是实心的，不能用是删除线，悬停显示原因。
private struct FormatBadge: View {
    let title: String
    let reason: String?

    var body: some View {
        Text(title)
            .font(.caption2.weight(.medium))
            .strikethrough(reason != nil)
            .foregroundStyle(reason == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(reason == nil ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .capsule)
            .overlay { Capsule().strokeBorder(.quaternary) }
            .help(reason.map { "\(title)：\($0)" } ?? "\(title)：可以转换")
            .accessibilityLabel(reason.map { "\(title) 不支持：\($0)" } ?? "\(title) 支持")
    }
}

// MARK: - 导出

private struct ExportSection: View {
    @Environment(AppModel.self) private var model
    @State private var showDetails = false

    var body: some View {
        @Bindable var nodes = model.nodes
        let result = nodes.result
        Section {
            Picker("格式", selection: $nodes.format) {
                ForEach(NodeFormat.allCases) { format in
                    Text(format.title).tag(format)
                }
            }
            LabeledContent("适用于", value: nodes.format.clients)

            DisclosureGroup(isExpanded: $showDetails) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(result.report.skipped, id: \.self) { item in
                        Label {
                            Text("\(item.name)：\(item.message)")
                        } icon: {
                            Image(systemName: "minus.circle").foregroundStyle(.secondary)
                        }
                    }
                    ForEach(result.report.notes, id: \.self) { item in
                        Label {
                            Text("\(item.name)：\(item.message)")
                        } icon: {
                            Image(systemName: "info.circle").foregroundStyle(.orange)
                        }
                    }
                }
                .font(.callout)
                .textSelection(.enabled)
            } label: {
                StatusLabel(text: result.report.summary, tone: result.report.converted.isEmpty ? .warning : .ok)
            }
            .disabled(result.report.skipped.isEmpty && result.report.notes.isEmpty)

            HStack {
                Spacer()
                CopyButton(text: result.text, label: "复制内容")
                    .disabled(result.report.converted.isEmpty)
                Button {
                    nodes.export()
                } label: {
                    Label("导出文件…", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.glassProminent)
                .disabled(result.report.converted.isEmpty)
            }
        } header: {
            Text("导出")
        } footer: {
            Text("导出的文件里有节点地址和密码，只有当前用户能读。mihomo 和 sing-box 配置里只有一个包含全部节点的选择组，局域网地址直连，其余走这个组。")
        }
    }
}

// MARK: - 共享

private struct ShareSection: View {
    @Environment(AppModel.self) private var model
    @State private var qrApp: NodeShare.ImportApp = .clash

    var body: some View {
        @Bindable var nodes = model.nodes
        Section {
            Toggle(isOn: Binding(get: { nodes.isSharing }, set: { nodes.setSharing($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("共享节点给局域网设备").font(.headline)
                    if let status = nodes.shareStatus {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(statusText(status, now: context.date))
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .monospacedDigit()
                        }
                    } else {
                        Text("关闭时，谁打开节点链接都读不到")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .toggleStyle(.switch)
            .disabled(!nodes.isSharing && !nodes.canStartSharing)

            if !model.serverState.isRunning {
                HStack {
                    StatusLabel(text: "\(ProductName.display) 服务没有运行，链接打不开", tone: .warning)
                    Spacer()
                    Button("启动服务") { Task { await model.startServer() } }.buttonStyle(.glass)
                }
            } else if model.serverBaseURL == nil {
                StatusLabel(text: "没有可用的局域网地址，请连接网络后刷新探测", tone: .warning)
            }

            Picker("自动关闭", selection: $nodes.autoCloseMinutes) {
                Text("5 分钟后").tag(5)
                Text("10 分钟后").tag(10)
                Text("30 分钟后").tag(30)
                Text("不自动关闭").tag(0)
            }
            .disabled(nodes.isSharing)
            Toggle("被读取一次后就关闭", isOn: $nodes.closeAfterRead)
                .disabled(nodes.isSharing)

            if nodes.isSharing && model.serverBaseURL != nil {
                SharingDetails(qrApp: $qrApp)
            }

            if !nodes.accesses.isEmpty {
                DisclosureGroup("读取记录（\(nodes.accesses.count) 次）") {
                    ForEach(nodes.accesses) { access in
                        LabeledContent {
                            Text(access.format.title)
                        } label: {
                            Text("\(access.date.formatted(date: .omitted, time: .standard))  \(access.remote)")
                                .monospacedDigit()
                        }
                    }
                }
            } else if nodes.isSharing {
                Text("还没有设备读取").foregroundStyle(.secondary)
            }
        } header: {
            Text("共享")
        } footer: {
            Text("每次开启都会生成新链接并清空上次的读取记录。共享链接只显示在这里。更改勾选后需重新开启共享，已选的 Mac 局域网代理会跟随本机地址和端口更新。")
        }
    }

    private func statusText(_ status: NodeShare.Status, now: Date) -> String {
        var parts = ["正在共享 \(status.nodeCount) 个节点"]
        if let expires = status.expiresAt {
            let remaining = max(0, Int(expires.timeIntervalSince(now)))
            parts.append(String(format: "%d:%02d 后自动关闭", remaining / 60, remaining % 60))
        }
        if status.closeAfterRead { parts.append("被读取一次后关闭") }
        return parts.joined(separator: " · ")
    }
}

private struct SharingDetails: View {
    @Environment(AppModel.self) private var model
    @Binding var qrApp: NodeShare.ImportApp

    var body: some View {
        let nodes = model.nodes
        HStack(alignment: .top, spacing: 20) {
            if let link = nodes.link(for: qrApp) {
                QRCodeView(text: link, size: 170)
            }
            VStack(alignment: .leading, spacing: 10) {
                Picker("客户端", selection: $qrApp) {
                    ForEach(NodeShare.ImportApp.allCases) { app in
                        Text(app.title).tag(app)
                    }
                }
                Text(hint(for: qrApp))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let link = nodes.link(for: qrApp) {
                    Text(link)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    CopyButton(text: link, label: "复制链接", prominent: true)
                }
            }
        }
        .padding(.vertical, 6)

        DisclosureGroup("各格式的网址") {
            ForEach(NodeFormat.allCases) { format in
                if let url = nodes.url(for: format) {
                    CopyField(title: format.title, value: url)
                }
            }
        }
    }

    private func hint(for app: NodeShare.ImportApp) -> String {
        switch app {
        case .clash: "手机或电脑上装了 FlClash、Clash Verge Rev、Clash Party、Clash Meta for Android 时，扫码或打开链接即可导入。"
        case .stash: "iPhone 上的 Stash 扫码导入。"
        case .singBox: "sing-box 官方客户端扫码导入（需要 1.12 以上版本）。"
        case .shadowrocket: "Shadowrocket 首页右上角扫码，作为订阅添加。"
        case .v2ray: "在 v2rayN、v2rayNG、Hiddify 里添加订阅，填这个网址。"
        }
    }
}
