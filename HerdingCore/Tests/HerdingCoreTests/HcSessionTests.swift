import Foundation
import Synchronization
import Testing
@testable import HerdingCore

/// Hands out fake transports that answer `hello` with `generation` and `events.subscribe` with an empty snapshot.
final class FakeCores: Sendable {
    let generation: Int
    let made = Mutex<[FakeTransport]>([])

    init(generation: Int = 1) {
        self.generation = generation
    }

    func make(_ url: URL) throws -> HcTransport {
        let transport = FakeTransport()
        made.withLock { $0.append(transport) }
        let generation = generation
        Task {
            for await line in transport.sent {
                struct Request: Decodable { let id: Int; let method: String }
                guard let request = try? JSONDecoder().decode(Request.self, from: line) else { continue }
                let result = switch request.method {
                case "hello": #"{"generation":\#(generation)}"#
                case "events.subscribe": #"{"channel":null,"seq":1,"terminals":[]}"#
                default: "null"
                }
                transport.push(#"{"jsonrpc":"2.0","id":\#(request.id),"result":\#(result)}"#)
            }
        }
        return transport
    }

    var count: Int { made.withLock { $0.count } }
    func transport(_ index: Int) -> FakeTransport { made.withLock { $0[index] } }
}

struct HcSessionTests {
    private let hc = URL(filePath: "/usr/local/bin/hc")

    @Test func nextConnectsAPairAndSubscribes() async throws {
        let cores = FakeCores()
        let session = HcSession(hcPath: hc, makeTransport: cores.make)
        var states = session.states.makeAsyncIterator()

        var feed = try await session.next().feed.makeAsyncIterator()
        #expect(cores.count == 2)
        #expect(try await feed.next() == .snapshot([]))
        #expect(await states.next() == .connecting)
        #expect(await states.next() == .connected)
    }

    @Test func sessionRestartsAfterTransportEnds() async throws {
        let cores = FakeCores()
        let session = HcSession(hcPath: hc, makeTransport: cores.make)
        var feed = try await session.next().feed.makeAsyncIterator()
        _ = try await feed.next()

        // The request connection ends: the event connection is closed too, so the feed throws.
        cores.transport(0).finish()
        await #expect(throws: HcClosed.self) { _ = try await feed.next() }

        let started = ContinuousClock.now
        var second = try await session.next().feed.makeAsyncIterator()
        #expect(ContinuousClock.now - started >= .seconds(1))
        #expect(cores.count == 4)
        #expect(try await second.next() == .snapshot([]))
    }

    @Test func generationMismatchFails() async throws {
        let session = HcSession(hcPath: hc, makeTransport: FakeCores(generation: 2).make)
        var states = session.states.makeAsyncIterator()
        let next = Task { try await session.next() }

        #expect(await states.next() == .connecting)
        #expect(await states.next() == .failed("hc protocol generation 2 is not supported"))
        next.cancel()
        await #expect(throws: CancellationError.self) { _ = try await next.value }
    }

    @Test func transportThatCannotStartIsRetried() async throws {
        let cores = FakeCores()
        let attempts = Mutex(0)
        let session = HcSession(hcPath: hc) { url in
            let attempt = attempts.withLock { count in
                count += 1
                return count
            }
            if attempt == 1 { throw CocoaError(.fileNoSuchFile) }
            return try cores.make(url)
        }
        _ = try await session.next()
        #expect(attempts.withLock { $0 } == 3)
    }
}
