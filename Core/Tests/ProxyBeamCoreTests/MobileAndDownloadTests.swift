import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import NIOCore
import Testing
@testable import ProxyBeamCore

struct MobileConfigTests {
    let target = ShareTarget(host: "192.168.50.100", httpPort: 6152, socksPort: 6153, serverPort: 7788, token: "tok", sourceName: "Surge")

    func payload(_ data: Data) throws -> [String: Any] {
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["PayloadType"] as? String == "Configuration")
        let content = try #require(plist["PayloadContent"] as? [[String: Any]])
        return try #require(content.first)
    }

    @Test func manualProxyProfile() throws {
        let wifi = WiFiConfig(ssid: "家里的 Wi-Fi", password: "password123")
        let wifiPayload = try payload(MobileConfigRenderer.render(target, wifi: wifi))
        #expect(wifiPayload["PayloadType"] as? String == "com.apple.wifi.managed")
        #expect(wifiPayload["SSID_STR"] as? String == "家里的 Wi-Fi")
        #expect(wifiPayload["Password"] as? String == "password123")
        #expect(wifiPayload["EncryptionType"] as? String == "Any")
        #expect(wifiPayload["ProxyType"] as? String == "Manual")
        #expect(wifiPayload["ProxyServer"] as? String == "192.168.50.100")
        #expect(wifiPayload["ProxyServerPort"] as? Int == 6152)
    }

    @Test func pacProfileAndOpenNetwork() throws {
        var pac = target
        pac.preferredMode = .pac
        let wifiPayload = try payload(MobileConfigRenderer.render(pac, wifi: WiFiConfig(ssid: "Cafe", password: "")))
        #expect(wifiPayload["ProxyType"] as? String == "Auto")
        #expect(wifiPayload["ProxyPACURL"] as? String == pac.pacURL)
        #expect(wifiPayload["ProxyPACFallbackAllowed"] as? Bool == true)
        #expect(wifiPayload["EncryptionType"] as? String == "None")
        #expect(wifiPayload["Password"] == nil)
    }

    @Test func sameSSIDKeepsSameIdentifiers() throws {
        let a = try PropertyListSerialization.propertyList(from: MobileConfigRenderer.render(target, wifi: .init(ssid: "A", password: "12345678")), format: nil) as? [String: Any]
        let b = try PropertyListSerialization.propertyList(from: MobileConfigRenderer.render(target.with(host: "10.0.0.2"), wifi: .init(ssid: "A", password: "87654321")), format: nil) as? [String: Any]
        let c = try PropertyListSerialization.propertyList(from: MobileConfigRenderer.render(target, wifi: .init(ssid: "B", password: "12345678")), format: nil) as? [String: Any]
        #expect(a?["PayloadDisplayName"] as? String == "懒喵 LANMeow · A")
        #expect(a?["PayloadOrganization"] as? String == "懒喵 LANMeow")
        #expect(a?["PayloadIdentifier"] as? String == "app.proxybeam.profile.67eb5bcb")
        #expect(a?["PayloadUUID"] as? String == "67EB5BCB-1DDB-5B1E-BE38-9A16616AF7A8")
        #expect(a?["PayloadUUID"] as? String == b?["PayloadUUID"] as? String)
        #expect(a?["PayloadUUID"] as? String != c?["PayloadUUID"] as? String)
    }

    @Test func wifiValidation() {
        #expect(WiFiConfig(ssid: "x", password: "").isValid)
        #expect(WiFiConfig(ssid: "x", password: "12345678").isValid)
        #expect(!WiFiConfig(ssid: "x", password: "1234567").isValid)
        #expect(!WiFiConfig(ssid: "", password: "12345678").isValid)
        #expect(!WiFiConfig(ssid: String(repeating: "长", count: 11), password: "").isValid) // 33 字节
    }

    @Test func clashConfigPrefersSocks() {
        let yaml = ClashRenderer.render(target, nodeName: "Mac · \"Surge\"")
        #expect(yaml.contains("type: socks5"))
        #expect(yaml.contains("port: 6153"))
        #expect(yaml.contains(#"name: "Mac · \"Surge\"""#))
        #expect(yaml.contains(#"name: "懒喵 LANMeow""#))
        #expect(yaml.contains("MATCH,懒喵 LANMeow"))
        let httpOnly = ClashRenderer.render(ShareTarget(host: "10.0.0.2", httpPort: 8080, socksPort: nil, serverPort: 7788, token: "t"), nodeName: "x")
        #expect(httpOnly.contains("type: http") && httpOnly.contains("port: 8080"))
        let link = ClashRenderer.importURL(target)
        #expect(link.hasPrefix("clash://install-config?url=http%3A%2F%2F192%2E168%2E50%2E100%3A7788%2Fc%2Ftok%2F"))
        #expect(link.removingPercentEncoding == "clash://install-config?url=\(target.baseURL)/c/tok/LANMeow.yaml&name=懒喵 LANMeow")
        #expect(link.allSatisfy { $0.isASCII && !$0.isWhitespace })
    }

    @Test func profileAndClashRoutes() async throws {
        let target = ShareTarget(host: "192.168.50.100", httpPort: 6152, socksPort: 6153, serverPort: 7788, token: "goodtoken123")
        let context = ShareContext(target: target)
        let app = Application(router: ShareServer.makeRouter(context: context))
        try await app.test(.router) { client in
            try await client.execute(uri: "/i/goodtoken123/LANMeow.mobileconfig", method: .get) { #expect($0.status == .conflict) }
            context.updateWiFi(WiFiConfig(ssid: "Home", password: "password123"))
            try await client.execute(uri: "/i/goodtoken123/LANMeow.mobileconfig", method: .get) { response in
                #expect(response.status == .ok)
                #expect(response.headers[.contentType] == MobileConfigRenderer.contentType)
                let disposition = response.headers[.contentDisposition]
                #expect(disposition?.contains("LANMeow-Home.mobileconfig") == true)
                #expect(disposition?.removingPercentEncoding?.contains("filename*=UTF-8''懒喵 LANMeow-Home.mobileconfig") == true)
            }
            try await client.execute(uri: "/i/badtoken0000/LANMeow.mobileconfig", method: .get) { #expect($0.status == .notFound) }
            try await client.execute(uri: "/c/goodtoken123/LANMeow.yaml", method: .get) { response in
                #expect(response.status == .ok)
                #expect(response.headers[.contentDisposition]?.removingPercentEncoding?.contains("filename*=UTF-8''懒喵 LANMeow.yaml") == true)
                #expect(response.headers[HTTPField.Name("profile-title")!] == "LANMeow")
                #expect(String(buffer: response.body).contains("server: 192.168.50.100"))
            }
            // 旧版生成的链接仍然可用。
            try await client.execute(uri: "/i/goodtoken123/proxy-beam.mobileconfig", method: .get) { #expect($0.status == .ok) }
            try await client.execute(uri: "/c/goodtoken123/proxy-beam.yaml", method: .get) { #expect($0.status == .ok) }
            try await client.execute(uri: "/s/goodtoken123", method: .get) { response in
                let html = String(buffer: response.body)
                #expect(html.contains("<title>懒喵 LANMeow · 接入代理</title>"))
                #expect(html.contains("data:image/png;base64,iVBORw0KGgo"))
                #expect(html.contains("\"profileURL\":\"/i/goodtoken123/LANMeow.mobileconfig?v=1\""))
                #expect(!html.contains("/*__DATA__*/"))
            }
        }
    }

    @Test func landingEscapesScriptBreakout() {
        var target = self.target
        target.sourceName = "</script><script>alert(1)</script>"
        let html = LandingRenderer.render(target, wifi: nil)
        #expect(!html.contains("</script><script>alert(1)"))
    }

    private func landingPageData() throws -> [String: Any] {
        let html = LandingRenderer.render(target, wifi: nil)
        let start = try #require(html.range(of: #"<script id="pb-data" type="application/json">"#))
        let contents = html[start.upperBound...]
        let end = try #require(contents.range(of: "</script>"))
        let json = try JSONSerialization.jsonObject(with: Data(contents[..<end.lowerBound].utf8))
        return try #require(json as? [String: Any])
    }

    @Test func landingIncludesSurgeWithoutGitHub() throws {
        let page = try landingPageData()
        let direct = try #require(page["directDownloads"] as? [[String: String]])
        let surge = try #require(direct.first { $0["id"] == "surge" })
        #expect(surge["name"] == "Surge Mac")
        #expect(surge["platform"] == "macos")
        #expect(surge["url"] == "https://dl.nssurge.com/mac/v6/Surge-latest.zip")
        #expect(surge["summary"]?.contains("ZIP") == true)
        let store = try #require(page["appStore"] as? [[String: Any]])
        let iphone = try #require(store.first { $0["name"] as? String == "Surge" })
        #expect(iphone["url"] as? String == "https://apps.apple.com/us/app/surge-6/id1442620678")
        #expect(iphone["iconID"] as? String == "ios-1442620678")
        #expect(iphone["isUSStore"] as? Bool == true)
        #expect(store.filter { $0["isUSStore"] as? Bool == true }.count == 1)
    }

    @Test func landingEmbedsEveryBundledClientIcon() throws {
        let page = try landingPageData()
        let icons = try #require(page["icons"] as? [String: String])
        let catalog = ClientCatalog.builtIn
        let ids = catalog.clients.map(\.id) + catalog.directDownloads.map(\.id) + catalog.ios.map(\.iconID)
        #expect(Set(icons.keys) == Set(ids))
        for id in ids {
            let encoded = try #require(icons[id], "缺少 \(id) 的图标")
            let data = try #require(Data(base64Encoded: encoded))
            #expect(data == ClientCatalog.icons[id])
            #expect(data.starts(with: "RIFF".utf8))
            #expect(data.dropFirst(8).starts(with: "WEBP".utf8))
        }
    }
}

func sink(_ url: URL, _ size: Int, _ sha: String?) -> CacheSink? {
    CacheSink(destination: url, expectedSize: size, expectedSHA256: sha, onClose: {})
}

struct DownloadTests {
    let release: ClientRelease = {
        let json = """
        {"tag_name":"v1.2.3","published_at":"2026-11-26T08:31:49Z","assets":[
          {"name":"App-1.2.3-android-arm64.apk","size":10,"browser_download_url":"https://example.com/a","digest":"sha256:ABCDEF"},
          {"name":"App-1.2.3-android-armv7.apk","size":11,"browser_download_url":"https://example.com/b","digest":null},
          {"name":"App-1.2.3-SHA256SUMS","size":1,"browser_download_url":"https://example.com/c"},
          {"name":"App-1.2.3-windows-amd64-setup.exe","size":12,"browser_download_url":"https://example.com/d"}
        ]}
        """
        return try! DownloadRelay.parseRelease(Data(json.utf8))
    }()

    let client = ClientCatalog.Client(id: "app", name: "App", repo: "o/app", summary: "", platforms: [
        "android": .init(primary: "^App-.*-android-arm64\\.apk$", others: "^App-.*-android-.*\\.apk$"),
    ])

    @Test func parsesRelease() throws {
        #expect(release.tag == "v1.2.3")
        #expect(release.publishedAt != nil)
        #expect(release.assets[0].sha256 == "abcdef")
        #expect(release.assets[1].sha256 == nil)
    }

    @Test func picksAssetsByRule() throws {
        let rule = try #require(client.rule(for: .android))
        let picked = release.assets(for: rule)
        #expect(picked.primary?.name == "App-1.2.3-android-arm64.apk")
        #expect(picked.others.map(\.name) == ["App-1.2.3-android-armv7.apk"])
        #expect(release.isListed("App-1.2.3-android-armv7.apk", in: client))
        #expect(!release.isListed("App-1.2.3-SHA256SUMS", in: client))
        #expect(!release.isListed("App-1.2.3-windows-amd64-setup.exe", in: client))
    }

    @Test func builtInCatalogIsWellFormed() {
        let catalog = ClientCatalog.builtIn
        #expect(catalog.clients.first?.id == "flclash")
        #expect(catalog.client(id: "flclash")?.repo == "concord-net/FlClash")
        #expect(catalog.client(id: "surge") == nil)
        #expect(catalog.ios.contains { $0.name == "Surge" })
        for entry in catalog.directDownloads {
            #expect(entry.url.scheme == "https")
            #expect(catalog.client(id: entry.id) == nil)
        }
        for platform in ClientPlatform.allCases {
            #expect(catalog.clients(for: platform).first?.id == "flclash", "\(platform)")
            #expect(catalog.clients(for: platform).count >= 5)
        }
        for item in catalog.clients {
            for rule in item.platforms.values {
                #expect((try? NSRegularExpression(pattern: rule.primary)) != nil, "\(item.id)")
                if let others = rule.others { #expect((try? NSRegularExpression(pattern: others)) != nil, "\(item.id)") }
            }
        }
        #expect(catalog.ios.count >= 4)
    }

    @Test func parsesRanges() {
        #expect(DownloadRelay.parseRange("bytes=0-99", size: 1000) == 0...99)
        #expect(DownloadRelay.parseRange("bytes=900-", size: 1000) == 900...999)
        #expect(DownloadRelay.parseRange("bytes=-100", size: 1000) == 900...999)
        #expect(DownloadRelay.parseRange("bytes=990-2000", size: 1000) == 990...999)
        #expect(DownloadRelay.parseRange("bytes=1000-", size: 1000) == nil)
        #expect(DownloadRelay.parseRange("bytes=0-1,5-6", size: 1000) == nil)
        #expect(DownloadRelay.parseRange("items=0-1", size: 1000) == nil)
    }

    @Test func contentTypes() {
        #expect(DownloadRelay.contentType(for: "a.apk") == "application/vnd.android.package-archive")
        #expect(DownloadRelay.contentType(for: "a.DMG") == "application/x-apple-diskimage")
        #expect(DownloadRelay.contentType(for: "a.unknown") == "application/octet-stream")
    }

    @Test func cacheSinkKeepsOnlyVerifiedFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pbeam-sink-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let body = ByteBuffer(string: "hello")
        // sha256("hello")
        let good = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"

        let ok = try #require(sink(dir.appendingPathComponent("ok.bin"), 5, good))
        ok.append(body)
        #expect(ok.commit())
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("ok.bin").path))

        let bad = try #require(sink(dir.appendingPathComponent("bad.bin"), 5, String(repeating: "0", count: 64)))
        bad.append(body)
        #expect(!bad.commit())
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("bad.bin").path))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("bad.bin.part").path))

        let short = try #require(sink(dir.appendingPathComponent("short.bin"), 6, nil))
        short.append(body)
        #expect(!short.commit())
    }

    @Test func evictsOldestFirst() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pbeam-evict-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        var settings = DownloadRelay.Settings()
        settings.cacheDirectory = dir
        settings.cacheLimitBytes = 25
        let relay = DownloadRelay(settings: settings)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (index, name) in ["old", "mid", "new"].enumerated() {
            let url = dir.appendingPathComponent(name)
            try Data(repeating: 1, count: 10).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(index * 100 - 1000))], ofItemAtPath: url.path)
        }
        relay.evictIfNeeded()
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        #expect(left == ["mid", "new"])
    }

    @Test func downloadRouteRejectsUnknownClient() async throws {
        let target = ShareTarget(host: "192.168.50.100", httpPort: 6152, socksPort: nil, serverPort: 7788, token: "goodtoken123")
        let context = ShareContext(target: target, relay: DownloadRelay())
        let app = Application(router: ShareServer.makeRouter(context: context))
        try await app.test(.router) { client in
            try await client.execute(uri: "/dl/goodtoken123/nope/file.apk", method: .get) { #expect($0.status == .notFound) }
            try await client.execute(uri: "/dl/badtoken0000/flclash/file.apk", method: .get) { #expect($0.status == .notFound) }
            try await client.execute(uri: "/api/goodtoken123/clients/ios", method: .get) { #expect($0.status == .notFound) }
        }
    }
}
