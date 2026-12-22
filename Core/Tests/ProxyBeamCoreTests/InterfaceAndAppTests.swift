import Testing
@testable import ProxyBeamCore

struct InterfaceTests {
    @Test(arguments: [
        ("en0", "192.168.50.100", AddressKind.lan),
        ("en7", "10.0.0.5", .lan),
        ("bridge0", "172.20.1.2", .lan),
        ("utun4", "198.18.0.10", .virtualTUN),
        ("utun9", "172.31.50.20", .vpn),
        ("utun3", "100.101.102.103", .tailscale),
        ("lo0", "172.30.50.21", .loopback),
        ("lo0", "127.0.0.1", .loopback),
        ("en0", "169.254.3.4", .linkLocal),
        ("en0", "8.8.8.8", .other),
        ("en0", "not-an-ip", .other),
    ])
    func classifies(name: String, address: String, expected: AddressKind) {
        #expect(InterfaceAddress.classify(name: name, address: address) == expected)
    }

    @Test func prefersPhysicalLANOverVPNAndTUN() {
        let list = [
            InterfaceAddress(name: "utun4", address: "198.18.0.10"),
            InterfaceAddress(name: "utun9", address: "172.31.50.20"),
            InterfaceAddress(name: "bridge0", address: "192.168.2.1"),
            InterfaceAddress(name: "en0", address: "192.168.50.100"),
        ]
        #expect(NetworkInterfaces.preferred(from: list)?.address == "192.168.50.100")
    }

    @Test func fallsBackToTailscale() {
        let list = [
            InterfaceAddress(name: "utun4", address: "198.18.0.10"),
            InterfaceAddress(name: "utun3", address: "100.64.50.10"),
        ]
        #expect(NetworkInterfaces.preferred(from: list)?.kind == .tailscale)
        #expect(NetworkInterfaces.preferred(from: [InterfaceAddress(name: "utun4", address: "198.18.0.10")]) == nil)
    }
}

struct KnownAppTests {
    @Test(arguments: [
        ("Surge", "surge"),
        ("verge-mihomo", "clash-verge"),
        ("mihomo", "mihomo"),
        ("ClashX Meta", "clashx-meta"),
        ("V2rayU", "v2rayu"),
        ("v2ray", "v2ray"),
        ("FlClashCore", "flclash"),
    ])
    func matches(process: String, id: String) {
        #expect(KnownApp.match(processName: process)?.id == id)
    }

    @Test func unknownProcess() {
        #expect(KnownApp.match(processName: "ControlCenter") == nil)
    }
}
