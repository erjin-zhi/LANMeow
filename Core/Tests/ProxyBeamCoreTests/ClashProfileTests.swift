import Foundation
import Testing
@testable import ProxyBeamCore

struct ClashProfileTests {
    func sample() throws -> NodeProfile {
        let url = try #require(Bundle.module.url(forResource: "sample-clash", withExtension: "yaml", subdirectory: "Fixtures"))
        return try NodeProfile.load(url)
    }

    func node(_ profile: NodeProfile, _ name: String) throws -> ProxyNode {
        try #require(profile.nodes.first { $0.name == name }, "\(name)")
    }

    // MARK: YAML

    @Test func yamlSubset() {
        let yaml = YAML.parse("""
        # 注释
        a: 1
        b: "x # 不是注释"
        c: 'it''s'
        d: plain # 注释
        e:
        - one
        - {k: v, list: [1, "2, 3"]}
        - k: v
          k2: v2
        f: |
          line1
          line2
        g: >-
          folded
          text
        base: &base {x: 1, y: 2}
        h:
          <<: *base
          y: 3
        "quoted key": ok
        url: http://example.com:8080/a#b
        """)
        #expect(yaml["a"]?.int == 1)
        #expect(yaml["b"]?.string == "x # 不是注释")
        #expect(yaml["c"]?.string == "it's")
        #expect(yaml["d"]?.string == "plain")
        let e = yaml["e"]?.array ?? []
        #expect(e.count == 3 && e[0].string == "one")
        #expect(e[1]["list"]?.strings == ["1", "2, 3"])
        #expect(e[2]["k2"]?.string == "v2")
        #expect(yaml["f"]?.string == "line1\nline2\n")
        #expect(yaml["g"]?.string == "folded text")
        #expect(yaml["h"]?["x"]?.int == 1 && yaml["h"]?["y"]?.int == 3)
        #expect(yaml["quoted key"]?.string == "ok")
        #expect(yaml["url"]?.string == "http://example.com:8080/a#b")
    }

    @Test func yamlJSONAndMultilineFlow() {
        let yaml = YAML.parse("""
        {"proxies": [{"name": "a\\u00e9", "port": 1},
          {"name": "b", "port": 2}]}
        """)
        #expect(yaml["proxies"]?.array?.map { $0["name"]?.string } == ["aé", "b"])
    }

    // MARK: 节点

