import Foundation

/// 生成 Mac（sh）和 Windows（PowerShell）的设置代理、取消代理脚本。
///
/// 模板放在 `Resources/scripts/`，用 `{{名称}}` 占位。所有插入的值都按目标语言转义成字符串字面量，
/// 即使地址或 token 里出现引号也不会破坏脚本。
public enum ScriptRenderer {
    public static func macOn(_ target: ShareTarget) -> String {
        fill(template("mac-on.sh"), [
            "HOST": sh(target.host),
            "HTTP_PORT": sh(target.httpPort.map(String.init) ?? ""),
            "SOCKS_PORT": sh(target.socksPort.map(String.init) ?? ""),
            "PAC_URL": sh(target.pacURL),
            "MODE": sh(target.mode.rawValue),
            "SELF_URL": sh(target.macScriptURL),
            "OFF_COMMAND": sh(target.macOffCommand),
            "BYPASS": BypassList.mac.map(sh).joined(separator: " "),
        ], comments: ["HOST": target.host, "OFF_COMMAND": target.macOffCommand])
    }

    public static func macOff(_ target: ShareTarget) -> String {
        fill(template("mac-off.sh"), [
            "PAC_MARK": sh(pacMark(target)),
            "SELF_URL": "\(target.macScriptURL)/off",
        ])
    }

    public static func windowsOn(_ target: ShareTarget) -> String {
        fill(template("windows-on.ps1"), [
            "HOST": ps(target.host),
            "HTTP_PORT": ps(target.httpPort.map(String.init) ?? ""),
            "SOCKS_PORT": ps(target.socksPort.map(String.init) ?? ""),
            "PAC_URL": ps(target.pacURL),
            "MODE": ps(target.mode.rawValue),
            "BYPASS": ps(BypassList.windows),
            "OFF_COMMAND": ps(target.windowsOffCommand),
            "COMMON": template("windows-common.ps1"),
        ], comments: ["HOST": target.host, "OFF_COMMAND": target.windowsOffCommand])
    }

    public static func windowsOff(_ target: ShareTarget) -> String {
        fill(template("windows-off.ps1"), [
            "COMMON": template("windows-common.ps1"),
            "PAC_MARK_RAW": psInner(pacMark(target)),
        ])
    }

    /// PAC 网址里能唯一标识本机共享服务的部分。取消代理时，只有自动代理指向它才会关掉。
    static func pacMark(_ target: ShareTarget) -> String {
        "/pac/\(target.pacToken ?? target.token)/"
    }

    // MARK: - 模板

    static func template(_ name: String) -> String {
        guard let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Resources/scripts"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            preconditionFailure("缺少脚本模板 \(name)")
        }
        return text.replacingOccurrences(of: "{{PRODUCT_NAME}}", with: ProductName.display)
    }

    /// 替换占位符。注释行（以 `#` 开头）里用 `comments` 中的原文，不加引号，便于阅读。
    static func fill(_ template: String, _ values: [String: String], comments: [String: String] = [:]) -> String {
        var lines: [String] = []
        for line in template.components(separatedBy: "\n") {
            var output = line
            let isComment = line.trimmingCharacters(in: .whitespaces).hasPrefix("#") && !line.hasPrefix("#!")
            let table = isComment ? values.merging(comments) { _, raw in raw } : values
            for (key, value) in table {
                output = output.replacingOccurrences(of: "{{\(key)}}", with: value)
            }
            lines.append(output)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 转义

    /// sh 单引号字符串：`it's` → `'it'\''s'`
    static func sh(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// PowerShell 单引号字符串：`it's` → `'it''s'`
    static func ps(_ value: String) -> String {
        "'" + psInner(value) + "'"
    }

    static func psInner(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "''")
            .replacingOccurrences(of: "\u{2018}", with: "\u{2018}\u{2018}")
            .replacingOccurrences(of: "\u{2019}", with: "\u{2019}\u{2019}")
    }
}
