import Foundation
import Testing
@testable import HerdingCore

struct HcConnectionTests {
    struct Echo: Decodable, Equatable, Sendable { let value: String }

    @Test func callMatchesResponseById() async throws {
        let transport = FakeTransport()
        let connection = HcConnection(transport: transport)
        let first = Task { () async throws -> Echo in try await connection.call("test.first", ["n": 1]) }
        let second = Task { () async throws -> Echo in try await connection.call("test.second", ["n": 2]) }

        var sent = transport.sent.makeAsyncIterator()
        let ids = [try requestID(try #require(await sent.next())), try requestID(try #require(await sent.next()))]
        // Reverse order: the second request's response arrives first.
        for id in ids.reversed() {
            transport.push(#"{"jsonrpc":"2.0","id":\#(id),"result":{"value":"r\#(id)"}}"#)
        }

        let results = [try await first.value, try await second.value]
        #expect(Set(results.map(\.value)) == Set(ids.map { "r\($0)" }))
        #expect(results[0] != results[1])
    }

    @Test func callSendsJsonRpcRequestLine() async throws {
        let transport = FakeTransport()
        let connection = HcConnection(transport: transport)
        let reply = Task { () async throws -> JSONValue in try await connection.call("hello", [String: String]()) }
        var sent = transport.sent.makeAsyncIterator()
        let line = try #require(await sent.next())
        let request = try JSONDecoder().decode(JSONValue.self, from: line)
        let id = try requestID(line)
        #expect(request == .object(["jsonrpc": .string("2.0"), "id": .number(Decimal(id)), "method": .string("hello"), "params": .object([:])]))
        #expect(!line.contains(0x0A))
        transport.push(#"{"jsonrpc":"2.0","id":\#(id),"result":null}"#)
        #expect(try await reply.value == .null)
    }

    @Test func callThrowsHcErrorWithKind() async throws {
        let transport = FakeTransport()
        let connection = HcConnection(transport: transport)
        let reply = Task { () async throws -> Echo in try await connection.call("terminal.get", ["terminal": "t99"]) }
        var sent = transport.sent.makeAsyncIterator()
        let id = try requestID(try #require(await sent.next()))
        transport.push(#"{"id":\#(id),"error":{"code":-32000,"message":"not_found","data":{"kind":"not_found"}}}"#)
        await #expect(throws: HcError(code: -32000, kind: "not_found", message: "not_found")) {
            try await reply.value
        }
    }

    @Test func notificationsAreDelivered() async throws {
        let transport = FakeTransport()
        let connection = HcConnection(transport: transport)
        transport.push(#"{"jsonrpc":"2.0","method":"event","params":{"type":"finished","terminal":"t6","seq":5,"data":{"exit_code":0}}}"#)
        var notifications = connection.notifications.makeAsyncIterator()
        let notification = try #require(await notifications.next())
        #expect(notification == HcNotification(method: "event", params: .object([
            "type": .string("finished"),
            "terminal": .string("t6"),
            "seq": .number(5),
            "data": .object(["exit_code": .number(0)]),
        ])))
    }

    @Test func otherNotificationsAreDelivered() async throws {
        let transport = FakeTransport()
        let connection = HcConnection(transport: transport)
        transport.push(#"{"jsonrpc":"2.0","method":"heartbeat","params":{"seq":1919}}"#)
        var notifications = connection.notifications.makeAsyncIterator()
        #expect(await notifications.next() == HcNotification(method: "heartbeat", params: .object(["seq": .number(1919)])))
    }

    @Test func transportEndFailsPendingCalls() async throws {
        let transport = FakeTransport()
        let connection = HcConnection(transport: transport)
        let reply = Task { () async throws -> Echo in try await connection.call("test.pending", ["n": 1]) }
        var sent = transport.sent.makeAsyncIterator()
        _ = await sent.next()
        transport.finish()
        await #expect(throws: HcClosed.self) { try await reply.value }
        await #expect(throws: HcClosed.self) {
            let _: Echo = try await connection.call("test.later", ["n": 2])
        }
    }

    @Test func malformedLineIsSkipped() async throws {
        let transport = FakeTransport()
        let connection = HcConnection(transport: transport)
        let reply = Task { () async throws -> Echo in try await connection.call("test.echo", ["n": 1]) }
        var sent = transport.sent.makeAsyncIterator()
        let id = try requestID(try #require(await sent.next()))
        transport.push("this is not json")
        transport.push(#"{"jsonrpc":"2.0","id":\#(id),"result":{"value":"ok"}}"#)
        #expect(try await reply.value == Echo(value: "ok"))
    }

    @Test func notificationsFinishWhenTransportEnds() async throws {
        let transport = FakeTransport()
        let connection = HcConnection(transport: transport)
        transport.finish()
        var notifications = connection.notifications.makeAsyncIterator()
        #expect(await notifications.next() == nil)
    }

    @Test func closeClosesTransportAndFailsLaterCalls() async throws {
        let transport = FakeTransport()
        let connection = HcConnection(transport: transport)
        await connection.close()
        await #expect(throws: HcClosed.self) {
            let _: Echo = try await connection.call("test.after", ["n": 1])
        }
    }
}

struct JSONValueTests {
    @Test func roundTripsEveryKind() throws {
        let json = #"{"a":null,"b":true,"c":1.5,"d":"x","e":[1,"y"],"f":{"g":false}}"#
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        #expect(value == .object([
            "a": .null, "b": .bool(true), "c": .number(Decimal(string: "1.5")!), "d": .string("x"),
            "e": .array([.number(1), .string("y")]), "f": .object(["g": .bool(false)]),
        ]))
        let again = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
        #expect(again == value)
    }

    @Test func decodesLargeUInt64Exactly() throws {
        struct Seq: Decodable { let seq: UInt64 }
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"seq":18446744073709551615}"#.utf8))
        #expect(try value.decode(Seq.self).seq == UInt64.max)
    }
}
