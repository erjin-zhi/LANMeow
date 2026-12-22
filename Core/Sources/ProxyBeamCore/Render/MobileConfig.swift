import CryptoKit
import Foundation

/// iPhone 要加入的 Wi-Fi。只保存在内存里，不写盘、不打日志。
public struct WiFiConfig: Sendable, Hashable {
    public var ssid: String
    /// 为空表示开放网络
    public var password: String

    public init(ssid: String, password: String) {
        self.ssid = ssid
        self.password = password
    }

    public var isValid: Bool {
        let length = ssid.utf8.count
        guard (1...32).contains(length) else { return false }
        if password.isEmpty { return true }
        return (8...63).contains(password.count)
    }
}

/// 生成 iPhone / iPad 用的 Wi-Fi 描述文件（`com.apple.wifi.managed`），里面带上代理设置。
/// 非监管设备也能安装；安装后这个 Wi-Fi 的代理就指向 Mac。
public enum MobileConfigRenderer {
    public static let contentType = "application/x-apple-aspen-config"

    public static func render(_ target: ShareTarget, wifi: WiFiConfig) throws -> Data {
        // 保留最初的种子和 PayloadIdentifier，改名后同一个 Wi-Fi 仍能覆盖旧的描述文件。
        let seed = "proxy-beam|\(wifi.ssid)"
        let profileUUID = stableUUID(seed + "|profile")
        let payloadUUID = stableUUID(seed + "|wifi")
        let suffix = String(profileUUID.uuidString.prefix(8)).lowercased()

        var wifiPayload: [String: Any] = [
            "PayloadType": "com.apple.wifi.managed",
            "PayloadVersion": 1,
            "PayloadIdentifier": "app.proxybeam.wifi.\(suffix)",
            "PayloadUUID": payloadUUID.uuidString,
            "PayloadDisplayName": "Wi-Fi 代理：\(wifi.ssid)",
            "SSID_STR": wifi.ssid,
            "HIDDEN_NETWORK": false,
            "AutoJoin": true,
            "EncryptionType": wifi.password.isEmpty ? "None" : "Any",
            "ProxyCaptiveLoginAllowed": true,
        ]
        if !wifi.password.isEmpty {
            wifiPayload["Password"] = wifi.password
        }

        let proxyDescription: String
        if target.mode == .pac || target.httpPort == nil {
            wifiPayload["ProxyType"] = "Auto"
            wifiPayload["ProxyPACURL"] = target.pacURL
            // PAC 取不到（例如 Mac 关了服务）时直连，避免整个 Wi-Fi 断网。
            wifiPayload["ProxyPACFallbackAllowed"] = true
            proxyDescription = "自动代理（PAC）：\(target.pacURL)\n需要 Mac 上的\(ProductName.display) 保持运行。"
        } else if let port = target.httpPort {
            wifiPayload["ProxyType"] = "Manual"
            wifiPayload["ProxyServer"] = target.host
            wifiPayload["ProxyServerPort"] = Int(port)
            proxyDescription = "HTTP 代理：\(target.host):\(port)"
        } else {
            proxyDescription = ""
        }

        let profile: [String: Any] = [
            "PayloadType": "Configuration",
            "PayloadVersion": 1,
            "PayloadIdentifier": "app.proxybeam.profile.\(suffix)",
            "PayloadUUID": profileUUID.uuidString,
            "PayloadDisplayName": "\(ProductName.display) · \(wifi.ssid)",
            "PayloadDescription": "连接 Wi-Fi「\(wifi.ssid)」时使用 Mac 上的代理。\n\(proxyDescription)\n删除这个描述文件即可取消代理。",
            "PayloadOrganization": ProductName.display,
            "PayloadRemovalDisallowed": false,
            "PayloadContent": [wifiPayload],
        ]
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }

    /// 文件名只保留安全字符，中文 SSID 用 RFC 5987 的 filename* 另外给出。
    public static func contentDisposition(for wifi: WiFiConfig) -> String {
        let ascii = wifi.ssid.unicodeScalars.filter { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains(Character($0)) || $0 == "-" || $0 == "_") }
        let safe = ascii.isEmpty ? "wifi" : String(String.UnicodeScalarView(ascii))
        let encodedSSID = wifi.ssid.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? safe
        let utf8 = "\(ProductName.urlEncoded)-\(encodedSSID).mobileconfig"
        return "attachment; filename=\"\(ProductName.ascii)-\(safe).mobileconfig\"; filename*=UTF-8''\(utf8)"
    }

    static func stableUUID(_ seed: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(seed.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // 版本 5 风格
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

/// 读取本机 Wi-Fi 信息。macOS 27 不给普通程序当前 SSID（返回 `<redacted>`），所以只能列出已保存的网络让用户选。
public enum WiFiInfo {
    /// Wi-Fi 网卡名，通常是 en0
    public static func interfaceName() -> String? {
        guard let output = Shell.run("/usr/sbin/networksetup", ["-listallhardwareports"]) else { return nil }
        var isWiFi = false
        for line in output.split(separator: "\n") {
            if line.hasPrefix("Hardware Port:") {
                isWiFi = line.contains("Wi-Fi") || line.contains("AirPort")
            } else if isWiFi, line.hasPrefix("Device:") {
                return line.dropFirst("Device:".count).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    /// 已保存的 Wi-Fi，按系统里的优先顺序排列（第一个通常就是当前连接的网络）。
    public static func preferredNetworks() -> [String] {
        guard let device = interfaceName(),
              let output = Shell.run("/usr/sbin/networksetup", ["-listpreferredwirelessnetworks", device]) else { return [] }
        return output.split(separator: "\n").dropFirst()
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// 尝试读取当前 SSID；系统隐藏时返回 nil。
    public static func currentSSID() -> String? {
        guard let device = interfaceName(),
              let output = Shell.run("/usr/sbin/ipconfig", ["getsummary", device]) else { return nil }
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("SSID :") else { continue }
            let value = trimmed.dropFirst("SSID :".count).trimmingCharacters(in: .whitespaces)
            return value.isEmpty || value == "<redacted>" ? nil : value
        }
        return nil
    }

    /// 从钥匙串读取 Wi-Fi 密码。系统会弹出授权框，用户拒绝或没有保存时返回 nil。
    public static func passwordFromKeychain(ssid: String) -> String? {
        guard let output = Shell.run("/usr/bin/security", ["find-generic-password", "-D", "AirPort network password", "-wa", ssid]) else { return nil }
        let value = output.trimmingCharacters(in: .newlines)
        return value.isEmpty ? nil : value
    }
}
