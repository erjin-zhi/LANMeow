import Testing
@testable import ProxyBeamCore

struct ListenerParsingTests {
    // 模拟 macOS 27 的 `netstat -anv -p tcp` 输出，使用虚构的网络地址
    let sample = """
    Active Internet connections (including servers)
    Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)          rxbytes      txbytes  rhiwat  shiwat          process:pid    state  options           gencnt    flags   flags1 usecnt rtncnt fltrs
    tcp4       0      0  192.168.50.100.54766   203.0.113.7.443        SYN_SENT               0            0  131072  131072            Surge:19561  00104 00000008 00000000005b1b64 00080081 04000900      2      0 000000
    tcp4       0      0  *.6153                 *.*                    LISTEN                 0            0  131072  131072            Surge:19561  00100 00000006 000000000032c30a 00000001 00000800      1      0 000000
    tcp4       0      0  *.6152                 *.*                    LISTEN                 0            0  131072  131072            Surge:19561  00100 00000006 000000000032c309 00000001 00000800      1      0 000000
    tcp4       0      0  127.0.0.1.6171         *.*                    LISTEN                 0            0  131072  131072            Surge:19561  00100 00000006 000000000032c300 00000001 00000800      1      0 000000
    tcp4       0      0  *.10155                *.*                    LISTEN                 0            0  131072  131072 O+Connect Servic:80111  00180 00000006 000000000058b11c 00000001 00000800      1      0 000000
    tcp6       0      0  ::1.8080               *.*                    LISTEN                 0            0  131072  131072             node:4242  00100 00000006 000000000032c111 00000001 00000800      1      0 000000
    tcp46      0      0  *.7890                 *.*                    LISTEN                 0            0  131072  131072     verge-mihomo:777  00100 00000006 000000000032c112 00000001 00000800      1      0 000000
    tcp4       0      0  192.168.50.100.1080    *.*                    LISTEN                 0            0  131072  131072           xray:888  00100 00000006 000000000032c113 00000001 00000800      1      0 000000
    """

    @Test func parsesOnlyListenLines() {
        let listeners = NetstatParser.parse(sample)
        #expect(listeners.count == 7)
        #expect(!listeners.contains { $0.port == 54766 })
    }

    @Test func parsesAddressScopeAndProcess() throws {
        let listeners = NetstatParser.parse(sample)
        let http = try #require(listeners.first { $0.port == 6152 })
        #expect(http.process == "Surge")
        #expect(http.pid == 19561)
        #expect(http.scope == .any)

        let controller = try #require(listeners.first { $0.port == 6171 })
        #expect(controller.scope == .loopback)

        let spaced = try #require(listeners.first { $0.port == 10155 })
        #expect(spaced.process == "O+Connect Servic")

        let v6 = try #require(listeners.first { $0.port == 8080 })
        #expect(v6.isIPv6Only)
        #expect(v6.scope == .loopback)

        let dual = try #require(listeners.first { $0.port == 7890 })
        #expect(!dual.isIPv6Only)
        #expect(dual.scope == .any)

        let specific = try #require(listeners.first { $0.port == 1080 })
        #expect(specific.scope == .address("192.168.50.100"))
    }

    @Test func parsesLsofListeners() throws {
        let output = "p713\ncControlCenter\nf11\ntIPv4\nn*:7000\nf12\ntIPv6\nn*:7000\np19561\ncSurge\nf23\ntIPv4\nn127.0.0.1:6171\nf24\ntIPv4\nn*:6152\np42\ncnode\nf3\ntIPv6\nn[::1]:8080\n"
        let listeners = LsofParser.listeners(output)
        // 7000 的 IPv4 和 IPv6 `*` 监听合并成一条
        #expect(listeners.count == 4)
        let surge = try #require(listeners.first { $0.port == 6152 })
        #expect(surge.process == "Surge" && surge.pid == 19561 && surge.scope == .any)
        let dual = try #require(listeners.first { $0.port == 7000 && $0.isIPv6Only == false && $0.host == "*" })
        #expect(dual.process == "ControlCenter")
        let v6 = try #require(listeners.first { $0.port == 8080 })
        #expect(v6.host == "::1" && v6.isIPv6Only && v6.scope == .loopback)
    }

    @Test func decodesLsofEscapes() {
        let output = "p713\ncControlCenter\nf11\nn*:7000\np1028\nc\\xe4\\xbc\\x81\\xe4\\xb8\\x9a\\xe5\\xbe\\xae\\xe4\\xbf\\xa1\nf3\n"
        let names = LsofParser.processNames(output)
        #expect(names[713] == "ControlCenter")
        #expect(names[1028] == "企业微信")
    }

    @Test func candidatesSkipUnknownLoopbackAndMergeDuplicates() {
        let listeners = NetstatParser.parse(sample) + [
            Listener(pid: 19561, process: "Surge", host: "*", port: 6152, isIPv6Only: true),
        ]
        let all = ProxyDetector.candidates(from: listeners, excluding: [10155])
        let candidates = all.filter { !$0.isFallback }
        let ports = candidates.map(\.port)
        // 6171 是 Surge 的回环端口，Surge 已有对外端口，所以不探测
        #expect(ports == [1080, 6152, 6153, 7890])

        // 已列出的端口不再兜底；没列出的常见端口要兜底探测
        let fallback = Set(all.filter(\.isFallback).map(\.port))
        #expect(!fallback.contains(6152))
        #expect(!fallback.contains(8080) || !ProxyDetector.wellKnownPorts.contains(8080))
        #expect(fallback.contains(7897))
        #expect(candidates.first { $0.port == 1080 }?.probeHost == "192.168.50.100")
        #expect(candidates.first { $0.port == 6152 }?.probeHost == "127.0.0.1")
        #expect(candidates.first { $0.port == 7890 }?.app?.id == "clash-verge")
    }
}
