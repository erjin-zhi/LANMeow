import Foundation
import Testing
@testable import ProxyBeamCore

/// 在临时目录里真的运行生成的 sh 脚本，用假的 networksetup 记录设置，检查设置和恢复是否正确。
/// 不会碰这台 Mac 的真实网络设置。
struct MacScriptTests {
    struct Sandbox {
        let dir: URL
        let state: URL
        let home: URL
        let bin: URL

        init(services: [String: Any]) throws {
            dir = FileManager.default.temporaryDirectory.appendingPathComponent("pbeam-\(UUID().uuidString)")
            home = dir.appendingPathComponent("home")
            bin = dir.appendingPathComponent("bin")
            state = dir.appendingPathComponent("state.json")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            let fake = try #require(Bundle.module.url(forResource: "networksetup", withExtension: nil, subdirectory: "Fixtures"))
            let destination = bin.appendingPathComponent("networksetup")
            try FileManager.default.copyItem(at: fake, to: destination)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
            try JSONSerialization.data(withJSONObject: ["services": services]).write(to: state)
        }

        /// 运行脚本，返回（退出码，输出）。
        func run(_ script: String, env extra: [String: String] = [:]) throws -> (Int32, String) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-s"]
            var env = [
                "PATH": "\(bin.path):/usr/bin:/bin:/usr/sbin:/sbin",
                "HOME": home.path,
                "FAKE_NS_STATE": state.path,
            ]
            env.merge(extra) { _, new in new }
            process.environment = env
            let input = Pipe()
            let output = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = output
            try process.run()
            input.fileHandleForWriting.write(Data(script.utf8))
            try input.fileHandleForWriting.close()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        }

