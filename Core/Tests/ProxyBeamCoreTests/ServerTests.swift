import Foundation
import Hummingbird
import HummingbirdTesting
import Testing
@testable import ProxyBeamCore

struct ServerTests {
    let target = ShareTarget(host: "192.168.50.100", httpPort: 6152, socksPort: 6153, serverPort: 7788, token: "goodtoken123")

    func app(_ context: ShareContext) -> some ApplicationProtocol {
        Application(router: ShareServer.makeRouter(context: context))
    }

    @Test func servesAllEndpointsWithToken() async throws {
        let context = ShareContext(target: target)
        try await app(context).test(.router) { client in
            let cases: [(String, String, String)] = [
                ("/s/goodtoken123", "text/html", "irm http://192.168.50.100:7788/w/goodtoken123 | iex"),
                ("/pac/goodtoken123/proxy.pac", "application/x-ns-proxy-autoconfig", "PROXY 192.168.50.100:6152"),
                ("/m/goodtoken123", "text/plain", "PB_HTTP_PORT='6152'"),
                ("/m/goodtoken123/off", "text/plain", "restore.sh"),
                ("/w/goodtoken123", "text/plain", "$PbHttpPort = '6152'"),
                ("/w/goodtoken123/off", "text/plain", "backup.json"),
            ]
            for (uri, type, needle) in cases {
                try await client.execute(uri: uri, method: .get) { response in
                    #expect(response.status == .ok, "\(uri)")
                    #expect(response.headers[.contentType]?.hasPrefix(type) == true, "\(uri)")
                    #expect(response.headers[.cacheControl] == "no-store")
                    #expect(String(buffer: response.body).contains(needle), "\(uri)")
                }
            }
        }
    }

