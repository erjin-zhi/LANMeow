import Dispatch
import Foundation

/// 设置环境变量 `PBEAM_DEBUG=1` 时，把每一步探测写到标准错误，排查问题用。
enum ProbeLog {
    static let enabled = ProcessInfo.processInfo.environment["PBEAM_DEBUG"] != nil
    static func write(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        FileHandle.standardError.write(Data("[probe] \(message())\n".utf8))
    }
}

public enum ProxyProtocol: String, Sendable, Codable, Hashable {
    case http
    case socks5

    public var displayName: String {
        switch self {
        case .http: "HTTP"
        case .socks5: "SOCKS5"
        }
    }
}

public struct ProbeOptions: Sendable {
    /// 协议握手的超时（秒）
    public var handshakeTimeout: Double = 1.2
    /// 出口连通测试的超时（秒）
    public var egressTimeout: Double = 6
    public var testEgress: Bool = true
    public var egressHost: String = "cp.cloudflare.com"
    public var egressPath: String = "/generate_204"

    public init() {}
}

public struct ProbeResult: Sendable, Codable, Hashable {
    public var http = false
    public var httpNeedsAuth = false
    public var socks5 = false
    public var socks5NeedsAuth = false
    /// nil 表示没有测试（不是代理，或关闭了出口测试）
    public var egressOK: Bool?
    public var latencyMs: Int?

    public init() {}

    public var isProxy: Bool { http || socks5 || httpNeedsAuth || socks5NeedsAuth }

    /// 不需要认证、可以直接给其他设备用的协议
    public var usableProtocols: [ProxyProtocol] {
        var list: [ProxyProtocol] = []
        if http { list.append(.http) }
        if socks5 { list.append(.socks5) }
        return list
    }
}