        func services() throws -> [String: [String: Any]] {
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: state)) as? [String: Any]
            return try #require(json?["services"] as? [String: [String: Any]])
        }

        func proxy(_ service: String, _ kind: String) throws -> [String: Any] {
            try #require(try services()[service]?[kind] as? [String: Any])
        }
    }

    static func service(webOn: Bool = false, server: String = "", port: Int = 0, bypass: [String] = [], pac: String = "", pacOn: Bool = false, disabled: Bool = false) -> [String: Any] {
        let web: [String: Any] = ["on": webOn, "server": server, "port": port]
        return ["web": web, "secureweb": web, "socks": ["on": false, "server": "", "port": 0] as [String: Any],
                "bypass": bypass, "pac": pac, "pacOn": pacOn, "disabled": disabled]
    }

    let target = ShareTarget(host: "192.168.50.100", httpPort: 6152, socksPort: 6153, serverPort: 7788, token: "tok123")

    @Test func setsManualProxyAndRestoresOriginal() throws {
        let sandbox = try Sandbox(services: [
            "Wi-Fi": Self.service(webOn: true, server: "127.0.0.1", port: 7890, bypass: ["*.corp.example", "localhost"]),
            "USB 10/100 LAN": Self.service(),
            "PPPoE": Self.service(disabled: true),
        ])

        let (status, output) = try sandbox.run(ScriptRenderer.macOn(target))
        #expect(status == 0, "\(output)")
        #expect(output.contains("✓ Wi-Fi"))
        #expect(output.contains("✓ USB 10/100 LAN"))
        #expect(!output.contains("PPPoE"))

        for name in ["Wi-Fi", "USB 10/100 LAN"] {
            let web = try sandbox.proxy(name, "web")
            #expect(web["on"] as? Bool == true && web["server"] as? String == "192.168.50.100" && web["port"] as? Int == 6152)
            let socks = try sandbox.proxy(name, "socks")
            #expect(socks["on"] as? Bool == true && socks["port"] as? Int == 6153)
            #expect((try sandbox.services()[name]?["bypass"] as? [String])?.contains("192.168.*") == true)
        }
        // 禁用的服务不动
        #expect(try sandbox.proxy("PPPoE", "web")["on"] as? Bool == false)

        // 再运行一次不会覆盖最初的备份
        _ = try sandbox.run(ScriptRenderer.macOn(target))

        let (offStatus, offOutput) = try sandbox.run(ScriptRenderer.macOff(target))
        #expect(offStatus == 0, "\(offOutput)")
        #expect(offOutput.contains("已恢复"))
        let wifi = try sandbox.proxy("Wi-Fi", "web")
        #expect(wifi["on"] as? Bool == true && wifi["server"] as? String == "127.0.0.1" && wifi["port"] as? Int == 7890)
        #expect(try sandbox.services()["Wi-Fi"]?["bypass"] as? [String] == ["*.corp.example", "localhost"])
        let usb = try sandbox.proxy("USB 10/100 LAN", "web")
        #expect(usb["on"] as? Bool == false)
        #expect(try sandbox.services()["USB 10/100 LAN"]?["bypass"] as? [String] == [])
        #expect(try sandbox.proxy("USB 10/100 LAN", "socks")["on"] as? Bool == false)
        #expect(!FileManager.default.fileExists(atPath: sandbox.home.appendingPathComponent(".proxy-beam/restore.sh").path))
    }

    @Test func pacModeSetsAutoProxy() throws {
        let sandbox = try Sandbox(services: ["Wi-Fi": Self.service(webOn: true, server: "127.0.0.1", port: 7890)])
        var pac = target
        pac.preferredMode = .pac
        let (status, output) = try sandbox.run(ScriptRenderer.macOn(pac))
        #expect(status == 0, "\(output)")
        let wifi = try #require(try sandbox.services()["Wi-Fi"])
        #expect(wifi["pac"] as? String == pac.pacURL)
        #expect(wifi["pacOn"] as? Bool == true)
        #expect(try sandbox.proxy("Wi-Fi", "web")["on"] as? Bool == false)
    }

    @Test func socksOnlyFallsBackToPAC() {
        let socksOnly = ShareTarget(host: "10.0.0.2", httpPort: nil, socksPort: 1080, serverPort: 7788, token: "t")
        #expect(socksOnly.mode == .pac)
        #expect(ScriptRenderer.macOn(socksOnly).contains("PB_MODE='pac'"))
        #expect(PACRenderer.render(socksOnly).contains("\"SOCKS5 10.0.0.2:1080; SOCKS 10.0.0.2:1080; DIRECT\""))
    }

    @Test func offWithoutBackupDisablesProxyAndOnlyOurPAC() throws {
        let sandbox = try Sandbox(services: [
            "Wi-Fi": Self.service(webOn: true, server: "192.168.50.100", port: 6152, pac: "http://1.2.3.4:7788/pac/tok123/proxy.pac", pacOn: true),
            "Ethernet": Self.service(pac: "http://corp.example/proxy.pac", pacOn: true),
        ])
        let (status, output) = try sandbox.run(ScriptRenderer.macOff(target))
        #expect(status == 0, "\(output)")
        #expect(output.contains("没有找到备份"))
        #expect(try sandbox.proxy("Wi-Fi", "web")["on"] as? Bool == false)
        #expect(try sandbox.services()["Wi-Fi"]?["pacOn"] as? Bool == false)
        // 别人的 PAC 不动
        #expect(try sandbox.services()["Ethernet"]?["pacOn"] as? Bool == true)
    }

    @Test func reportsWhenAdminIsNeeded() throws {
        let sandbox = try Sandbox(services: ["Wi-Fi": Self.service()])
        let (status, output) = try sandbox.run(ScriptRenderer.macOn(target), env: ["FAKE_NS_READONLY": "1"])
        #expect(status == 1)
        #expect(output.contains("sudo sh"))
        #expect(output.contains("✗ Wi-Fi"))
    }

    @Test func serviceNamesWithSpacesAndQuotesSurvive() throws {
        let weird = "Bob's \"Wi-Fi\" *2"
        let sandbox = try Sandbox(services: [weird: Self.service(bypass: ["a b.example"])])
        let (status, output) = try sandbox.run(ScriptRenderer.macOn(target))
        #expect(status == 0, "\(output)")
        #expect(try sandbox.proxy(weird, "web")["port"] as? Int == 6152)
        _ = try sandbox.run(ScriptRenderer.macOff(target))
        #expect(try sandbox.services()[weird]?["bypass"] as? [String] == ["a b.example"])
    }
}
