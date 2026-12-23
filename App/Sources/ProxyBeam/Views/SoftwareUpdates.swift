import Sparkle
import SwiftUI

/// 整个应用共用一个更新器。Sparkle 持久化偏好，并通过 KVO 同步更新弹窗中的选择。
@MainActor
final class SoftwareUpdates: ObservableObject {
    private let controller = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
    )

    @Published private(set) var canCheck = false
    @Published private(set) var automaticChecks = false
    @Published private(set) var automaticDownloads = false

    init() {
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automaticChecks)
        updater.publisher(for: \.automaticallyDownloadsUpdates).assign(to: &$automaticDownloads)
    }

    func check() {
        controller.checkForUpdates(nil)
    }

    func setAutomaticChecks(_ enabled: Bool) {
        controller.updater.automaticallyChecksForUpdates = enabled
    }

    func setAutomaticDownloads(_ enabled: Bool) {
        controller.updater.automaticallyDownloadsUpdates = enabled
    }
}

struct CheckForUpdatesButton: View {
    @ObservedObject var updates: SoftwareUpdates

    var body: some View {
        Button("检查更新…", action: updates.check)
            .disabled(!updates.canCheck)
    }
}

struct SoftwareUpdateSettings: View {
    @ObservedObject var updates: SoftwareUpdates

    var body: some View {
        Section("软件更新") {
            LabeledContent("当前版本") {
                Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                CheckForUpdatesButton(updates: updates)
            }
            Toggle("自动检查更新", isOn: Binding(
                get: { updates.automaticChecks }, set: updates.setAutomaticChecks
            ))
            Toggle("自动下载并在退出时安装", isOn: Binding(
                get: { updates.automaticChecks && updates.automaticDownloads }, set: updates.setAutomaticDownloads
            ))
            .disabled(!updates.automaticChecks)
        }
    }
}
