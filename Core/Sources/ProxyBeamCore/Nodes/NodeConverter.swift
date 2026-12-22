import Foundation

/// 导出格式。
public enum NodeFormat: String, Sendable, Hashable, CaseIterable, Identifiable, Codable {
    case mihomo
    case mihomoProvider = "mihomo-provider"
    case singBox = "sing-box"
    case shadowrocket
    case uri
    case uriBase64 = "uri-base64"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .mihomo: "mihomo 配置"
        case .mihomoProvider: "mihomo 节点文件"
        case .singBox: "sing-box 配置"
        case .shadowrocket: "Shadowrocket 配置"
        case .uri: "分享链接"
        case .uriBase64: "Base64 订阅"
        }
    }

    /// 适用的客户端
    public var clients: String {
        switch self {
        case .mihomo: "FlClash、Clash Verge Rev、Clash Party、ClashX Meta、Clash Meta for Android、Stash"
        case .mihomoProvider: "已有 mihomo 配置，用 proxy-providers 引用"
        case .singBox: "sing-box（SFA / SFI / SFM / SFW）"
        case .shadowrocket: "Shadowrocket"
        case .uri: "v2rayN、v2rayNG、NekoBox、Hiddify，每行一个节点"
        case .uriBase64: "v2rayN、v2rayNG、Shadowrocket、Hiddify 订阅"
        }
    }

    public var fileName: String {
        switch self {
        case .mihomo: "nodes.yaml"
        case .mihomoProvider: "nodes-provider.yaml"
        case .singBox: "nodes.json"
        case .shadowrocket: "nodes-shadowrocket.conf"
        case .uri: "nodes.txt"
        case .uriBase64: "nodes-base64.txt"
        }
    }

    public var contentType: String {
        switch self {
        case .mihomo, .mihomoProvider: "text/yaml; charset=utf-8"
        case .singBox: "application/json; charset=utf-8"
        case .shadowrocket, .uri, .uriBase64: "text/plain; charset=utf-8"
        }
    }

    /// 分享链接和 Base64 订阅的节点能力相同，报告里看作一种
    var family: NodeFormat { self == .uriBase64 ? .uri : (self == .mihomoProvider ? .mihomo : self) }
}

/// 一次转换的结果说明：转了哪些、跳过哪些、去掉了什么参数。只含节点名称，不含地址和密码。
public struct ConversionReport: Sendable, Hashable {
    public struct Item: Sendable, Hashable {
        public var name: String
        public var message: String
    }

    public var converted: [String] = []
    public var skipped: [Item] = []
    public var notes: [Item] = []

    public var summary: String {
        skipped.isEmpty ? "转换了 \(converted.count) 个节点" : "转换了 \(converted.count) 个节点，跳过 \(skipped.count) 个"
    }

    /// 命令行和日志用的多行文字
    public var text: String {
        var lines = [summary]
        for item in skipped { lines.append("  跳过 \(item.name)：\(item.message)") }
        for item in notes { lines.append("  注意 \(item.name)：\(item.message)") }
        return lines.joined(separator: "\n")
    }
}

public struct ConversionResult: Sendable {
    public var format: NodeFormat
    public var text: String
    public var report: ConversionReport
}

/// 把节点转成各客户端的格式。转换只在本机进行，不经过任何在线服务。
public enum NodeConverter {
    /// 所有导出配置里的选择组名称
    public static let groupName = ProductName.display

