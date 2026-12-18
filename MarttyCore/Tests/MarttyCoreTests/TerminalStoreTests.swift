import Foundation
import Testing
@testable import MarttyCore

/// A fixture file's JSON. Fixtures were captured with `hc connect` from `hgtest` terminals (addresses renamed to `t1`, hosts redacted); `missed`, `lost` and `restarted` are derived from `hc schema`.
func fixture(_ name: String) throws -> JSONValue {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url))
}

/// The `HcEvent` in a fixture's `event` notification.
func fixtureEvent(_ name: String) throws -> HcEvent {
    struct Params: Decodable { let type: String; let terminal: String?; let data: JSONValue }
    guard case .object(let notification) = try fixture(name), let params = notification["params"] else {
        throw CocoaError(.coderReadCorrupt)
    }
    let decoded = try params.decode(Params.self)
    return try HcEvent.decode(type: decoded.type, terminal: decoded.terminal, data: decoded.data)
}

func terminal(_ address: String, state: String = "live", status: String? = nil) -> TerminalInfo {
    TerminalInfo(
        address: address, argv: ["/bin/sh"], cwd: "/tmp", state: state,
        status: status.map { TerminalInfo.Status(app: "hgtest", state: $0, msg: nil, title: nil, kind: nil) },
        title: "", labels: [:], parent: nil, foregroundCwd: nil
    )
}

struct TerminalDecodingTests {
    @Test func decodesTerminalList() throws {
        struct ListResult: Decodable { let terminals: [TerminalInfo]; let machines: [Machine] }
        let list = try fixture("terminal.list").decode(ListResult.self)

        #expect(list.terminals.map(\.address) == ["t1", "devbox/t1"])
        let local = list.terminals[0]
        #expect(local.machine == nil)
        #expect(local.argv == ["/bin/sh"])
        #expect(local.cwd == "/tmp")
        #expect(local.state == "live")
        #expect(local.status == nil)
        #expect(local.labels == ["hgtest": "1"])
        #expect(local.parent == nil)
        #expect(local.foregroundCwd == "/private/tmp")
        #expect(local.pid == 46595)
        #expect(local.foregroundPid == 46595)
        #expect(local.foregroundName == "bash")
        #expect(!local.dieWithParent)

        let remote = list.terminals[1]
        #expect(remote.machine == "devbox")
        #expect(remote.status == TerminalInfo.Status(app: "claude", state: "working", msg: "editing", title: "fix bug", kind: nil))
        #expect(remote.title == "fix bug")
        #expect(remote.foregroundCwd == nil)
        #expect(remote.foregroundPid == nil)

        #expect(list.machines == [Machine(name: "devbox", state: "connected"), Machine(name: "test", state: "unreachable")])
    }

    @Test func decodesSubscribeSnapshot() throws {
        struct Snapshot: Decodable { let seq: UInt64; let terminals: [TerminalInfo] }
        let snapshot = try fixture("events.subscribe").decode(Snapshot.self)
        #expect(snapshot.seq == 1922)
        #expect(snapshot.terminals.map(\.address) == ["t1"])
    }

    @Test func eachEventDecodesFromItsFixture() throws {
        guard case .created(let created) = try fixtureEvent("event.created") else {
            Issue.record("created did not decode as .created")
            return
        }
        #expect(created.address == "t1")
        #expect(created.state == "live")
        #expect(created.labels == ["hgtest": "1"])

        #expect(try fixtureEvent("event.foreground") == .foreground(terminal: "t1", pid: 45895, name: "bash", cwd: "/usr"))
        #expect(try fixtureEvent("event.status") == .status(terminal: "t1", TerminalInfo.Status(app: "hgtest", state: "done", msg: nil, title: nil, kind: nil)))
        #expect(try fixtureEvent("event.turn") == .turn(terminal: "t1", 1))
        #expect(try fixtureEvent("event.title") == .title(terminal: "t1", "hg-title"))
        #expect(try fixtureEvent("event.labels") == .labels(terminal: "t1", ["extra": "yes", "hgtest": "1"]))
        #expect(try fixtureEvent("event.finished") == .finished(terminal: "t1"))
        #expect(try fixtureEvent("event.removed") == .removed(terminal: "t1"))
        #expect(try fixtureEvent("event.lost") == .lost(terminal: "t1"))
        #expect(try fixtureEvent("event.restarted") == .restarted(terminal: "t1"))
    }

