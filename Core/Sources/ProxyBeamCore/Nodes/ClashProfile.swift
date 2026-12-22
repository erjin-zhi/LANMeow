import Foundation

/// 解析 Clash / mihomo 配置里的代理节点：`proxies` 列表，以及 `proxy-providers` 里已经缓存在本机的节点文件。
/// 不读策略组和规则。
///
/// 节点里有密码和私钥：这里只解析，不打日志、不落盘。
public enum ClashProfile {
    public static func load(_ url: URL) throws -> NodeProfile {
        let text = try String(contentsOf: url, encoding: .utf8)
        return parse(text, fileName: url.lastPathComponent, baseDirectory: url.deletingLastPathComponent())
    }

    /// 解析一段 YAML。`baseDirectory` 用于找 `proxy-providers` 的本地文件。
    public static func parse(_ text: String, fileName: String = "config.yaml", baseDirectory: URL? = nil) -> NodeProfile {
        var nodes: [ProxyNode] = []
        var warnings: [String] = []
        let root = YAML.parse(text)
        guard root.pairs != nil else {
            return NodeProfile(warnings: ["\(fileName) 不是 Clash 配置（没有 proxies）"], source: .clash)
        }

        func read(_ list: [YAML], from file: String) {
            for item in list {
                guard item.pairs != nil else { warnings.append("\(file)：有一个节点格式不对，已跳过"); continue }
                if let node = parseProxy(item, baseDirectory: baseDirectory) {
                    nodes.append(node)
                } else {
                    warnings.append("\(file)：有一个节点缺少名称或类型，已跳过")
                }
            }
        }
        read(root["proxies"]?.array ?? [], from: fileName)

        // proxy-providers：只读已经下载到本机的文件，不联网
        for (name, provider) in root["proxy-providers"]?.pairs ?? [] {
            guard let path = provider["path"]?.string, !path.isEmpty else {
                warnings.append("节点集「\(name)」没有本地文件，没读到")
                continue
            }
            let url = resolve(path, baseDirectory: baseDirectory)
            guard let url, let data = FileManager.default.contents(atPath: url.path), let content = String(data: data, encoding: .utf8) else {
                warnings.append("节点集「\(name)」的本地文件还没下载，没读到")
                continue
            }
            let list = YAML.parse(content)["proxies"]?.array
            guard let list else {
                warnings.append("节点集「\(name)」的本地文件不是 Clash 节点格式，没读到")
                continue
            }
            read(list, from: "节点集「\(name)」")
        }

        NodeProfile.makeNamesUnique(&nodes)
        for index in nodes.indices where nodes[index].kind != .unsupported {
            let surge = SurgeLineWriter.write(nodes[index])
            nodes[index].surgeLine = surge.line
            nodes[index].surgeSection = surge.section
        }
        if nodes.isEmpty, root["proxies"] == nil, root["proxy-providers"] == nil {
            warnings.append("\(fileName) 里没有 proxies")
        }
        return NodeProfile(nodes: nodes, warnings: warnings, source: .clash)
    }

    /// 粗略判断一段文本是不是 Clash 配置：顶层有 `proxies:` 或 `proxy-providers:`
    static func looksLikeClash(_ text: String) -> Bool {
        text.components(separatedBy: .newlines).contains { $0.hasPrefix("proxies:") || $0.hasPrefix("proxy-providers:") }
    }

    static func resolve(_ path: String, baseDirectory: URL?) -> URL? {
        let expanded = (path as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return URL(fileURLWithPath: expanded) }
        return baseDirectory?.appending(path: expanded)
    }

    // MARK: - 找配置文件

    struct Location {
        var app: String
        var directory: String
        /// 软件里配置的显示名称：文件名（不含扩展名）→ 名称
        var titles: (URL) -> [String: String] = { _ in [:] }
    }

