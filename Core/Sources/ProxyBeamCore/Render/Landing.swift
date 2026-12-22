import Foundation

/// 落地页：`Resources/web/landing.html` 是一个不依赖外网的单文件页面，数据以 JSON 嵌进去，由页面脚本渲染。
public enum LandingRenderer {
    struct PageData: Encodable {
        struct Commands: Encodable {
            var windowsOn, windowsOff, macOn, macOff: String
        }
        struct IPhone: Encodable {
            var profileURL: String?
            var ssid: String?
        }
        struct Android: Encodable {
            var clashImport: String
        }
        struct AppStore: Encodable {
            var name, summary, price, url, iconID: String
            var isUSStore: Bool
        }
        var version: Int
        var source: String
        var host: String
        var http: String?
        var socks: String?
        var mode: String
        var pacURL: String
        var commands: Commands
        var iphone: IPhone
        var android: Android
        var appStore: [AppStore]
        var directDownloads: [ClientCatalog.DirectDownload]
        var icons: [String: Data]
        var apiBase: String
    }

    public static func render(_ target: ShareTarget, wifi: WiFiConfig?, version: Int = 0, catalog: ClientCatalog = .builtIn) -> String {
        let data = PageData(
            version: version,
            source: target.sourceName,
            host: target.host,
            http: target.httpPort.map { "\(target.host):\($0)" },
            socks: target.socksPort.map { "\(target.host):\($0)" },
            mode: target.mode.rawValue,
            pacURL: target.pacURL,
            commands: .init(windowsOn: target.windowsCommand, windowsOff: target.windowsOffCommand,
                            macOn: target.macCommand, macOff: target.macOffCommand),
            iphone: .init(profileURL: wifi?.isValid == true ? "\(target.mobileConfigPath)?v=\(version)" : nil, ssid: wifi?.ssid),
            android: .init(clashImport: ClashRenderer.importURL(target)),
            appStore: catalog.ios.map {
                .init(name: $0.name, summary: $0.summary, price: $0.price, url: $0.url,
                      iconID: $0.iconID, isUSStore: $0.usStoreSlug != nil)
            },
            directDownloads: catalog.directDownloads,
            icons: ClientCatalog.icons,
            apiBase: "/api/\(target.token)"
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let json = (try? encoder.encode(data)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        // 嵌在 <script> 里：把 < 转义，避免数据里出现 </script> 提前结束标签。
        let safe = json.replacingOccurrences(of: "<", with: "\\u003c")
        return template.replacingOccurrences(of: "/*__DATA__*/", with: safe)
    }

    static let template: String = {
        guard let url = Bundle.module.url(forResource: "landing", withExtension: "html", subdirectory: "Resources/web"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            preconditionFailure("缺少落地页模板 landing.html")
        }
        guard let iconURL = Bundle.module.url(forResource: "lanmeow", withExtension: "png", subdirectory: "Resources/web"),
              let icon = try? Data(contentsOf: iconURL) else {
            preconditionFailure("缺少落地页图标 lanmeow.png")
        }
        return text
            .replacingOccurrences(of: "{{PRODUCT_NAME}}", with: ProductName.display)
            .replacingOccurrences(of: "{{ICON_PNG}}", with: icon.base64EncodedString())
    }()
}