    public static func convert(_ nodes: [ProxyNode], to format: NodeFormat) -> ConversionResult {
        var report = ConversionReport()
        var accepted: [(ProxyNode, Any)] = []
        for node in nodes {
            switch entry(node, family: format.family) {
            case .skip(let reason):
                report.skipped.append(.init(name: node.name, message: reason))
            case .ok(let value, let notes):
                accepted.append((node, value))
                report.converted.append(node.name)
                report.notes += notes.map { .init(name: node.name, message: $0) }
                // Shadowrocket 沿用原文，参数不会丢
                if !node.droppedParameters.isEmpty && format.family != .shadowrocket {
                    report.notes.append(.init(name: node.name, message: "去掉了目标客户端不支持的参数：\(node.droppedParameters.joined(separator: "、"))"))
                }
            }
        }

        let text: String
        switch format {
        case .mihomo:
            text = MihomoExporter.fullConfig(accepted.map { ($0.0, $0.1 as! ConfigValue) })
        case .mihomoProvider:
            text = MihomoExporter.provider(accepted.map { $0.1 as! ConfigValue })
        case .singBox:
            text = SingBoxExporter.fullConfig(accepted.map { $0.1 as! SingBoxExporter.Item })
        case .shadowrocket:
            text = ShadowrocketExporter.config(accepted.map(\.0))
        case .uri:
            text = accepted.map { $0.1 as! String }.joined(separator: "\n") + (accepted.isEmpty ? "" : "\n")
        case .uriBase64:
            text = Data(accepted.map { $0.1 as! String }.joined(separator: "\n").utf8).base64EncodedString()
        }
        return ConversionResult(format: format, text: text, report: report)
    }

    /// 某个节点能不能转成某种格式；能转返回 nil，不能转返回原因。
    public static func unsupportedReason(_ node: ProxyNode, for format: NodeFormat) -> String? {
        if case .skip(let reason) = entry(node, family: format.family) { return reason }
        return nil
    }

    enum Entry {
        case ok(Any, notes: [String])
        case skip(String)
    }

    static func entry(_ node: ProxyNode, family: NodeFormat) -> Entry {
        if node.kind == .unsupported { return .skip(node.unsupportedReason ?? "不支持的节点类型 \(node.surgeType)") }
        if node.kind == .ssh, node.sshPrivateKey == nil, node.password == nil {
            if family == .mihomo || family == .singBox {
                let keyName = node.sshKeyName.map { "「\($0)」" } ?? ""
                return .skip("配置里只有密钥名称或路径\(keyName)，读不到密钥内容；选一个本机私钥文件后才能转换")
            }
        }
        switch family {
        case .mihomo: return MihomoExporter.proxy(node)
        case .singBox: return SingBoxExporter.item(node)
        case .shadowrocket: return ShadowrocketExporter.entry(node)
        default: return URIExporter.uri(node)
        }
    }

    /// 局域网地址直连的规则（mihomo 写法），各格式共用同一组网段
    static let privateCIDRs = ["127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "100.64.0.0/10"]
}

// MARK: - mihomo

enum MihomoExporter {
    static func fullConfig(_ proxies: [(ProxyNode, ConfigValue)]) -> String {
        var root = ConfigObject()
        root.set("mixed-port", 7890)
        root.set("allow-lan", false)
        root.set("mode", "rule")
        root.set("log-level", "warning")
        root.set("ipv6", true)
        var dns = ConfigObject()
        dns.set("enable", true)
        dns.set("enhanced-mode", "fake-ip")
        dns.set("fake-ip-range", "198.18.0.1/16")
        dns.set("fake-ip-filter", strings: ["+.lan", "+.local"])
        // 只有直连的域名才会用到这里的 DNS；走代理的域名由节点那一端解析
        dns.set("nameserver", strings: ["223.5.5.5", "119.29.29.29"])
        root.set("dns", dns)
        root.set("proxies", value: .array(proxies.map(\.1)))
        var group = ConfigObject()
        group.set("name", NodeConverter.groupName)
        group.set("type", "select")
        group.set("proxies", strings: proxies.map(\.0.name) + ["DIRECT"])
        root.set("proxy-groups", value: .array([group.value]))
        let rules = NodeConverter.privateCIDRs.map { "IP-CIDR,\($0),DIRECT,no-resolve" }
            + ["DOMAIN-SUFFIX,local,DIRECT", "MATCH,\(NodeConverter.groupName)"]
        root.set("rules", strings: rules)
        return "# 由\(ProductName.display) 生成：只有节点，没有分流规则。局域网地址直连，其余走「\(NodeConverter.groupName)」组。\n"
            + YAMLWriter.write(root.value)
    }

