import Darwin
import Foundation
import Testing
@testable import ProxyBeamCore

/// 在 127.0.0.1 随机端口上跑一个假服务器，按收到的第一个字节决定怎么回应。
final class FakeServer: @unchecked Sendable {
    enum Behavior: Sendable {
        case httpProxy          // CONNECT → 200
        case httpProxyAuth      // CONNECT → 407
        case socksProxy         // 05 01 00 → 05 00
        case socksProxyAuth     // 05 01 00 → 05 FF
        case mixedProxy         // 两种都支持
        case webServer          // 任何请求 → 400
        case silent             // 接受连接但不回应
    }

    let port: UInt16
    private let fd: Int32

    init(_ behavior: Behavior) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, 16) == 0 else { throw SocketError(code: errno, operation: "bind/listen") }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        self.fd = fd
        port = UInt16(bigEndian: address.sin_port)

        let listenFD = fd
        Thread.detachNewThread {
            while true {
                let client = accept(listenFD, nil, nil)
                if client < 0 { return }
                Thread.detachNewThread { Self.handle(client, behavior) }
            }
        }
    }

    deinit {
        close(fd)
    }

    private static func handle(_ client: Int32, _ behavior: Behavior) {
        defer { close(client) }
        var buffer = [UInt8](repeating: 0, count: 1024)
        let count = recv(client, &buffer, buffer.count, 0)
        guard count > 0 else { return }
        let isSocks = buffer[0] == 0x05
        func reply(_ bytes: [UInt8]) { _ = bytes.withUnsafeBufferPointer { send(client, $0.baseAddress, $0.count, 0) } }
        func reply(_ text: String) { reply(Array(text.utf8)) }

        switch (behavior, isSocks) {
        case (.httpProxy, false), (.mixedProxy, false): reply("HTTP/1.1 200 Connection established\r\n\r\n")
        case (.httpProxyAuth, false): reply("HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic\r\n\r\n")
        case (.socksProxy, true), (.mixedProxy, true): reply([0x05, 0x00])
        case (.socksProxyAuth, true): reply([0x05, 0xFF])
        case (.webServer, _): reply("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n")
        case (.silent, _): usleep(1_500_000); return
        default: return // 协议不对：直接断开，模拟真实代理
        }
        usleep(200_000)
    }
}

struct ProxyProbeTests {
    var options: ProbeOptions {
        var options = ProbeOptions()
        options.testEgress = false
        options.handshakeTimeout = 0.5
        return options
    }

    func probe(_ behavior: FakeServer.Behavior) async throws -> ProbeResult {
        let server = try FakeServer(behavior)
        return await ProxyProbe.probe(host: "127.0.0.1", port: server.port, options: options)
    }

    @Test func detectsHTTPProxy() async throws {
        let result = try await probe(.httpProxy)
        #expect(result.http && !result.socks5)
        #expect(result.usableProtocols == [.http])
        #expect(result.egressOK == nil)
    }

    @Test func detectsSOCKS5Proxy() async throws {
        let result = try await probe(.socksProxy)
        #expect(result.socks5 && !result.http)
        #expect(result.usableProtocols == [.socks5])
    }

    @Test func detectsMixedPort() async throws {
        let result = try await probe(.mixedProxy)
        #expect(result.usableProtocols == [.http, .socks5])
    }

    @Test func detectsAuthRequired() async throws {
        let http = try await probe(.httpProxyAuth)
        #expect(http.httpNeedsAuth && !http.http && http.isProxy && http.usableProtocols.isEmpty)
        let socks = try await probe(.socksProxyAuth)
        #expect(socks.socks5NeedsAuth && !socks.socks5 && socks.isProxy)
    }

    @Test func ignoresNonProxies() async throws {
        #expect(try await probe(.webServer).isProxy == false)
        #expect(try await probe(.silent).isProxy == false)
    }

    @Test func closedPortIsNotProxy() async {
        // 端口 1 基本不会有服务监听
        let result = await ProxyProbe.probe(host: "127.0.0.1", port: 1, options: options)
        #expect(!result.isProxy)
    }

    @Test func parsesStatusLine() {
        #expect(ProxyProbe.statusCode(Array("HTTP/1.1 204 No Content\r\n\r\n".utf8)) == 204)
        #expect(ProxyProbe.statusCode(Array("HTTP/1.0 200 OK\r\n".utf8)) == 200)
        #expect(ProxyProbe.statusCode(Array("SSH-2.0-OpenSSH\r\n".utf8)) == nil)
        #expect(ProxyProbe.containsHeaderEnd(Array("a\r\n\r\n".utf8)))
        #expect(!ProxyProbe.containsHeaderEnd(Array("a\r\n".utf8)))
    }
}