    @Test func rejectsWrongOrMissingToken() async throws {
        let context = ShareContext(target: target)
        try await app(context).test(.router) { client in
            for uri in ["/s/badtoken0000", "/m/goodtoken12", "/w/goodtoken1234/off", "/pac/x/proxy.pac", "/m", "/"] {
                try await client.execute(uri: uri, method: .get) { response in
                    #expect(response.status == .notFound, "\(uri)")
                    #expect(!String(buffer: response.body).contains("6152"))
                }
            }
            try await client.execute(uri: "/health", method: .get) { #expect($0.status == .ok) }
        }
    }

    @Test func returns404WhenNothingShared() async throws {
        try await app(ShareContext()).test(.router) { client in
            try await client.execute(uri: "/m/goodtoken123", method: .get) { #expect($0.status == .notFound) }
        }
    }

    @Test func onlyUndoRemainsAvailableWithoutAnUpstreamProxy() async throws {
        let context = ShareContext(target: target)
        var offline = target
        offline.httpPort = nil
        offline.socksPort = nil
        context.update(offline)
        try await app(context).test(.router) { client in
            for platform in ["m", "w"] {
                try await client.execute(uri: "/\(platform)/goodtoken123/off", method: .get) {
                    #expect($0.status == .ok)
                    #expect(String(buffer: $0.body).contains("/pac/goodtoken123/"))
                }
            }
            for path in ["/m/goodtoken123", "/w/goodtoken123", "/s/goodtoken123", "/w/badtoken/off",
                         "/pac/goodtoken123/proxy.pac", "/c/goodtoken123/config.yaml", "/i/goodtoken123/config.mobileconfig"] {
                try await client.execute(uri: path, method: .get) { #expect($0.status == .notFound) }
            }
        }
    }

    @Test func pacLinkSurvivesSessionChangeButCannotAccessOtherRoutes() async throws {
        var updated = target
        updated.pacToken = "paconly"
        let context = ShareContext(target: updated)
        let previousURL = updated.pacURL
        updated.token = "nextsession"
        context.update(updated)
        #expect(updated.pacURL == previousURL)
        #expect(ScriptRenderer.macOff(updated).contains("/pac/paconly/"))
        #expect(ScriptRenderer.windowsOff(updated).contains("/pac/paconly/"))
        try await app(context).test(.router) { client in
            try await client.execute(uri: "/pac/paconly/proxy.pac", method: .get) { #expect($0.status == .ok) }
            for path in ["/s/goodtoken123", "/s/paconly", "/w/paconly/off", "/api/paconly/status"] {
                try await client.execute(uri: path, method: .get) { #expect($0.status == .notFound) }
            }
        }
    }

    @Test func stalePageCannotDownloadChangedWiFiAndPollingDoesNotResetIdleTime() async throws {
        let context = ShareContext(target: target)
        let first = WiFiConfig(ssid: "First", password: "example-a")
        context.updateWiFi(first)
        context.updateWiFi(first)
        let before = context.lastActivity
        try await app(context).test(.router) { client in
            try await client.execute(uri: "/api/goodtoken123/status", method: .get) {
                #expect(String(buffer: $0.body) == "1")
            }
            #expect(context.lastActivity == before)
            context.updateWiFi(.init(ssid: "Second", password: "example-b"))
            try await client.execute(uri: "/i/goodtoken123/LANMeow.mobileconfig?v=1", method: .get) {
                #expect($0.status == .conflict)
                #expect(!String(buffer: $0.body).contains("example-b"))
            }
            try await client.execute(uri: "/i/goodtoken123/LANMeow.mobileconfig?v=2", method: .get) {
                #expect($0.status == .ok)
                #expect(String(buffer: $0.body).contains("Second"))
            }
        }
    }

    @Test func onlyWildcardPortsFollowDeviceToAnotherInterface() throws {
        let other = "100.64.50.10"
        var bound = target
        bound.httpBindAddress = target.host
        let context = ShareContext(target: bound, localAddresses: [bound.host, other])
        let changed = try #require(context.snapshot(for: target.token, requestHost: other)?.target)
        #expect(changed.httpPort == nil && changed.socksPort == target.socksPort)
        bound.socksBindAddress = target.host
        context.update(bound)
        #expect(context.snapshot(for: target.token, requestHost: other) == nil)
        #expect(context.snapshot(for: target.token, requestHost: other, access: .undo) != nil)
    }

    @Test func picksUpTargetChanges() async throws {
        let context = ShareContext(target: target)
        try await app(context).test(.router) { client in
            var changed = target
            changed.httpPort = 7890
            context.update(changed)
            try await client.execute(uri: "/m/goodtoken123", method: .get) { response in
                #expect(String(buffer: response.body).contains("PB_HTTP_PORT='7890'"))
            }
        }
    }

    @Test func usesTheAddressTheRequestCameIn() {
        let context = ShareContext(target: target, localAddresses: ["192.168.50.100", "100.64.50.10"])
        #expect(context.snapshot(for: "goodtoken123", requestHost: "100.64.50.10")?.target.host == "100.64.50.10")
        // 不是本机地址（例如经端口转发、用了别的名字）时保持原地址
        #expect(context.snapshot(for: "goodtoken123", requestHost: "evil.example")?.target.host == "192.168.50.100")
        #expect(context.snapshot(for: "goodtoken123", requestHost: nil)?.target.host == "192.168.50.100")
        #expect(context.snapshot(for: "nope", requestHost: "100.64.50.10") == nil)
        #expect(ShareServer.hostWithoutPort("192.168.50.100:7788") == "192.168.50.100")
        #expect(ShareServer.hostWithoutPort("[::1]:7788") == nil)
    }

    @Test func tokens() {
        let a = Token.generate()
        #expect(a.count == 12)
        #expect(a != Token.generate())
        #expect(a.allSatisfy { $0.isLowercase || $0.isNumber })
        #expect(Token.matches(a, a))
        #expect(!Token.matches(a, a + "x"))
    }
}

struct RenderTests {
    @Test func noPlaceholdersLeft() {
        let targets = [
            ShareTarget(host: "192.168.50.100", httpPort: 6152, socksPort: 6153, serverPort: 7788, token: "abc"),
            ShareTarget(host: "10.0.0.2", httpPort: nil, socksPort: 1080, serverPort: 7788, token: "abc"),
            ShareTarget(host: "10.0.0.2", httpPort: 8080, socksPort: nil, serverPort: 7788, token: "abc", preferredMode: .pac),
        ]
        for target in targets {
            for script in [ScriptRenderer.macOn(target), ScriptRenderer.macOff(target),
                           ScriptRenderer.windowsOn(target), ScriptRenderer.windowsOff(target),
                           PACRenderer.render(target), LandingRenderer.render(target, wifi: nil),
                           ClashRenderer.render(target, nodeName: "x")] {
                #expect(!script.contains("{{"), "\(script.prefix(200))")
                #expect(script.contains("懒喵 LANMeow"), "\(script.prefix(200))")
            }
        }
    }

    @Test func escapesQuotes() {
        #expect(ScriptRenderer.sh("it's") == #"'it'\''s'"#)
        #expect(ScriptRenderer.ps("it's") == "'it''s'")
        #expect(ScriptRenderer.ps("a\u{2019}b") == "'a\u{2019}\u{2019}b'")
    }

    @Test func windowsScriptShape() {
        let target = ShareTarget(host: "192.168.50.100", httpPort: 6152, socksPort: 6153, serverPort: 7788, token: "abc")
        let on = ScriptRenderer.windowsOn(target)
        #expect(on.hasPrefix("# 懒喵 LANMeow：把这台电脑的系统代理指向 192.168.50.100。"))
        #expect(on.contains("$PbBypass = 'localhost;*.local;127.*;10.*;172.16.*;"))
        #expect(on.contains("<local>'"))
        #expect(on.contains("InternetSetOption(IntPtr.Zero, 75"))
        let off = ScriptRenderer.windowsOff(target)
        #expect(off.contains("-like '*/pac/abc/*'"))
        // here-string 的开头和结尾都必须单独成行，否则 PowerShell 解析失败
        for script in [on, off] {
            let lines = script.components(separatedBy: "\n")
            #expect(lines.filter { $0.hasSuffix("@'") }.count == 1)
            #expect(lines.filter { $0 == "'@" }.count == 1)
            #expect(script.filter { $0 == "{" }.count == script.filter { $0 == "}" }.count)
        }
    }

    @Test func selectsProxiesFromReport() {
        func proxy(_ port: UInt16, http: Bool, socks: Bool, pid: Int32, egress: Bool? = true, app: KnownApp? = KnownApp.match(processName: "Surge")) -> DetectedProxy {
            var probe = ProbeResult()
            probe.http = http
            probe.socks5 = socks
            probe.egressOK = egress
            return DetectedProxy(port: port, scope: .any, pid: pid, processName: "x", app: app, probe: probe)
        }
        let report = DetectionReport(date: .now, interfaces: [], preferredAddress: nil, exposed: [
            proxy(8080, http: true, socks: false, pid: 9, egress: false),
            proxy(1080, http: false, socks: true, pid: 9),
            proxy(6152, http: true, socks: false, pid: 1),
            proxy(6153, http: false, socks: true, pid: 1),
        ], loopbackOnly: [])
        let selection = ShareTarget.select(from: report)
        #expect(selection.http?.port == 6152)
        #expect(selection.socks?.port == 6153)
    }
}
