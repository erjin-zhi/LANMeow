import Darwin

struct SocketError: Error, CustomStringConvertible {
    let code: Int32
    let operation: String
    var description: String { "\(operation): \(String(cString: strerror(code)))" }
}

/// 一个带超时的阻塞式 IPv4 TCP 客户端，只用于端口探测。
///
/// 每次探测只连一两次、交换几十个字节，用 POSIX socket + poll 比 Network.framework 更直接，
/// 超时也更好控制。调用方负责把它放到后台线程上执行。
final class TCPClient {
    private let fd: Int32

    private init(fd: Int32) {
        self.fd = fd
    }

    deinit {
        Darwin.close(fd)
    }

    static func connect(host: String, port: UInt16, deadline: ContinuousClock.Instant) throws -> TCPClient {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else {
            throw SocketError(code: EINVAL, operation: "inet_pton")
        }

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError(code: errno, operation: "socket") }
        let client = TCPClient(fd: fd)

        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK)

        let rc = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc != 0 {
            guard errno == EINPROGRESS else { throw SocketError(code: errno, operation: "connect") }
            try client.wait(for: Int16(POLLOUT), until: deadline)
            var error: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length)
            guard error == 0 else { throw SocketError(code: error, operation: "connect") }
        }
        return client
    }

    func send(_ bytes: [UInt8], deadline: ContinuousClock.Instant) throws {
        var offset = 0
        while offset < bytes.count {
            try wait(for: Int16(POLLOUT), until: deadline)
            let sent = bytes.withUnsafeBufferPointer {
                Darwin.send(fd, $0.baseAddress! + offset, bytes.count - offset, 0)
            }
            if sent > 0 {
                offset += sent
            } else if sent < 0, errno == EAGAIN || errno == EINTR {
                continue
            } else {
                throw SocketError(code: errno, operation: "send")
            }
        }
    }

    func send(_ text: String, deadline: ContinuousClock.Instant) throws {
        try send(Array(text.utf8), deadline: deadline)
    }

    /// 一直读到 `isComplete` 返回 true、对方关闭连接或读够 `maxBytes`。
    func receive(
        maxBytes: Int = 4096,
        deadline: ContinuousClock.Instant,
        until isComplete: ([UInt8]) -> Bool
    ) throws -> [UInt8] {
        var data: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 2048)
        while !isComplete(data), data.count < maxBytes {
            try wait(for: Int16(POLLIN), until: deadline)
            // 最多只读到 maxBytes，避免把后续协议数据（例如 SOCKS5 回复的剩余部分）一起读走。
            let wanted = min(buffer.count, maxBytes - data.count)
            let count = buffer.withUnsafeMutableBufferPointer { recv(fd, $0.baseAddress, wanted, 0) }
            if count > 0 {
                data.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                break
            } else if errno == EAGAIN || errno == EINTR {
                continue
            } else {
                throw SocketError(code: errno, operation: "recv")
            }
        }
        return data
    }

    func receive(exactly count: Int, deadline: ContinuousClock.Instant) throws -> [UInt8] {
        let data = try receive(maxBytes: count, deadline: deadline) { $0.count >= count }
        guard data.count >= count else { throw SocketError(code: ECONNRESET, operation: "recv") }
        return data
    }

    private func wait(for events: Int16, until deadline: ContinuousClock.Instant) throws {
        while true {
            let remaining = deadline - ContinuousClock.now
            let milliseconds = remaining.components.seconds * 1000
                + remaining.components.attoseconds / 1_000_000_000_000_000
            guard milliseconds > 0 else { throw SocketError(code: ETIMEDOUT, operation: "poll") }
            var descriptor = pollfd(fd: fd, events: events, revents: 0)
            let ready = poll(&descriptor, 1, Int32(min(milliseconds, Int64(Int32.max))))
            if ready > 0 {
                if descriptor.revents & Int16(POLLNVAL) != 0 {
                    throw SocketError(code: EBADF, operation: "poll")
                }
                return
            }
            if ready == 0 { throw SocketError(code: ETIMEDOUT, operation: "poll") }
            if errno != EINTR { throw SocketError(code: errno, operation: "poll") }
        }
    }
}