    static func provider(_ proxies: [ConfigValue]) -> String {
        "# 由\(ProductName.display) 生成：节点文件，可在已有配置里用 proxy-providers 引用\n"
            + YAMLWriter.write(.object([("proxies", .array(proxies))]))
    }

    static func proxy(_ node: ProxyNode) -> NodeConverter.Entry {
        var p = ConfigObject()
        var notes: [String] = []
        p.set("name", node.name)

        func base(_ type: String) {
            p.set("type", type)
            p.set("server", node.server)
            p.set("port", node.port)
        }
        func ws() {
            guard let ws = node.ws else { return }
            p.set("network", "ws")
            var opts = ConfigObject()
            opts.set("path", ws.path)
            if let host = ws.host { opts.set("headers", value: .object([("Host", .string(host))])) }
            p.set("ws-opts", opts)
        }
        func tlsFields(sniKey: String) {
            p.set(sniKey, node.tls.sni)
            if node.tls.skipCertVerify { p.set("skip-cert-verify", true) }
            p.set("alpn", strings: node.tls.alpn)
        }

        switch node.kind {
        case .http:
            base("http")
            p.set("username", node.username)
            p.set("password", node.password)
            if node.tls.enabled { p.set("tls", true); tlsFields(sniKey: "sni") }
        case .socks5:
            base("socks5")
            p.set("username", node.username)
            p.set("password", node.password)
            if node.tls.enabled {
                p.set("tls", true)
                if node.tls.skipCertVerify { p.set("skip-cert-verify", true) }
            }
            p.set("udp", node.udp)
        case .shadowsocks:
            base("ss")
            p.set("cipher", node.cipher)
            p.set("password", node.password)
            p.set("udp", node.udp)
            if let obfs = node.obfs {
                p.set("plugin", "obfs")
                var opts = ConfigObject()
                opts.set("mode", obfs.mode)
                opts.set("host", obfs.host)
                p.set("plugin-opts", opts)
            }
        case .vmess:
            base("vmess")
            p.set("uuid", node.uuid)
            p.set("alterId", 0)
            p.set("cipher", "auto")
            p.set("udp", true)
            if node.tls.enabled { p.set("tls", true); tlsFields(sniKey: "servername") }
            ws()
        case .vless:
            base("vless")
            p.set("uuid", node.uuid)
            p.set("udp", true)
            p.set("flow", node.flow)
            if let encryption = node.vlessEncryption {
                p.set("encryption", encryption)
                notes.append("用了 VLESS 加密（mlkem768），需要 2025 年 9 月以后的 mihomo 内核")
            }
            if node.tls.enabled {
                p.set("tls", true)
                tlsFields(sniKey: "servername")
                if node.tls.isReality || node.tls.fingerprint != nil {
                    p.set("client-fingerprint", node.tls.fingerprint ?? "chrome")
                }
                if node.tls.isReality {
                    var reality = ConfigObject()
                    reality.set("public-key", node.tls.realityPublicKey)
                    reality.set("short-id", node.tls.realityShortID)
                    p.set("reality-opts", reality)
                }
            }
            if node.ws != nil { ws() } else { p.set("network", "tcp") }
        case .trojan:
            base("trojan")
            p.set("password", node.password)
            p.set("udp", true)
            tlsFields(sniKey: "sni")
            ws()
        case .snell:
            let version = node.snellVersion ?? 1
            guard (1...3).contains(version) else {
                return .skip("mihomo 只支持 Snell v1–v3，这个节点是 v\(version)")
            }
            base("snell")
            p.set("psk", node.password)
            p.set("version", version)
            if version == 3 { p.set("udp", true) }
            if let obfs = node.obfs {
                var opts = ConfigObject()
                opts.set("mode", obfs.mode)
                opts.set("host", obfs.host)
                p.set("obfs-opts", opts)
            }
        case .wireguard:
            guard let wg = node.wireguard else { return .skip("缺少 WireGuard 配置") }
            base("wireguard")
            p.set("ip", wg.selfIP.map(stripPrefix))
            p.set("ipv6", wg.selfIPv6.map(stripPrefix))
            p.set("private-key", wg.privateKey)
            p.set("public-key", wg.peerPublicKey)
            p.set("pre-shared-key", wg.presharedKey)
            p.set("reserved", ints: wg.reserved)
            p.set("allowed-ips", strings: wg.allowedIPs)
            p.set("mtu", wg.mtu)
            p.set("udp", true)
            if !wg.dnsServers.isEmpty {
                p.set("remote-dns-resolve", true)
                p.set("dns", strings: wg.dnsServers)
            }
            if wg.extraPeers { notes.append("WireGuard 段里有多个 peer，只转了第一个") }
        case .ssh:
            base("ssh")
            p.set("username", node.username)
            p.set("password", node.password)
            p.set("private-key", node.sshPrivateKey)
        case .hysteria2:
            base("hysteria2")
            p.set("ports", node.portHopping)
            p.set("password", node.password)
            tlsFields(sniKey: "sni")
        case .tuic:
            base("tuic")
            p.set("uuid", node.uuid)
            p.set("password", node.password)
            tlsFields(sniKey: "sni")
            p.set("congestion-controller", "bbr")
            p.set("udp-relay-mode", "native")
        case .anytls:
            base("anytls")
            p.set("password", node.password)
            p.set("client-fingerprint", node.tls.fingerprint ?? "chrome")
            p.set("udp", true)
            tlsFields(sniKey: "sni")
        case .unsupported:
            return .skip(node.unsupportedReason ?? "不支持")
        }
        if node.tfo { p.set("tfo", true) }
        if node.kind == .ssh, node.sshPrivateKey != nil { notes.append("私钥内容已写进导出文件，注意保管") }
        return .ok(p.value, notes: notes)
    }

