import Foundation
import Hummingbird
import HummingbirdTesting
import Testing
@testable import ProxyBeamCore

struct NodeConversionTests {
    func sample() throws -> NodeProfile {
        let url = try #require(Bundle.module.url(forResource: "sample-surge", withExtension: "conf", subdirectory: "Fixtures"))
        return try SurgeProfile.load(url)
    }

    func node(_ profile: NodeProfile, _ name: String) throws -> ProxyNode {
        try #require(profile.nodes.first { $0.name == name }, "\(name)")
    }

    // MARK: 解析

    @Test func parsesEveryKind() throws {
        let profile = try sample()
        #expect(profile.warnings.isEmpty)
        // 来自 #!include 的 sample.list 也读到了
        #expect(profile.nodes.map(\.name) == [
            "🚀 Direct", "🇯🇵 VLESS Reality", "VLESS 加密", "☁️ Trojan WS", "Snell v3", "Snell v4", "WG", "SSH 跳板",
            "Tailscale", "带, 逗号", "重名", "重名 2", "Hy2", "SS 旧版", "VMess",
        ])

        let reality = try node(profile, "🇯🇵 VLESS Reality")
        #expect(reality.kind == .vless && reality.tls.enabled && reality.tls.isReality)
        #expect(reality.flow == "xtls-rprx-vision" && reality.tls.sni == "www.example.com")

        let encrypted = try node(profile, "VLESS 加密")
        #expect(encrypted.vlessEncryption?.hasPrefix("mlkem768") == true && !encrypted.tls.enabled)

        let trojan = try node(profile, "☁️ Trojan WS")
        #expect(trojan.password == "p,ass")
        #expect(trojan.ws == .init(path: "/ws", host: "cdn.example.com"))
        #expect(trojan.tfo && trojan.droppedParameters.isEmpty)

        let snell = try node(profile, "Snell v4")
        #expect(snell.snellVersion == 4 && snell.droppedParameters == ["reuse"])

        let wg = try #require(try node(profile, "WG").wireguard)
        #expect(try node(profile, "WG").endpoint == "engage.example.com:2408")
        #expect(wg.reserved == [83, 12, 235] && wg.allowedIPs == ["0.0.0.0/0", "::/0"] && wg.keepalive == 25)
        #expect(wg.dnsServers == ["1.1.1.1", "8.8.8.8"] && wg.mtu == 1280)

        let http = try node(profile, "带, 逗号")
        #expect(http.username == "user" && http.password == "pass")
        #expect(try node(profile, "重名 2").tls.enabled)

        let ss = try node(profile, "SS 旧版")
        #expect(ss.cipher == "chacha20-ietf-poly1305" && ss.password == "sspass" && ss.obfs == .init(mode: "tls", host: "example.com"))

        #expect(try node(profile, "Hy2").portHopping == "20000-30000,40000")
        #expect(try node(profile, "Tailscale").kind == .unsupported)
        #expect(try node(profile, "SSH 跳板").sshKeyName == "my_key")
    }

    @Test func missingWireGuardSectionIsReported() {
        let profile = SurgeProfile.parse("[Proxy]\nwg = wireguard, section-name=Nope\nbad line\n")
        #expect(profile.nodes.first?.kind == .unsupported)
        #expect(profile.warnings.count == 1)
    }

    // MARK: 导出

    @Test func mihomoOutput() throws {
        let result = NodeConverter.convert(try sample().nodes, to: .mihomo)
        let text = result.text
        #expect(result.report.skipped.map(\.name) == ["🚀 Direct", "Snell v4", "SSH 跳板", "Tailscale"])
        #expect(text.contains("reality-opts:\n      public-key: PUBKEYPUBKEY"))
        #expect(text.contains("encryption: mlkem768x25519plus.native.0rtt.FAKE"))
        #expect(text.contains("password: p,ass"))
        #expect(text.contains("ws-opts:\n      path: \"/ws\"\n      headers:\n        Host: cdn.example.com"))
        #expect(text.contains("reserved:\n      - 83"))
        #expect(text.contains("name: \"重名 2\""))
        #expect(text.contains("plugin: obfs"))
        #expect(text.contains(#"name: "懒喵 LANMeow""#))
        #expect(text.contains(#"- "MATCH,懒喵 LANMeow""#))
        // 数字开头的值都加引号，不会被当成数字
        #expect(text.contains("uuid: \"11111111-2222"))
        #expect(text.contains("server: \"203.0.113.10\""))
        #expect(!text.contains("my_key"))
    }

    @Test func providerHasOnlyProxies() throws {
        let text = NodeConverter.convert(try sample().nodes, to: .mihomoProvider).text
        #expect(text.contains("proxies:\n  - name:"))
        #expect(!text.contains("proxy-groups") && !text.contains("rules:"))
    }

    @Test func singBoxOutputIsValidJSON() throws {
        let result = NodeConverter.convert(try sample().nodes, to: .singBox)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
        let outbounds = try #require(json["outbounds"] as? [[String: Any]])
        let endpoints = try #require(json["endpoints"] as? [[String: Any]])
        let selector = try #require(outbounds.first)
        #expect(selector["type"] as? String == "selector")
        #expect(selector["tag"] as? String == "懒喵 LANMeow")
        #expect((json["route"] as? [String: Any])?["final"] as? String == "懒喵 LANMeow")
        #expect((selector["outbounds"] as? [String])?.contains("WG") == true)
        #expect(endpoints.first?["type"] as? String == "wireguard")
        // selector 引用的每个 tag 都存在
        let tags = Set((outbounds + endpoints).compactMap { $0["tag"] as? String })
        for tag in selector["outbounds"] as? [String] ?? [] { #expect(tags.contains(tag), "\(tag)") }
        #expect(result.report.skipped.contains { $0.name == "VLESS 加密" })
        #expect(result.report.skipped.contains { $0.name == "重名 2" }) // SOCKS5 over TLS
        let hy2 = try #require(outbounds.first { $0["tag"] as? String == "Hy2" })
        #expect(hy2["server_ports"] as? [String] == ["20000:30000", "40000:40000"])
    }

    @Test func shadowrocketKeepsSurgeLines() throws {
        let result = NodeConverter.convert(try sample().nodes, to: .shadowrocket)
        #expect(result.text.contains("Snell v4 = snell, 203.0.113.13, 8001, psk=snellpsk4, version=4, reuse=true"))
        #expect(result.text.contains("重名 2 = socks5-tls"))
        #expect(result.text.contains("[WireGuard WGA]\nprivate-key = WGPRIVATEKEY="))
        #expect(result.text.contains("懒喵 LANMeow = select, 🇯🇵 VLESS Reality,"))
        #expect(result.text.contains("FINAL,懒喵 LANMeow"))
        #expect(result.text.contains("\"带, 逗号\", 重名"))
        #expect(result.report.skipped.map(\.name) == ["🚀 Direct", "SSH 跳板", "Tailscale"])
    }

    @Test func shareLinks() throws {
        let result = NodeConverter.convert(try sample().nodes, to: .uri)
        let lines = result.text.split(separator: "\n").map(String.init)
        #expect(lines.contains { $0.hasPrefix("vless://11111111-2222-3333-4444-555555555555@203.0.113.10:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=www.example.com&fp=chrome&pbk=PUBKEYPUBKEY&sid=abcd&type=tcp#") })
        #expect(lines.contains("trojan://p%2Cass@cdn.example.com:443?security=tls&type=ws&path=%2Fws&host=cdn.example.com#%E2%98%81%EF%B8%8F%20Trojan%20WS"))
        // SIP002：userinfo 是 base64url(method:password)
        #expect(lines.contains { $0.hasPrefix("ss://\(URIExporter.base64URL("chacha20-ietf-poly1305:sspass"))@203.0.113.20:8388/?plugin=obfs-local") })
        let vmess = try #require(lines.first { $0.hasPrefix("vmess://") })
        let decoded = try #require(Data(base64Encoded: String(vmess.dropFirst("vmess://".count))))
        let json = try #require(try JSONSerialization.jsonObject(with: decoded) as? [String: String])
        #expect(json["net"] == "ws" && json["path"] == "/v" && json["tls"] == "tls" && json["ps"] == "VMess")

        let base64 = NodeConverter.convert(try sample().nodes, to: .uriBase64).text
        #expect(String(data: Data(base64Encoded: base64)!, encoding: .utf8) == result.text.trimmingCharacters(in: .newlines))
    }

    @Test func sshNeedsAKeyFile() throws {
        var nodes = try sample().nodes.filter { $0.kind == .ssh }
        #expect(NodeConverter.convert(nodes, to: .mihomo).report.converted.isEmpty)

        let keyFile = FileManager.default.temporaryDirectory.appending(path: "pbeam-test-key-\(UUID().uuidString)")
        try "-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----\n".write(to: keyFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: keyFile) }
        nodes[0].sshPrivateKey = try ProxyNode.readSSHKey(at: keyFile)
        let result = NodeConverter.convert(nodes, to: .mihomo)
        #expect(result.report.converted == ["SSH 跳板"])
        #expect(result.text.contains("private-key: \"-----BEGIN OPENSSH PRIVATE KEY-----\\nAAAA"))
        #expect(NodeConverter.convert(nodes, to: .singBox).text.contains("\"private_key\": \"-----BEGIN"))

        let notKey = FileManager.default.temporaryDirectory.appending(path: "pbeam-test-notkey-\(UUID().uuidString)")
        try "hello".write(to: notKey, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: notKey) }
        #expect(throws: SSHKeyError.self) { try ProxyNode.readSSHKey(at: notKey) }
    }

    @Test func lanNodePrefersSocks() throws {
        let target = ShareTarget(host: "192.168.50.100", httpPort: 6152, socksPort: 6153, serverPort: 7788, token: "t", sourceName: "Surge")
        let lan = try #require(ProxyNode.lan(target))
        #expect(lan.name == "Mac · Surge" && lan.kind == .socks5 && lan.port == 6153)
        let text = NodeConverter.convert([lan], to: .mihomo).text
        #expect(text.contains("type: socks5") && text.contains("server: \"192.168.50.100\""))
    }

    /// 本机装了 mihomo / sing-box 时，用它们实际检查一遍生成的配置。
    @Test func validatesWithInstalledCores() throws {
        let nodes = try sample().nodes
        let directory = FileManager.default.temporaryDirectory.appending(path: "pbeam-validate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        func run(_ tool: String, _ arguments: [String]) -> (Int32, String)? {
            let candidates = ["/opt/homebrew/bin/\(tool)", "/usr/local/bin/\(tool)"]
            guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try? process.run()
            process.waitUntilExit()
            return (process.terminationStatus, String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
        }

        let yaml = directory.appending(path: "config.yaml")
        try NodeConverter.convert(nodes, to: .mihomo).text.write(to: yaml, atomically: true, encoding: .utf8)
        if let (status, output) = run("mihomo", ["-t", "-d", directory.path, "-f", yaml.path]) {
            #expect(status == 0, "\(output)")
        }
        let json = directory.appending(path: "config.json")
        try NodeConverter.convert(nodes, to: .singBox).text.write(to: json, atomically: true, encoding: .utf8)
        if let (status, output) = run("sing-box", ["check", "-c", json.path]) {
            #expect(status == 0, "\(output)")
        }
    }

    // MARK: 共享开关

    @Test func shareIsClosedByDefaultAndRotatesToken() async throws {
        let target = ShareTarget(host: "192.168.50.100", httpPort: 6152, socksPort: 6153, serverPort: 7788, token: "goodtoken123")
        let context = ShareContext(target: target)
        let app = Application(router: ShareServer.makeRouter(context: context))
        let nodes = try sample().nodes
        try await app.test(.router) { client in
            // 关闭时：落地页 token 也读不到节点
            try await client.execute(uri: "/n/goodtoken123/nodes.yaml", method: .get) { #expect($0.status == .notFound) }

            let first = context.nodeShare.open(nodes: nodes, autoCloseMinutes: 10, closeAfterRead: false)
            #expect(first.count == 16)
            for format in NodeFormat.allCases {
                let path = String(NodeShare.url(baseURL: "", token: first, format: format))
                try await client.execute(uri: path, method: .get) { response in
                    #expect(response.status == .ok, "\(path)")
                    #expect(response.headers[.contentType] == format.contentType)
                    #expect(response.headers[.cacheControl] == "no-store")
                }
            }
            #expect(context.nodeShare.accesses.count == NodeFormat.allCases.count)
            try await client.execute(uri: "/n/\(first)/unknown.txt", method: .get) { #expect($0.status == .notFound) }
            try await client.execute(uri: "/n/goodtoken123/nodes.yaml", method: .get) { #expect($0.status == .notFound) }

            // 重新打开：旧链接作废
            let second = context.nodeShare.open(nodes: nodes, autoCloseMinutes: 10, closeAfterRead: false)
            #expect(second != first)
            try await client.execute(uri: "/n/\(first)/nodes.yaml", method: .get) { #expect($0.status == .notFound) }
            try await client.execute(uri: "/n/\(second)/sub", method: .get) { #expect($0.status == .ok) }

            context.nodeShare.close()
            try await client.execute(uri: "/n/\(second)/sub", method: .get) { #expect($0.status == .notFound) }

            // 读取一次后关闭
            let once = context.nodeShare.open(nodes: nodes, autoCloseMinutes: 0, closeAfterRead: true)

            // 节点共享开启时也不能把令牌或入口暴露给普通落地页。
            try await client.execute(uri: "/s/goodtoken123", method: .get) { response in
                #expect(response.status == .ok)
                var html = String(buffer: response.body)
                #expect(!html.contains(once))
                // 图标的 Base64 字节可能刚好包含 /n/，只排除已知的图标内容。
                for image in ClientCatalog.icons.values {
                    html = html.replacingOccurrences(of: image.base64EncodedString(), with: "")
                }
                #expect(!html.contains("/n/"))
            }
            try await client.execute(uri: "/n/\(once)/nodes.json", method: .get) { #expect($0.status == .ok) }
            try await client.execute(uri: "/n/\(once)/nodes.json", method: .get) { #expect($0.status == .notFound) }
            #expect(!context.nodeShare.isOpen)
        }
    }

    @Test func shareExpires() {
        let share = NodeShare()
        let start = Date()
        let token = share.open(nodes: [], autoCloseMinutes: 10, closeAfterRead: false, now: start)
        #expect(share.status(now: start.addingTimeInterval(599)) != nil)
        #expect(share.read(token: token, format: .uri, remote: nil, now: start.addingTimeInterval(601)) == nil)
        #expect(share.status() == nil)
    }

    @Test func importLinks() {
        let base = "http://192.168.50.100:7788"
        let clash = NodeShare.ImportApp.clash.link(baseURL: base, token: "abc")
        let singBox = NodeShare.ImportApp.singBox.link(baseURL: base, token: "abc")
        #expect(clash.hasPrefix("clash://install-config?url=http%3A%2F%2F192%2E168%2E50%2E100%3A7788%2Fn%2Fabc%2Fnodes%2Eyaml"))
        #expect(clash.removingPercentEncoding?.hasSuffix("&name=懒喵 LANMeow-nodes") == true)
        #expect(singBox.hasPrefix("sing-box://import-remote-profile?url="))
        #expect(singBox.removingPercentEncoding?.hasSuffix("#懒喵 LANMeow") == true)
        #expect(NodeShare.ImportApp.shadowrocket.link(baseURL: base, token: "abc") == "\(base)/n/abc/sub")
    }
}