    @Test func nullsClear() throws {
        #expect(try HcEvent.decode(type: "status", terminal: "t1", data: .object(["status": .null])) == .status(terminal: "t1", nil))
        #expect(try HcEvent.decode(type: "title", terminal: "t1", data: .object(["title": .null])) == .title(terminal: "t1", nil))
        #expect(try HcEvent.decode(type: "foreground", terminal: "t1", data: .null) == .foreground(terminal: "t1", pid: nil, name: nil, cwd: nil))
    }

    @Test func unknownTypeBecomesOther() throws {
        #expect(try HcEvent.decode(type: "size", terminal: "t1", data: .object(["cols": .number(80)])) == .other(type: "size"))
    }

    @Test func terminalEventWithoutAddressThrows() {
        #expect(throws: (any Error).self) { try HcEvent.decode(type: "finished", terminal: nil, data: .object([:])) }
    }
}

struct TerminalStoreTests {
    private func store(_ terminals: TerminalInfo...) -> TerminalStore {
        var store = TerminalStore()
        _ = store.apply(.snapshot(terminals))
        return store
    }

    @Test func createdAdds() throws {
        var store = TerminalStore()
        let event = try fixtureEvent("event.created")
        #expect(store.apply(.event(event)) == [.added("t1")])
        #expect(store.terminals["t1"]?.state == "live")
    }

    @Test func statusReportsFromAndTo() throws {
        var store = store(terminal("t1", status: "working"))
        let event = try fixtureEvent("event.status")
        #expect(store.apply(.event(event)) == [.statusChanged("t1", from: "working", to: "done")])
        #expect(store.terminals["t1"]?.status?.app == "hgtest")
    }

    @Test func statusWithSameStateIsAnUpdate() {
        var store = store(terminal("t1", status: "working"))
        let working = TerminalInfo.Status(app: "hgtest", state: "working", msg: "step 2", title: nil, kind: nil)
        #expect(store.apply(.event(.status(terminal: "t1", working))) == [.updated("t1")])
        #expect(store.terminals["t1"]?.status?.msg == "step 2")
    }

