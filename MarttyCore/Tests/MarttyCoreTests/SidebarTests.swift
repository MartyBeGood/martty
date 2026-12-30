import Testing
@testable import MarttyCore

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

    private func sections(_ layout: Layout, _ store: TerminalStore, machines: [Machine] = [], machineHomes: [String: String] = [:]) -> [SidebarSection] {
        sidebar(layout: layout, store: store, machines: machines, home: "/Users/me", machineHomes: machineHomes, isRepoRoot: { $0 == "/src/app" })
    }

    private func groups(_ layout: Layout, _ store: TerminalStore) -> [SidebarSection] {
        sidebarGroups(layout: layout, store: store, sections: sections(layout, store))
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

    @Test func machineGroupsKeepSpaceOrderAndExcludeUnsorted() {
        let layout = layout(
            .addSpace(id: s1, machine: "devbox", tab: b1, terminal: "devbox/t1"),
            .addSpace(id: s2, machine: nil, tab: b2, terminal: "t2"),
            .addSpace(id: s3, machine: "devbox", tab: b3, terminal: "devbox/t3")
        )
        let machines = SidebarMachine.groups(in: sections(layout, store(info("t4"))))
        #expect(machines.map(\.id) == [nil, "devbox"])
        #expect(machines.map { $0.sections.compactMap(\.space) } == [[s2], [s1, s3]])
    }

    @Test func splitIconFollowsFocusedProgramEvenWhenRenamed() {
        let layout = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .split(target: "t1", axis: .horizontal, newTerminal: "t2"),
            .renameTab(b1, "web & worker")
        )
        var editor = info("t2")
        editor.foregroundName = "nvim"
        var agent = info("t1", status: "done")
        agent.status?.app = "codex"
        let snapshot = store(agent, editor)
        let row = sections(layout, snapshot)[0].rows[0]
        #expect(row.icon == .neovim)
        #expect(row.paneCount == 2)
        #expect(row.directory == nil)
        #expect(groups(layout, snapshot)[0].rows[0].icon == .openAI)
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
        #expect(result[0].rows.map(\.title) == ["/bin/sh", "/bin/sh", "/bin/sh"])
        #expect(result[0].agentCount == 4)

        let withError = sections(layout, store(info("t1", status: "error"), info("t2", status: "blocked")))
        #expect(withError[0].rows[0].status == .error)
    }

    @Test func tabRowPrefersDoneOverWorking() {
        let layout = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .split(target: "t1", axis: .horizontal, newTerminal: "t2")
        )
        let result = sections(layout, store(info("t1", status: "working"), info("t2", status: "done")))
        #expect(result[0].rows[0].status == .done)
    }

    @Test func childDoneShowsIdleAndLeavesAgents() {
        let layout = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        let store = store(info("t1", status: "done"), info("t2", parent: "t1", status: "done"))
        #expect(sections(layout, store)[0].rows.map(\.status) == [.done, .idle])
        #expect(groups(layout, store)[0].rows.map(\.kind) == [.agent(terminal: "t1")])
        #expect(isChild("t2", layout: layout, store: store))
        #expect(!isChild("t1", layout: layout, store: store))
    }

    @Test func seenDoneShowsIdle() {
        let layout = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        var done = info("t1", status: "done", labels: ["martty.seen": "3"])
        done.turn = 3
        let seen = store(done)
        #expect(sections(layout, seen)[0].rows[0].status == .idle)
        #expect(groups(layout, seen).isEmpty)

        done.labels["martty.seen"] = "2"
        let stale = store(done)
        #expect(sections(layout, stale)[0].rows[0].status == .done)
        #expect(groups(layout, stale)[0].rows.map(\.kind) == [.agent(terminal: "t1")])

        done.labels["martty.seen"] = "3"
        done.status = TerminalInfo.Status(app: nil, state: "working", msg: nil, title: nil, kind: nil)
        #expect(!done.isSeen)
    }

    @Test func childErrorShowsBlocked() {
        let layout = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        let store = store(info("t1"), info("t2", parent: "t1", status: "error"))
        #expect(sections(layout, store)[0].rows.map(\.status) == [nil, .blocked])
        #expect(groups(layout, store)[0].rows.map(\.status) == [.blocked])
    }

    @Test func unsortedChildrenNestUnderUnsortedParent() {
        let layout = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        let result = sections(layout, store(info("t1"), info("u2", parent: "u1", status: "done"), info("u1")))
        #expect(result[1].rows.map(\.kind) == [.unsorted(terminal: "u1"), .unsorted(terminal: "u2")])
        #expect(result[1].rows.map(\.depth) == [0, 1])
        #expect(result[1].rows.map(\.status) == [nil, .idle])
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
            info("t3", labels: ["martty.space": "spgone", "martty.tab": "tbgone"]),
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

    @Test func rowsShowTheirTerminalsDirectoryUnlessItIsAnAgent() {
        let layout = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .split(target: "t1", axis: .horizontal, newTerminal: "t2"),
            .addTab(space: s1, tab: b2, terminal: "t3"),
            .setPinned(tab: b1, pinned: true),
            .setPinned(tab: b2, pinned: true),
            .focusTab(b1)
        )
        var focused = info("t2", cwd: "/Users/me/src/app")
        focused.foregroundCwd = "/Users/me/src/app/lib"
        let store = store(
            info("t1"), focused, info("t3", status: "working"),
            info("t4", parent: "t2", cwd: "/Users/me"), info("t5", parent: "t2", status: "idle"), info("t6", cwd: "/var")
        )
        let rows = sections(layout, store).flatMap(\.rows)
        #expect(rows.map(\.kind) == [
            .tab(b1), .child(terminal: "t4", parentTab: b1), .child(terminal: "t5", parentTab: b1), .tab(b2), .unsorted(terminal: "t6"),
        ])
        #expect(rows.map(\.directory) == ["~/src/app/lib", "~", nil, nil, "/var"])
        let groups = groups(layout, store)
        #expect(groups[0].rows.map(\.directory) == ["~/src/app/lib", nil])
        #expect(groups[1].rows.allSatisfy { $0.directory == nil })
    }

    @Test func remoteRowsUseTheirMachinesHome() {
        let layout = layout(
            .addSpace(id: s1, machine: "devbox", tab: b1, terminal: "devbox/t1"),
            .addSpace(id: s2, machine: "test", tab: b2, terminal: "test/t1")
        )
        let store = store(info("devbox/t1", cwd: "/home/me/src"), info("test/t1", cwd: "/home/me/src"))
        let rows = sections(layout, store, machineHomes: ["devbox": "/home/me"]).flatMap(\.rows)
        #expect(rows.map(\.directory) == ["~/src", "/home/me/src"])
    }

    // MARK: Pinned

    @Test func noGroupsWhenNothingIsPinned() {
        let layout = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        #expect(groups(layout, store(info("t1"))).isEmpty)
    }

    @Test func pinnedTabsInLayoutOrderTitledSpaceAndTab() {
        let layout = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .addTab(space: s1, tab: b2, terminal: "t2"),
            .renameSpace(s1, "app"),
            .renameTab(b2, "tests"),
            .addSpace(id: s2, machine: "devbox", tab: b3, terminal: "devbox/t3"),
            .renameSpace(s2, "remote"),
            .setPinned(tab: b3, pinned: true),
            .setPinned(tab: b1, pinned: true),
            .setPinned(tab: b2, pinned: true),
            .focusTab(b2)
        )
        let store = store(info("t1", status: "blocked"), info("t2"), info("devbox/t3"))
        let result = groups(layout, store)
        #expect(result.map(\.id) == ["pinned", "agents"])
        let pinned = result[0]
        #expect(pinned.id == "pinned")
        #expect(pinned.title == "Pinned")
        #expect(pinned.space == nil)
        #expect(pinned.machine == nil)
        #expect(!pinned.isUnsorted)
        #expect(pinned.rows.map(\.id) == ["pinned:\(b1.raw)", "pinned:\(b2.raw)", "pinned:\(b3.raw)"])
        #expect(pinned.rows.map(\.kind) == [.tab(b1), .tab(b2), .tab(b3)])
        #expect(pinned.rows.map(\.title) == ["app › /bin/sh", "app › tests", "remote › /bin/sh"])
        #expect(pinned.rows.map(\.status) == [.blocked, nil, nil])
        #expect(pinned.rows.map(\.isFocused) == [false, true, false])
        #expect(pinned.rows.allSatisfy { $0.depth == 0 })
    }

    @Test func pinningLeavesSectionsAndThePaletteUnchanged() {
        let plain = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .addTab(space: s1, tab: b2, terminal: "t2"))
        var pinned = plain
        pinned.apply(.setPinned(tab: b1, pinned: true))
        let store = store(info("t1"), info("t2"))
        #expect(sections(pinned, store) == sections(plain, store))
        let keys = AppConfig.defaults.keys
        #expect(paletteItems(sections: sections(pinned, store), keys: keys) == paletteItems(sections: sections(plain, store), keys: keys))
    }

    // MARK: Agents

    private func agentsFixture() -> (Layout, TerminalStore) {
        let layout = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .split(target: "t1", axis: .horizontal, newTerminal: "t2"),
            .addTab(space: s1, tab: b2, terminal: "t3"),
            .renameSpace(s1, "app"),
            .renameTab(b2, "tests"),
            .addSpace(id: s2, machine: nil, tab: b3, terminal: "t4"),
            .renameSpace(s2, "remote")
        )
        var child = info("t5", parent: "t1", status: "blocked")
        child.title = "✳ Claude Code"
        var unsortedError = info("t7", status: "error")
        unsortedError.status = TerminalInfo.Status(app: "claude", state: "error", msg: nil, title: "Fixing", kind: nil)
        let store = store(
            info("t1", status: "done"), info("t2", status: "working"), info("t3", status: "blocked"), info("t4", status: "idle"),
            child, info("t6", status: "done"), unsortedError,
            info("t8", state: "finished", status: "blocked"), info("t9")
        )
        return (layout, store)
    }

    @Test func agentsOrderErrorBlockedDoneWorking() {
        let layout = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        let store = store(info("t1", status: "working"), info("t2", status: "done"), info("t3", status: "blocked"), info("t4", status: "error"))
        #expect(groups(layout, store)[0].rows.map(\.status) == [.error, .blocked, .done, .working])
    }

    @Test func agentsAreOrderedByStatusThenSidebarOrder() {
        let (layout, store) = agentsFixture()
        let result = groups(layout, store)
        #expect(result.map(\.id) == ["agents"])
        let agents = result[0]
        #expect(agents.title == "Agents")
        #expect(agents.space == nil)
        #expect(agents.machine == nil)
        #expect(agents.rows.map(\.kind) == ["t7", "t5", "t3", "t1", "t6", "t2"].map { .agent(terminal: $0) })
        #expect(agents.rows.map(\.id) == ["agent:t7", "agent:t5", "agent:t3", "agent:t1", "agent:t6", "agent:t2"])
        #expect(agents.rows.map(\.status) == [.error, .blocked, .blocked, .done, .done, .working])
        #expect(agents.rows.map(\.title) == ["Fixing", "Claude Code", "/bin/sh", "/bin/sh", "/bin/sh", "/bin/sh"])
        #expect(agents.rows.map(\.subtitle) == ["Unsorted", "app › /bin/sh", "app › tests", "app › /bin/sh", "Unsorted", "app › /bin/sh"])
        #expect(agents.rows.allSatisfy { $0.depth == 0 && !$0.isFocused })
        #expect(agents.agentCount == 6)
    }

    @Test func existingRowsHaveNoSubtitle() {
        let (layout, store) = agentsFixture()
        #expect(sections(layout, store).flatMap(\.rows).allSatisfy { $0.subtitle == nil })
    }

    @Test func noAgentsGroupWithoutAReportingAgent() {
        let layout = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        #expect(groups(layout, store(info("t1", status: "idle"), info("t2"), info("t3", state: "finished", status: "done"))).isEmpty)
    }

    @Test func agentsComeAfterPinnedAndRowIdsAreUnique() {
        let (unpinned, store) = agentsFixture()
        var layout = unpinned
        layout.apply(.setPinned(tab: b2, pinned: true))
        let result = groups(layout, store)
        #expect(result.map(\.id) == ["pinned", "agents"])
        let ids = (result + sections(layout, store)).flatMap { $0.rows.map(\.id) } + (result + sections(layout, store)).map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    // MARK: Viewing a Child

    @Test func viewedChildRowIsFocusedAndItsTabRowNot() {
        let viewing = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .addTab(space: s1, tab: b2, terminal: "t2"),
            .addSpace(id: s2, machine: nil, tab: b3, terminal: "t3"),
            .viewChild(terminal: "t4", tab: b1)
        )
        let store = store(info("t1"), info("t2"), info("t3"), info("t4", parent: "t1"))
        #expect(viewedChild(layout: viewing, store: store) == "t4")
        let rows = sections(viewing, store)[0].rows
        #expect(rows.map(\.kind) == [.tab(b1), .child(terminal: "t4", parentTab: b1), .tab(b2)])
        #expect(rows.map(\.isFocused) == [false, true, false])

        // In a background Space nothing is focused.
        var background = viewing
        background.apply(.focusSpace(s2))
        #expect(viewedChild(layout: background, store: store) == nil)
        #expect(sections(background, store)[0].rows.map(\.isFocused) == [false, false, false])
    }

    @Test func agentRowsOfChildrenNameTheirTab() {
        let (layout, store) = agentsFixture()
        let agents = groups(layout, store)[0].rows
        #expect(agents.map(\.childTab) == [nil, b1, nil, nil, nil, nil])
        #expect(sections(layout, store).flatMap(\.rows).allSatisfy { $0.childTab == nil })
    }

    @Test func terminalRowTitleFallsBackFromStatusTitleToAddress() {
        var named = info("t1")
        named.status = TerminalInfo.Status(app: "claude", state: "working", msg: nil, title: "✳ Fixing", kind: nil)
        named.title = "zsh"
        #expect(Naming.terminalRowTitle(named) == "Fixing")
        named.status = nil
        #expect(Naming.terminalRowTitle(named) == "zsh")
        named.title = nil
        #expect(Naming.terminalRowTitle(named) == "/bin/sh")
        named.argv = []
        #expect(Naming.terminalRowTitle(named) == "t1")
    }

    @Test func selectionFallsBackToTheSpaceSectionsFocusedRow() {
        let layout = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .addTab(space: s1, tab: b2, terminal: "t2"),
            .setPinned(tab: b2, pinned: true)
        )
        let store = store(info("t1"), info("t2"))
        let sections = sections(layout, store)
        let groups = sidebarGroups(layout: layout, store: store, sections: sections)
        #expect(sidebarSelection(chosen: nil, groups: groups, sections: sections) == "tab:\(b2.raw)")
    }

    @Test func chosenRowIsSelectedWhileItExists() {
        let layout = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .addTab(space: s1, tab: b2, terminal: "t2"),
            .setPinned(tab: b2, pinned: true)
        )
        let store = store(info("t1"), info("t2"))
        let sections = sections(layout, store)
        let groups = sidebarGroups(layout: layout, store: store, sections: sections)
        #expect(sidebarSelection(chosen: "pinned:\(b2.raw)", groups: groups, sections: sections) == "pinned:\(b2.raw)")
        #expect(sidebarSelection(chosen: "tab:gone", groups: groups, sections: sections) == "tab:\(b2.raw)")
    }

    @Test func agentRowShowsFocusWhenItsTerminalIsVisible() {
        let layout = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .setPinned(tab: b1, pinned: true)
        )
        let store = store(info("t1", status: "blocked"))
        let sections = sections(layout, store)
        let groups = sidebarGroups(layout: layout, store: store, sections: sections)
        let agent = groups[1].rows[0]
        #expect(agent.id == "agent:t1")
        #expect(agent.showsFocus(visibleTerminal: "t1"))
        #expect(!agent.showsFocus(visibleTerminal: "t2"))
        for row in [groups[0].rows[0], sections[0].rows[0]] {
            #expect(row.showsFocus(visibleTerminal: "t1"))
            #expect(row.showsFocus(visibleTerminal: "t2"))
        }
    }

    @Test func unsortedTerminalNamesUnsortedAndUnsortedAgentRows() {
        let layout = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        let store = store(info("t1", status: "working"), info("t9", status: "working"))
        let sections = sections(layout, store)
        let agents = sidebarGroups(layout: layout, store: store, sections: sections)[0].rows
        let unsorted = sections[1].rows[0]
        #expect(unsorted.id == "unsorted:t9")
        #expect(unsorted.unsortedTerminal(in: sections) == "t9")
        #expect(agents.first { $0.id == "agent:t9" }?.unsortedTerminal(in: sections) == "t9")
        #expect(agents.first { $0.id == "agent:t1" }?.unsortedTerminal(in: sections) == nil)
        #expect(sections[0].rows[0].unsortedTerminal(in: sections) == nil)
    }
}