    /// 各 Clash 客户端在 Mac 上存配置的地方
    static func locations(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Location] {
        let support = "Library/Application Support"
        return [
            Location(app: "FlClash", directory: "\(support)/com.follow.clash/profiles", titles: flClashTitles),
            Location(app: "Clash Party", directory: "\(support)/mihomo-party/profiles", titles: { indexTitles($0.deletingLastPathComponent().appending(path: "profile.yaml"), id: "id") }),
            Location(app: "Clash Verge", directory: "\(support)/io.github.clash-verge-rev.clash-verge-rev/profiles", titles: { indexTitles($0.deletingLastPathComponent().appending(path: "profiles.yaml"), id: "uid") }),
            Location(app: "ClashX Meta", directory: ".config/clash.meta"),
            Location(app: "mihomo", directory: ".config/mihomo"),
            Location(app: "Clash", directory: ".config/clash"),
        ]
    }

    /// 各 Clash 客户端配置目录里的 YAML。只列出有节点的文件（规则集、覆写文件不算）。
    public static func profileFiles() -> [NodeProfile.ProfileFile] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var files: [NodeProfile.ProfileFile] = []
        for location in locations(home: home) {
            let directory = home.appending(path: location.directory, directoryHint: .isDirectory)
            guard NodeProfile.existingDirectories([directory]).isEmpty == false else { continue }
            let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
            let yamls = items.filter { ["yaml", "yml"].contains($0.pathExtension.lowercased()) && hasProxies($0) }
            guard !yamls.isEmpty else { continue }
            let titles = location.titles(directory)
            for url in yamls {
                let stem = url.deletingPathExtension().lastPathComponent
                files.append(NodeProfile.ProfileFile(url: url, modified: NodeProfile.modificationDate(url), app: location.app, title: titles[stem]))
            }
        }
        return files
    }

    static func hasProxies(_ url: URL) -> Bool {
        guard let data = FileManager.default.contents(atPath: url.path), let text = String(data: data, encoding: .utf8) else { return false }
        guard looksLikeClash(text) else { return false }
        let root = YAML.parse(text)
        return !(root["proxies"]?.array ?? []).isEmpty || !(root["proxy-providers"]?.pairs ?? []).isEmpty
    }

    /// Clash Party 的 `profile.yaml`、Clash Verge 的 `profiles.yaml`：`items` 里每项有编号和名称
    static func indexTitles(_ index: URL, id: String) -> [String: String] {
        guard let data = FileManager.default.contents(atPath: index.path), let text = String(data: data, encoding: .utf8) else { return [:] }
        var result: [String: String] = [:]
        for item in YAML.parse(text)["items"]?.array ?? [] {
            guard let name = item["name"]?.string, !name.isEmpty else { continue }
            if let file = item["file"]?.string {
                result[(file as NSString).deletingPathExtension] = name
            } else if let key = item[id]?.string {
                result[key] = name
            }
        }
        return result
    }

    /// FlClash 把配置名称存在 `database.sqlite` 的 profiles 表里，只读 id 和 label 两列
    static func flClashTitles(_ directory: URL) -> [String: String] {
        let database = directory.deletingLastPathComponent().appending(path: "database.sqlite")
        guard FileManager.default.fileExists(atPath: database.path),
              let output = Shell.run("/usr/bin/sqlite3", ["-readonly", "-separator", "\t", database.path, "SELECT id, label FROM profiles"])
        else { return [:] }
        var result: [String: String] = [:]
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            if parts.count == 2, !parts[1].isEmpty { result[parts[0]] = parts[1] }
        }
        return result
    }

    // MARK: - 节点

    static func parseProxy(_ item: YAML, baseDirectory: URL?) -> ProxyNode? {
        var f = Fields(item.pairs ?? [])
        guard let name = f.string("name"), !name.isEmpty, let type = f.string("type")?.lowercased(), !type.isEmpty else { return nil }
        var node = ProxyNode(name: name, kind: .unsupported, surgeType: type)

        func address() -> Bool {
            guard let server = f.string("server"), !server.isEmpty, let port = f.int("port"), (1...65535).contains(port) else { return false }
            node.server = server
            node.port = port
            return true
        }
        func unsupported(_ reason: String) {
            node.kind = .unsupported
            node.unsupportedReason = reason
        }
        func tls(enabled: Bool, sniKey: String = "sni") {
            node.tls.enabled = enabled
            node.tls.sni = f.string(sniKey) ?? (sniKey == "sni" ? nil : f.string("sni"))
            node.tls.skipCertVerify = f.bool("skip-cert-verify") ?? false
            node.tls.alpn = f.take("alpn")?.strings ?? []
            node.tls.fingerprint = f.string("client-fingerprint")
            _ = f.take("fingerprint").map { _ in node.droppedParameters.append("fingerprint") }
        }
        /// network：tcp 和 ws 能转，其余（grpc、h2、http、xhttp…）跳过
        func transport() -> Bool {
            let network = f.string("network")?.lowercased() ?? "tcp"
            switch network {
            case "tcp", "": return true
            case "ws":
                var ws = ProxyNode.WebSocket()
                if let opts = f.take("ws-opts") {
                    if let path = opts["path"]?.string, !path.isEmpty { ws.path = path }
                    ws.host = opts["headers"]?["Host"]?.string ?? opts["headers"]?["host"]?.string
                    if let early = opts["max-early-data"]?.int, early > 0, !ws.path.contains("ed=") {
                        node.droppedParameters.append("ws-opts.max-early-data")
                    }
                }
                node.ws = ws
                return true
            default:
                unsupported("传输方式 \(network) 暂不支持转换")
                return false
            }
        }

        switch type {
        case "http", "socks5":
            guard address() else { return invalid(node) }
            node.kind = type == "http" ? .http : .socks5
            node.username = f.string("username")
            node.password = f.string("password")
            tls(enabled: f.bool("tls") ?? false)
            node.udp = node.kind == .socks5 && (f.bool("udp") ?? true)
        case "ss":
            guard address() else { return invalid(node) }
            node.kind = .shadowsocks
            node.cipher = f.string("cipher")
            node.password = f.string("password")
            node.udp = f.bool("udp") ?? true
            if let plugin = f.string("plugin"), !plugin.isEmpty {
                let opts = f.take("plugin-opts")
                if plugin == "obfs", let mode = opts?["mode"]?.string {
                    node.obfs = .init(mode: mode, host: opts?["host"]?.string)
                } else {
                    unsupported("用了 \(plugin) 插件，暂不支持转换")
                }
            }
            if node.kind != .unsupported, node.cipher == nil || node.password == nil {
                unsupported("缺少加密方式或密码")
            }
        case "vmess":
            guard address() else { return invalid(node) }
            node.kind = .vmess
            node.uuid = f.string("uuid")
            if let alterId = f.int("alterId"), alterId != 0 { node.droppedParameters.append("alterId") }
            _ = f.take("cipher")
            tls(enabled: f.bool("tls") ?? false, sniKey: "servername")
            _ = transport()
        case "vless":
            guard address() else { return invalid(node) }
            node.kind = .vless
            node.uuid = f.string("uuid")
            node.flow = f.string("flow")
            if let encryption = f.string("encryption"), encryption != "none" { node.vlessEncryption = encryption }
            if let reality = f.take("reality-opts") {
                node.tls.realityPublicKey = reality["public-key"]?.string
                node.tls.realityShortID = reality["short-id"]?.string
            }
            tls(enabled: f.bool("tls") ?? false, sniKey: "servername")
            if node.tls.isReality { node.tls.enabled = true }
            _ = f.take("packet-encoding")
            _ = transport()
        case "trojan":
            guard address() else { return invalid(node) }
            node.kind = .trojan
            node.password = f.string("password")
            tls(enabled: true)
            if f.take("reality-opts") != nil { unsupported("Trojan + Reality 暂不支持转换"); break }
            _ = transport()
        case "snell":
            guard address() else { return invalid(node) }
            node.kind = .snell
            node.password = f.string("psk")
            node.snellVersion = f.int("version") ?? 1
            if let opts = f.take("obfs-opts"), let mode = opts["mode"]?.string, !mode.isEmpty, mode != "none" {
                node.obfs = .init(mode: mode, host: opts["host"]?.string)
            }
        case "wireguard":
            node.kind = .wireguard
            guard let config = wireguard(&f, node: &node) else {
                unsupported("缺少密钥、对端公钥或服务器地址")
                break
            }
            node.wireguard = config
        case "ssh":
            guard address() else { return invalid(node) }
            node.kind = .ssh
            node.username = f.string("username")
            node.password = f.string("password")
            node.udp = false
            if let key = f.string("private-key"), !key.isEmpty {
                if key.hasPrefix("-----BEGIN") {
                    node.sshPrivateKey = key.hasSuffix("\n") ? key : key + "\n"
                } else if let url = resolve(key, baseDirectory: baseDirectory), let content = try? ProxyNode.readSSHKey(at: url) {
                    node.sshPrivateKey = content
                } else {
                    node.sshKeyName = key
                }
            }
            if f.string("private-key-passphrase") != nil { node.droppedParameters.append("private-key-passphrase") }
        case "hysteria2", "hy2":
            guard address() else { return invalid(node) }
            node.kind = .hysteria2
            node.password = f.string("password") ?? f.string("auth")
            if let ports = f.string("ports"), !ports.isEmpty {
                node.portHopping = ports.replacingOccurrences(of: "/", with: ",").replacingOccurrences(of: " ", with: "")
            }
            if let obfs = f.string("obfs"), !obfs.isEmpty {
                unsupported("用了 \(obfs) 混淆，暂不支持转换")
                break
            }
            tls(enabled: true)
        case "tuic":
            guard address() else { return invalid(node) }
            if f.string("token") != nil {
                unsupported("TUIC v4（token）已经很少有客户端支持")
                break
            }
            node.kind = .tuic
            node.uuid = f.string("uuid")
            node.password = f.string("password")
            tls(enabled: true)
            if node.tls.alpn.isEmpty { node.tls.alpn = ["h3"] }
        case "anytls":
            guard address() else { return invalid(node) }
            node.kind = .anytls
            node.password = f.string("password")
            tls(enabled: true)
        case "ssr": unsupported("ShadowsocksR 节点暂不支持转换")
        case "hysteria": unsupported("Hysteria v1 节点暂不支持转换")
        case "direct", "reject", "dns", "pass": unsupported("\(type) 不是代理节点")
        default: unsupported("不认识的节点类型 \(type)")
        }

        node.tfo = f.bool("tfo") ?? false
        if node.kind != .unsupported {
            node.droppedParameters += f.remaining.filter { !silentKeys.contains($0) }
        }
        return node
    }

    /// 地址或端口不对：保留下来显示在列表里，标成不支持
    static func invalid(_ node: ProxyNode) -> ProxyNode {
        var node = node
        node.kind = .unsupported
        node.unsupportedReason = "缺少服务器地址或端口"
        return node
    }

    /// 导出时不需要提示的参数：只影响 Clash 自己的测速、界面，或者导出时已经按同样的默认值写好
    static let silentKeys: Set<String> = ["udp", "up", "down", "benchmark-url", "benchmark-timeout", "ip-version", "skip-cert-verify", "remote-dns-resolve", "congestion-controller", "udp-relay-mode"]

    static func wireguard(_ f: inout Fields, node: inout ProxyNode) -> ProxyNode.WireGuard? {
        guard let privateKey = f.string("private-key") else { return nil }
        var peer = Fields(f.take("peers")?.array?.first?.pairs ?? [])
        let extraPeers = (f.take("peers")?.array?.count ?? 0) > 1
        // 只有一个 peer 时，Clash 把它的字段直接写在节点上
        func value(_ key: String) -> YAML? { peer.take(key) ?? f.take(key) }
        guard let publicKey = value("public-key")?.string,
              let server = value("server")?.string, !server.isEmpty,
              let port = value("port")?.int, (1...65535).contains(port) else { return nil }
        node.server = server
        node.port = port
        var config = ProxyNode.WireGuard(privateKey: privateKey, peerPublicKey: publicKey)
        config.selfIP = f.string("ip")
        config.selfIPv6 = f.string("ipv6")
        config.dnsServers = f.take("dns")?.strings ?? []
        config.mtu = f.int("mtu")
        config.presharedKey = value("pre-shared-key")?.string
        if let allowed = value("allowed-ips")?.strings, !allowed.isEmpty { config.allowedIPs = allowed }
        config.keepalive = f.int("persistent-keepalive")
        config.reserved = reserved(value("reserved"))
        config.extraPeers = extraPeers
        if f.take("amnezia-wg-option") != nil { node.droppedParameters.append("amnezia-wg-option") }
        return config
    }

    /// reserved 有三种写法：`[1, 2, 3]`、`"1,2,3"`、base64 的 3 个字节
    static func reserved(_ value: YAML?) -> [Int] {
        if let items = value?.array { return items.compactMap(\.int) }
        guard let text = value?.string?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return [] }
        let numbers = text.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        if !numbers.isEmpty, numbers.count == text.split(separator: ",").count { return numbers }
        if let data = Data(base64Encoded: text) { return data.map { Int($0) } }
        return []
    }

    /// 节点的字段：取走一个就记下，剩下的就是导出时会丢掉的参数
    struct Fields {
        private var pairs: [(String, YAML)]
        private var used: Set<String> = ["name", "type"]

        init(_ pairs: [(String, YAML)]) { self.pairs = pairs }

        mutating func take(_ key: String) -> YAML? {
            guard let value = pairs.last(where: { $0.0 == key })?.1 else { return nil }
            used.insert(key)
            if case .null = value { return nil }
            return value
        }

        mutating func string(_ key: String) -> String? { take(key)?.string }
        mutating func int(_ key: String) -> Int? { take(key)?.int }
        mutating func bool(_ key: String) -> Bool? { take(key)?.bool }

        var remaining: [String] {
            var seen = Set<String>()
            return pairs.map(\.0).filter { !used.contains($0) && seen.insert($0).inserted }
        }
    }
}