    @Test func turnDecodesAndAdvancesWhenLeavingWorking() throws {
        struct ListResult: Decodable { let terminals: [TerminalInfo] }
        #expect(try fixture("terminal.list").decode(ListResult.self).terminals.map(\.turn) == [0, 0])
        let decoded = try JSONDecoder().decode(TerminalInfo.self, from: Data(#"{"address":"t1","argv":[],"state":"live","turn":4}"#.utf8))
        #expect(decoded.turn == 4)

        var store = store(terminal("t1", status: "working"))
        let done = TerminalInfo.Status(app: "hgtest", state: "done", msg: nil, title: nil, kind: nil)
        _ = store.apply(.event(.status(terminal: "t1", done)))
        #expect(store.terminals["t1"]?.turn == 1)
        // Leaving a state other than working doesn't advance it.
        let idle = TerminalInfo.Status(app: "hgtest", state: "idle", msg: nil, title: nil, kind: nil)
        _ = store.apply(.event(.status(terminal: "t1", idle)))
        #expect(store.terminals["t1"]?.turn == 1)
        // hc's own turn event overwrites the mirrored value.
        #expect(store.apply(.event(try fixtureEvent("event.turn"))) == [.updated("t1")])
        #expect(store.terminals["t1"]?.turn == 1)
        #expect(store.apply(.event(.turn(terminal: "t1", 7))) == [.updated("t1")])
        #expect(store.terminals["t1"]?.turn == 7)
    }

    @Test func snapshotOverwritesMirroredTurn() {
        var store = store(terminal("t1", status: "working"))
        _ = store.apply(.event(.status(terminal: "t1", TerminalInfo.Status(app: nil, state: "done", msg: nil, title: nil, kind: nil))))
        var fresh = terminal("t1", status: "done")
        fresh.turn = 5
        _ = store.apply(.snapshot([fresh]))
        #expect(store.terminals["t1"]?.turn == 5)
    }

    @Test func foregroundUpdatesForegroundCwd() throws {
        var store = store(terminal("t1"))
        #expect(store.apply(.event(try fixtureEvent("event.foreground"))) == [.updated("t1")])
        #expect(store.terminals["t1"]?.foregroundCwd == "/usr")
        #expect(store.terminals["t1"]?.foregroundPid == 45895)
        #expect(store.terminals["t1"]?.foregroundName == "bash")
    }

    @Test func titleNullClears() throws {
        var store = store(terminal("t1"))
        _ = store.apply(.event(try fixtureEvent("event.title")))
        #expect(store.terminals["t1"]?.title == "hg-title")
        #expect(store.apply(.event(.title(terminal: "t1", nil))) == [.updated("t1")])
        #expect(store.terminals["t1"]?.title == nil)
    }

    @Test func labelsReplace() throws {
        var store = store(terminal("t1"))
        #expect(store.apply(.event(try fixtureEvent("event.labels"))) == [.updated("t1")])
        #expect(store.terminals["t1"]?.labels == ["extra": "yes", "hgtest": "1"])
    }

    @Test func finishedSetsState() throws {
        var store = store(terminal("t1"))
        #expect(store.apply(.event(try fixtureEvent("event.finished"))) == [.finished("t1")])
        #expect(store.terminals["t1"]?.state == "finished")
    }

    @Test func removedDeletes() throws {
        var store = store(terminal("t1", state: "finished"))
        #expect(store.apply(.event(try fixtureEvent("event.removed"))) == [.removed("t1")])
        #expect(store.terminals["t1"] == nil)
    }

    @Test func lostAndRestartedAreReported() throws {
        var store = store(terminal("t1"))
        #expect(store.apply(.event(try fixtureEvent("event.lost"))) == [.lost("t1")])
        #expect(store.apply(.event(try fixtureEvent("event.restarted"))) == [.restarted("t1")])
        #expect(store.terminals["t1"] == terminal("t1"))
    }

    @Test func restartedClearsPidsAndName() throws {
        var info = terminal("t1")
        info.pid = 10
        info.foregroundPid = 10
        info.foregroundName = "bash"
        var store = store(info)
        _ = store.apply(.event(try fixtureEvent("event.restarted")))
        #expect(store.terminals["t1"]?.pid == nil)
        #expect(store.terminals["t1"]?.foregroundPid == nil)
        #expect(store.terminals["t1"]?.foregroundName == nil)
    }

    @Test func snapshotReplacesEverything() {
        var store = store(terminal("t1"), terminal("t2"))
        #expect(store.apply(.snapshot([terminal("t3")])) == [.resynced])
        #expect(store.terminals == ["t3": terminal("t3")])
    }

    @Test func eventForUnknownAddressIsIgnored() throws {
        var store = store(terminal("t2"))
        for name in ["event.foreground", "event.status", "event.turn", "event.title", "event.labels", "event.finished", "event.removed", "event.lost", "event.restarted"] {
            #expect(store.apply(.event(try fixtureEvent(name))) == [], "\(name)")
        }
        #expect(store.terminals == ["t2": terminal("t2")])
    }

    @Test func otherEventChangesNothing() {
        var store = store(terminal("t1"))
        #expect(store.apply(.event(.other(type: "size"))) == [])
        #expect(store.terminals == ["t1": terminal("t1")])
    }
}
