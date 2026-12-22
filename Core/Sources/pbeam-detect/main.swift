import Foundation
import ProxyBeamCore

// 调试用命令行：列出本机地址和探测到的代理。
//   swift run pbeam-detect             中文表格
//   swift run pbeam-detect --json      JSON
//   swift run pbeam-detect --no-egress 不做出口测试（只判断协议）

let arguments = Set(CommandLine.arguments.dropFirst())
if arguments.contains("-h") || arguments.contains("--help") {
    print("用法：pbeam-detect [--json] [--no-egress] [--listeners]")
    exit(0)
}

let testEgress = !arguments.contains("--no-egress")

// --listeners：只列出 netstat/lsof 看到的监听端口，排查探测问题用
if arguments.contains("--listeners") {
    for item in ListenerScanner.scan().sorted(by: { $0.port < $1.port }) {
        print("\(item.port)\t\(item.host)\t\(item.isIPv6Only ? "v6" : "v4")\t\(item.pid)\t\(item.process)")
    }
    exit(0)
}
var options = ProbeOptions()
options.testEgress = testEgress
let report = await ProxyDetector(options: options).run()

if arguments.contains("--json") {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    let data = try encoder.encode(report)
    print(String(decoding: data, as: UTF8.self))
    exit(report.exposed.isEmpty ? 1 : 0)
}

func pad(_ text: String, _ width: Int) -> String {
    // 中文按两个字符宽度计算，保证列对齐。
    let visible = text.reduce(0) { $0 + ($1.unicodeScalars.first.map { $0.value > 0x2E80 ? 2 : 1 } ?? 1) }
    return text + String(repeating: " ", count: max(1, width - visible))
}

func kindLabel(_ kind: AddressKind) -> String {
    switch kind {
    case .lan: "局域网"
    case .tailscale: "Tailscale"
    case .vpn: "VPN"
    case .virtualTUN: "虚拟网卡（其他设备访问不到）"
    case .loopback: "回环"
    case .linkLocal: "链路本地"
    case .other: "其他"
    }
}

func protocolsLabel(_ probe: ProbeResult) -> String {
    var parts = probe.usableProtocols.map(\.displayName)
    if probe.httpNeedsAuth { parts.append("HTTP（需认证）") }
    if probe.socks5NeedsAuth { parts.append("SOCKS5（需认证）") }
    return parts.joined(separator: " + ")
}

func egressLabel(_ probe: ProbeResult) -> String {
    switch probe.egressOK {
    case .some(true): "出口正常 \(probe.latencyMs ?? 0) ms"
    case .some(false): "出口不通"
    case .none: testEgress ? "未测试" : "已跳过出口测试"
    }
}

print("本机地址")
for item in report.interfaces where item.kind != .loopback {
    let mark = item == report.preferredAddress ? "★" : " "
    print("  \(mark) \(pad(item.name, 8))\(pad(item.address, 17))\(kindLabel(item.kind))")
}
if report.preferredAddress == nil {
    print("  没有找到可供其他设备访问的局域网地址")
}

print("\n已对局域网开放的代理")
if report.exposed.isEmpty {
    print("  没有找到")
}
for proxy in report.exposed {
    let bind = "\(proxy.scope.displayHost):\(proxy.port)"
    print("  \(pad(proxy.displayName, 14))\(pad(protocolsLabel(proxy.probe), 16))\(pad(bind, 22))\(egressLabel(proxy.probe))")
}

if !report.loopbackOnly.isEmpty {
    print("\n只监听本机、其他设备连不上的代理")
    for proxy in report.loopbackOnly {
        let bind = "\(proxy.scope.displayHost):\(proxy.port)"
        print("  \(pad(proxy.displayName, 14))\(pad(protocolsLabel(proxy.probe), 16))\(bind)")
        print("    提示：\(proxy.lanHint)")
    }
}

if let address = report.preferredAddress, let first = report.exposed.first(where: { $0.probe.http }) ?? report.exposed.first {
    print("\n其他设备可填写：\(address.address):\(first.port)")
}

exit(report.exposed.isEmpty ? 1 : 0)