// MARK: - 转成 Surge 写法

/// Shadowrocket 读的是 Surge 的写法。Clash 节点没有原文，这里按 Surge 格式写一行（wireguard 再加一个段），
/// 写法与 `SurgeProfile` 能读回来的一致。
enum SurgeLineWriter {
    static func write(_ node: ProxyNode) -> (line: String, section: String?) {
        var fields: [String] = []
        var section: String?

        func add(_ key: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            fields.append("\(key)=\(quote(value))")
        }
        func address() {
            fields.append(quote(node.server))
            fields.append(String(node.port))
        }
        func tls(always: Bool = false) {
            guard node.tls.enabled else { return }
            if !always { fields.append("tls=true") }
            add("sni", node.tls.sni)
            if node.tls.skipCertVerify { fields.append("skip-cert-verify=true") }
            if !node.tls.alpn.isEmpty { add("alpn", node.tls.alpn.joined(separator: ",")) }
        }
        func ws() {
            guard let ws = node.ws else { return }
            fields.append("ws=true")
            add("ws-path", ws.path)
            add("ws-headers", ws.host.map { "Host:\($0)" })
        }

        switch node.kind {
        case .http, .socks5:
            let tlsType = node.kind == .http ? "https" : "socks5-tls"
            let plainType = node.kind == .http ? "http" : "socks5"
            fields.append(node.tls.enabled ? tlsType : plainType)
            address()
            add("username", node.username)
            add("password", node.password)
            tls(always: true)
        case .shadowsocks:
            fields.append("ss")
            address()
            add("encrypt-method", node.cipher)
            add("password", node.password)
            add("obfs", node.obfs?.mode)
            add("obfs-host", node.obfs?.host)
        case .vmess:
            fields.append("vmess")
            address()
            add("username", node.uuid)
            fields.append("vmess-aead=true")
            tls()
            ws()
        case .vless:
            fields.append("vless")
            address()
            add("username", node.uuid)
            add("flow", node.flow)
            add("encryption", node.vlessEncryption)
            add("reality-public-key", node.tls.realityPublicKey)
            add("reality-short-id", node.tls.realityShortID)
            add("client-fingerprint", node.tls.fingerprint)
            tls()
            ws()
        case .trojan:
            fields.append("trojan")
            address()
            add("password", node.password)
            tls(always: true)
            ws()
        case .snell:
            fields.append("snell")
            address()
            add("psk", node.password)
            add("version", node.snellVersion.map(String.init))
            add("obfs", node.obfs?.mode)
            add("obfs-host", node.obfs?.host)
        case .wireguard:
            let name = node.name.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
            fields.append("wireguard")
            add("section-name", name)
            if let wg = node.wireguard { section = wireguardSection(name: name, node: node, wg: wg) }
        case .ssh:
            fields.append("ssh")
            address()
            add("username", node.username)
            add("password", node.password)
        case .hysteria2:
            fields.append("hysteria2")
            address()
            add("password", node.password)
            add("port-hopping", node.portHopping?.replacingOccurrences(of: ",", with: ";"))
            tls(always: true)
        case .tuic:
            fields.append("tuic-v5")
            address()
            add("uuid", node.uuid)
            add("password", node.password)
            tls(always: true)
        case .anytls:
            fields.append("anytls")
            address()
            add("password", node.password)
            tls(always: true)
        case .unsupported:
            return ("", nil)
        }
        if node.udp, [.shadowsocks, .socks5].contains(node.kind) { fields.append("udp-relay=true") }
        if node.tfo { fields.append("tfo=true") }
        return ("\(ShadowrocketExporter.surgeName(node.name)) = " + fields.joined(separator: ", "), section)
    }