    static func stripPrefix(_ address: String) -> String {
        address.split(separator: "/").first.map(String.init) ?? address
    }
}

// MARK: - sing-box

enum SingBoxExporter {
    /// wireguard 在 sing-box 1.11 起是 endpoint，其余是 outbound
    struct Item {
        var tag: String
        var value: ConfigValue
        var isEndpoint: Bool
    }

    static func fullConfig(_ items: [Item]) -> String {
        let tags = items.map(\.tag)
        var root = ConfigObject()
        root.set("log", ConfigObject(pairs: [("level", .string("warn"))]))

        var fakeip = ConfigObject()
        fakeip.set("type", "fakeip")
        fakeip.set("tag", "fakeip")
        fakeip.set("inet4_range", "198.18.0.0/15")
        fakeip.set("inet6_range", "fc00::/18")
        var local = ConfigObject()
        local.set("type", "local")
        local.set("tag", "local")
        var dns = ConfigObject()
        dns.set("servers", value: .array([fakeip.value, local.value]))
        var localRule = ConfigObject()
        localRule.set("domain_suffix", strings: ["local", "lan"])
        localRule.set("server", "local")
        var fakeRule = ConfigObject()
        fakeRule.set("query_type", strings: ["A", "AAAA"])
        fakeRule.set("server", "fakeip")
        dns.set("rules", value: .array([localRule.value, fakeRule.value]))
        dns.set("final", "local")
        dns.set("independent_cache", true)
        root.set("dns", dns)

        var tun = ConfigObject()
        tun.set("type", "tun")
        tun.set("tag", "tun-in")
        tun.set("address", strings: ["172.19.0.1/30", "fdfe:dcba:9876::1/126"])
        tun.set("auto_route", true)
        tun.set("strict_route", true)
        root.set("inbounds", value: .array([tun.value]))

        var selector = ConfigObject()
        selector.set("type", "selector")
        selector.set("tag", NodeConverter.groupName)
        selector.set("outbounds", strings: tags + ["direct"])
        selector.set("default", tags.first)
        var direct = ConfigObject()
        direct.set("type", "direct")
        direct.set("tag", "direct")
        let outbounds = [selector.value] + items.filter { !$0.isEndpoint }.map(\.value) + [direct.value]
        root.set("outbounds", value: .array(outbounds))
        let endpoints = items.filter(\.isEndpoint).map(\.value)
        if !endpoints.isEmpty { root.set("endpoints", value: .array(endpoints)) }

        var sniff = ConfigObject()
        sniff.set("action", "sniff")
        var hijack = ConfigObject()
        hijack.set("protocol", "dns")
        hijack.set("action", "hijack-dns")
        var privateRule = ConfigObject()
        privateRule.set("ip_is_private", true)
        privateRule.set("outbound", "direct")
        var route = ConfigObject()
        route.set("rules", value: .array([sniff.value, hijack.value, privateRule.value]))
        route.set("final", NodeConverter.groupName)
        route.set("auto_detect_interface", true)
        route.set("default_domain_resolver", "local")
        root.set("route", route)

        var cache = ConfigObject()
        cache.set("enabled", true)
        cache.set("store_fakeip", true)
        root.set("experimental", ConfigObject(pairs: [("cache_file", cache.value)]))

        return JSONWriter.write(root.value) + "\n"
    }

