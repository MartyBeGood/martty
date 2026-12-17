import Foundation
import os

private let log = Logger(subsystem: "local.herding-ghosts", category: "hc")

/// A JSON-RPC 2.0 client over one transport: calls are matched to responses by id, notifications go to `notifications`.
public actor HcConnection {
    private let transport: HcTransport
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    private var isClosed = false
    private let notificationsContinuation: AsyncStream<HcNotification>.Continuation
    private var readTask: Task<Void, Never>?

    /// Each notification (`event`, `heartbeat`, `missed`). Single consumer.
    public nonisolated let notifications: AsyncStream<HcNotification>

    public init(transport: HcTransport) {
        self.transport = transport
        (notifications, notificationsContinuation) = AsyncStream.makeStream()
        Task { await self.startReading() }
    }

    /// Calls `method` and decodes its result. A reply that never comes because the connection ended throws `HcClosed`; nothing is retried.
    public func call<R: Decodable & Sendable>(_ method: String, _ params: some Encodable & Sendable) async throws -> R {
        guard !isClosed else { throw HcClosed() }
        let id = nextID
        nextID += 1
        let line = try JSONEncoder().encode(Request(id: id, method: method, params: params))

        let reply = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            pending[id] = continuation
            Task { await self.send(line, id: id) }
        }
        let envelope = try JSONDecoder().decode(Reply<R>.self, from: reply)
        if let error = envelope.error {
            throw HcError(code: error.code, kind: error.data?.kind, message: error.message)
        }
        guard let result = envelope.result else {
            // A `null` result: decode R from JSON null (Optional or JSONValue accept it).
            return try JSONDecoder().decode(R.self, from: Data("null".utf8))
        }
        return result
    }

    /// Closes the transport; pending and later calls throw `HcClosed`.
    public func close() async {
        await transport.close()
        end()
    }

    private func send(_ line: Data, id: Int) async {
        do {
            try await transport.send(line)
        } catch {
            pending.removeValue(forKey: id)?.resume(throwing: HcClosed())
        }
    }

    private func startReading() {
        guard readTask == nil else { return }
        readTask = Task { await self.readLoop() }
    }

    private func readLoop() async {
        do {
            for try await line in transport.lines {
                handle(line)
            }
        } catch {
            log.error("hc transport failed: \(String(describing: error), privacy: .public)")
        }
        end()
    }

    private func handle(_ line: Data) {
        guard let header = try? JSONDecoder().decode(Header.self, from: line) else {
            log.error("skipping malformed line from hc: \(String(decoding: line.prefix(200), as: UTF8.self), privacy: .public)")
            return
        }
        if let method = header.method, header.id == nil {
            notificationsContinuation.yield(HcNotification(method: method, params: header.params ?? .null))
        } else if let id = header.id, let continuation = pending.removeValue(forKey: id) {
            continuation.resume(returning: line)
        } else {
            log.error("skipping hc line with unknown id or method")
        }
    }

    private func end() {
        isClosed = true
        let waiting = pending
        pending = [:]
        for continuation in waiting.values { continuation.resume(throwing: HcClosed()) }
        notificationsContinuation.finish()
    }
}

private struct Request<P: Encodable>: Encodable {
    let jsonrpc = "2.0"
    let id: Int
    let method: String
    let params: P
}

private struct Header: Decodable {
    let id: Int?
    let method: String?
    let params: JSONValue?
}

private struct Reply<R: Decodable>: Decodable {
    struct ErrorBody: Decodable {
        struct ErrorData: Decodable { let kind: String? }
        let code: Int
        let message: String
        let data: ErrorData?
    }

    let result: R?
    let error: ErrorBody?
}

/// A JSON-RPC notification: its method and params.
public struct HcNotification: Sendable, Equatable {
    public let method: String
    public let params: JSONValue

    public init(method: String, params: JSONValue) {
        self.method = method
        self.params = params
    }
}

/// A JSON-RPC error from the core; `kind` is `error.data.kind`.
public struct HcError: Error, Equatable, Sendable {
    public let code: Int
    public let kind: String?
    public let message: String

    public init(code: Int, kind: String?, message: String) {
        self.code = code
        self.kind = kind
        self.message = message
    }
}

/// The connection ended: its transport closed or its process exited.
public struct HcClosed: Error, Equatable, Sendable {
    public init() {}
}
