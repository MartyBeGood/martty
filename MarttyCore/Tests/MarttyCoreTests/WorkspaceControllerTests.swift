import Foundation
import Testing
@testable import MarttyCore

/// A controller running against a fake session; `start` hands it one pair and its first snapshot.
@MainActor
final class Harness {
    let api = FakeHcAPI()
    let session = FakeSession()
    let controller: WorkspaceController
    var feed: AsyncThrowingStream<FeedMessage, Error>.Continuation?
    private var task: Task<Void, Never>?
    var statusChanges: [(String, String?, String?)] = []

    init(config: AppConfig = .defaults) {
        controller = WorkspaceController(session: session, config: config, home: "/Users/me", isRepoRoot: { _ in false })
        controller.onStatusChange = { [unowned self] info, from in statusChanges.append((info.address, from, info.status?.state)) }
    }

    /// Writes `doc`, sets the Machines and what `terminal.list` returns (default: the snapshot), connects and sends `snapshot`; returns once the snapshot is applied.
    func start(doc: Layout? = nil, machines: [Machine] = [], snapshot: [TerminalInfo], listed: [TerminalInfo]? = nil) async throws {
        if let doc { try await api.writeBehindTheBack(doc) }
        await api.set(machines: machines)
        await api.set(listed: listed ?? snapshot)
        feed = await session.push(api)
        task = Task { await controller.run() }
        feed?.yield(.snapshot(snapshot))
        let addresses = Set(snapshot.map(\.address))
        #expect(await eventually { Set(controller.store.terminals.keys) == addresses && controller.machines == machines })
        await settle()
    }

    func send(_ event: HcEvent) async {
        feed?.yield(.event(event))
        await settle()
    }

    /// Lets the feed and pending saves run.
    func settle() async {
        for _ in 0..<20 { await Task.yield() }
        await controller.waitUntilSaved()
    }

    func stop() {
        task?.cancel()
    }

    var saved: Layout? {
        get async throws { try await api.savedLayout }
    }
}

/// A shell at its prompt.
func idle(_ address: String, parent: String? = nil) -> TerminalInfo {
    busyShell(address, name: "zsh", parent: parent)
}

/// A terminal whose own process is the foreground one, named `name`.
func busyShell(_ address: String, name: String, parent: String? = nil) -> TerminalInfo {
    var info = live(address, parent: parent)
    info.pid = 10
    info.foregroundPid = 10
    info.foregroundName = name
    return info
}

func live(_ address: String, cwd: String = "/tmp", foreground: String? = nil, parent: String? = nil, status: String? = nil) -> TerminalInfo {
    var info = terminal(address, status: status)
    info.cwd = cwd
    info.foregroundCwd = foreground
    info.parent = parent
    return info
}

@MainActor
struct WorkspaceControllerTests {
    // MARK: Each pair: load, snapshot, machines, prune

