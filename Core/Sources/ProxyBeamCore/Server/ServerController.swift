import Foundation
import Hummingbird
import Synchronization

public enum ServerError: Error, CustomStringConvertible {
    case alreadyRunning
    case failedToStart(String)

    public var description: String {
        switch self {
        case .alreadyRunning: "服务已经在运行"
        case .failedToStart(let reason): "服务启动失败：\(reason)"
        }
    }
}

/// 启动和停止本机 HTTP 服务。命令行和 App 共用。
public final class ServerController: Sendable {
    private let task = Mutex<Task<Void, Never>?>(nil)
    private let port = Mutex<Int?>(nil)

    public init() {}

    public var isRunning: Bool { port.withLock { $0 != nil } }
    public var runningPort: Int? { port.withLock { $0 } }

    /// 启动服务，等它真正开始监听后返回实际端口；端口被占用等错误会直接抛出。
    @discardableResult
    public func start(context: ShareContext, port requested: UInt16) async throws -> Int {
        guard task.withLock({ $0 == nil }) else { throw ServerError.alreadyRunning }

        let (stream, continuation) = AsyncStream.makeStream(of: Result<Int, Error>.self)
        let app = ShareServer.makeApplication(context: context, port: requested) { actual in
            continuation.yield(.success(actual))
        }
        let runner = Task { [weak self] in
            do {
                try await app.runService()
                continuation.yield(.failure(ServerError.failedToStart("服务意外退出")))
            } catch {
                continuation.yield(.failure(ServerError.failedToStart(Self.describe(error))))
            }
            continuation.finish()
            self?.port.withLock { $0 = nil }
        }
        task.withLock { $0 = runner }

        for await result in stream {
            switch result {
            case .success(let actual):
                port.withLock { $0 = actual }
                return actual
            case .failure(let error):
                task.withLock { $0 = nil }
                throw error
            }
        }
        task.withLock { $0 = nil }
        throw ServerError.failedToStart("服务没有启动")
    }

    public func stop() async {
        let running = task.withLock { current in
            let value = current
            current = nil
            return value
        }
        running?.cancel()
        await running?.value
        port.withLock { $0 = nil }
    }

    static func describe(_ error: Error) -> String {
        let text = String(describing: error)
        if text.contains("Address already in use") || text.contains("EADDRINUSE") || text.contains("errno: 48") {
            return "端口已被占用，请在设置里换一个端口"
        }
        return text
    }
}
