import Foundation

/// 解析 Surge 配置里的代理节点：`[Proxy]` 段、`#!include` 引入的文件、单独的 `.list` 节点文件，
/// 以及 wireguard 节点引用的 `[WireGuard xxx]` 段。不读策略组和规则。
///
/// 节点里有密码和私钥：这里只解析，不打日志、不落盘。
public enum SurgeProfile {
    /// 读一个 Surge 配置或 `.list` 文件，`extraFiles` 是额外勾选的节点文件。
    public static func load(_ url: URL, extraFiles: [URL] = []) throws -> NodeProfile {
        var parser = Parser()
        try parser.parseFile(url)
        for file in extraFiles where file.standardizedFileURL != url.standardizedFileURL {
            try parser.parseFile(file)
        }
        return parser.finish()
    }

    /// 解析一段文本。`baseDirectory` 用于找 `#!include` 的文件。
    public static func parse(_ text: String, fileName: String = "profile.conf", baseDirectory: URL? = nil) -> NodeProfile {
        var parser = Parser()
        parser.parseText(text, fileName: fileName, baseDirectory: baseDirectory, defaultSection: nil)
        return parser.finish()
    }

    // MARK: - 找配置文件

    /// 本机 Surge 的配置目录：偏好设置里的 `ConfigDirectoryPath`，加上 iCloud 里的 Surge 目录。
    public static func configDirectories() -> [URL] {
        var result: [URL] = []
        let home = FileManager.default.homeDirectoryForCurrentUser
        if let path = UserDefaults(suiteName: "com.nssurge.surge-mac")?.string(forKey: "ConfigDirectoryPath") {
            result.append(URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true))
        }
        result.append(home.appending(path: "Library/Mobile Documents/iCloud~com~nssurge~inc/Documents", directoryHint: .isDirectory))
        result.append(home.appending(path: "Library/Application Support/Surge/Profiles", directoryHint: .isDirectory))
        return NodeProfile.existingDirectories(result)
    }

    /// 配置目录里的 `.conf` 和 `.list`。备份文件（`.bak_xxx`）不算。
    public static func profileFiles(in directories: [URL] = configDirectories()) -> [NodeProfile.ProfileFile] {
        var files: [NodeProfile.ProfileFile] = []
        for directory in directories {
            let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
            for url in items where ["conf", "list"].contains(url.pathExtension.lowercased()) {
                files.append(NodeProfile.ProfileFile(url: url, modified: NodeProfile.modificationDate(url), app: "Surge"))
            }
        }
        return files.sorted { $0.modified > $1.modified }
    }
}

// MARK: - 解析器

private struct Parser {
    var nodes: [ProxyNode] = []
    var warnings: [String] = []
    /// `[WireGuard xxx]` 段：名称 → 键值和原文
    var wireguardSections: [String: (values: [String: String], text: String)] = [:]
    var visitedFiles = Set<String>()

    mutating func parseFile(_ url: URL) throws {
        let key = url.standardizedFileURL.path
        guard visitedFiles.insert(key).inserted else { return }
        let text = try String(contentsOf: url, encoding: .utf8)
        // `.list` 文件没有分段，每行就是一个节点
        let defaultSection = url.pathExtension.lowercased() == "list" ? "proxy" : nil
        parseText(text, fileName: url.lastPathComponent, baseDirectory: url.deletingLastPathComponent(), defaultSection: defaultSection)
    }

    mutating func parseText(_ text: String, fileName: String, baseDirectory: URL?, defaultSection: String?) {
        var section = defaultSection
        var sectionHeader = ""
        var sectionLines: [String] = []

        func flushWireGuard(_ parser: inout Parser) {
            guard sectionHeader.lowercased().hasPrefix("wireguard ") else { return }
            let name = String(sectionHeader.dropFirst("wireguard ".count)).trimmingCharacters(in: .whitespaces)
            var values: [String: String] = [:]
            for line in sectionLines {
                guard let (key, value) = splitAssignment(line) else { continue }
                // 同名键（多个 peer）合并成一个值，用逗号连起来
                values[key.lowercased()] = values[key.lowercased()].map { "\($0), \(value)" } ?? value
            }
            let raw = (["[\(sectionHeader)]"] + sectionLines).joined(separator: "\n")
            parser.wireguardSections[name] = (values, raw)
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") && line.hasSuffix("]") {
                flushWireGuard(&self)
                sectionHeader = String(line.dropFirst().dropLast())
                sectionLines = []
                section = sectionHeader.lowercased()
                continue
            }
            if line.hasPrefix("#!include") {
                guard section == "proxy" else { continue }
                let list = line.dropFirst("#!include".count).split(separator: ",")
                for item in list {
                    let path = item.trimmingCharacters(in: .whitespaces)
                    guard !path.isEmpty else { continue }
                    guard let baseDirectory else { warnings.append("\(fileName)：没法找到引入的文件 \(path)"); continue }
                    let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : baseDirectory.appending(path: path)
                    do { try parseFile(url) } catch { warnings.append("\(fileName)：读不到引入的文件 \(path)") }
                }
                continue
            }
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") || line.hasPrefix("//") { continue }

