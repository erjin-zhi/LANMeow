import ProxyBeamCore
import SwiftUI

struct SettingsView: View {
    let updates: SoftwareUpdates
    @Environment(AppModel.self) private var model
    @State private var portText = ""
    @State private var portError: String?
    @State private var launchAtLogin = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section("服务") {
                HStack {
                    TextField("端口", text: $portText)
                        .frame(width: 90)
                        .disabled(model.changingPort)
                        .onChange(of: portText) { portError = nil }
                        .onSubmit(applyPort)
                    Button("应用", action: applyPort)
                        .disabled(newPort == nil)
                }
                if let portError {
                    StatusLabel(text: portError, tone: .error)
                } else if (UInt16(portText) ?? 0) == 0 {
                    Text("端口范围为 1–65535").foregroundStyle(.secondary)
                }
                Picker("闲置后自动停止", selection: $model.idleMinutes) {
                    Text("不自动停止").tag(0)
                    Text("15 分钟").tag(15)
                    Text("30 分钟").tag(30)
                    Text("1 小时").tag(60)
                    Text("3 小时").tag(180)
                }
                Picker("默认代理方式", selection: $model.mode) {
                    Text("手动代理").tag(ProxyMode.manual)
                    Text("自动代理（PAC）").tag(ProxyMode.pac)
                }
                if model.target?.mode == .pac, model.idleMinutes > 0 {
                    Text("使用自动代理（PAC）期间不会因闲置停止服务。")
                        .foregroundStyle(.secondary)
                }
                Toggle("开机时启动", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, value in
                        if model.launchAtLogin != value { model.launchAtLogin = value }
                    }
            }

            Section {
                Toggle("缓存下载的安装包", isOn: $model.cacheEnabled)
                Picker("缓存上限", selection: $model.cacheLimitGB) {
                    Text("1 GB").tag(1)
                    Text("2 GB").tag(2)
                    Text("5 GB").tag(5)
                    Text("10 GB").tag(10)
                }
                .disabled(!model.cacheEnabled)
            } header: {
                Text("客户端下载")
            } footer: {
                Text("超过上限时，先删掉最久没用的文件。")
            }
            SoftwareUpdateSettings(updates: updates)
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            portText = String(model.port)
            launchAtLogin = model.launchAtLogin
        }
    }

    private var newPort: UInt16? {
        guard let value = UInt16(portText), value > 0, Int(value) != model.port, !model.serverBusy else { return nil }
        return value
    }

    private func applyPort() {
        guard let value = newPort else { return }
        Task {
            do {
                try await model.changePort(to: value)
                portError = nil
            } catch {
                portError = "\(error)。仍使用端口 \(model.port)。"
            }
        }
    }
}
