import ProxyBeamCore
import SwiftUI

@main
struct LANMeowApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window(ProductName.display, id: "main") {
            MainView()
                .environment(model)
                .task { await model.launch() }
        }
        .defaultSize(width: 920, height: 640)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("重新探测代理") { Task { await model.detect() } }
                    .keyboardShortcut("r")
            }
        }

        MenuBarExtra {
            MenuBarPanel()
                .environment(model)
        } label: {
            Image(systemName: model.menuBarSymbol)
                .accessibilityLabel("\(ProductName.display)：\(model.statusText)")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}
