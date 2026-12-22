import Foundation
import Testing
@testable import LANMeow
@testable import ProxyBeamCore

@MainActor
@Suite(.serialized)
struct AppModelTests {
    @Test func wifiRequiresPasswordOrExplicitOpenNetwork() {
        let model = AppModel()
        model.wifiSSID = "First"
        #expect(model.wifiConfig == nil)
        model.wifiPassword = "example-a"
        #expect(model.wifiConfig?.ssid == "First")
        model.wifiSSID = "Second"
        #expect(model.wifiPassword.isEmpty && model.wifiConfig == nil)
        model.isOpenNetwork = true
        #expect(model.wifiConfig?.password == "")
        model.wifiSSID = "Third"
        #expect(!model.isOpenNetwork && model.wifiConfig == nil)
    }

    @Test func latePasswordResultDoesNotOverwriteEdits() async {
        let model = AppModel()
        model.wifiSSID = "First"
        let gate = DispatchSemaphore(value: 0)
        let read = Task {
            await model.readPasswordFromKeychain { _ in
                gate.wait()
                return "example-a"
            }
        }
        while !model.readingPassword { await Task.yield() }
        model.wifiSSID = "Second"
        model.wifiPassword = "example-b"
        gate.signal()
        await read.value
        #expect(model.wifiConfig?.password == "example-b")
    }

    @Test func switchingProfilesClearsSelectedKey() throws {
        let savedProfile = UserDefaults.standard.string(forKey: "nodes.profile")
        defer { UserDefaults.standard.set(savedProfile, forKey: "nodes.profile") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let nodes = NodesModel(share: NodeShare())
        let key = dir.appendingPathComponent("sample.key")
        try "-----BEGIN TEST PRIVATE KEY-----\nEXAMPLE".write(to: key, atomically: true, encoding: .utf8)
        for id in ["first", "second"] {
            let url = dir.appendingPathComponent("\(id).conf")
            try "[Proxy]\nTest = ssh, \(id).example.org, 22, username=test, private-key=sample".write(to: url, atomically: true, encoding: .utf8)
            nodes.profileURL = url
            #expect(nodes.nodes.first?.server == "\(id).example.org")
            if id == "first" {
                nodes.loadSSHKey(at: key, for: "Test")
                #expect(nodes.nodes.first?.sshPrivateKey?.contains("EXAMPLE") == true)
            }
        }
        #expect(nodes.sshKeys.isEmpty && nodes.sshKeyFiles.isEmpty)
        #expect(nodes.nodes.first?.sshPrivateKey == nil)
        nodes.setSharing(true)
        #expect(!nodes.isSharing)
    }

    @Test func changingPortPreservesServiceStateAndRunningShare() async throws {
        let savedPort = UserDefaults.standard.object(forKey: "port")
        defer { UserDefaults.standard.set(savedPort, forKey: "port") }
        let model = AppModel()
        let reserved = ServerController()
        let initial = try await reserved.start(context: ShareContext(), port: 0)
        await reserved.stop()
        try await model.changePort(to: UInt16(initial))
        #expect(!model.serverState.isRunning && model.port == initial)
        try await model.changePort(to: 0)
        #expect(model.port == initial)

        let lan = InterfaceAddress(name: "en0", address: "192.168.50.100")
        var probe = ProbeResult()
        probe.http = true
        let proxy = DetectedProxy(port: 8080, scope: .any, pid: 1, processName: "Test", probe: probe)
        model.applyReport(.init(date: .now, interfaces: [lan], preferredAddress: lan, exposed: [proxy], loopbackOnly: []))
        await model.startServer()
        model.nodes.setSharing(true)
        let link = try #require(model.nodes.shareStatus?.token)
        func checkShare(on port: Int) async throws {
            let url = try #require(URL(string: "http://127.0.0.1:\(port)/n/\(link)/nodes.yaml"))
            let (data, response) = try await URLSession.shared.data(from: url)
            #expect((response as? HTTPURLResponse)?.statusCode == 200)
            #expect(String(decoding: data, as: UTF8.self).contains(lan.address))
        }
        let next = try await reserved.start(context: ShareContext(), port: 0)
        do {
            try await model.changePort(to: UInt16(next))
            Issue.record("不应切换到已在使用的端口")
        } catch {
            #expect(model.serverState == .running(port: initial))
            #expect(model.port == initial)
        }
        await reserved.stop()
        try await checkShare(on: initial)
        try await model.changePort(to: UInt16(next))
        #expect(model.serverState == .running(port: next))
        #expect(model.nodes.shareStatus?.token == link)
        #expect(model.nodes.url(for: .mihomo)?.contains(":\(next)/n/") == true)
        try await checkShare(on: next)
        await model.stopServer()
        #expect(!model.nodes.isSharing && model.serverBaseURL == nil)
    }

    @Test func refreshRespectsProtocolAddressAndExplicitDisable() {
        let model = AppModel()
        let lan = InterfaceAddress(name: "en0", address: "192.168.50.100")
        let other = InterfaceAddress(name: "utun1", address: "100.64.50.10")
        var probe = ProbeResult()
        probe.http = true
        probe.socks5 = true
        let proxy = DetectedProxy(port: 8080, scope: .address(lan.address), pid: 1, processName: "Test", probe: probe)
        var report = DetectionReport(date: .now, interfaces: [lan, other], preferredAddress: other, exposed: [proxy], loopbackOnly: [])
        model.applyReport(report)
        #expect(model.selectedAddress == lan.address)
        #expect(model.selectedHTTPPort == 8080 && model.selectedSOCKSPort == 8080)
        model.selectedSOCKSPort = nil
        model.applyReport(report)
        #expect(model.selectedSOCKSPort == nil)
        report.exposed[0].probe.http = false
        model.applyReport(report)
        #expect(model.target == nil && model.serviceTarget != nil)
        model.selectedSOCKSPort = 8080
        #expect(model.target?.mode == .pac && !model.idleStopEnabled)
        model.selectedAddress = other.address
        #expect(model.socksProxies.isEmpty && model.target == nil)
        model.selectedAddress = lan.address
        #expect(model.selectedSOCKSPort == 8080 && model.selectedHTTPPort == nil)
    }
}