    static func item(_ node: ProxyNode) -> NodeConverter.Entry {
        var o = ConfigObject()
        var notes: [String] = []

        func base(_ type: String) {
            o.set("type", type)
            o.set("tag", node.name)
            o.set("server", node.server)
            o.set("server_port", node.port)
        }
        func tls(force: Bool = false) {
            guard node.tls.enabled || force else { return }
            var t = ConfigObject()
            t.set("enabled", true)
            t.set("server_name", node.tls.sni)
            if node.tls.skipCertVerify { t.set("insecure", true) }
            t.set("alpn", strings: node.tls.alpn)
            if node.tls.isReality || node.tls.fingerprint != nil {
                var utls = ConfigObject()
                utls.set("enabled", true)
                utls.set("fingerprint", node.tls.fingerprint ?? "chrome")
                t.set("utls", utls)
            }
            if node.tls.isReality {
                var reality = ConfigObject()
                reality.set("enabled", true)
                reality.set("public_key", node.tls.realityPublicKey)
                reality.set("short_id", node.tls.realityShortID)
                t.set("reality", reality)
            }
            o.set("tls", t)
        }
        func transport() {
            guard let ws = node.ws else { return }
            var t = ConfigObject()
            t.set("type", "ws")
            t.set("path", ws.path)
            if let host = ws.host { t.set("headers", value: .object([("Host", .string(host))])) }
            o.set("transport", t)
        }

        switch node.kind {
        case .http:
            base("http")
            o.set("username", node.username)
            o.set("password", node.password)
            tls()
        case .socks5:
            if node.tls.enabled { return .skip("sing-box 的 SOCKS5 不支持 TLS") }
            base("socks")
            o.set("version", "5")
            o.set("username", node.username)
            o.set("password", node.password)
        case .shadowsocks:
            base("shadowsocks")
            o.set("method", node.cipher)
            o.set("password", node.password)
            if let obfs = node.obfs {
                o.set("plugin", "obfs-local")
                o.set("plugin_opts", "obfs=\(obfs.mode)" + (obfs.host.map { ";obfs-host=\($0)" } ?? ""))
            }
            if !node.udp { o.set("network", "tcp") }
        case .vmess:
            base("vmess")
            o.set("uuid", node.uuid)
            o.set("security", "auto")
            o.set("alter_id", 0)
            tls()
            transport()
        case .vless:
            if node.vlessEncryption != nil { return .skip("sing-box 不支持 VLESS 加密（mlkem768）") }
            base("vless")
            o.set("uuid", node.uuid)
            o.set("flow", node.flow)
            tls()
            transport()
        case .trojan:
            base("trojan")
            o.set("password", node.password)
            tls(force: true)
            transport()
        case .snell:
            return .skip("sing-box 不支持 Snell")
        case .wireguard:
            guard let wg = node.wireguard else { return .skip("缺少 WireGuard 配置") }
            o.set("type", "wireguard")
            o.set("tag", node.name)
            var addresses: [String] = []
            if let ip = wg.selfIP { addresses.append(ip.contains("/") ? ip : "\(ip)/32") }
            if let ip = wg.selfIPv6 { addresses.append(ip.contains("/") ? ip : "\(ip)/128") }
            o.set("address", strings: addresses)
            o.set("private_key", wg.privateKey)
            o.set("mtu", wg.mtu)
            var peer = ConfigObject()
            peer.set("address", node.server)
            peer.set("port", node.port)
            peer.set("public_key", wg.peerPublicKey)
            peer.set("pre_shared_key", wg.presharedKey)
            peer.set("allowed_ips", strings: wg.allowedIPs)
            peer.set("persistent_keepalive_interval", wg.keepalive)
            peer.set("reserved", ints: wg.reserved)
            o.set("peers", value: .array([peer.value]))
            if wg.extraPeers { notes.append("WireGuard 段里有多个 peer，只转了第一个") }
            if !wg.dnsServers.isEmpty { notes.append("sing-box 的 WireGuard 不单独设 DNS，Surge 里的 dns-server 没有转") }
            return .ok(Item(tag: node.name, value: o.value, isEndpoint: true), notes: notes)
        case .ssh:
            base("ssh")
            o.set("user", node.username)
            o.set("password", node.password)
            o.set("private_key", node.sshPrivateKey)
            if node.sshPrivateKey != nil { notes.append("私钥内容已写进导出文件，注意保管") }
        case .hysteria2:
            base("hysteria2")
            if let hopping = node.portHopping {
                // sing-box 写成 `起:止`，单个端口也要写成范围
                o.set("server_ports", strings: hopping.split(separator: ",").map { part in
                    let range = part.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "-", with: ":")
                    return range.contains(":") ? range : "\(range):\(range)"
                })
            }
            o.set("password", node.password)
            tls(force: true)
        case .tuic:
            base("tuic")
            o.set("uuid", node.uuid)
            o.set("password", node.password)
            o.set("congestion_control", "bbr")
            tls(force: true)
        case .anytls:
            base("anytls")
            o.set("password", node.password)
            tls(force: true)
        case .unsupported:
            return .skip(node.unsupportedReason ?? "不支持")
        }
        if node.tfo { o.set("tcp_fast_open", true) }
        return .ok(Item(tag: node.name, value: o.value, isEndpoint: false), notes: notes)
    }
}

