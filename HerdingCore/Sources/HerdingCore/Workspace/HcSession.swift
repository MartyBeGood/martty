import Foundation
import os

private let log = Logger(subsystem: "local.herding-ghosts", category: "hc")

public enum SessionState: Sendable, Equatable {
    case connecting, connected
    case failed(String)
}

/// Hands out a connected request API and event feed, one pair at a time.
public protocol SessionSource: Sendable {
    func next() async throws -> (api: HcAPI, feed: AsyncThrowingStream<FeedMessage, Error>)
}

/// Owns the two `hc connect` connections (requests, events): when either ends, the next `next()` closes both, waits for them to be reaped, backs off and connects a new pair.
public actor HcSession: SessionSource {
    public nonisolated let states: AsyncStream<SessionState>
    private let statesContinuation: AsyncStream<SessionState>.Continuation
    private let hcPath: URL
    private let makeTransport: @Sendable (URL) throws -> HcTransport
    private var current: (requests: HcConnection, events: HcConnection, since: ContinuousClock.Instant)?
    private var attempt = 0

    public init(hcPath: URL, makeTransport: @escaping @Sendable (URL) throws -> HcTransport = { try ProcessTransport(hcPath: $0) }) {
        self.hcPath = hcPath
        self.makeTransport = makeTransport
        (states, statesContinuation) = AsyncStream.makeStream()
    }

    /// The next connected pair. Waits until cancelled when the core speaks another protocol generation.
    public func next() async throws -> (api: HcAPI, feed: AsyncThrowingStream<FeedMessage, Error>) {
        if let current {
            await current.requests.close()
            await current.events.close()
            if ContinuousClock.now - current.since >= .seconds(30) { attempt = 0 }
            self.current = nil
        }
        while true {
            statesContinuation.yield(.connecting)
            if attempt > 0 {
                try await Task.sleep(for: .seconds(min(1 << (attempt - 1), 30)))
            }
            attempt += 1
            var connections: (requests: HcConnection?, events: HcConnection?) = (nil, nil)
            do {
                let requests = HcConnection(transport: try makeTransport(hcPath))
                connections.requests = requests
                let events = HcConnection(transport: try makeTransport(hcPath))
                connections.events = events
                struct Hello: Decodable, Sendable { let generation: Int }
                let hello: Hello = try await requests.call("hello", ["generation": 1])
                guard hello.generation == 1 else {
                    try await fail("hc protocol generation \(hello.generation) is not supported", requests, events)
                }
                let feed = try await EventFeed.messages(events)
                current = (requests, events, ContinuousClock.now)
                // The feed ends with the event connection; end it when the request connection ends too.
                Task {
                    for await _ in requests.notifications {}
                    await events.close()
                }
                statesContinuation.yield(.connected)
                return (LiveHcAPI(connection: requests), feed)
            } catch let error as HcError where error.kind == "unsupported_generation" {
                try await fail(error.message, connections.requests, connections.events)
            } catch {
                log.error("hc connection failed: \(String(describing: error), privacy: .public)")
                await connections.requests?.close()
                await connections.events?.close()
                try Task.checkCancellation()
            }
        }
    }

    private func fail(_ message: String, _ requests: HcConnection?, _ events: HcConnection?) async throws -> Never {
        await requests?.close()
        await events?.close()
        statesContinuation.yield(.failed(message))
        while true { try await Task.sleep(for: .seconds(3600)) }
    }
}
