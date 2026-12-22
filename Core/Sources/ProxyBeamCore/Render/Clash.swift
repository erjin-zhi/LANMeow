import Foundation

/// 给安卓 Clash 类 App（FlClash、Clash Meta for Android）导入的配置。
/// 只有一个节点：Mac 上的代理；局域网地址直连，其余全部走 Mac。
public enum ClashRenderer {
    public static let contentType = "text/yaml; charset=utf-8"

    public static func render(_ target: ShareTarget, nodeName: String) -> String {
        let name = yamlString(nodeName)
        // SOCKS5 支持 UDP，优先用它；没有 SOCKS5 时用 HTTP。
        let node: String
        if let port = target.socksPort {
            node = """
              - name: \(name)
                type: socks5
                server: \(target.host)
                port: \(port)
                udp: true
            """
        } else if let port = target.httpPort {
            node = """
              - name: \(name)
                type: http
                server: \(target.host)
                port: \(port)
            """
        } else {
            node = ""
        }

        return """
        # 由\(ProductName.display) 生成：所有流量经 Mac（\(target.host)）上的代理转发
        mixed-port: 7890
        allow-lan: false
        mode: rule
        log-level: warning
        ipv6: false

        proxies:
        \(node)

        proxy-groups:
          - name: \(yamlString(NodeConverter.groupName))
            type: select
            proxies:
              - \(name)
              - DIRECT

        rules:
          - IP-CIDR,127.0.0.0/8,DIRECT,no-resolve
          - IP-CIDR,10.0.0.0/8,DIRECT,no-resolve
          - IP-CIDR,172.16.0.0/12,DIRECT,no-resolve
          - IP-CIDR,192.168.0.0/16,DIRECT,no-resolve
          - IP-CIDR,169.254.0.0/16,DIRECT,no-resolve
          - IP-CIDR,100.64.0.0/10,DIRECT,no-resolve
          - DOMAIN-SUFFIX,local,DIRECT
          - MATCH,\(NodeConverter.groupName)

        """
    }

    /// 导入链接：FlClash 和 Clash Meta for Android 都认 `clash://install-config?url=`。
    public static func importURL(_ target: ShareTarget) -> String {
        let encoded = target.clashURL.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? target.clashURL
        return "clash://install-config?url=\(encoded)&name=\(ProductName.urlEncoded)"
    }

    static func yamlString(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
