import CoreImage
import CoreImage.CIFilterBuiltins
import ProxyBeamCore
import SwiftUI

/// 二维码：始终画在不透明的白底上，深色模式和玻璃背景下也保证扫得出来。
struct QRCodeView: View {
    let text: String
    var size: CGFloat = 200

    var body: some View {
        Group {
            if let image = Self.render(text) {
                Image(decorative: image, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "qrcode").font(.largeTitle).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .padding(14)
        .background(.white, in: .rect(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.black.opacity(0.08))
        }
        .accessibilityLabel("二维码：\(text)")
    }

    static func render(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)) else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}

/// 复制按钮：成功后短暂显示「已复制」并换成对勾，不弹窗。
struct CopyButton: View {
    @Environment(AppModel.self) private var model
    let text: String
    var label = "复制"
    var prominent = false
    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        let button = Button {
            model.copy(text)
            copied = true
            resetTask?.cancel()
            resetTask = Task {
                try? await Task.sleep(for: .seconds(1.6))
                if !Task.isCancelled { copied = false }
            }
        } label: {
            Label(copied ? "已复制" : label, systemImage: copied ? "checkmark" : "doc.on.doc")
                .contentTransition(.symbolEffect(.replace))
        }
        .accessibilityLabel(copied ? "已复制" : label)

        if prominent {
            button.buttonStyle(.glassProminent)
        } else {
            button.buttonStyle(.glass)
        }
    }
}

/// 一行可复制的值：等宽字体、可选中，右侧是复制按钮。
struct CopyField: View {
    let title: String
    let value: String
    var large = false

    var body: some View {
        LabeledContent {
            HStack(spacing: 10) {
                Text(value)
                    .font(large ? .title3.monospaced().weight(.semibold) : .body.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(large ? 1 : 3)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                CopyButton(text: value)
                    .labelStyle(.iconOnly)
                    .help("复制\(title)")
            }
        } label: {
            Text(title)
        }
    }
}

/// 状态点：颜色 + 图标 + 文字，不只靠颜色区分。
struct StatusLabel: View {
    enum Tone { case ok, warning, error, idle }
    let text: String
    let tone: Tone

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
    }

    private var symbol: String {
        switch tone {
        case .ok: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        case .idle: "pause.circle.fill"
        }
    }

    private var color: Color {
        switch tone {
        case .ok: .green
        case .warning: .orange
        case .error: .red
        case .idle: .secondary
        }
    }
}

extension AppModel.ServerState {
    var tone: StatusLabel.Tone {
        switch self {
        case .running: .ok
        case .starting: .idle
        case .stopped: .idle
        case .failed: .error
        }
    }
}

/// 没有可分享的代理时，各页面顶部显示的提示。
struct NoProxyNotice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.target == nil, !model.isDetecting {
            Section {
                StatusLabel(text: "没有可分享的代理", tone: .warning)
                Text(model.proxyHint)
                    .foregroundStyle(.secondary)
                if model.availableProxies.isEmpty, let hint = model.report?.loopbackOnly.first {
                    Text("\(hint.displayName) 目前只监听 127.0.0.1:\(String(hint.port))。\(hint.lanHint)")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// 手动代理仍可填写服务器和端口，下载、导入和脚本则需要共享服务。
struct ServiceNotice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.serverState.isRunning {
            Section {
                HStack {
                    StatusLabel(text: model.statusText, tone: model.serverState.tone)
                    Spacer()
                    Button("启动服务") { Task { await model.startServer() } }
                        .disabled(model.serverBusy)
                }
            }
        }
    }
}

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