    @Test func parsesEveryKind() throws {
        let profile = try sample()
        #expect(profile.source == .clash)
        #expect(profile.nodes.map(\.name) == [
            "🇭🇰 SS 混淆", "Trojan, WS", "🇯🇵 VLESS Reality", "VMess WS", "Hy2 跳跃", "Hy2 混淆", "WG 多写法", "Snell v3",
            "TUIC", "AnyTLS", "SOCKS 带 TLS", "HTTP", "SSH 内嵌私钥", "SSH 路径", "gRPC", "V2Ray 插件", "SSR", "HTTP 2",
            "节点集 VLESS",
        ])
        // 在线订阅没下载过，只给提示，不联网
        #expect(profile.warnings == ["节点集「在线订阅」的本地文件还没下载，没读到"])

        let ss = try node(profile, "🇭🇰 SS 混淆")
        #expect(ss.kind == .shadowsocks && ss.cipher == "aes-128-gcm" && ss.password == "sspass#1")
        #expect(ss.obfs == .init(mode: "http", host: "bing.com") && ss.droppedParameters.isEmpty)

        let trojan = try node(profile, "Trojan, WS")
        #expect(trojan.kind == .trojan && trojan.tls.enabled && trojan.ws == .init(path: "/tr", host: "cdn.example.net"))

        let reality = try node(profile, "🇯🇵 VLESS Reality")
        #expect(reality.tls.isReality && reality.tls.sni == "www.example.org" && reality.tls.realityShortID == "0123")
        #expect(reality.tls.fingerprint == "safari" && reality.flow == "xtls-rprx-vision")

        let vmess = try node(profile, "VMess WS")
        #expect(vmess.ws?.path == "/vm?ed=2048" && vmess.tls.sni == "v.example.org")
        #expect(vmess.droppedParameters == ["alterId"])

        let hy2 = try node(profile, "Hy2 跳跃")
        #expect(hy2.kind == .hysteria2 && hy2.portHopping == "20000-30000,40000" && hy2.tls.skipCertVerify)
        #expect(hy2.droppedParameters.isEmpty)
        #expect(try node(profile, "Hy2 混淆").unsupportedReason?.contains("salamander") == true)

        let wg = try #require(try node(profile, "WG 多写法").wireguard)
        #expect(wg.reserved == [1, 2, 3] && wg.dnsServers == ["1.1.1.1", "8.8.8.8"] && wg.selfIP == "172.16.0.2/32")

        #expect(try node(profile, "Snell v3").obfs == .init(mode: "tls", host: "example.org"))
        #expect(try node(profile, "TUIC").droppedParameters == ["reduce-rtt"])
        #expect(try node(profile, "SOCKS 带 TLS").tls.enabled)
        #expect(try node(profile, "HTTP 2").droppedParameters == ["dialer-proxy"])

        #expect(try node(profile, "SSH 内嵌私钥").sshPrivateKey?.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----\nCLASHSSHKEY") == true)
        let sshPath = try node(profile, "SSH 路径")
        #expect(sshPath.sshPrivateKey == nil && sshPath.sshKeyName == "./no-such-key")

        for name in ["gRPC", "V2Ray 插件", "SSR"] {
            #expect(try node(profile, name).kind == .unsupported, "\(name)")
        }
        #expect(try node(profile, "节点集 VLESS").vlessEncryption?.hasPrefix("mlkem768") == true)
    }

    /// 生成的 Surge 行能被 Surge 解析器原样读回来
    @Test func surgeLinesRoundTrip() throws {
        let profile = try sample()
        let converted = profile.nodes.filter { $0.kind != .unsupported }
        var text = "[Proxy]\n" + converted.map(\.surgeLine).joined(separator: "\n") + "\n"
        for section in converted.compactMap(\.surgeSection) { text += section + "\n" }
        let back = SurgeProfile.parse(text)
        #expect(back.warnings.isEmpty)
        #expect(back.nodes.map(\.name) == converted.map(\.name))
        for (original, parsed) in zip(converted, back.nodes) {
            #expect(parsed.kind == original.kind, "\(original.name)")
            #expect(parsed.server == original.server && parsed.port == original.port, "\(original.name)")
            #expect(parsed.password == original.password && parsed.uuid == original.uuid, "\(original.name)")
            #expect(parsed.tls.enabled == original.tls.enabled && parsed.tls.sni == original.tls.sni, "\(original.name)")
            #expect(parsed.ws == original.ws && parsed.obfs == original.obfs, "\(original.name)")
            #expect(parsed.tls.realityPublicKey == original.tls.realityPublicKey, "\(original.name)")
            #expect(parsed.portHopping == original.portHopping, "\(original.name)")
            #expect(parsed.droppedParameters.isEmpty, "\(original.name): \(parsed.droppedParameters)")
        }
        let wg = try #require(back.nodes.first { $0.name == "WG 多写法" }?.wireguard)
        #expect(wg.reserved == [1, 2, 3] && wg.privateKey == "CLASHWGPRIVATE=" && wg.mtu == 1280)
    }

    @Test func exportsAllFormats() throws {
        let nodes = try sample().nodes
        let mihomo = NodeConverter.convert(nodes, to: .mihomo)
        #expect(mihomo.report.skipped.map(\.name) == ["Hy2 混淆", "SSH 路径", "gRPC", "V2Ray 插件", "SSR"])
        #expect(mihomo.text.contains("private-key: \"-----BEGIN OPENSSH PRIVATE KEY-----\\nCLASHSSHKEY"))
        #expect(mihomo.report.notes.contains { $0.name == "VMess WS" && $0.message.contains("alterId") })

        let shadowrocket = NodeConverter.convert(nodes, to: .shadowrocket)
        #expect(shadowrocket.text.contains("\"Trojan, WS\" = trojan, cdn.example.net, 443, password=trpass, sni=cdn.example.net, ws=true, ws-path=/tr, ws-headers=Host:cdn.example.net"))
        #expect(shadowrocket.text.contains("[WireGuard WG 多写法]\nprivate-key = CLASHWGPRIVATE=\nself-ip = 172.16.0.2"))
        #expect(shadowrocket.text.contains("Hy2 跳跃 = hysteria2, hy.example.org, 443, password=hypass, port-hopping=20000-30000;40000"))

        let singBox = NodeConverter.convert(nodes, to: .singBox)
        #expect(try JSONSerialization.jsonObject(with: Data(singBox.text.utf8)) is [String: Any])
        #expect(singBox.report.skipped.contains { $0.name == "节点集 VLESS" })

        let uri = NodeConverter.convert(nodes, to: .uri).text
        #expect(uri.contains("vless://11111111-2222-3333-4444-666666666666@203.0.113.31:443?"))
    }

    @Test func notAClashFile() {
        let profile = ClashProfile.parse("just text")
        #expect(profile.nodes.isEmpty && profile.warnings.count == 1)
        #expect(ClashProfile.looksLikeClash("mode: rule\nproxies:\n  - {name: a}"))
        #expect(ClashProfile.reserved(.string("AQID")) == [1, 2, 3])
    }

    @Test func profileIndexTitles() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "pbeam-clash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let index = directory.appending(path: "profile.yaml")
        try "items:\n  - id: abc123\n    name: 🛜 机场\n    type: remote\n  - uid: x\n    name: 本地\n    file: x9.yaml\ncurrent: abc123\n"
            .write(to: index, atomically: true, encoding: .utf8)
        #expect(ClashProfile.indexTitles(index, id: "id") == ["abc123": "🛜 机场", "x9": "本地"])
    }
}
