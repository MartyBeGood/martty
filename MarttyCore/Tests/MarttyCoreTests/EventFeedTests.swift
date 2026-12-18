import Foundation
import Testing
@testable import MarttyCore

struct EventFeedTests {
    /// Starts the feed, answers its `events.subscribe` with the fixture snapshot (seq 1922) and returns the sent request and the message iterator.
    private func subscribedFeed(_ transport: FakeTransport) async throws -> (request: JSONValue, messages: AsyncThrowingStream<FeedMessage, Error>.AsyncIterator) {
        let connection = HcConnection(transport: transport)
        let feed = Task { try await EventFeed.messages(connection) }
        var sent = transport.sent.makeAsyncIterator()
        let line = try #require(await sent.next())
        let result = String(decoding: try JSONEncoder().encode(try fixture("events.subscribe")), as: UTF8.self)
        transport.push(#"{"jsonrpc":"2.0","id":\#(try requestID(line)),"result":\#(result)}"#)
        return (try JSONDecoder().decode(JSONValue.self, from: line), try await feed.value.makeAsyncIterator())
    }

    private func pushFixture(_ transport: FakeTransport, _ name: String) throws {
        transport.push(String(decoding: try JSONEncoder().encode(try fixture(name)), as: UTF8.self))
    }

    private func pushTitle(_ transport: FakeTransport, seq: UInt64, _ title: String) {
        transport.push(#"{"jsonrpc":"2.0","method":"event","params":{"data":{"title":"\#(title)"},"seq":\#(seq),"terminal":"t1","type":"title"}}"#)
    }

    @Test func subscribesWithEmptyParams() async throws {
        let (request, _) = try await subscribedFeed(FakeTransport())
        guard case .object(let fields) = request else { Issue.record("request is not an object"); return }
        #expect(fields["method"] == .string("events.subscribe"))
        #expect(fields["params"] == .object([:]))
    }

    @Test func yieldsSnapshotThenEventsAboveIt() async throws {
        let transport = FakeTransport()
        var (_, messages) = try await subscribedFeed(transport)

        guard case .snapshot(let terminals) = try await messages.next() else { Issue.record("first message is not a snapshot"); return }
        #expect(terminals.map(\.address) == ["t1"])

        pushTitle(transport, seq: 1922, "not above the snapshot")
        try pushFixture(transport, "heartbeat")
        try pushFixture(transport, "event.status")
        #expect(try await messages.next() == .event(try fixtureEvent("event.status")))
    }

    @Test func dropsEventsNotAboveMissedSnapshot() async throws {
        let transport = FakeTransport()
        var (_, messages) = try await subscribedFeed(transport)
        _ = try await messages.next()

        try pushFixture(transport, "missed")
        pushTitle(transport, seq: 1999, "old")
        pushTitle(transport, seq: 2000, "old")
        pushTitle(transport, seq: 2001, "new")

        guard case .snapshot(let terminals) = try await messages.next() else { Issue.record("missed did not yield a snapshot"); return }
        #expect(terminals.map(\.address) == ["t1"])
        #expect(try await messages.next() == .event(.title(terminal: "t1", "new")))
    }

    @Test func unknownEventTypeBecomesOther() async throws {
        let transport = FakeTransport()
        var (_, messages) = try await subscribedFeed(transport)
        _ = try await messages.next()

        transport.push(#"{"jsonrpc":"2.0","method":"event","params":{"data":{"cols":80},"seq":1930,"terminal":"t1","type":"size"}}"#)
        #expect(try await messages.next() == .event(.other(type: "size")))
    }

    @Test func throwsWhenConnectionEnds() async throws {
        let transport = FakeTransport()
        var (_, messages) = try await subscribedFeed(transport)
        _ = try await messages.next()

        transport.finish()
        await #expect(throws: HcClosed.self) { _ = try await messages.next() }
    }
}
