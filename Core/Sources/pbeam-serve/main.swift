import Foundation
import ProxyBeamCore

// 调试用命令行：探测代理 → 启动本机 HTTP 服务 → 打印各平台命令。Ctrl-C 退出。
//   swift run pbeam-serve [--port 7788] [--token xxx] [--mode manual|pac] [--host 地址]
//                         [--ssid Wi-Fi名称] [--wifi-password 密码 | --keychain]

func value(after flag: String) -> String? {
    let args = CommandLine.arguments
    guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
    return args[index + 1]
}

if CommandLine.arguments.contains("-h") || CommandLine.arguments.contains("--help") {
    print("用法：pbeam-serve [--port 7788] [--token xxx] [--mode manual|pac] [--host 地址] [--ssid 名称] [--wifi-password 密码 | --keychain]")
    exit(0)
}

let port = value(after: "--port").flatMap(UInt16.init) ?? ShareServer.defaultPort
let token = value(after: "--token") ?? Token.generate()
let mode = value(after: "--mode").flatMap(ProxyMode.init(rawValue:)) ?? .manual

print("正在探测本机代理…")
let report = await ProxyDetector(excludedPorts: [port]).run()
guard let host = value(after: "--host") ?? report.sharingAddress else {
    print("没有找到可供其他设备访问的局域网地址，可以用 --host 指定。")
    exit(1)
}
let selection = ShareTarget.select(from: report, host: host)
guard selection.http != nil || selection.socks != nil else {
    print("没有找到监听该地址的代理。可以先运行 pbeam-detect 查看详情。")
    exit(1)
}

let target = ShareTarget(
    host: host,
    http: selection.http,
    socks: selection.socks,
    serverPort: port,
    token: token,
    preferredMode: mode
)
let reachable = Set(report.interfaces.filter(\.isReachableFromOtherDevices).map(\.address))
let relay = DownloadRelay(proxy: DownloadRelay.proxy(for: target))
let context = ShareContext(target: target, localAddresses: reachable, relay: relay)

var wifiLine = "iPhone 描述文件：未设置 Wi-Fi（用 --ssid 指定）"
if let ssid = value(after: "--ssid") {
    var password = value(after: "--wifi-password") ?? ""
    if password.isEmpty, CommandLine.arguments.contains("--keychain") {
        password = WiFiInfo.passwordFromKeychain(ssid: ssid) ?? ""
    }
    let wifi = WiFiConfig(ssid: ssid, password: password)
    if wifi.isValid {
        context.updateWiFi(wifi)
        wifiLine = "iPhone 描述文件：Wi-Fi「\(ssid)」\(password.isEmpty ? "（开放网络）" : "")"
    } else {
        wifiLine = "iPhone 描述文件：Wi-Fi 名称或密码不合法（密码需 8–63 位），已忽略"
    }
}

let controller = ServerController()
let actualPort: Int
do {
    actualPort = try await controller.start(context: context, port: port)
} catch {
    print(error)
    exit(1)
}

let proxies = [selection.http.map { "\($0.displayName) HTTP \(host):\($0.port)" },
               selection.socks.map { "\($0.displayName) SOCKS5 \(host):\($0.port)" }].compactMap { $0 }
print("""

\(ProductName.display) 已启动（端口 \(actualPort)，Ctrl-C 退出）
代理：\(proxies.joined(separator: "，"))
方式：\(target.mode == .pac ? "PAC" : "手动代理")\(target.mode != mode ? "（没有 HTTP 代理，已自动改用 PAC）" : "")
\(wifiLine)

落地页：      \(target.landingURL)
PAC：         \(target.pacURL)

Windows：     \(target.windowsCommand)
Windows 取消：\(target.windowsOffCommand)
Mac：         \(target.macCommand)
Mac 取消：    \(target.macOffCommand)
""")

signal(SIGINT, SIG_IGN)
let stop = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
stop.setEventHandler {
    Task {
        await controller.stop()
        exit(0)
    }
}
stop.resume()
while true {
    try await Task.sleep(for: .seconds(3600))
}