            if section?.hasPrefix("wireguard ") == true {
                sectionLines.append(line)
            } else if section == "proxy" {
                if let node = parseProxyLine(line) {
                    nodes.append(node)
                } else {
                    warnings.append("\(fileName)：有一行节点格式不对，已跳过")
                }
            }
        }
        flushWireGuard(&self)
    }

    mutating func finish() -> NodeProfile {
        // wireguard 节点在所有文件读完后再去找它引用的段
        for index in nodes.indices where nodes[index].kind == .wireguard && nodes[index].wireguard == nil {
            let sectionName = nodes[index].unsupportedReason ?? ""
            nodes[index].unsupportedReason = nil
            if let section = wireguardSections[sectionName], let config = parseWireGuard(section.values, node: &nodes[index]) {
                nodes[index].wireguard = config
                nodes[index].surgeSection = section.text
            } else {
                nodes[index].kind = .unsupported
                nodes[index].unsupportedReason = "找不到对应的 [WireGuard \(sectionName)] 段，或者段里缺少密钥 / peer"
            }
        }
        NodeProfile.makeNamesUnique(&nodes)
        return NodeProfile(nodes: nodes, warnings: warnings, source: .surge)
    }

    // MARK: 节点行

    func parseProxyLine(_ line: String) -> ProxyNode? {
        guard let (name, rest) = splitAssignment(line), !name.isEmpty else { return nil }
        let fields = splitFields(rest)
        guard let rawType = fields.first?.lowercased(), !rawType.isEmpty else { return nil }

        var positional: [String] = []
        var options: [(key: String, value: String)] = []
        for field in fields.dropFirst() {
            // `键=值`：键只由字母、数字和 - 组成。module-url 这类网址里的等号不算
            if let equal = field.firstIndex(of: "="), !field[..<equal].isEmpty,
               field[..<equal].trimmingCharacters(in: .whitespaces).allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) {
                let key = field[..<equal].trimmingCharacters(in: .whitespaces).lowercased()
                let value = unquote(field[field.index(after: equal)...].trimmingCharacters(in: .whitespaces))
                options.append((key, value))
            } else {
                positional.append(unquote(field))
            }
        }
        var opts = Options(options)

        var node = ProxyNode(name: unquote(name), kind: .unsupported, surgeType: rawType)
        node.surgeLine = line

        func address() -> Bool {
            guard positional.count >= 2, let port = Int(positional[1]), (1...65535).contains(port) else { return false }
            node.server = positional[0]
            node.port = port
            return true
        }
        func commonTLS(defaultEnabled: Bool) {
            node.tls.enabled = opts.bool("tls") ?? defaultEnabled
            node.tls.sni = opts.take("sni")
            node.tls.skipCertVerify = opts.bool("skip-cert-verify") ?? false
            if let alpn = opts.take("alpn") { node.tls.alpn = alpn.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
            if node.tls.sni?.lowercased() == "off" { node.tls.sni = nil }
        }
        func commonWS() {
            guard opts.bool("ws") == true else { return }
            var ws = ProxyNode.WebSocket()
            if let path = opts.take("ws-path"), !path.isEmpty { ws.path = path }
            if let headers = opts.take("ws-headers") {
                for header in headers.split(separator: "|") {
                    let parts = header.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                    if parts.count == 2, parts[0].lowercased() == "host" { ws.host = parts[1] }
                }
            }
            node.ws = ws
        }
        func obfs() {
            guard let mode = opts.take("obfs"), !mode.isEmpty, mode != "none" else { return }
            node.obfs = .init(mode: mode, host: opts.take("obfs-host"))
        }

        switch rawType {
        case "http", "https", "socks5", "socks5-tls":
            guard address() else { return nil }
            node.kind = rawType.hasPrefix("socks5") ? .socks5 : .http
            node.username = opts.take("username") ?? positional[safe: 2]
            node.password = opts.take("password") ?? positional[safe: 3]
            commonTLS(defaultEnabled: rawType == "https" || rawType == "socks5-tls")
            node.udp = node.kind == .socks5 && (opts.bool("udp-relay") ?? true)
        case "ss", "custom":
            guard address() else { return nil }
            node.kind = .shadowsocks
            node.cipher = opts.take("encrypt-method") ?? positional[safe: 2]
            node.password = opts.take("password") ?? positional[safe: 3]
            _ = opts.take("module-url")
            obfs()
            node.udp = opts.bool("udp-relay") ?? true
            guard node.cipher != nil, node.password != nil else {
                node.kind = .unsupported
                node.unsupportedReason = "缺少加密方式或密码"
                break
            }
        case "vmess":
            guard address() else { return nil }
            node.kind = .vmess
            node.uuid = opts.take("username")
            _ = opts.take("vmess-aead")
            commonTLS(defaultEnabled: false)
            commonWS()
        case "vless":
            guard address() else { return nil }
            node.kind = .vless
            node.uuid = opts.take("username")
            node.flow = opts.take("flow")
            if let encryption = opts.take("encryption"), encryption != "none", !encryption.isEmpty {
                node.vlessEncryption = encryption
            }
            node.tls.realityPublicKey = opts.take("reality-public-key")
            node.tls.realityShortID = opts.take("reality-short-id")
            node.tls.fingerprint = opts.take("client-fingerprint")
            let hasSNI = opts.has("sni")
            commonTLS(defaultEnabled: node.tls.isReality || hasSNI)
            commonWS()
        case "trojan":
            guard address() else { return nil }
            node.kind = .trojan
            node.password = opts.take("password")
            commonTLS(defaultEnabled: true)
            node.tls.enabled = true
            commonWS()
        case "snell":
            guard address() else { return nil }
            node.kind = .snell
            node.password = opts.take("psk")
            node.snellVersion = Int(opts.take("version") ?? "1") ?? 1
            obfs()
        case "wireguard":
            node.kind = .wireguard
            // 先把段名记在这里，所有文件读完后在 finish() 里解析
            node.unsupportedReason = opts.take("section-name") ?? ""
        case "ssh":
            guard address() else { return nil }
            node.kind = .ssh
            node.username = opts.take("username")
            node.password = opts.take("password")
            node.sshKeyName = opts.take("private-key")
            node.udp = false
        case "hysteria2":
            guard address() else { return nil }
            node.kind = .hysteria2
            node.password = opts.take("password")
            node.portHopping = opts.take("port-hopping")?.replacingOccurrences(of: ";", with: ",")
            _ = opts.take("download-bandwidth")
            commonTLS(defaultEnabled: true)
        case "tuic", "tuic-v5":
            guard address() else { return nil }
            if rawType == "tuic" || opts.has("token") {
                node.unsupportedReason = "TUIC v4（token）已经很少有客户端支持"
                break
            }
            node.kind = .tuic
            node.uuid = opts.take("uuid")
            node.password = opts.take("password")
            commonTLS(defaultEnabled: true)
            if node.tls.alpn.isEmpty { node.tls.alpn = ["h3"] }
        case "anytls":
            guard address() else { return nil }
            node.kind = .anytls
            node.password = opts.take("password")
            commonTLS(defaultEnabled: true)
        case "direct", "reject", "reject-drop", "reject-tinygif", "reject-no-drop":
            node.unsupportedReason = "\(rawType) 不是代理节点"
        case "tailscale":
            node.unsupportedReason = "Tailscale 节点只有 Surge 支持"
        case "external":
            node.unsupportedReason = "external 节点依赖本机程序，没法转换"
        default:
            if address() == false { node.server = "" }
            node.unsupportedReason = "不认识的节点类型 \(rawType)"
        }

        node.udp = opts.bool("udp-relay") ?? node.udp
        node.tfo = opts.bool("tfo") ?? false
        if node.kind != .unsupported {
            node.droppedParameters = opts.remaining.filter { !Self.silentKeys.contains($0) }
        }
        return node
    }

    /// 导出时不需要提示的参数（只影响 Surge 自己的测速、界面）
    static let silentKeys: Set<String> = ["test-url", "test-timeout", "test-udp", "no-error-alert", "udp-relay"]

    // MARK: WireGuard

    func parseWireGuard(_ values: [String: String], node: inout ProxyNode) -> ProxyNode.WireGuard? {
        guard let privateKey = values["private-key"], let peers = values["peer"] else { return nil }
        let groups = parenthesizedGroups(peers)
        guard let first = groups.first else { return nil }
        var peer: [String: String] = [:]
        for field in splitFields(first) {
            if let (key, value) = splitAssignment(field) { peer[key.lowercased()] = unquote(value) }
        }
        guard let publicKey = peer["public-key"], let endpoint = peer["endpoint"], let (host, port) = splitHostPort(endpoint) else { return nil }
        node.server = host
        node.port = port
        var config = ProxyNode.WireGuard(privateKey: privateKey, peerPublicKey: publicKey)
        config.selfIP = values["self-ip"]
        config.selfIPv6 = values["self-ip-v6"]
        config.dnsServers = values["dns-server"]?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } ?? []
        config.mtu = values["mtu"].flatMap { Int($0) }
        config.presharedKey = peer["preshared-key"]
        if let allowed = peer["allowed-ips"] {
            config.allowedIPs = allowed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        config.keepalive = peer["keepalive"].flatMap { Int($0) }
        config.reserved = peer["client-id"]?.split(separator: "/").compactMap { Int($0) } ?? []
        config.extraPeers = groups.count > 1
        return config
    }
}

