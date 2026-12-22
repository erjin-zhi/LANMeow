/// 常见代理工具。只用来显示名称、给出“如何开放局域网访问”的提示，不影响是否判定为代理。
public struct KnownApp: Sendable, Codable, Hashable {
    public let id: String
    public let displayName: String
    /// 进程名（小写）包含其中任意一个即视为匹配
    let processKeywords: [String]
    /// 代理只监听 127.0.0.1 时，告诉用户怎么打开局域网访问
    public let lanHint: String

    /// 顺序有意义：更具体的写在前面（如 verge-mihomo 要排在 mihomo 前，v2rayu 要排在 v2ray 前）。
    public static let all: [KnownApp] = [
        KnownApp(id: "surge", displayName: "Surge", processKeywords: ["surge"],
                 lanHint: "在 Surge 里开启局域网访问（配置项 allow-wifi-access = true）"),
        KnownApp(id: "clashx-meta", displayName: "ClashX Meta", processKeywords: ["clashx meta", "clashx.meta"],
                 lanHint: "在 ClashX Meta 菜单中勾选「允许局域网连接」（配置项 allow-lan: true）"),
        KnownApp(id: "clashx", displayName: "ClashX", processKeywords: ["clashx"],
                 lanHint: "在 ClashX 菜单中勾选「允许局域网连接」（配置项 allow-lan: true）"),
        KnownApp(id: "clash-verge", displayName: "Clash Verge", processKeywords: ["verge-mihomo", "clash-verge", "clash verge"],
                 lanHint: "在 Clash Verge 设置中打开「局域网连接」（配置项 allow-lan: true）"),
        KnownApp(id: "clash-party", displayName: "Clash Party", processKeywords: ["clash-party", "clash party", "mihomo-party", "mihomo party"],
                 lanHint: "在 Clash Party 设置中打开「允许局域网连接」（配置项 allow-lan: true）"),
        KnownApp(id: "flclash", displayName: "FlClash", processKeywords: ["flclash"],
                 lanHint: "在 FlClash 设置中打开「局域网代理」（配置项 allow-lan: true）"),
        KnownApp(id: "mihomo", displayName: "mihomo", processKeywords: ["mihomo", "clash"],
                 lanHint: "在配置文件里设置 allow-lan: true，并让 bind-address 为 *"),
        KnownApp(id: "sing-box", displayName: "sing-box", processKeywords: ["sing-box", "sfm"],
                 lanHint: "把 inbound 的 listen 改为 0.0.0.0 或 ::"),
        KnownApp(id: "v2rayu", displayName: "V2rayU", processKeywords: ["v2rayu"],
                 lanHint: "在 V2rayU 偏好设置里把监听地址改为 0.0.0.0"),
        KnownApp(id: "v2rayn", displayName: "v2rayN", processKeywords: ["v2rayn"],
                 lanHint: "在 v2rayN 设置中打开「允许来自局域网的连接」"),
        KnownApp(id: "xray", displayName: "Xray", processKeywords: ["xray"],
                 lanHint: "把 inbound 的 listen 改为 0.0.0.0"),
        KnownApp(id: "v2ray", displayName: "V2Ray", processKeywords: ["v2ray"],
                 lanHint: "把 inbound 的 listen 改为 0.0.0.0"),
        KnownApp(id: "stash", displayName: "Stash", processKeywords: ["stash"],
                 lanHint: "在 Stash 设置中打开「允许局域网连接」"),
        KnownApp(id: "hiddify", displayName: "Hiddify", processKeywords: ["hiddify"],
                 lanHint: "在 Hiddify 设置中打开「允许局域网连接」"),
        KnownApp(id: "shadowrocket", displayName: "Shadowrocket", processKeywords: ["shadowrocket"],
                 lanHint: "在 Shadowrocket 设置中打开「代理共享」"),
        KnownApp(id: "quantumult-x", displayName: "Quantumult X", processKeywords: ["quantumult"],
                 lanHint: "在 Quantumult X 设置中打开局域网访问"),
    ]

    public static func match(processName: String) -> KnownApp? {
        let name = processName.lowercased()
        return all.first { app in app.processKeywords.contains { name.contains($0) } }
    }
}
