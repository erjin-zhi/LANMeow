import AppKit
import ProxyBeamCore
import SwiftUI

/// 菜单栏弹层：当前代理、二维码、复制命令、打开主窗口、启停服务。
struct MenuBarPanel: View {
    let updates: SoftwareUpdates
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Namespace private var glass

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 28, height: 28)
                        .accessibilityHidden(true)
                }
                Text(ProductName.display).font(.headline)
                Spacer()
                StatusLabel(text: model.statusText, tone: model.serverState.tone)
                    .font(.callout)
            }

            if let target = model.target {
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.sourceName.isEmpty ? "代理" : target.sourceName).font(.subheadline.weight(.semibold))
                    Text([target.httpPort.map { "HTTP \(target.host):\(String($0))" },
                          target.socksPort.map { "SOCKS5 \(String($0))" }].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    if let latency = model.report?.exposed.first(where: { $0.port == (target.httpPort ?? target.socksPort) })?.probe.latencyMs {
                        Text("延迟 \(latency) ms").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                StatusLabel(text: "没有对局域网开放的代理", tone: .warning).font(.callout)
            }

            if let target = model.target, model.serverState.isRunning {
                HStack {
                    Spacer()
                    QRCodeView(text: target.landingURL, size: 170)
                    Spacer()
                }
                Text("手机扫码，按网页提示操作")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)

                GlassEffectContainer(spacing: 8) {
                    VStack(spacing: 8) {
                        CopyButton(text: target.windowsCommand, label: "复制 Windows 命令")
                            .frame(maxWidth: .infinity)
                            .glassEffectID("windows", in: glass)
                        CopyButton(text: target.macCommand, label: "复制 Mac 命令")
                            .frame(maxWidth: .infinity)
                            .glassEffectID("mac", in: glass)
                    }
                    .controlSize(.large)
                }
            }

            if let status = model.nodes.shareStatus {
                HStack {
                    StatusLabel(text: "正在共享 \(status.nodeCount) 个节点", tone: .warning)
                        .font(.callout)
                    Spacer()
                    Button("停止共享") { model.nodes.setSharing(false) }
                        .buttonStyle(.glass)
                }
            }

            Divider()

            HStack(spacing: 8) {
                Button {
                    openWindow(id: "main")
                    NSApp.activate()
                } label: {
                    Label("打开\(ProductName.display)", systemImage: "macwindow")
                }
                Spacer()
                Button {
                    Task { await model.toggleServer() }
                } label: {
                    Label(model.serverState.isRunning ? "停止服务" : "启动服务",
                          systemImage: model.serverState.isRunning ? "stop.fill" : "play.fill")
                }
                .disabled(model.serverBusy)
            }
            .buttonStyle(.glass)

            HStack {
                CheckForUpdatesButton(updates: updates)
                Spacer()
                Button("退出\(ProductName.display)") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 320)
        .animation(.smooth, value: model.serverState)
    }
}
