import Foundation
@testable import HerdingCore

/// An in-memory transport: tests push lines the core would send and read the lines the connection sent.
final class FakeTransport: HcTransport, @unchecked Sendable {
    let lines: AsyncThrowingStream<Data, Error>
    let sent: AsyncStream<Data>
    private let linesContinuation: AsyncThrowingStream<Data, Error>.Continuation
    private let sentContinuation: AsyncStream<Data>.Continuation

    init() {
        (lines, linesContinuation) = AsyncThrowingStream.makeStream()
        (sent, sentContinuation) = AsyncStream.makeStream()
    }

    func send(_ line: Data) async throws {
        sentContinuation.yield(line)
    }

    func close() async {
        linesContinuation.finish()
    }

    func push(_ json: String) {
        linesContinuation.yield(Data(json.utf8))
    }

    func finish() {
        linesContinuation.finish()
    }
}

/// The id of a JSON-RPC request line.
func requestID(_ line: Data) throws -> Int {
    struct Request: Decodable { let id: Int }
    return try JSONDecoder().decode(Request.self, from: line).id
}
