public enum PACRenderer {
    /// 生成 PAC 文件。
    ///
    /// - 本机、局域网和 `.local` 地址直连。只对 IP 字面量做网段判断，不调用 `dnsResolve`，避免每个请求都等 DNS。
    /// - 其余地址依次尝试 HTTP 代理、SOCKS5 代理，都不可用时直连。
    public static func render(_ target: ShareTarget) -> String {
        var routes: [String] = []
        if let port = target.httpPort { routes.append("PROXY \(target.host):\(port)") }
        if let port = target.socksPort {
            routes.append("SOCKS5 \(target.host):\(port)")
            routes.append("SOCKS \(target.host):\(port)")
        }
        routes.append("DIRECT")

        return """
        // 由\(ProductName.display) 生成
        function FindProxyForURL(url, host) {
          if (isPlainHostName(host) || host === "localhost" || dnsDomainIs(host, ".local")) {
            return "DIRECT";
          }
          if (/^\\d+\\.\\d+\\.\\d+\\.\\d+$/.test(host)) {
            if (isInNet(host, "10.0.0.0", "255.0.0.0") ||
                isInNet(host, "172.16.0.0", "255.240.0.0") ||
                isInNet(host, "192.168.0.0", "255.255.0.0") ||
                isInNet(host, "127.0.0.0", "255.0.0.0") ||
                isInNet(host, "169.254.0.0", "255.255.0.0")) {
              return "DIRECT";
            }
          }
          return "\(routes.joined(separator: "; "))";
        }

        """
    }
}