public enum ProxyProbe {
    /// 判断 `host:port` 是不是 HTTP / SOCKS5 代理，并经它测一次出口。
    /// 阻塞的网络操作放在 GCD 后台线程，不占 Swift 并发线程池。
    public static func probe(host: String, port: UInt16, options: ProbeOptions = .init()) async -> ProbeResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: probeSync(host: host, port: port, options: options))
            }
        }
    }

    /// 只测能不能建立 TCP 连接。
    public static func canConnect(host: String, port: UInt16, timeout: Double) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let deadline = ContinuousClock.now + .milliseconds(Int(timeout * 1000))
                continuation.resume(returning: (try? TCPClient.connect(host: host, port: port, deadline: deadline)) != nil)
            }
        }
    }

    static func probeSync(host: String, port: UInt16, options: ProbeOptions) -> ProbeResult {
        var result = ProbeResult()

        switch socksGreeting(host: host, port: port, timeout: options.handshakeTimeout) {
        case .open: result.socks5 = true
        case .needsAuth: result.socks5NeedsAuth = true
        case .notProxy: break
        }

        let connectTarget = "\(options.egressHost):443"
        switch httpConnect(host: host, port: port, target: connectTarget, timeout: options.handshakeTimeout) {
        case .open: result.http = true
        case .needsAuth: result.httpNeedsAuth = true
        case .notProxy: break
        }

        guard options.testEgress, result.http || result.socks5 else { return result }
        let start = ContinuousClock.now
        let ok = result.http
            ? httpEgress(host: host, port: port, options: options)
            : socksEgress(host: host, port: port, options: options)
        result.egressOK = ok
        if ok {
            let elapsed = ContinuousClock.now - start
            result.latencyMs = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        }
        return result
    }

    enum Handshake { case open, needsAuth, notProxy }

    /// SOCKS5 问候：发送 `05 01 00`（只支持“无认证”），代理回 `05 00`；回 `05 FF` 说明需要认证。
    static func socksGreeting(host: String, port: UInt16, timeout: Double) -> Handshake {
        let deadline = ContinuousClock.now + .milliseconds(Int(timeout * 1000))
        do {
            let client = try TCPClient.connect(host: host, port: port, deadline: deadline)
            try client.send([0x05, 0x01, 0x00], deadline: deadline)
            let reply = try client.receive(exactly: 2, deadline: deadline)
            guard reply[0] == 0x05 else { return .notProxy }
            if reply[1] == 0x00 { return .open }
            if reply[1] == 0xFF { return .needsAuth }
            return .notProxy
        } catch {
            ProbeLog.write("\(host):\(port) socks5 greeting: \(error)")
            return .notProxy
        }
    }

    /// HTTP 代理：发送 `CONNECT host:443`，代理回 200；回 407 说明需要认证。
    static func httpConnect(host: String, port: UInt16, target: String, timeout: Double) -> Handshake {
        let deadline = ContinuousClock.now + .milliseconds(Int(timeout * 1000))
        do {
            let client = try TCPClient.connect(host: host, port: port, deadline: deadline)
            try client.send("CONNECT \(target) HTTP/1.1\r\nHost: \(target)\r\nUser-Agent: \(ProductName.ascii)\r\n\r\n", deadline: deadline)
            let response = try client.receive(maxBytes: 2048, deadline: deadline) { containsHeaderEnd($0) }
            switch statusCode(response) {
            case 200: return .open
            case 407: return .needsAuth
            default: return .notProxy
            }
        } catch {
            ProbeLog.write("\(host):\(port) http connect: \(error)")
            return .notProxy
        }
    }

    /// 经 HTTP 代理请求 `http://cp.cloudflare.com/generate_204`，拿到 204 算出口正常。
    static func httpEgress(host: String, port: UInt16, options: ProbeOptions) -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(Int(options.egressTimeout * 1000))
        do {
            let client = try TCPClient.connect(host: host, port: port, deadline: deadline)
            let request = "GET http://\(options.egressHost)\(options.egressPath) HTTP/1.1\r\n"
                + "Host: \(options.egressHost)\r\nUser-Agent: \(ProductName.ascii)\r\nConnection: close\r\n\r\n"
            try client.send(request, deadline: deadline)
            let response = try client.receive(maxBytes: 2048, deadline: deadline) { containsHeaderEnd($0) }
            ProbeLog.write("\(host):\(port) http egress status: \(statusCode(response).map(String.init) ?? "无")")
            return statusCode(response) == 204
        } catch {
            ProbeLog.write("\(host):\(port) http egress: \(error)")
            return false
        }
    }

    /// 经 SOCKS5 代理连到 `cp.cloudflare.com:80`（由代理解析域名），再请求 generate_204。
    static func socksEgress(host: String, port: UInt16, options: ProbeOptions) -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(Int(options.egressTimeout * 1000))
        let domain = Array(options.egressHost.utf8)
        guard domain.count <= 255 else { return false }
        do {
            let client = try TCPClient.connect(host: host, port: port, deadline: deadline)
            try client.send([0x05, 0x01, 0x00], deadline: deadline)
            guard try client.receive(exactly: 2, deadline: deadline) == [0x05, 0x00] else { return false }

            try client.send([0x05, 0x01, 0x00, 0x03, UInt8(domain.count)] + domain + [0x00, 80], deadline: deadline)
            let head = try client.receive(exactly: 4, deadline: deadline)
            guard head[0] == 0x05, head[1] == 0x00 else { return false }
            // 读掉代理回报的绑定地址和端口，长度取决于地址类型。
            let remaining: Int
            switch head[3] {
            case 0x01: remaining = 4 + 2
            case 0x04: remaining = 16 + 2
            case 0x03: remaining = Int(try client.receive(exactly: 1, deadline: deadline)[0]) + 2
            default: return false
            }
            _ = try client.receive(exactly: remaining, deadline: deadline)

            try client.send(
                "GET \(options.egressPath) HTTP/1.1\r\nHost: \(options.egressHost)\r\nUser-Agent: \(ProductName.ascii)\r\nConnection: close\r\n\r\n",
                deadline: deadline
            )
            let response = try client.receive(maxBytes: 2048, deadline: deadline) { containsHeaderEnd($0) }
            ProbeLog.write("\(host):\(port) socks5 egress status: \(statusCode(response).map(String.init) ?? "无")")
            return statusCode(response) == 204
        } catch {
            ProbeLog.write("\(host):\(port) socks5 egress: \(error)")
            return false
        }
    }

    static func containsHeaderEnd(_ data: [UInt8]) -> Bool {
        guard data.count >= 4 else { return false }
        for i in 0...(data.count - 4) where data[i] == 13 && data[i + 1] == 10 && data[i + 2] == 13 && data[i + 3] == 10 {
            return true
        }
        return false
    }

    /// 从 `HTTP/1.1 200 Connection established` 里取出状态码。
    static func statusCode(_ data: [UInt8]) -> Int? {
        let text = String(decoding: data.prefix(64), as: UTF8.self)
        guard text.hasPrefix("HTTP/1.") else { return nil }
        let parts = text.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2 else { return nil }
        return Int(parts[1].prefix(3))
    }
}