    static func wireguardSection(name: String, node: ProxyNode, wg: ProxyNode.WireGuard) -> String {
        var lines = ["[WireGuard \(name)]", "private-key = \(wg.privateKey)"]
        if let ip = wg.selfIP { lines.append("self-ip = \(MihomoExporter.stripPrefix(ip))") }
        if let ip = wg.selfIPv6 { lines.append("self-ip-v6 = \(MihomoExporter.stripPrefix(ip))") }
        if !wg.dnsServers.isEmpty { lines.append("dns-server = \(wg.dnsServers.joined(separator: ", "))") }
        if let mtu = wg.mtu { lines.append("mtu = \(mtu)") }
        var peer = ["public-key = \(wg.peerPublicKey)", "allowed-ips = \"\(wg.allowedIPs.joined(separator: ", "))\"", "endpoint = \(node.endpoint)"]
        if let psk = wg.presharedKey { peer.append("preshared-key = \(psk)") }
        if let keepalive = wg.keepalive { peer.append("keepalive = \(keepalive)") }
        if !wg.reserved.isEmpty { peer.append("client-id = \(wg.reserved.map(String.init).joined(separator: "/"))") }
        lines.append("peer = (\(peer.joined(separator: ", ")))")
        return lines.joined(separator: "\n")
    }

    /// 含逗号或引号的值用双引号括起来（Surge 的值里没法再写双引号，只能去掉）
    static func quote(_ value: String) -> String {
        value.contains(",") || value.contains("\"") || value.hasPrefix(" ") || value.hasSuffix(" ")
            ? "\"\(value.replacingOccurrences(of: "\"", with: ""))\""
            : value
    }
}