    @Test func startLoadsTheDocAndPrunesGoneTerminals() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .split(target: "t1", axis: .horizontal, newTerminal: "t2"))
        try await harness.start(doc: doc, snapshot: [live("t1")])

        #expect(harness.controller.layout.allTerminals == ["t1"])
        #expect(try await harness.saved?.allTerminals == ["t1"])
    }

    @Test func startKeepsPanesOnDisconnectedMachine() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .addSpace(id: s2, machine: "devbox", tab: b2, terminal: "devbox/t1"))
        try await harness.start(doc: doc, machines: [Machine(name: "devbox", state: "unreachable")], snapshot: [live("t1")])

        #expect(harness.controller.layout.allTerminals == ["t1", "devbox/t1"])
        #expect(harness.controller.sidebarSections[1].isDisconnected)
    }

    @Test func pruneAfterMachineConnects() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(
            .addSpace(id: s1, machine: "devbox", tab: b1, terminal: "devbox/t1"),
            .split(target: "devbox/t1", axis: .horizontal, newTerminal: "devbox/t2")
        )
        try await harness.start(doc: doc, machines: [Machine(name: "devbox", state: "connecting")], snapshot: [live("devbox/t1")])
        #expect(harness.controller.layout.allTerminals == ["devbox/t1", "devbox/t2"])

        await harness.api.set(machines: [Machine(name: "devbox", state: "connected")])
        await harness.controller.refreshMachines()
        await harness.settle()
        #expect(harness.controller.layout.allTerminals == ["devbox/t1"])
    }

    @Test func connectedMachinesHomesShortenTheirRowDirectories() async throws {
        let harness = Harness()
        defer { harness.stop() }
        await harness.api.set(exec: WorkspaceController.homeCommand, ExecOutput(code: 0, stdout: Data("/home/me".utf8)))
        let doc = layout(
            .addSpace(id: s1, machine: "devbox", tab: b1, terminal: "devbox/t1"),
            .addSpace(id: s2, machine: "test", tab: b2, terminal: "test/t1")
        )
        try await harness.start(
            doc: doc, machines: [Machine(name: "devbox", state: "connected"), Machine(name: "test", state: "connecting")],
            snapshot: [live("devbox/t1", cwd: "/home/me/src"), live("test/t1", cwd: "/home/me/src")]
        )
        let directories = { harness.controller.sidebarSections.flatMap(\.rows).map(\.directory) }
        #expect(await eventually { directories() == ["~/src", "/home/me/src"] })
        #expect(await harness.api.execCalls.map(\.on) == ["devbox"])

        await harness.api.set(machines: [Machine(name: "devbox", state: "connected"), Machine(name: "test", state: "connected")])
        await harness.controller.refreshMachines()
        #expect(await eventually { directories() == ["~/src", "~/src"] })
        #expect(await harness.api.execCalls.map(\.on) == ["devbox", "test"])
    }

    @Test func aSlowHomeLookupBlocksNothingAndIsNotRepeated() async throws {
        let harness = Harness()
        defer { harness.stop() }
        await harness.api.set(held: true)
        await harness.api.set(exec: WorkspaceController.homeCommand, ExecOutput(code: 0, stdout: Data("/home/me/".utf8)))
        let doc = layout(.addSpace(id: s1, machine: "devbox", tab: b1, terminal: "devbox/t1"))
        try await harness.start(doc: doc, machines: [Machine(name: "devbox", state: "connected")], snapshot: [live("devbox/t1", cwd: "/home/me/src")])

        await harness.send(.foreground(terminal: "devbox/t1", pid: 12, name: "nvim", cwd: "/home/me/src/app"))
        #expect(harness.controller.store.terminals["devbox/t1"]?.foregroundName == "nvim")
        await harness.controller.refreshMachines()
        #expect(await harness.api.execCalls.count == 1)

        await harness.api.set(held: false)
        #expect(await eventually { harness.controller.machineHomes == ["devbox": "/home/me"] })
        #expect(harness.controller.sidebarSections[0].rows[0].directory == "~/src/app")
    }

    @Test func aDisconnectedMachinesHomeIsForgotten() async throws {
        let harness = Harness()
        defer { harness.stop() }
        await harness.api.set(exec: WorkspaceController.homeCommand, ExecOutput(code: 0, stdout: Data("/home/me".utf8)))
        try await harness.start(machines: [Machine(name: "devbox", state: "connected")], snapshot: [])
        #expect(await eventually { harness.controller.machineHomes == ["devbox": "/home/me"] })

        await harness.api.set(machines: [Machine(name: "devbox", state: "unreachable")])
        await harness.controller.refreshMachines()
        #expect(harness.controller.machineHomes.isEmpty)
    }

    @Test func aRootHomeIsNotUsed() async throws {
        let harness = Harness()
        defer { harness.stop() }
        await harness.api.set(exec: WorkspaceController.homeCommand, ExecOutput(code: 0, stdout: Data("/".utf8)))
        try await harness.start(machines: [Machine(name: "devbox", state: "connected")], snapshot: [])
        #expect(await eventually { await harness.api.execCalls.count == 1 })
        await harness.settle()
        #expect(harness.controller.machineHomes.isEmpty)
    }

    @Test func reconnectPruneTrustsTerminalListOverTheStore() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(
            .addSpace(id: s1, machine: "devbox", tab: b1, terminal: "devbox/t1"),
            .split(target: "devbox/t1", axis: .horizontal, newTerminal: "devbox/t2")
        )
        try await harness.start(doc: doc, machines: [Machine(name: "devbox", state: "connecting")], snapshot: [])

        // The feed hasn't delivered devbox's terminals yet, but terminal.list has devbox/t1.
        await harness.api.set(listed: [live("devbox/t1")])
        await harness.api.set(machines: [Machine(name: "devbox", state: "connected")])
        await harness.controller.refreshMachines()
        await harness.settle()
        #expect(harness.controller.layout.allTerminals == ["devbox/t1"])
        #expect(harness.controller.store.terminals["devbox/t1"] == nil)
    }

    @Test func startPruneTrustsTerminalListForConnectedMachines() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .addSpace(id: s2, machine: "devbox", tab: b2, terminal: "devbox/t1"))
        try await harness.start(doc: doc, machines: [Machine(name: "devbox", state: "connected")], snapshot: [live("t1")], listed: [live("t1"), live("devbox/t1")])
        #expect(harness.controller.layout.allTerminals == ["t1", "devbox/t1"])
    }

    @Test func failedTerminalListSkipsThePrune() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .split(target: "t1", axis: .horizontal, newTerminal: "t2"))
        await harness.api.set(listError: HcClosed())
        try await harness.start(doc: doc, snapshot: [live("t1")])
        #expect(harness.controller.layout.allTerminals == ["t1", "t2"])
    }

    @Test func sessionRestartReloadsTheDoc() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(snapshot: [])
        try await harness.api.writeBehindTheBack(layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1")))
        await harness.api.set(listed: [live("t1")])

        let second = await harness.session.push(harness.api)
        harness.feed?.finish(throwing: HcClosed())
        second.yield(.snapshot([live("t1")]))
        #expect(await eventually { harness.controller.layout.allTerminals == ["t1"] })
    }

    // MARK: Mutations

    @Test func newSpaceRunsWithLabelsAndAddsAFocusedSpace() async throws {
        var config = AppConfig.defaults
        config.newTabCommand = ["claude"]
        let harness = Harness(config: config)
        defer { harness.stop() }
        try await harness.start(snapshot: [])

        await harness.controller.newSpace(on: "devbox")
        await harness.settle()

        let space = try #require(harness.controller.layout.spaces.first)
        #expect(space.machine == "devbox")
        #expect(harness.controller.layout.focusedSpace == space.id)
        #expect(space.tabs[0].root == .pane(terminal: "devbox/t10"))
        #expect(await harness.api.runs == [.init(on: "devbox", argv: ["claude"], cwd: nil, labels: ["martty.space": space.id.raw, "martty.tab": space.tabs[0].id.raw])])
        #expect(try await harness.saved == harness.controller.layout)
    }

    @Test func newTabStartsInTheFocusedPanesCwd() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1")), snapshot: [live("t1", cwd: "/tmp", foreground: "/src/app")])

        await harness.controller.newTab(in: s1)
        await harness.settle()

        #expect(await harness.api.runs.first?.cwd == "/src/app")
        #expect(harness.controller.layout.spaces[0].tabs.count == 2)
        #expect(harness.controller.layout.focusedTab?.root == .pane(terminal: "t10"))
    }

    @Test func newSpaceOnAnotherMachineGetsNoCwd() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1")), snapshot: [live("t1", cwd: "/src")])

        await harness.controller.newSpace(on: "devbox")
        harness.controller.focus(terminal: "t1")
        await harness.controller.newSpace(on: nil)
        #expect(await harness.api.runs.map(\.cwd) == [nil, "/src"])
    }

    @Test func splitPlacesTheNewTerminalBesideTheFocusedPane() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1")), snapshot: [live("t1", cwd: "/src")])

        await harness.controller.perform(.splitDown)
        await harness.settle()

        #expect(harness.controller.layout.focusedTab?.root == .split(axis: .vertical, ratio: 0.5, first: .pane(terminal: "t1"), second: .pane(terminal: "t10")))
        #expect(await harness.api.runs == [.init(on: nil, argv: [], cwd: "/src", labels: ["martty.space": s1.raw, "martty.tab": b1.raw])])
    }

    @Test func failedRunSetsProblemAndChangesNothing() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        try await harness.start(doc: doc, snapshot: [live("t1")])
        await harness.api.set(runError: HcError(code: -32000, kind: "spawn_failed", message: "spawn_failed"))

        await harness.controller.perform(.splitRight)
        await harness.controller.perform(.newTab)
        await harness.controller.newSpace(on: nil)
        await harness.settle()

        #expect(harness.controller.problem != nil)
        #expect(harness.controller.layout == doc)
        #expect(await harness.api.runs.isEmpty)
    }

    @Test func dismissProblemClearsIt() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1")), snapshot: [live("t1")])
        await harness.api.set(runError: HcError(code: -32000, kind: "spawn_failed", message: "spawn_failed"))
        await harness.controller.perform(.newTab)
        #expect(harness.controller.problem != nil)

        harness.controller.dismissProblem()
        #expect(harness.controller.problem == nil)
    }

    @Test func nextSuccessfulRequestClearsARequestProblem() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1")), snapshot: [live("t1")])
        await harness.api.set(runError: HcError(code: -32000, kind: "spawn_failed", message: "spawn_failed"))
        await harness.controller.perform(.newTab)
        #expect(harness.controller.problem != nil)

        await harness.api.set(runError: nil)
        await harness.controller.perform(.newTab)
        #expect(harness.controller.problem == nil)
    }

    @Test func layoutProblemClearsWhenALaterSaveSucceeds() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1")), snapshot: [live("t1")])
        await harness.api.set(docSetError: HcClosed())
        await harness.controller.rename(tab: b1, to: "a")
        await harness.settle()
        #expect(harness.controller.problem != nil)

        await harness.api.set(docSetError: nil)
        await harness.controller.rename(tab: b1, to: "b")
        await harness.settle()
        #expect(harness.controller.problem == nil)
    }

    @Test func layoutProblemClearsWhenTheLayoutLoadsAgain() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1")), snapshot: [live("t1")])
        await harness.api.set(docSetError: HcClosed())
        await harness.controller.rename(tab: b1, to: "a")
        await harness.settle()
        #expect(harness.controller.problem != nil)

        await harness.api.set(docSetError: nil)
        let second = await harness.session.push(harness.api)
        harness.feed?.finish(throwing: HcClosed())
        second.yield(.snapshot([live("t1")]))
        #expect(await eventually { harness.controller.problem == nil })
    }

    @Test func successfulSaveKeepsARequestProblem() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1")), snapshot: [live("t1")])
        await harness.api.set(runError: HcError(code: -32000, kind: "spawn_failed", message: "spawn_failed"))
        await harness.controller.perform(.newTab)
        #expect(harness.controller.problem != nil)

        await harness.controller.rename(tab: b1, to: "a")
        await harness.settle()
        #expect(try await harness.saved?.spaces.first?.tabs.first?.name == "a")
        #expect(harness.controller.problem != nil)
    }

    @Test func closePaneKillsAndTheFinishEventRemovesIt() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .split(target: "t1", axis: .horizontal, newTerminal: "t2")), snapshot: [live("t1"), live("t2")])

        await harness.controller.perform(.closePane)
        #expect(await harness.api.killed == ["t2"])
        #expect(harness.controller.layout.allTerminals == ["t1", "t2"])

        await harness.send(.finished(terminal: "t2"))
        #expect(harness.controller.layout.allTerminals == ["t1"])
        await harness.send(.removed(terminal: "t1"))
        #expect(harness.controller.layout.spaces.isEmpty)
    }

    @Test func quietMeansIdleShell() async throws {
        func shell(_ name: String, pid: Int32? = 10, foregroundPid: Int32? = 10, status: String? = nil) -> TerminalInfo {
            var info = live("t1", status: status)
            info.pid = pid
            info.foregroundPid = foregroundPid
            info.foregroundName = name
            return info
        }
        #expect(shell("zsh").isQuiet)
        #expect(!shell("vim", pid: 10, foregroundPid: 11).isQuiet)
        #expect(!shell("claude").isQuiet)
        #expect(!shell("zsh", status: "working").isQuiet)
        #expect(!shell("zsh", status: "blocked").isQuiet)
        #expect(shell("zsh", status: "done").isQuiet)
        #expect(!shell("zsh", pid: nil).isQuiet)
        #expect(!shell("zsh", foregroundPid: nil).isQuiet)

        var unnamed = shell("zsh")
        unnamed.foregroundName = nil
        unnamed.argv = ["/bin/bash"]
        #expect(unnamed.isQuiet)

        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(snapshot: [shell("zsh")])
        #expect(harness.controller.store.terminals["t1"]?.isQuiet == true)
        await harness.send(.restarted(terminal: "t1"))
        #expect(harness.controller.store.terminals["t1"]?.isQuiet == false)
        await harness.send(.foreground(terminal: "t1", pid: 12, name: "zsh", cwd: "/tmp"))
        #expect(harness.controller.store.terminals["t1"]?.foregroundPid == 12)
    }

    @Test func busyListsOnlyBusyTerminals() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .split(target: "t1", axis: .horizontal, newTerminal: "t2"), .split(target: "t2", axis: .horizontal, newTerminal: "t3"))
        try await harness.start(doc: doc, snapshot: [idle("t1"), busyShell("t2", name: "vim"), idle("t3", parent: "t2"), busyShell("t4", name: "claude", parent: "t1")])

        #expect(harness.controller.busy(.tab(b1)).map(\.address).sorted() == ["t2", "t4"])
        #expect(harness.controller.busy(.terminal("t3")).isEmpty)
        #expect(harness.controller.busy(.space(s1)).map(\.address).sorted() == ["t2", "t4"])
    }

    @Test func busyIncludesPlacedDescendantsEndedWithTheParent() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .addTab(space: s1, tab: b2, terminal: "t3"))
        var c3 = busyShell("t3", name: "claude", parent: "t1")
        c3.dieWithParent = true
        try await harness.start(doc: doc, snapshot: [idle("t1"), c3])

        #expect(harness.controller.busy(.tab(b1)).map(\.address) == ["t3"])
    }

    @Test func busyNamesAQuietPlacedDescendantEndedWithTheParent() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .addTab(space: s1, tab: b2, terminal: "t3"))
        var c3 = idle("t3", parent: "t1")
        c3.dieWithParent = true
        try await harness.start(doc: doc, snapshot: [idle("t1"), c3])

        #expect(harness.controller.busy(.tab(b1)).map(\.address) == ["t3"])
    }

    @Test func busyReachesUnplacedDescendantsBelowAPlacedOneEndedWithTheParent() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .addTab(space: s1, tab: b2, terminal: "t3"))
        var b = idle("t3", parent: "t1")
        b.dieWithParent = true
        var running = busyShell("t5", name: "claude", parent: "t3")
        running.dieWithParent = true
        var quiet = idle("t6", parent: "t3")
        quiet.dieWithParent = true
        var surviving = busyShell("t7", name: "claude", parent: "t3")
        surviving.dieWithParent = false
        try await harness.start(doc: doc, snapshot: [idle("t1"), b, running, quiet, surviving])

        #expect(harness.controller.busy(.tab(b1)).map(\.address).sorted() == ["t3", "t5"])
    }

    @Test func closeSpaceKillsEveryTerminalAndRemovesIt() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .addSpace(id: s2, machine: nil, tab: b2, terminal: "t2"),
            .split(target: "t2", axis: .horizontal, newTerminal: "t3"),
            .addTab(space: s2, tab: b3, terminal: "t4")
        )
        try await harness.start(doc: doc, snapshot: [live("t1"), live("t2"), live("t3"), live("t4")])

        await harness.controller.close(.space(s2))
        await harness.settle()
        #expect(Set(await harness.api.killed) == ["t2", "t3", "t4"])
        #expect(harness.controller.layout.spaces.map(\.id) == [s1])
        #expect(try await harness.saved?.spaces.map(\.id) == [s1])
    }

    @Test func closePaneKillsItsChildren() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1")), snapshot: [live("t1"), live("t2", parent: "t1"), live("t3", parent: "t2")])

        await harness.controller.perform(.closePane)
        #expect(Set(await harness.api.killed) == ["t1", "t2", "t3"])
    }

    @Test func closeUnplacedChildKillsItsFamily() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1")), snapshot: [live("t1"), live("t2", parent: "t1"), live("t3", parent: "t2")])

        await harness.controller.close(.terminal("t2"))
        #expect(Set(await harness.api.killed) == ["t2", "t3"])
    }

    @Test func closeTabKillsPanesAndChildren() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .split(target: "t1", axis: .horizontal, newTerminal: "t2"), .addTab(space: s1, tab: b2, terminal: "t3"))
        try await harness.start(doc: doc, snapshot: [live("t1"), live("t2"), live("t3"), live("t4", parent: "t2"), live("t5", parent: "t3")])

        await harness.controller.close(.tab(b1))
        #expect(Set(await harness.api.killed) == ["t1", "t2", "t4"])
        #expect(harness.controller.layout.spaces.first?.tabs.count == 2)
    }

    @Test func closeSpaceKillsEveryTabsFamily() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .addTab(space: s1, tab: b2, terminal: "t2"), .addSpace(id: s2, machine: nil, tab: b3, terminal: "t3"))
        try await harness.start(doc: doc, snapshot: [live("t1"), live("t2"), live("t3"), live("t4", parent: "t1"), live("t5", parent: "t4"), live("t6", parent: "t3")])

        await harness.controller.close(.space(s1))
        await harness.settle()
        #expect(Set(await harness.api.killed) == ["t1", "t2", "t4", "t5"])
        #expect(harness.controller.layout.spaces.map(\.id) == [s2])
    }

    @Test func closeLastTabClosesSpace() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .addSpace(id: s2, machine: nil, tab: b2, terminal: "t2"))
        try await harness.start(doc: doc, snapshot: [live("t1"), live("t2")])

        await harness.controller.close(.tab(b1))
        await harness.send(.finished(terminal: "t1"))
        #expect(harness.controller.layout.spaces.map(\.id) == [s2])
    }

    @Test func detachMovesChildLabels() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .split(target: "t1", axis: .horizontal, newTerminal: "t2")), snapshot: [live("t1"), live("t2"), live("t3", parent: "t2")])

        await harness.controller.perform(.detachPane)
        await harness.settle()
        #expect(await harness.api.labelled["t2"] == ["martty.space": "", "martty.tab": ""])
        #expect(await harness.api.labelled["t3"] == ["martty.space": "", "martty.tab": ""])
        #expect(await harness.api.labelled["t1"] == nil)
    }

    @Test func detachPaneRemovesItAndClearsLabels() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .split(target: "t1", axis: .horizontal, newTerminal: "t2")), snapshot: [live("t1"), live("t2")])

        await harness.controller.perform(.detachPane)
        await harness.settle()
        #expect(harness.controller.layout.allTerminals == ["t1"])
        #expect(await harness.api.labelled["t2"] == ["martty.space": "", "martty.tab": ""])
        #expect(await harness.api.killed.isEmpty)
        #expect(harness.controller.sidebarSections.last?.rows.map(\.kind) == [.unsorted(terminal: "t2")])
    }

    // MARK: Dragging a split

    /// s1: b1 = t1 | t2, b2 = t3 split t6 (t6 focused); s2 on devbox: b3 = devbox/t4. t5 is t2's Child.
    private let moveDoc = layout(
        .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
        .split(target: "t1", axis: .horizontal, newTerminal: "t2"),
        .addTab(space: s1, tab: b2, terminal: "t3"),
        .split(target: "t3", axis: .vertical, newTerminal: "t6"),
        .addSpace(id: s2, machine: "devbox", tab: b3, terminal: "devbox/t4"),
        .focusTerminal("t2")
    )
    private let moveSnapshot = [live("t1"), live("t2"), live("t3"), live("devbox/t4"), live("t5", parent: "t2"), live("t6")]
    private let devbox = [Machine(name: "devbox", state: "connected")]

    @Test func moveIntoAnotherTabSplitsRightOfFocused() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: moveDoc, machines: devbox, snapshot: moveSnapshot)

        await harness.controller.move(pane: "t1", intoTab: b2)
        await harness.settle()
        let tabs = harness.controller.layout.spaces[0].tabs
        #expect(tabs.first { $0.id == b2 }?.root == .split(axis: .vertical, ratio: 0.5, first: .pane(terminal: "t3"), second: .split(axis: .horizontal, ratio: 0.5, first: .pane(terminal: "t6"), second: .pane(terminal: "t1"))))
        #expect(harness.controller.layout.focusedTab?.focusedTerminal == "t1")
        #expect(try await harness.saved == harness.controller.layout)
    }

    @Test func crossMachineMoveIsRefused() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: moveDoc, machines: devbox, snapshot: moveSnapshot)
        let before = harness.controller.layout

        #expect(!harness.controller.canMove(pane: "devbox/t4", to: s1))
        #expect(!harness.controller.canMove(pane: "t1", to: s2))
        #expect(harness.controller.canMove(pane: "t1", to: s1))
        await harness.controller.move(pane: "devbox/t4", onto: "t1", edge: .left)
        await harness.controller.move(pane: "t1", intoTab: b3)
        await harness.controller.move(pane: "t1", toNewTabIn: s2, at: 0)
        await harness.settle()
        #expect(harness.controller.layout == before)
        #expect(await harness.api.labelCalls.isEmpty)
    }

    @Test func moveRelabelsFamily() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: moveDoc, machines: devbox, snapshot: moveSnapshot)

        await harness.controller.move(pane: "t2", onto: "t3", edge: .top)
        await harness.settle()
        #expect(harness.controller.layout.locate(terminal: "t2")! == (s1, b2))
        #expect(await harness.api.labelled["t2"] == ["martty.space": s1.raw, "martty.tab": b2.raw])
        #expect(await harness.api.labelled["t5"] == ["martty.space": s1.raw, "martty.tab": b2.raw])
        #expect(await harness.api.labelled["t3"] == nil)

        await harness.controller.move(pane: "t2", toNewTabIn: s1, at: 0)
        await harness.settle()
        let tab = harness.controller.layout.spaces[0].tabs[0]
        #expect(tab.root == .pane(terminal: "t2"))
        #expect(await harness.api.labelled["t5"] == ["martty.space": s1.raw, "martty.tab": tab.id.raw])
    }

    @Test func movePlacedDescendantKeepsItsLabels() async throws {
        let harness = Harness()
        defer { harness.stop() }
        // t6, a Pane of b2, is t2's Child; t5 is t2's unplaced Child.
        let snapshot = moveSnapshot.filter { $0.address != "t6" } + [live("t6", parent: "t2")]
        try await harness.start(doc: moveDoc, machines: devbox, snapshot: snapshot)

        await harness.controller.move(pane: "t2", toNewTabIn: s1, at: 0)
        await harness.settle()
        let tab = harness.controller.layout.spaces[0].tabs[0]
        #expect(tab.root == .pane(terminal: "t2"))
        #expect(await harness.api.labelled["t5"] == ["martty.space": s1.raw, "martty.tab": tab.id.raw])
        #expect(await harness.api.labelled["t6"] == nil)
        #expect(await harness.api.labelCalls.map(\.0).sorted() == ["t2", "t5"])
    }

    @Test func moveWithinItsTabWritesNoLabels() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: moveDoc, machines: devbox, snapshot: moveSnapshot)

        await harness.controller.move(pane: "t2", onto: "t1", edge: .top)
        harness.controller.swap(pane: "t6", with: "t3")
        await harness.settle()
        #expect(harness.controller.layout.spaces[0].tabs[0].root == .split(axis: .vertical, ratio: 0.5, first: .pane(terminal: "t2"), second: .pane(terminal: "t1")))
        #expect(harness.controller.layout.spaces[0].tabs[1].root.terminals == ["t6", "t3"])
        #expect(await harness.api.labelCalls.isEmpty)
    }

    @Test func failedRelabelReportsOnceAndTheLayoutStillMoves() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: moveDoc, machines: devbox, snapshot: moveSnapshot)
        await harness.api.set(labelError: HcError(code: -32000, kind: "not_found", message: "gone"))

        await harness.controller.move(pane: "t2", intoTab: b2)
        await harness.settle()
        #expect(harness.controller.layout.locate(terminal: "t2")! == (s1, b2))
        #expect(try await harness.saved == harness.controller.layout)
        #expect(harness.controller.problem != nil)
        #expect(await harness.api.labelCalls.map(\.0) == ["t2"])
    }

    @Test func movingLastPaneIntoSiblingTabKeepsFocusOnIt() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: moveDoc, machines: devbox, snapshot: moveSnapshot)

        await harness.controller.move(pane: "t2", onto: "t3", edge: .left)
        await harness.controller.move(pane: "t1", intoTab: b2)
        await harness.settle()
        // b1 emptied and closed; focus stays on the moved Pane.
        #expect(harness.controller.layout.spaces[0].tabs.map(\.id) == [b2])
        #expect(harness.controller.layout.focusedSpace == s1)
        #expect(harness.controller.visibleTerminal == "t1")
    }

    @Test func paneExitedWhileLiveReattachesOnceThenFails() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1")), snapshot: [live("t1")])
        var requests = harness.controller.reattachRequests.makeAsyncIterator()

        harness.controller.paneExited(terminal: "t1")
        #expect(await requests.next() == "t1")
        harness.controller.paneExited(terminal: "t1")
        #expect(harness.controller.attachFailed == ["t1"])

        harness.controller.retryAttach(terminal: "t1")
        #expect(harness.controller.attachFailed.isEmpty)
        #expect(await requests.next() == "t1")

        // A restart starts a new live period and retries a failed Pane.
        harness.controller.paneExited(terminal: "t1")
        #expect(harness.controller.attachFailed == ["t1"])
        await harness.send(.restarted(terminal: "t1"))
        #expect(harness.controller.attachFailed.isEmpty)
        #expect(await requests.next() == "t1")
        harness.controller.paneExited(terminal: "t1")
        #expect(harness.controller.attachFailed == ["t1"])
    }

    @Test func snapshotStartsANewLivePeriod() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1")), snapshot: [live("t1")])
        var requests = harness.controller.reattachRequests.makeAsyncIterator()
        harness.controller.paneExited(terminal: "t1")
        #expect(await requests.next() == "t1")

        harness.feed?.yield(.snapshot([live("t1")]))
        await harness.settle()
        harness.controller.paneExited(terminal: "t1")
        #expect(await requests.next() == "t1")
        #expect(harness.controller.attachFailed.isEmpty)
    }

    @Test func paneExitedAfterTheTerminalFinishedDoesNothing() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .addTab(space: s1, tab: b2, terminal: "t2")), snapshot: [live("t1"), terminal("t2", state: "finished")])
        harness.controller.paneExited(terminal: "t2")
        harness.controller.paneExited(terminal: "t2")
        #expect(harness.controller.attachFailed.isEmpty)
    }

    // MARK: Open

    @Test func openingAPlacedTerminalFocusesIt() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .addSpace(id: s2, machine: nil, tab: b2, terminal: "t2")), snapshot: [live("t1"), live("t2")])

        await harness.controller.open(terminal: "t1")
        #expect(harness.controller.layout.focusedTab?.id == b1)
        #expect(await harness.api.labelled.isEmpty)
    }

    // MARK: Viewing a Child

    /// Space s1 with Tabs b1 (t1) and b2 (t2), Space s2 with b3 (t3), focus on t3.
    private let viewDoc = layout(
        .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
        .addTab(space: s1, tab: b2, terminal: "t2"),
        .addSpace(id: s2, machine: nil, tab: b3, terminal: "t3")
    )

    /// t1's Child c4 and grandchild c5.
    private let viewSnapshot = [live("t1"), live("t2"), live("t3"), live("c4", parent: "t1"), live("c5", parent: "c4")]

    @Test func openingChildViewsIt() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: viewDoc, snapshot: viewSnapshot)

        await harness.controller.open(terminal: "c5")
        await harness.settle()
        #expect(harness.controller.viewedChild == "c5")
        #expect(harness.controller.visibleTerminal == "c5")
        #expect(harness.controller.layout.focusedSpace == s1)
        #expect(harness.controller.layout.focusedTab?.id == b1)
        #expect(harness.controller.layout.allTerminals == ["t1", "t2", "t3"])
        #expect(await harness.api.labelled.isEmpty)
        #expect(try await harness.saved?.spaces[0].viewedChild == "c5")
        #expect(harness.controller.sidebarSections[0].rows.filter(\.isFocused).map(\.kind) == [.child(terminal: "c5", parentTab: b1)])
    }

    @Test func childFinishingEndsView() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: viewDoc, snapshot: viewSnapshot)

        harness.controller.view(child: "c4")
        // It finishes while its Space is in the background.
        harness.controller.focus(space: s2)
        await harness.send(.finished(terminal: "c4"))
        #expect(harness.controller.layout.spaces[0].viewedChild == nil)
        harness.controller.focus(space: s1)
        #expect(harness.controller.viewedChild == nil)
        #expect(harness.controller.visibleTerminal == "t1")

        harness.controller.view(child: "c5")
        #expect(harness.controller.viewedChild == "c5")
        await harness.send(.removed(terminal: "c5"))
        #expect(harness.controller.layout.spaces[0].viewedChild == nil)
        #expect(try await harness.saved?.spaces[0].viewedChild == nil)
    }

    @Test func viewingDoneChildMarksSeen() async throws {
        let harness = Harness()
        defer { harness.stop() }
        harness.controller.appActive = true
        var child = live("c4", parent: "t1", status: "done")
        child.turn = 3
        try await harness.start(doc: viewDoc, snapshot: [live("t1"), live("t2"), live("t3"), child])

        harness.controller.view(child: "c4")
        await harness.settle()
        #expect(await seenCalls(harness) == [["c4", "martty.seen=3"]])
    }

    @Test func keepAsTabMakesTabAfterParent() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: viewDoc, snapshot: viewSnapshot)

        harness.controller.view(child: "c4")
        await harness.controller.keepAsTab(child: "c4")
        await harness.settle()
        let space = harness.controller.layout.spaces[0]
        try #require(space.tabs.count == 3)
        #expect(space.tabs[0].id == b1)
        let kept = space.tabs[1]
        #expect(kept.root == .pane(terminal: "c4"))
        #expect(space.tabs[2].id == b2)
        #expect(space.viewedChild == nil)
        #expect(harness.controller.layout.focusedTab?.id == kept.id)
        #expect(harness.controller.viewedChild == nil)
        #expect(await harness.api.labelled["c4"] == ["martty.space": s1.raw, "martty.tab": kept.id.raw])
        #expect(await harness.api.labelled["c5"] == ["martty.space": s1.raw, "martty.tab": kept.id.raw])
        #expect(try await harness.saved == harness.controller.layout)
    }

    @Test func keepAsTabFollowsTheParentAfterAReorderReplay() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: viewDoc, snapshot: viewSnapshot)
        harness.controller.view(child: "c4")
        await harness.settle()

        // Another client moves b1 after b2 before this keep is saved.
        var theirs = try #require(try await harness.saved)
        theirs.apply(.moveTab(b1, to: 1))
        try await harness.api.writeBehindTheBack(theirs)
        await harness.controller.keepAsTab(child: "c4")
        await harness.settle()

        let saved = try #require(try await harness.saved)
        try #require(saved.spaces[0].tabs.count == 3)
        #expect(Array(saved.spaces[0].tabs.map(\.id).prefix(2)) == [b2, b1])
        #expect(saved.spaces[0].tabs[2].root == .pane(terminal: "c4"))
        #expect(harness.controller.layout == saved)
    }

    @Test func keepAsTabAfterParentGoneIsNoOp() async throws {
        let harness = Harness()
        defer { harness.stop() }
        // c6's parent t6 isn't placed: there is no Tab to keep it after.
        try await harness.start(doc: viewDoc, snapshot: viewSnapshot + [live("t6"), live("c6", parent: "t6")])
        let before = harness.controller.layout
        await harness.controller.keepAsTab(child: "c6")
        await harness.settle()
        #expect(harness.controller.layout == before)
        #expect(await harness.api.labelled.isEmpty)

        // Another client closed b1 before this keep is saved: replayed, it does nothing, and nothing is labelled.
        var theirs = try #require(try await harness.saved)
        theirs.apply(.remove(terminal: "t1"))
        try await harness.api.writeBehindTheBack(theirs)
        await harness.controller.keepAsTab(child: "c4")
        await harness.settle()
        #expect(try await harness.saved?.allTerminals == ["t2", "t3"])
        #expect(harness.controller.layout.allTerminals == ["t2", "t3"])
        #expect(await harness.api.labelled.isEmpty)
    }

    @Test func keepAsTabPlacesEvenWhenLabellingFails() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: viewDoc, snapshot: viewSnapshot)
        await harness.api.set(labelError: HcError(code: -32000, kind: "not_found", message: "gone"))

        await harness.controller.keepAsTab(child: "c4")
        await harness.settle()
        #expect(harness.controller.layout.spaces[0].tabs.count == 3)
        #expect(harness.controller.layout.focusedTab?.root == .pane(terminal: "c4"))
        #expect(harness.controller.problem != nil)
        // The first failure reports and stops, so no later success clears the problem.
        #expect(await harness.api.labelCalls.map(\.0) == ["c4"])
    }

    @Test func closePaneWhileViewingClosesChild() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: viewDoc, snapshot: viewSnapshot)

        harness.controller.view(child: "c4")
        await harness.controller.perform(.closePane)
        #expect(Set(await harness.api.killed) == ["c4", "c5"])
    }

    @Test func focusDirectionWhileViewingReturnsToTab() async throws {
        let harness = Harness()
        defer { harness.stop() }
        var doc = viewDoc
        doc.apply(.split(target: "t1", axis: .horizontal, newTerminal: "t7"))
        doc.apply(.focusTerminal("t1"))
        try await harness.start(doc: doc, snapshot: viewSnapshot + [live("t7")])

        harness.controller.view(child: "c4")
        await harness.controller.perform(.focusRight)
        #expect(harness.controller.viewedChild == nil)
        #expect(harness.controller.layout.spaces[0].viewedChild == nil)
        #expect(harness.controller.layout.focusedTab?.id == b1)
        #expect(harness.controller.visibleTerminal == "t1")
    }

    @Test func splitAndDetachWhileViewingDoNothing() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: viewDoc, snapshot: viewSnapshot)

        harness.controller.view(child: "c4")
        let before = harness.controller.layout
        for action in [Action.splitRight, .splitDown, .detachPane] {
            await harness.controller.perform(action)
        }
        await harness.settle()
        #expect(harness.controller.layout == before)
        #expect(harness.controller.viewedChild == "c4")
        #expect(await harness.api.runs.isEmpty)
        #expect(await harness.api.labelled.isEmpty)
    }

    @Test func viewedChildIgnoredWhenGoneOrMoved() async throws {
        // c9 isn't a live Terminal; c4's placed ancestor t3 lives in another Space.
        for (child, parent) in [("c9", "t1"), ("c4", "t3")] {
            let harness = Harness()
            defer { harness.stop() }
            var doc = viewDoc
            doc.apply(.viewChild(terminal: child, tab: b1))
            try await harness.start(doc: doc, snapshot: [live("t1"), live("t2"), live("t3"), live("c4", parent: parent)])

            #expect(harness.controller.viewedChild == nil)
            #expect(harness.controller.visibleTerminal == "t1")
            #expect(harness.controller.layout.spaces[0].viewedChild == child)
            #expect(harness.controller.sidebarSections[0].rows.filter(\.isFocused).map(\.kind) == [.tab(b1)])
        }
    }

    @Test func viewSurvivesDisconnectedMachine() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .addSpace(id: s2, machine: "devbox", tab: b2, terminal: "devbox/t1"),
            .viewChild(terminal: "devbox/c2", tab: b2)
        )
        try await harness.start(doc: doc, machines: [Machine(name: "devbox", state: "unreachable")], snapshot: [live("t1")])
        #expect(harness.controller.viewedChild == nil)
        #expect(harness.controller.layout.spaces[1].viewedChild == "devbox/c2")
        #expect(try await harness.saved?.spaces[1].viewedChild == "devbox/c2")

        let back = [live("t1"), live("devbox/t1"), live("devbox/c2", parent: "devbox/t1")]
        await harness.api.set(machines: [Machine(name: "devbox", state: "connected")])
        await harness.api.set(listed: back)
        harness.feed?.yield(.snapshot(back))
        #expect(await eventually { harness.controller.viewedChild == "devbox/c2" })
    }

    @Test func openingAnUnsortedTerminalAddsATabOnItsMachine() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(
            doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .addSpace(id: s2, machine: "devbox", tab: b2, terminal: "devbox/t1")),
            machines: [Machine(name: "devbox", state: "connected")],
            snapshot: [live("t1"), live("devbox/t1"), live("devbox/t5")]
        )

        await harness.controller.open(terminal: "devbox/t5")
        await harness.settle()
        let space = harness.controller.layout.spaces[1]
        #expect(space.tabs.count == 2)
        #expect(harness.controller.layout.focusedTab?.root == .pane(terminal: "devbox/t5"))
        #expect(await harness.api.labelled["devbox/t5"] == ["martty.space": s2.raw, "martty.tab": space.tabs[1].id.raw])
    }

    @Test func openingAnUnsortedTerminalWithoutASpaceOnItsMachineAddsOne() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1")), machines: [Machine(name: "devbox", state: "connected")], snapshot: [live("t1"), live("devbox/t5")])

        await harness.controller.open(terminal: "devbox/t5")
        await harness.settle()
        let space = try #require(harness.controller.layout.spaces.last)
        #expect(space.machine == "devbox")
        #expect(harness.controller.layout.focusedSpace == space.id)
        #expect(await harness.api.labelled["devbox/t5"] == ["martty.space": space.id.raw, "martty.tab": space.tabs[0].id.raw])
    }

    @Test func spawnThenSaveFailureLeavesTerminalUnsorted() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(snapshot: [])
        await harness.api.set(docSetError: HcClosed())

        await harness.controller.newSpace(on: nil)
        await harness.settle()
        #expect(harness.controller.problem != nil)

        // The session comes back: the doc never got the new Space, so its Terminal is Unsorted.
        await harness.api.set(docSetError: nil)
        let second = await harness.session.push(harness.api)
        harness.feed?.finish(throwing: HcClosed())
        var spawned = live("t10")
        spawned.labels = ["martty.space": "spx", "martty.tab": "tbx"]
        second.yield(.snapshot([spawned]))
        #expect(await eventually { harness.controller.store.terminals["t10"] != nil })
        #expect(harness.controller.layout.spaces.isEmpty)
        #expect(harness.controller.sidebarSections.last?.rows.map(\.kind) == [.unsorted(terminal: "t10")])
    }

    // MARK: Focus, perform, status

    @Test func spaceShortcutsFollowMachineGroupsAndWrap() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(
            .addSpace(id: s1, machine: "devbox", tab: b1, terminal: "devbox/a"),
            .addSpace(id: s2, machine: nil, tab: b2, terminal: "b"),
            .addSpace(id: s3, machine: "devbox", tab: b3, terminal: "devbox/c")
        )
        try await harness.start(doc: doc, snapshot: [live("devbox/a"), live("b"), live("devbox/c")])
        let controller = harness.controller
        await controller.perform(.nextSpace)
        #expect(controller.layout.focusedSpace == s2)
        await controller.perform(.nextSpace)
        #expect(controller.layout.focusedSpace == s1)
        await controller.perform(.prevSpace)
        #expect(controller.layout.focusedSpace == s2)
        await controller.perform(.prevSpace)
        #expect(controller.layout.focusedSpace == s3)
    }

    @Test func performMovesFocusAndWraps() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "a"),
            .split(target: "a", axis: .horizontal, newTerminal: "b"),
            .addTab(space: s1, tab: b2, terminal: "c"),
            .addSpace(id: s2, machine: nil, tab: b3, terminal: "d"),
            .focusTerminal("a")
        )
        try await harness.start(doc: doc, snapshot: [live("a"), live("b"), live("c"), live("d")])
        let controller = harness.controller

        await controller.perform(.focusRight)
        #expect(controller.layout.focusedTab?.focusedTerminal == "b")
        await controller.perform(.focusLeft)
        #expect(controller.layout.focusedTab?.focusedTerminal == "a")
        await controller.perform(.prevTab)
        #expect(controller.layout.focusedTab?.id == b2)
        await controller.perform(.nextTab)
        #expect(controller.layout.focusedTab?.id == b1)
        await controller.perform(.prevSpace)
        #expect(controller.layout.focusedSpace == s2)
        await controller.perform(.nextSpace)
        #expect(controller.layout.focusedSpace == s1)
        await controller.perform(.focusUp)
        #expect(controller.layout.focusedTab?.focusedTerminal == "a")

        controller.focus(space: s2)
        #expect(controller.layout.focusedTab?.id == b3)
        controller.focus(tab: b2)
        #expect(controller.layout.focusedTab?.id == b2)
        controller.focus(terminal: "b")
        #expect(controller.layout.focusedTab?.focusedTerminal == "b")
        await harness.settle()
        #expect(try await harness.saved == controller.layout)
    }

    @Test func renameAndRatioEditsAreSaved() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "a"), .split(target: "a", axis: .horizontal, newTerminal: "b")), snapshot: [live("a"), live("b")])

        await harness.controller.rename(space: s1, to: "work")
        await harness.controller.rename(tab: b1, to: "build")
        harness.controller.setRatio(tab: b1, path: [], ratio: 0.3)
        await harness.settle()

        let saved = try #require(try await harness.saved)
        #expect(saved.spaces[0].name == "work")
        #expect(saved.spaces[0].tabs[0].name == "build")
        #expect(saved.spaces[0].tabs[0].root == .split(axis: .horizontal, ratio: 0.3, first: .pane(terminal: "a"), second: .pane(terminal: "b")))
        #expect(harness.controller.sidebarSections[0].title == "work")
    }

    @Test func movesAndPinningNameTheirTargetAndAreSaved() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .addTab(space: s1, tab: b2, terminal: "t2"), .addSpace(id: s2, machine: nil, tab: b3, terminal: "t3"), .focusTab(b1)), snapshot: [live("t1"), live("t2"), live("t3")])

        harness.controller.move(space: s2, to: 0)
        harness.controller.move(tab: b2, to: 0)
        // Pins the named Tab, not the focused one.
        harness.controller.setPinned(tab: b2, pinned: true)
        await harness.settle()

        let saved = try #require(try await harness.saved)
        #expect(saved.spaces.map(\.id) == [s2, s1])
        #expect(saved.spaces[1].tabs.map(\.id) == [b2, b1])
        #expect(saved.spaces[1].tabs.map(\.pinned) == [true, false])
        #expect(saved.focusedTab?.id == b1)
        harness.controller.setPinned(tab: b2, pinned: false)
        #expect(harness.controller.layout.spaces[1].tabs[0].pinned == false)
    }

    @Test func pinTabFlipsTheFocusedTabsPin() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .addTab(space: s1, tab: b2, terminal: "t2")), snapshot: [live("t1"), live("t2")])

        await harness.controller.perform(.pinTab)
        await harness.settle()
        #expect(try await harness.saved?.spaces[0].tabs.map(\.pinned) == [false, true])
        #expect(harness.controller.sidebarGroups.map(\.id) == ["pinned"])

        await harness.controller.perform(.pinTab)
        await harness.settle()
        #expect(try await harness.saved?.spaces[0].tabs.map(\.pinned) == [false, false])
        #expect(harness.controller.sidebarGroups.isEmpty)
    }

    @Test func uiOnlyActionsChangeNothing() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        try await harness.start(doc: doc, snapshot: [live("t1")])
        for action in [Action.toggleSidebar, .toggleChanges] {
            await harness.controller.perform(action)
        }
        await harness.settle()
        #expect(harness.controller.layout == doc)
        #expect(await harness.api.docSetCalls == 0)
        #expect(await harness.api.runs.isEmpty)
    }

    @Test func pinTabWithoutAFocusedTabDoesNothing() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(snapshot: [])
        await harness.controller.perform(.pinTab)
        await harness.settle()
        #expect(harness.controller.layout == Layout())
        #expect(await harness.api.docSetCalls == 0)
    }

    @Test func statusChangesAreReported() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(snapshot: [live("t1", status: "working")])

        await harness.send(.status(terminal: "t1", TerminalInfo.Status(app: "claude", state: "blocked", msg: "allow?", title: nil, kind: "permission")))
        #expect(harness.statusChanges.count == 1)
        #expect(harness.statusChanges.first?.0 == "t1")
        #expect(harness.statusChanges.first?.1 == "working")
        #expect(harness.statusChanges.first?.2 == "blocked")
    }

    @Test func applyConfigReplacesIt() async throws {
        let harness = Harness()
        var config = AppConfig.defaults
        config.notifications = false
        harness.controller.apply(config: config)
        #expect(harness.controller.config == config)
    }

    // MARK: Seen done

    private func done(_ address: String, turn: UInt64 = 2, seen: String? = nil) -> TerminalInfo {
        var info = live(address, status: "done")
        info.turn = turn
        if let seen { info.labels["martty.seen"] = seen }
        return info
    }

    private let seenLayout = layout(
        .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
        .split(target: "t1", axis: .horizontal, newTerminal: "t2"),
        .addTab(space: s1, tab: b2, terminal: "t3"),
        .addSpace(id: s2, machine: nil, tab: b3, terminal: "t4"),
        .focusTerminal("t1")
    )

    private func seenCalls(_ harness: Harness) async -> [[String]] {
        await harness.api.labelCalls.map { [$0.0] + $0.1.map { "\($0.key)=\($0.value)" } }
    }

    @Test func focusingDoneAgentLabelsItSeen() async throws {
        let harness = Harness()
        defer { harness.stop() }
        harness.controller.appActive = true
        try await harness.start(doc: seenLayout, snapshot: [live("t1"), done("t2", turn: 2), done("t3", turn: 3), done("t4", turn: 4)])
        #expect(await harness.api.labelCalls.isEmpty)

        harness.controller.focus(terminal: "t2")
        await harness.settle()
        #expect(await seenCalls(harness) == [["t2", "martty.seen=2"]])

        harness.controller.focus(tab: b2)
        await harness.settle()
        #expect(await seenCalls(harness).last == ["t3", "martty.seen=3"])

        harness.controller.focus(space: s2)
        await harness.settle()
        #expect(await seenCalls(harness).last == ["t4", "martty.seen=4"])
        #expect(await harness.api.labelCalls.count == 3)
    }

    @Test func doneWhileVisibleAndActiveIsSeen() async throws {
        let harness = Harness()
        defer { harness.stop() }
        harness.controller.appActive = true
        try await harness.start(doc: seenLayout, snapshot: [live("t1", status: "working"), live("t2")])
        let doneStatus = TerminalInfo.Status(app: "hgtest", state: "done", msg: nil, title: nil, kind: nil)

        await harness.send(.status(terminal: "t1", doneStatus))
        #expect(await seenCalls(harness) == [["t1", "martty.seen=1"]])
        // hc's own turn event for the same turn doesn't write again.
        await harness.send(.turn(terminal: "t1", 1))
        #expect(await harness.api.labelCalls.count == 1)

        // A done in a Pane that isn't the focused one stays unseen.
        await harness.send(.status(terminal: "t2", doneStatus))
        #expect(await harness.api.labelCalls.count == 1)
    }

    @Test func doneWhileInactiveIsNotSeen() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: seenLayout, snapshot: [live("t1", status: "working")])
        await harness.send(.status(terminal: "t1", TerminalInfo.Status(app: "hgtest", state: "done", msg: nil, title: nil, kind: nil)))
        #expect(await harness.api.labelCalls.isEmpty)
    }

    @Test func becomingActiveMarksVisible() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(doc: seenLayout, snapshot: [done("t1", turn: 5)])
        #expect(await harness.api.labelCalls.isEmpty)

        harness.controller.appActive = true
        await harness.settle()
        #expect(await seenCalls(harness) == [["t1", "martty.seen=5"]])
    }

    @Test func resyncMarksVisible() async throws {
        let harness = Harness()
        defer { harness.stop() }
        harness.controller.appActive = true
        try await harness.start(doc: seenLayout, snapshot: [done("t1", turn: 6)])
        #expect(await seenCalls(harness) == [["t1", "martty.seen=6"]])
    }

    @Test func seenIsWrittenOncePerTurn() async throws {
        let harness = Harness()
        defer { harness.stop() }
        harness.controller.appActive = true
        try await harness.start(doc: seenLayout, snapshot: [live("t1"), done("t2", turn: 2)])

        harness.controller.focus(terminal: "t2")
        harness.controller.focus(terminal: "t1")
        harness.controller.focus(terminal: "t2")
        await harness.settle()
        #expect(await harness.api.labelCalls.count == 1)

        // Its next turn is written again.
        await harness.send(.status(terminal: "t2", TerminalInfo.Status(app: "hgtest", state: "working", msg: nil, title: nil, kind: nil)))
        await harness.send(.status(terminal: "t2", TerminalInfo.Status(app: "hgtest", state: "done", msg: nil, title: nil, kind: nil)))
        #expect(await seenCalls(harness).last == ["t2", "martty.seen=3"])
    }

    @Test func failedSeenWriteReportsOnceAndIsNotRetriedThisTurn() async throws {
        let harness = Harness()
        defer { harness.stop() }
        harness.controller.appActive = true
        try await harness.start(doc: seenLayout, snapshot: [live("t1"), done("t2", turn: 2)])
        await harness.api.set(labelError: HcError(code: -32000, kind: "not_found", message: "gone"))

        harness.controller.focus(terminal: "t2")
        await harness.settle()
        #expect(await harness.api.labelCalls.count == 1)
        #expect(harness.controller.problem != nil)

        harness.controller.dismissProblem()
        harness.controller.focus(terminal: "t1")
        harness.controller.focus(terminal: "t2")
        await harness.send(.title(terminal: "t2", "x"))
        #expect(await harness.api.labelCalls.count == 1)
        #expect(harness.controller.problem == nil)
    }

    @Test func aSuccessfulSeenWriteLeavesARequestProblemAlone() async throws {
        let harness = Harness()
        defer { harness.stop() }
        harness.controller.appActive = true
        try await harness.start(doc: seenLayout, snapshot: [live("t1"), done("t2", turn: 2)])
        await harness.api.set(runError: HcError(code: -32000, kind: "spawn_failed", message: "spawn_failed"))
        await harness.controller.perform(.newTab)
        #expect(harness.controller.problem != nil)

        harness.controller.focus(terminal: "t2")
        await harness.settle()
        #expect(await harness.api.labelCalls.count == 1)
        #expect(harness.controller.problem != nil)
    }

    @Test func nonDoneIsNeverMarked() async throws {
        let harness = Harness()
        defer { harness.stop() }
        harness.controller.appActive = true
        try await harness.start(doc: seenLayout, snapshot: [live("t1", status: "working"), live("t2", status: "blocked"), live("t3", status: "idle")])
        harness.controller.focus(terminal: "t2")
        harness.controller.focus(tab: b2)
        harness.controller.focus(terminal: "t1")
        await harness.settle()
        #expect(await harness.api.labelCalls.isEmpty)
    }
}
