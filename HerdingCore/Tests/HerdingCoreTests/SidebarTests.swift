import Testing
@testable import HerdingCore

struct SidebarTests {
    private func info(_ address: String, parent: String? = nil, state: String = "live", status: String? = nil, labels: [String: String] = [:], cwd: String = "/tmp") -> TerminalInfo {
        var info = terminal(address, state: state, status: status)
        info.parent = parent
        info.labels = labels
        info.cwd = cwd
        return info
    }

    private func store(_ terminals: TerminalInfo...) -> TerminalStore {
        var store = TerminalStore()
        _ = store.apply(.snapshot(terminals))
        return store
    }

    private func sections(_ layout: Layout, _ store: TerminalStore, machines: [Machine] = []) -> [SidebarSection] {
        sidebar(layout: layout, store: store, machines: machines, home: "/Users/me", isRepoRoot: { $0 == "/src/app" })
    }

    @Test func oneSectionPerSpaceInLayoutOrder() {
        let layout = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .addSpace(id: s2, machine: nil, tab: b2, terminal: "t2"),
            .renameSpace(s2, "second")
        )
        let result = sections(layout, store(info("t1", cwd: "/src/app/lib"), info("t2")))
        #expect(result.map(\.title) == ["app", "second"])
        #expect(result.map(\.space) == [s1, s2])
        #expect(result.allSatisfy { !$0.isUnsorted && !$0.isDisconnected })
        #expect(result[1].rows.map(\.kind) == [.tab(b2)])
        #expect(result[1].rows[0].isFocused)
        #expect(!result[0].rows[0].isFocused)
    }

    @Test func tabRowsCarryTheMostUrgentStatus() {
        let layout = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .split(target: "t1", axis: .horizontal, newTerminal: "t2"),
            .split(target: "t2", axis: .vertical, newTerminal: "t3"),
            .addTab(space: s1, tab: b2, terminal: "t4"),
            .addTab(space: s1, tab: b3, terminal: "t5")
        )
        let result = sections(layout, store(
            info("t1", status: "done"), info("t2", status: "blocked"), info("t3", status: "working"),
            info("t4", status: "idle"), info("t5")
        ))
        #expect(result[0].rows.map(\.status) == [.blocked, .idle, nil])
        #expect(result[0].rows.map(\.title) == ["1", "2", "3"])
        #expect(result[0].agentCount == 4)

        let withError = sections(layout, store(info("t1", status: "error"), info("t2", status: "blocked")))
        #expect(withError[0].rows[0].status == .error)
    }

    @Test func unplacedDescendantsNestUnderTheirAncestorsTab() {
        let layout = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .addTab(space: s1, tab: b2, terminal: "t2")
        )
        let store = store(
            info("t1"), info("t2"),
            info("t3", parent: "t1", status: "working"),
            info("t4", parent: "t3"),
            info("t5", parent: "t2")
        )
        let rows = sections(layout, store)[0].rows
        #expect(rows.map(\.kind) == [
            .tab(b1), .child(terminal: "t3", parentTab: b1), .child(terminal: "t4", parentTab: b1),
            .tab(b2), .child(terminal: "t5", parentTab: b2),
        ])
        #expect(rows.map(\.depth) == [0, 1, 2, 0, 1])
        #expect(rows[1].status == .working)
        #expect(placedAncestorTab(of: "t4", layout: layout, store: store) == b1)
        #expect(placedAncestorTab(of: "t1", layout: layout, store: store) == nil)
    }

    @Test func liveTerminalsWithoutPlacedAncestorAreUnsorted() {
        let layout = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        let result = sections(layout, store(
            info("t1"),
            info("t2"),
            info("t3", labels: ["hg.space": "spgone", "hg.tab": "tbgone"]),
            info("t4", labels: ["herdr.space": "x"]),
            info("t5", parent: "t9")
        ))
        #expect(result.count == 2)
        let unsorted = result[1]
        #expect(unsorted.isUnsorted)
        #expect(unsorted.space == nil)
        #expect(unsorted.title == "Unsorted")
        #expect(unsorted.rows.map(\.kind) == [.unsorted(terminal: "t2"), .unsorted(terminal: "t3"), .unsorted(terminal: "t4"), .unsorted(terminal: "t5")])
    }

    @Test func terminalRowsDropTheTitlesStatusGlyph() {
        var agent = info("t2")
        agent.title = "✳ Claude Code"
        let result = sections(Layout(), store(agent))
        #expect(result[0].rows.map(\.title) == ["Claude Code"])
    }

    @Test func noUnsortedSectionWhenEverythingIsPlaced() {
        let layout = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        #expect(sections(layout, store(info("t1"))).count == 1)
    }

    @Test func finishedTerminalsNeverAppear() {
        let layout = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        let result = sections(layout, store(info("t1"), info("t2", parent: "t1", state: "finished"), info("t3", state: "finished")))
        #expect(result.count == 1)
        #expect(result[0].rows.map(\.kind) == [.tab(b1)])
    }

    @Test func spaceOnDisconnectedMachineIsMarked() {
        let layout = layout(
            .addSpace(id: s1, machine: "devbox", tab: b1, terminal: "devbox/t1"),
            .addSpace(id: s2, machine: "test", tab: b2, terminal: "test/t1"),
            .addSpace(id: s3, machine: "gone", tab: b3, terminal: "gone/t1")
        )
        let machines = [Machine(name: "devbox", state: "connected"), Machine(name: "test", state: "unreachable")]
        let result = sections(layout, store(), machines: machines)
        #expect(result.map(\.isDisconnected) == [false, true, true])
        #expect(result.map(\.machine) == ["devbox", "test", "gone"])
    }
}