// MARK: - Shadowrocket

/// Shadowrocket 读的是 Surge 的写法，节点行直接沿用原文，只补一层最小的外壳。
enum ShadowrocketExporter {
    static func entry(_ node: ProxyNode) -> NodeConverter.Entry {
        switch node.kind {
        case .ssh: return .skip("Shadowrocket 不支持 SSH 节点")
        case .unsupported: return .skip(node.unsupportedReason ?? "不支持")
        case .vless where node.vlessEncryption != nil:
            return .ok(line(node), notes: ["Shadowrocket 是否支持 VLESS 加密（mlkem768）还没确认，导入后先测一下"])
        case .snell where (node.snellVersion ?? 1) >= 5:
            return .ok(line(node), notes: ["Shadowrocket 是否支持 Snell v\(node.snellVersion ?? 0) 还没确认，导入后先测一下"])
        default: return .ok(line(node), notes: [])
        }
    }

    /// 名称去重后可能和原文不同，所以用新名称加原文等号后面的部分
    static func line(_ node: ProxyNode) -> String {
        let rest = splitAssignment(node.surgeLine)?.1 ?? ""
        return "\(surgeName(node.name)) = \(rest)"
    }

    static func surgeName(_ name: String) -> String {
        name.contains(",") || name.contains("=") ? "\"\(name.replacingOccurrences(of: "\"", with: ""))\"" : name
    }

    static func config(_ nodes: [ProxyNode]) -> String {
        var lines = [
            "# 由\(ProductName.display) 生成：只有节点，没有分流规则。局域网地址直连，其余走「\(NodeConverter.groupName)」组。",
            "[General]",
            "bypass-system = true",
            "skip-proxy = 192.168.0.0/16, 10.0.0.0/8, 172.16.0.0/12, 100.64.0.0/10, 127.0.0.1, localhost, *.local",
            "dns-server = system",
            "",
            "[Proxy]",
        ]
        lines += nodes.map(line)
        lines += ["", "[Proxy Group]",
                  "\(NodeConverter.groupName) = select, " + (nodes.map { surgeName($0.name) } + ["DIRECT"]).joined(separator: ", "),
                  "", "[Rule]"]
        lines += NodeConverter.privateCIDRs.map { "IP-CIDR,\($0),DIRECT,no-resolve" }
        lines += ["DOMAIN-SUFFIX,local,DIRECT", "FINAL,\(NodeConverter.groupName)"]
        var sections = Set<String>()
        for node in nodes {
            if let section = node.surgeSection, sections.insert(section).inserted {
                lines += ["", section]
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

// MARK: - 分享链接

enum URIExporter {
    static func uri(_ node: ProxyNode) -> NodeConverter.Entry {
        let fragment = "#" + encode(node.name)
        let host = node.server.contains(":") ? "[\(node.server)]" : node.server
        let address = "\(host):\(node.port)"
        var notes: [String] = []

        func query(_ items: [(String, String?)]) -> String {
            let parts = items.compactMap { key, value in value.map { "\(key)=\(encode($0))" } }
            return parts.isEmpty ? "" : "?" + parts.joined(separator: "&")
        }
        func tlsItems(security: String? = nil) -> [(String, String?)] {
            guard node.tls.enabled else { return [("security", "none")] }
            return [
                ("security", security ?? (node.tls.isReality ? "reality" : "tls")),
                ("sni", node.tls.sni),
                ("alpn", node.tls.alpn.isEmpty ? nil : node.tls.alpn.joined(separator: ",")),
                ("fp", node.tls.isReality ? (node.tls.fingerprint ?? "chrome") : node.tls.fingerprint),
                ("pbk", node.tls.realityPublicKey),
                ("sid", node.tls.realityShortID),
                ("allowInsecure", node.tls.skipCertVerify ? "1" : nil),
            ]
        }
        func transportItems() -> [(String, String?)] {
            guard let ws = node.ws else { return [("type", "tcp")] }
            return [("type", "ws"), ("path", ws.path), ("host", ws.host)]
        }

        let result: String
        switch node.kind {
        case .http:
            let auth = node.username.map { "\(encode($0)):\(encode(node.password ?? ""))@" } ?? ""
            result = "\(node.tls.enabled ? "https" : "http")://\(auth)\(address)\(fragment)"
            notes.append("HTTP 分享链接只有部分客户端认（如 v2rayN、NekoBox）")
        case .socks5:
            if node.tls.enabled { return .skip("SOCKS5 over TLS 没有通用的分享链接格式") }
            let auth = node.username.map { base64("\($0):\(node.password ?? "")") + "@" } ?? ""
            result = "socks://\(auth)\(address)\(fragment)"
        case .shadowsocks:
            guard let cipher = node.cipher, let password = node.password else { return .skip("缺少加密方式或密码") }
            let user = base64URL("\(cipher):\(password)")
            var plugin = ""
            if let obfs = node.obfs {
                plugin = "/?plugin=" + encode("obfs-local;obfs=\(obfs.mode)" + (obfs.host.map { ";obfs-host=\($0)" } ?? ""))
            }
            result = "ss://\(user)@\(address)\(plugin)\(fragment)"
        case .vmess:
            // v2rayN 的 vmess:// 是 Base64 编码的 JSON
            var json = ConfigObject()
            json.set("v", "2")
            json.set("ps", node.name)
            json.set("add", node.server)
            json.set("port", String(node.port))
            json.set("id", node.uuid)
            json.set("aid", "0")
            json.set("scy", "auto")
            json.set("net", node.ws == nil ? "tcp" : "ws")
            json.set("type", "none")
            json.set("host", node.ws?.host ?? "")
            json.set("path", node.ws?.path ?? "")
            json.set("tls", node.tls.enabled ? "tls" : "")
            json.set("sni", node.tls.sni ?? "")
            if node.tls.skipCertVerify { json.set("allowInsecure", "1") }
            let compact = JSONWriter.write(json.value).replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "  ", with: "")
            result = "vmess://" + base64(compact)
        case .vless:
            guard let uuid = node.uuid else { return .skip("缺少 UUID") }
            result = "vless://\(encode(uuid))@\(address)"
                + query([("encryption", node.vlessEncryption ?? "none"), ("flow", node.flow)] + tlsItems() + transportItems()) + fragment
        case .trojan:
            guard let password = node.password else { return .skip("缺少密码") }
            result = "trojan://\(encode(password))@\(address)" + query(tlsItems(security: "tls") + transportItems()) + fragment
        case .snell:
            return .skip("Snell 没有通用的分享链接格式")
        case .wireguard:
            guard let wg = node.wireguard else { return .skip("缺少 WireGuard 配置") }
            let addresses = [wg.selfIP.map { $0.contains("/") ? $0 : "\($0)/32" }, wg.selfIPv6.map { $0.contains("/") ? $0 : "\($0)/128" }]
                .compactMap { $0 }.joined(separator: ",")
            result = "wireguard://\(encode(wg.privateKey))@\(address)/" + query([
                ("publickey", wg.peerPublicKey),
                ("presharedkey", wg.presharedKey),
                ("address", addresses.isEmpty ? nil : addresses),
                ("reserved", wg.reserved.isEmpty ? nil : wg.reserved.map(String.init).joined(separator: ",")),
                ("mtu", wg.mtu.map(String.init)),
            ]) + fragment
            notes.append("wireguard:// 链接是 v2rayN 的格式，其他客户端不一定认")
        case .ssh:
            return .skip("SSH 没有通用的分享链接格式")
        case .hysteria2:
            guard let password = node.password else { return .skip("缺少密码") }
            result = "hysteria2://\(encode(password))@\(address)/" + query([
                ("sni", node.tls.sni),
                ("insecure", node.tls.skipCertVerify ? "1" : nil),
                ("mport", node.portHopping),
            ]) + fragment
        case .tuic:
            guard let uuid = node.uuid, let password = node.password else { return .skip("缺少 UUID 或密码") }
            result = "tuic://\(encode(uuid)):\(encode(password))@\(address)" + query([
                ("sni", node.tls.sni),
                ("alpn", node.tls.alpn.joined(separator: ",")),
                ("congestion_control", "bbr"),
                ("allow_insecure", node.tls.skipCertVerify ? "1" : nil),
            ]) + fragment
        case .anytls:
            guard let password = node.password else { return .skip("缺少密码") }
            result = "anytls://\(encode(password))@\(address)/" + query([
                ("sni", node.tls.sni),
                ("insecure", node.tls.skipCertVerify ? "1" : nil),
            ]) + fragment
        case .unsupported:
            return .skip(node.unsupportedReason ?? "不支持")
        }
        return .ok(result, notes: notes)
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    static func base64(_ value: String) -> String { Data(value.utf8).base64EncodedString() }

    static func base64URL(_ value: String) -> String {
        base64(value).replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
