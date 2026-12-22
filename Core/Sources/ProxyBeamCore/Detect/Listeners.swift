import Foundation

/// 端口监听在哪里。
public enum BindScope: Sendable, Codable, Hashable {
    /// `*` / `0.0.0.0` / `::`，所有网卡都能访问
    case any
    /// 只监听回环地址，其他设备访问不到
    case loopback
    /// 只监听某一个地址
    case address(String)

    public var isExposed: Bool { self != .loopback }

    public var displayHost: String {
        switch self {
        case .any: "*"
        case .loopback: "127.0.0.1"
        case .address(let ip): ip
        }
    }

    static func from(host: String) -> BindScope {
        switch host {
        case "*", "0.0.0.0", "::", "[::]": return .any
        case "::1", "[::1]", "localhost": return .loopback
        default:
            if host.hasPrefix("127.") { return .loopback }
            return .address(host)
        }
    }
}

/// 一个处于 LISTEN 状态的 TCP 端口。
public struct Listener: Sendable, Codable, Hashable {
    public var pid: Int32
    public var process: String
    public var host: String
    public var port: UInt16
    public var isIPv6Only: Bool
    public var scope: BindScope { BindScope.from(host: host) }

    public init(pid: Int32, process: String, host: String, port: UInt16, isIPv6Only: Bool = false) {
        self.pid = pid
        self.process = process
        self.host = host
        self.port = port
        self.isIPv6Only = isIPv6Only
    }
}

public enum ListenerScanner {
    /// 列出本机 TCP 监听端口。
    ///
    /// 以 `lsof` 为主：它能给出完整进程名，但只看得到当前用户的进程。
    /// `netstat -anv` 能看到所有用户的进程（包括以 root 运行的代理内核），可惜从普通编译出来的程序里调用时，
    /// macOS 27 会让它静默输出空内容，所以只作补充：拿得到就合并，拿不到就算了。
    /// 两者都看不到的代理，由 `ProxyDetector` 用常见端口兜底探测。
    public static func scan() -> [Listener] {
        var listeners: [Listener] = []
        if let lsof = Shell.run("/usr/sbin/lsof", ["+c", "0", "-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pctn"]) {
            listeners = LsofParser.listeners(lsof)
        }
        if let netstat = Shell.run("/usr/sbin/netstat", ["-anv", "-p", "tcp"]) {
            let known = Set(listeners.map { "\($0.pid)|\($0.port)" })
            listeners += NetstatParser.parse(netstat).filter { !known.contains("\($0.pid)|\($0.port)") }
        }
        return listeners
    }
}

enum NetstatParser {
    /// 解析 `netstat -anv -p tcp` 的输出，只保留 LISTEN 行。
    ///
    /// 例：`tcp4  0  0  *.6152  *.*  LISTEN  0  0  131072  131072  Surge:19561  00000 00000006 ...`
    /// 进程名可能带空格（如 `O+Connect Servic:80111`），所以用正则而不是按空格切分。
    static func parse(_ output: String) -> [Listener] {
        let pattern = /^(tcp46|tcp4|tcp6)\s+\d+\s+\d+\s+(\S+)\s+\S+\s+LISTEN\s+\d+\s+\d+\s+\d+\s+\d+\s+(.+?):(\d+)\s+[0-9a-fA-F]{5}\s+[0-9a-fA-F]{8}/
        var result: [Listener] = []
        for line in output.split(separator: "\n") {
            guard let match = try? pattern.firstMatch(in: line) else { continue }
            let (_, proto, local, process, pid) = match.output
            guard let (host, port) = splitAddress(String(local)), let pidValue = Int32(pid) else { continue }
            result.append(Listener(
                pid: pidValue,
                process: String(process).trimmingCharacters(in: .whitespaces),
                host: host,
                port: port,
                isIPv6Only: proto == "tcp6"
            ))
        }
        return result
    }

    /// netstat 用最后一个 `.` 分隔地址和端口：`*.7239`、`127.0.0.1.65000`、`::1.8080`。
    static func splitAddress(_ value: String) -> (String, UInt16)? {
        guard let dot = value.lastIndex(of: ".") else { return nil }
        let host = String(value[..<dot])
        guard let port = UInt16(value[value.index(after: dot)...]), !host.isEmpty else { return nil }
        return (host, port)
    }
}

enum LsofParser {
    /// 解析 `lsof -F pctn` 输出。每个进程以 `p<pid>`、`c<命令>` 开头，之后每个文件描述符有
    /// `f<fd>`、`t<IPv4|IPv6>`、`n<地址:端口>`，例如 `n*:6152`、`n127.0.0.1:6171`、`n[::1]:8080`。
    static func listeners(_ output: String) -> [Listener] {
        var result: [Listener] = []
        var seen = Set<String>()
        var pid: Int32 = 0
        var command = ""
        var type = ""
        for line in output.split(separator: "\n") {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            switch tag {
            case "p": pid = Int32(value) ?? 0; command = ""; type = ""
            case "c": command = decodeEscapes(value)
            case "f": type = ""
            case "t": type = value
            case "n":
                guard let colon = value.lastIndex(of: ":"), let port = UInt16(value[value.index(after: colon)...]) else { continue }
                var host = String(value[..<colon])
                if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
                // lsof 分不清 IPv6 的 `*` 是否同时接受 IPv4（tcp46），按能接受处理，交给探测去验证。
                let ipv6Only = type == "IPv6" && host != "*"
                let listener = Listener(pid: pid, process: command, host: host, port: port, isIPv6Only: ipv6Only)
                if seen.insert("\(pid)|\(host)|\(port)|\(ipv6Only)").inserted { result.append(listener) }
            default: break
            }
        }
        return result
    }

    /// 解析 `lsof -F pc` 输出，得到 pid → 完整进程名。
    static func processNames(_ output: String) -> [Int32: String] {
        var names: [Int32: String] = [:]
        var currentPID: Int32?
        for line in output.split(separator: "\n") {
            guard let tag = line.first else { continue }
            let value = line.dropFirst()
            switch tag {
            case "p": currentPID = Int32(value)
            case "c": if let pid = currentPID { names[pid] = decodeEscapes(String(value)) }
            default: break
            }
        }
        return names
    }

    /// lsof 会把非 ASCII 字节写成 `\xe4\xbc\x81` 这样的形式，这里还原成 UTF-8。
    static func decodeEscapes(_ value: String) -> String {
        guard value.contains("\\x") else { return value }
        var bytes: [UInt8] = []
        let scalars = Array(value.utf8)
        var i = 0
        while i < scalars.count {
            if scalars[i] == UInt8(ascii: "\\"), i + 3 < scalars.count, scalars[i + 1] == UInt8(ascii: "x"),
               let byte = UInt8(String(decoding: scalars[(i + 2)...(i + 3)], as: UTF8.self), radix: 16) {
                bytes.append(byte)
                i += 4
            } else {
                bytes.append(scalars[i])
                i += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