// MARK: - 工具

/// 节点参数：按顺序保存，取走一个就从「未使用」里去掉，剩下的就是导出时会丢掉的参数。
private struct Options {
    private var values: [String: String] = [:]
    private var order: [String] = []
    private var used = Set<String>()

    init(_ pairs: [(key: String, value: String)]) {
        for (key, value) in pairs {
            if values[key] == nil { order.append(key) }
            values[key] = value
        }
    }

    func has(_ key: String) -> Bool { values[key] != nil }

    mutating func take(_ key: String) -> String? {
        guard let value = values[key] else { return nil }
        used.insert(key)
        return value
    }

    mutating func bool(_ key: String) -> Bool? {
        take(key).map { ["true", "1", "yes", "on"].contains($0.lowercased()) }
    }

    var remaining: [String] { order.filter { !used.contains($0) } }
}

/// `名称 = 值`，按第一个等号拆开
func splitAssignment(_ line: String) -> (String, String)? {
    guard let equal = line.firstIndex(of: "=") else { return nil }
    let key = line[..<equal].trimmingCharacters(in: .whitespaces)
    let value = line[line.index(after: equal)...].trimmingCharacters(in: .whitespaces)
    return (key, value)
}

/// 按逗号拆字段，双引号和括号里的逗号不拆
func splitFields(_ text: String) -> [String] {
    var fields: [String] = []
    var current = ""
    var inQuotes = false
    var depth = 0
    for character in text {
        switch character {
        case "\"": inQuotes.toggle(); current.append(character)
        case "(" where !inQuotes: depth += 1; current.append(character)
        case ")" where !inQuotes: depth = max(0, depth - 1); current.append(character)
        case "," where !inQuotes && depth == 0:
            fields.append(current.trimmingCharacters(in: .whitespaces))
            current = ""
        default: current.append(character)
        }
    }
    let last = current.trimmingCharacters(in: .whitespaces)
    if !last.isEmpty || !fields.isEmpty { fields.append(last) }
    return fields
}

/// `(a), (b)` → `["a", "b"]`
func parenthesizedGroups(_ text: String) -> [String] {
    var groups: [String] = []
    var current = ""
    var depth = 0
    var inQuotes = false
    for character in text {
        if character == "\"" { inQuotes.toggle() }
        if character == "(" && !inQuotes {
            depth += 1
            if depth == 1 { current = ""; continue }
        }
        if character == ")" && !inQuotes {
            depth -= 1
            if depth == 0 { groups.append(current); continue }
        }
        if depth >= 1 { current.append(character) }
    }
    return groups
}

func unquote(_ value: String) -> String {
    if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
        return String(value.dropFirst().dropLast())
    }
    return value
}

/// `host:port`、`[::1]:port`
func splitHostPort(_ text: String) -> (String, Int)? {
    if text.hasPrefix("["), let close = text.firstIndex(of: "]") {
        let host = String(text[text.index(after: text.startIndex)..<close])
        let rest = text[text.index(after: close)...]
        guard rest.hasPrefix(":"), let port = Int(rest.dropFirst()) else { return nil }
        return (host, port)
    }
    guard let colon = text.lastIndex(of: ":"), let port = Int(text[text.index(after: colon)...]) else { return nil }
    return (String(text[..<colon]), port)
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
