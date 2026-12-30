import Foundation
import Observation

/// What a close action ends: a Pane or an unplaced Child, a Tab's Panes, or every Pane of a Space (each with its family).
public enum CloseScope: Equatable, Sendable {
    case terminal(String)
    case tab(TabID)
    case space(SpaceID)
}

/// The app's state and every workspace action: the layout, the terminals, the Machines, and the hc requests behind each change.
@MainActor
@Observable
public final class WorkspaceController {
    public static let docName = "martty.layout"

    public private(set) var layout = Layout()
    public private(set) var store = TerminalStore()
    public private(set) var config: AppConfig
    public private(set) var machines: [Machine] = []
    /// The home folder of each connected Machine that answered `homeCommand`, for shortening row directories.
    public private(set) var machineHomes: [String: String] = [:]
    public private(set) var problem: String?
    /// Panes whose `hc attach` exited twice in one live period: they show a Reattach button.
    public private(set) var attachFailed: Set<String> = []
    /// How many commands each Terminal's shell has reported finished, for `changesTrigger`.
    private var commandsFinished: [String: Int] = [:]
    /// Called with a Terminal's new facts and its previous status word.
    public var onStatusChange: ((TerminalInfo, _ from: String?) -> Void)?
    /// Whether Martty is the frontmost app; the app keeps it current. Nothing counts as seen while it is false.
    public var appActive = false {
        didSet { if appActive && !oldValue { markVisibleSeen() } }
    }
    /// The Child shown in place of the focused Tab: the focused Space's viewed Child while it is live and nested in that Space.
    public var viewedChild: String? { MarttyCore.viewedChild(layout: layout, store: store) }
    /// The Terminal the user is looking at: the viewed Child, else the focused Tab's focused Pane.
    public var visibleTerminal: String? { viewedChild ?? layout.focusedTab?.focusedTerminal }
    /// Terminals whose Pane should attach again.
    public let reattachRequests: AsyncStream<String>

    public var sidebarSections: [SidebarSection] {
        sidebar(layout: layout, store: store, machines: machines, home: home, machineHomes: machineHomes, isRepoRoot: isRepoRoot)
    }

    /// The groups above the Space sections: Pinned and Agents.
    public var sidebarGroups: [SidebarSection] {
        MarttyCore.sidebarGroups(layout: layout, store: store, sections: sidebarSections)
    }

    /// The visible Terminal's directory (foreground, else starting) on its Machine; nil without one or without a directory.
    public var changesTarget: ChangesTarget? {
        guard let terminal = visibleTerminal, let info = store.terminals[terminal],
              let directory = info.foregroundCwd ?? info.cwd
        else { return nil }
        let connected = info.machine.map { name in machines.contains { $0.name == name && $0.state == "connected" } } ?? true
        return ChangesTarget(machine: info.machine, directory: directory, connected: connected)
    }

    /// Changes when the changes panel should refresh: a new target, or a status change or finished command in the viewed Child, else in the focused Tab.
    public var changesTrigger: ChangesTrigger {
        let shown = viewedChild.map { [$0] } ?? layout.focusedTab?.root.terminals ?? []
        return ChangesTrigger(target: changesTarget, statuses: shown.map { store.terminals[$0]?.status?.state }, commandsFinished: shown.map { commandsFinished[$0, default: 0] })
    }

    @ObservationIgnored private let reattachContinuation: AsyncStream<String>.Continuation
    @ObservationIgnored private let session: any SessionSource
    @ObservationIgnored private let home: String
    @ObservationIgnored private let isRepoRoot: (String) -> Bool
    /// The current session pair's API, for the changes panel's git queries.
    @ObservationIgnored public private(set) var api: HcAPI?
    @ObservationIgnored private var saver: LayoutSaver?
    /// What `problem` is about, so the next success of that kind clears it.
    @ObservationIgnored private var problemKind: ProblemKind?
    /// Terminals already reattached automatically in their current live period.
    @ObservationIgnored private var reattached: Set<String> = []
    /// The turn of each Terminal's last `martty.seen` write attempt, kept after a failure so it isn't retried that turn.
    /// Machines with a home request in flight.
    @ObservationIgnored private var askingHome: Set<String> = []
    @ObservationIgnored private var attemptedSeen: [String: UInt64] = [:]

    public init(session: any SessionSource, config: AppConfig, home: String, isRepoRoot: @escaping (String) -> Bool) {
        self.session = session
        self.config = config
        self.home = home
        self.isRepoRoot = isRepoRoot
        (reattachRequests, reattachContinuation) = AsyncStream.makeStream()
    }

    /// Runs session pairs one after another until cancelled.
    public func run() async {
        while !Task.isCancelled {
            guard let (api, feed) = try? await session.next() else { return }
            await run(api: api, feed: feed)
        }
    }

    private func run(api: HcAPI, feed: AsyncThrowingStream<FeedMessage, Error>) async {
        self.api = api
        let saver = LayoutSaver(api: api, name: Self.docName)
        saver.onReload = { [weak self] in self?.layout = $0 }
        saver.onProblem = { [weak self] in self?.report(.layout, $0) }
        saver.onSaved = { [weak self] in self?.resolve(.layout) }
        do {
            layout = try await saver.load()
            self.saver = saver
            resolve(.connection, .layout)
        } catch {
            report(.layout, "The layout could not be read: \(error)")
        }
        let refresher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                await self?.refreshMachines()
            }
        }
        defer {
            refresher.cancel()
            self.api = nil
            self.saver = nil
        }
        do {
            for try await message in feed {
                await handle(message)
            }
        } catch {}
    }

    private func handle(_ message: FeedMessage) async {
        for change in store.apply(message) {
            switch change {
            case .resynced:
                reattached = []
                machines = (try? await api?.machines()) ?? machines
                await prune(Set([nil] + machines.filter { $0.state == "connected" }.map(\.name)))
                learnHomes()
            case .finished(let terminal), .removed(let terminal):
                attachFailed.remove(terminal)
                attemptedSeen[terminal] = nil
                reattached.remove(terminal)
                edit(.remove(terminal: terminal))
                edit(.endView(terminal))
            case .statusChanged(let terminal, let from, _):
                if let info = store.terminals[terminal] { onStatusChange?(info, from) }
            case .restarted(let terminal):
                if attachFailed.remove(terminal) != nil {
                    reattached.insert(terminal)
                    reattachContinuation.yield(terminal)
                } else {
                    reattached.remove(terminal)
                }
            case .added, .updated, .lost:
                break
            }
        }
        markVisibleSeen()
    }

    /// Labels the visible Terminal's done as seen, at most once per turn. A failed write reports like any request and waits for the next turn.
    private func markVisibleSeen() {
        guard appActive, let terminal = visibleTerminal, let info = store.terminals[terminal],
              info.status?.state == "done", !info.isSeen, attemptedSeen[terminal] != info.turn
        else { return }
        attemptedSeen[terminal] = info.turn
        Task { _ = await setLabels(terminal, ["martty.seen": String(info.turn)], resolvesRequest: false) }
    }

    /// Re-reads the Machines; one that became connected has its Panes pruned.
    func refreshMachines() async {
        guard let api, let fresh = try? await api.machines() else { return }
        let wasConnected = Set(machines.filter { $0.state == "connected" }.map(\.name))
        machines = fresh
        let connected = Set(fresh.filter { $0.state == "connected" }.map(\.name)).subtracting(wasConnected)
        if !connected.isEmpty { await prune(Set(connected.map { Optional($0) })) }
        learnHomes()
    }

    /// Prints a Machine's home folder.
    static let homeCommand = ["sh", "-c", "printf %s \"$HOME\""]

    /// Forgets the homes of Machines no longer connected, and asks each connected one without a known home for it, one request per Machine at a time. One that doesn't answer is asked again at the next refresh.
    private func learnHomes() {
        let connected = Set(machines.filter { $0.state == "connected" }.map(\.name))
        machineHomes = machineHomes.filter { connected.contains($0.key) }
        guard let api else { return }
        for machine in connected where machineHomes[machine] == nil && askingHome.insert(machine).inserted {
            Task { [weak self] in
                let output = try? await api.exec(on: machine, argv: Self.homeCommand, cwd: nil)
                guard let self else { return }
                askingHome.remove(machine)
                var home = output?.code == 0 ? output.flatMap { String(data: $0.stdout, encoding: .utf8) } ?? "" : ""
                while home.count > 1 && home.hasSuffix("/") { home.removeLast() }
                guard home.hasPrefix("/"), home != "/", machines.contains(where: { $0.name == machine && $0.state == "connected" }) else { return }
                machineHomes[machine] = home
            }
        }
    }

    /// Removes the Panes of `machines` whose Terminal `terminal.list` doesn't return: the feed may not hold a Machine's terminals yet when it connects. Skipped when the list can't be read.
    private func prune(_ machines: Set<String?>) async {
        guard let listed = try? await api?.list() else { return }
        edit(.prune(keeping: Set(listed.filter { $0.state == "live" }.map(\.address)), machines: machines))
    }

    /// Applies `edit` and queues it for saving.
    private func edit(_ edit: LayoutEdit) {
        let before = layout
        layout.apply(edit)
        if layout != before { saver?.record(edit) }
        markVisibleSeen()
    }

    func waitUntilSaved() async {
        await saver?.waitUntilIdle()
    }

    // MARK: Actions

    /// Runs `action`; renames, the palette and the sidebar and changes panel toggles belong to the UI and do nothing here.
    public func perform(_ action: Action) async {
        let space = layout.spaces.first { $0.id == layout.focusedSpace }
        let focused = layout.focusedTab?.focusedTerminal
        let viewed = viewedChild
        switch action {
        case .newSpace:
            await newSpace(on: space?.machine)
        case .newTab:
            if let space { await newTab(in: space.id) } else { await newSpace(on: nil) }
        case .splitRight, .splitDown:
            guard viewed == nil else { return }
            await split(action == .splitRight ? .horizontal : .vertical)
        case .closePane:
            if let terminal = viewed ?? focused { await close(.terminal(terminal)) }
        case .detachPane:
            if viewed == nil, let focused { await detach(focused) }
        case .closeSpace:
            if let space { await close(.space(space.id)) }
        case .nextTab, .prevTab:
            guard let space, let index = space.tabs.firstIndex(where: { $0.id == space.focusedTab }) else { return }
            let step = action == .nextTab ? 1 : -1
            focus(tab: space.tabs[(index + step + space.tabs.count) % space.tabs.count].id)
        case .nextSpace, .prevSpace:
            let spaces = SidebarMachine.groups(in: sidebarSections).flatMap { $0.sections.compactMap(\.space) }
            guard let index = spaces.firstIndex(where: { $0 == layout.focusedSpace }) else { return }
            let step = action == .nextSpace ? 1 : -1
            focus(space: spaces[(index + step + spaces.count) % spaces.count])
        case .focusLeft, .focusRight, .focusUp, .focusDown:
            let direction: Direction = switch action {
            case .focusLeft: .left
            case .focusRight: .right
            case .focusUp: .up
            default: .down
            }
            if let viewed {
                if let tab = placedAncestorTab(of: viewed, layout: layout, store: store) { focus(tab: tab) }
            } else if let focused, let neighbor = layout.neighbor(of: focused, direction) {
                focus(terminal: neighbor)
            }
        case .pinTab:
            if let tab = layout.focusedTab { edit(.setPinned(tab: tab.id, pinned: !tab.pinned)) }
        case .renameTab, .renameSpace, .commandPalette, .toggleSidebar, .toggleChanges:
            break
        }
    }

    public func newSpace(on machine: String?) async {
        let space = SpaceID.random()
        let tab = TabID.random()
        guard let address = await run(on: machine, cwdFrom: layout.focusedTab?.focusedTerminal, space: space, tab: tab) else { return }
        edit(.addSpace(id: space, machine: machine, tab: tab, terminal: address))
    }

    public func newTab(in spaceID: SpaceID) async {
        guard let space = layout.spaces.first(where: { $0.id == spaceID }) else { return }
        let tab = TabID.random()
        let focused = space.tabs.first { $0.id == space.focusedTab }?.focusedTerminal
        guard let address = await run(on: space.machine, cwdFrom: focused, space: spaceID, tab: tab) else { return }
        edit(.addTab(space: spaceID, tab: tab, terminal: address))
    }

    private func split(_ axis: Axis) async {
        guard let tab = layout.focusedTab, let space = layout.spaces.first(where: { $0.id == layout.focusedSpace }) else { return }
        let target = tab.focusedTerminal
        guard let address = await run(on: space.machine, cwdFrom: target, space: space.id, tab: tab.id) else { return }
        edit(.split(target: target, axis: axis, newTerminal: address))
    }

    /// Starts `config.newTabCommand` labelled for its Pane, in `cwdFrom`'s directory when that Terminal is on `machine`. Sets `problem` and returns nil on failure.
    private func run(on machine: String?, cwdFrom terminal: String?, space: SpaceID, tab: TabID) async -> String? {
        guard let api else {
            report(.connection, "Not connected to hc.")
            return nil
        }
        let info = terminal.flatMap { store.terminals[$0] }
        let cwd = info.flatMap { $0.machine == machine ? $0.foregroundCwd ?? $0.cwd : nil }
        do {
            let address = try await api.run(on: machine, argv: config.newTabCommand, cwd: cwd, labels: labels(space, tab))
            resolve(.request)
            return address
        } catch {
            report(.request, "Could not start a terminal: \(error)")
            return nil
        }
    }

    private func labels(_ space: SpaceID, _ tab: TabID) -> [String: String] {
        ["martty.space": space.raw, "martty.tab": tab.raw]
    }

    /// Kills each Terminal; their finish events close the Panes.
    private func kill(_ terminals: [String]) async -> Bool {
        guard let api else {
            report(.connection, "Not connected to hc.")
            return false
        }
        var failed = false
        for terminal in terminals {
            do {
                try await api.kill(terminal)
            } catch {
                report(.request, "Could not end \(terminal): \(error)")
                failed = true
            }
        }
        if !failed { resolve(.request) }
        return !failed
    }

    private func detach(_ terminal: String) async {
        for address in family(of: [terminal], layout: layout, store: store).kill {
            guard await setLabels(address, ["martty.space": "", "martty.tab": ""]) else { return }
        }
        edit(.remove(terminal: terminal))
    }

    /// `resolvesRequest` is false for writes the user didn't ask for, so a success doesn't clear another request's problem.
    private func setLabels(_ terminal: String, _ labels: [String: String], resolvesRequest: Bool = true) async -> Bool {
        guard let api else {
            report(.connection, "Not connected to hc.")
            return false
        }
        do {
            try await api.label(terminal, labels)
            if resolvesRequest { resolve(.request) }
            return true
        } catch {
            report(.request, "Could not label \(terminal): \(error)")
            return false
        }
    }

    private func roots(of scope: CloseScope) -> [String] {
        switch scope {
        case .terminal(let address):
            [address]
        case .tab(let id):
            layout.spaces.flatMap(\.tabs).first { $0.id == id }?.root.terminals ?? []
        case .space(let id):
            layout.spaces.first { $0.id == id }?.tabs.flatMap(\.root.terminals) ?? []
        }
    }

    /// The Terminals closing `scope` would end that the user should hear about: non-quiet ones in the family, and every placed Terminal hc ends with it.
    public func busy(_ scope: CloseScope) -> [TerminalInfo] {
        let family = family(of: roots(of: scope), layout: layout, store: store)
        let running = (family.kill + family.endsBelow).compactMap { store.terminals[$0] }.filter { $0.state == "live" && !$0.isQuiet }
        return running + family.alsoEnds.compactMap { store.terminals[$0] }.filter { $0.state == "live" }
    }

    /// Ends the scope's Terminals and their Children (the UI asks first when something runs). A Tab's Panes close as their finish events arrive; a Space is removed once the kills succeed.
    public func close(_ scope: CloseScope) async {
        guard await kill(family(of: roots(of: scope), layout: layout, store: store).kill.reversed()) else { return }
        if case .space(let id) = scope { edit(.removeSpace(id)) }
    }

    /// Shows `terminal`: focuses its Pane, else views it in place of its placed ancestor's Tab, else opens it in a new Tab of a Space on its Machine (a new Space if none).
    public func open(terminal: String) async {
        if layout.locate(terminal: terminal) != nil {
            focus(terminal: terminal)
            return
        }
        let machine = terminal.firstIndex(of: "/").map { String(terminal[..<$0]) }
        if placedAncestorTab(of: terminal, layout: layout, store: store) != nil {
            view(child: terminal)
        } else if let space = layout.spaces.first(where: { $0.machine == machine }) {
            let tab = TabID.random()
            guard await setLabels(terminal, labels(space.id, tab)) else { return }
            edit(.addTab(space: space.id, tab: tab, terminal: terminal))
        } else {
            let space = SpaceID.random()
            let tab = TabID.random()
            guard await setLabels(terminal, labels(space, tab)) else { return }
            edit(.addSpace(id: space, machine: machine, tab: tab, terminal: terminal))
        }
    }

    /// Shows a Child in place of its placed ancestor's Tab; the layout's tree and the Child's labels stay as they are.
    public func view(child: String) {
        guard isChild(child, layout: layout, store: store), let tab = placedAncestorTab(of: child, layout: layout, store: store) else { return }
        edit(.viewChild(terminal: child, tab: tab))
    }

    /// Makes a Child a Pane in a new Tab right after its placed ancestor's Tab. Once saved there, it and its unplaced descendants are labelled for that Tab, best effort: the first failure reports and stops.
    public func keepAsTab(child: String) async {
        guard isChild(child, layout: layout, store: store), let parentTab = placedAncestorTab(of: child, layout: layout, store: store) else { return }
        let tab = TabID.random()
        edit(.placeChildAsTab(terminal: child, after: parentTab, tab: tab))
        // A conflict replay may drop the placement; label only what the saved layout placed.
        await waitUntilSaved()
        guard let (space, placed) = layout.locate(terminal: child), placed == tab else { return }
        for address in family(of: [child], layout: layout, store: store).kill {
            guard await setLabels(address, labels(space, tab)) else { return }
        }
    }

    public func focus(space: SpaceID) {
        edit(.focusSpace(space))
    }

    public func focus(tab: TabID) {
        edit(.focusTab(tab))
    }

    public func focus(terminal: String) {
        edit(.focusTerminal(terminal))
    }

    public func move(space: SpaceID, to index: Int) {
        edit(.moveSpace(space, to: index))
    }

    public func move(tab: TabID, to index: Int) {
        edit(.moveTab(tab, to: index))
    }

    /// Splits `target` with `pane` on `edge`, wherever `target` is.
    public func move(pane: String, onto target: String, edge: DropEdge) async {
        guard let (space, _) = layout.locate(terminal: target) else { return }
        await move(pane, to: space, by: .movePane(terminal: pane, onto: target, edge: edge))
    }

    /// Makes `pane` a new Tab at `index` of `space`'s Tab order.
    public func move(pane: String, toNewTabIn space: SpaceID, at index: Int) async {
        await move(pane, to: space, by: .movePaneToNewTab(terminal: pane, space: space, tab: .random(), index: index))
    }

    /// Splits `tab`'s focused Pane with `pane` on its right.
    public func move(pane: String, intoTab tab: TabID) async {
        guard let target = layout.spaces.lazy.flatMap(\.tabs).first(where: { $0.id == tab })?.focusedTerminal else { return }
        await move(pane: pane, onto: target, edge: .right)
    }

    /// Exchanges two Panes of one Tab.
    public func swap(pane: String, with other: String) {
        guard let order = layout.spaces.lazy.flatMap(\.tabs).first(where: { $0.root.terminals.contains(pane) })?.root.terminals,
              let a = order.firstIndex(of: pane), let b = order.firstIndex(of: other)
        else { return }
        edit(a < b ? .swapPanes(first: pane, second: other) : .swapPanes(first: other, second: pane))
    }

    /// Whether `pane` may move into `space`: both on the same Machine.
    public func canMove(pane: String, to space: SpaceID) -> Bool {
        guard let (source, _) = layout.locate(terminal: pane),
              let from = layout.spaces.first(where: { $0.id == source }), let to = layout.spaces.first(where: { $0.id == space })
        else { return false }
        return from.machine == to.machine
    }

    /// Applies a move of `pane` into `space`. Once saved in another Tab, it and its unplaced descendants are labelled for that Tab, best effort: the first failure reports and stops.
    private func move(_ pane: String, to space: SpaceID, by edit: LayoutEdit) async {
        guard canMove(pane: pane, to: space), let before = layout.locate(terminal: pane) else { return }
        self.edit(edit)
        // A conflict replay may drop the move; label only what the saved layout placed.
        await waitUntilSaved()
        guard let placed = layout.locate(terminal: pane), placed != before else { return }
        for address in family(of: [pane], layout: layout, store: store).kill {
            guard await setLabels(address, labels(placed.0, placed.1)) else { return }
        }
    }

    public func setPinned(tab: TabID, pinned: Bool) {
        edit(.setPinned(tab: tab, pinned: pinned))
    }

    public func setRatio(tab: TabID, path: [SplitStep], ratio: Double) {
        edit(.setRatio(tab: tab, path: path, ratio: ratio))
    }

    public func rename(space: SpaceID, to name: String) async {
        edit(.renameSpace(space, name))
    }

    public func rename(tab: TabID, to name: String) async {
        edit(.renameTab(tab, name))
    }

    /// A Pane's `hc attach` exited. While its Terminal is live, the first exit in a live period reattaches and the next marks the Pane failed; otherwise the finish event closes it.
    public func paneExited(terminal: String) {
        guard store.terminals[terminal]?.state == "live" else { return }
        if reattached.insert(terminal).inserted {
            reattachContinuation.yield(terminal)
        } else {
            attachFailed.insert(terminal)
        }
    }

    /// A shown Terminal's shell ended a command, which may have changed its repository.
    public func commandFinished(terminal: String) {
        commandsFinished[terminal, default: 0] += 1
    }

    public func retryAttach(terminal: String) {
        attachFailed.remove(terminal)
        reattachContinuation.yield(terminal)
    }

    public func apply(config: AppConfig) {
        self.config = config
    }

    public func dismissProblem() {
        problem = nil
        problemKind = nil
    }

    private enum ProblemKind {
        /// No hc connection; cleared when a session pair loads the layout.
        case connection
        /// Reading or saving the layout doc; cleared when a session pair loads it or a later save succeeds.
        case layout
        /// A run, kill or label request; cleared by the next one that succeeds.
        case request
    }

    private func report(_ kind: ProblemKind, _ message: String) {
        problem = message
        problemKind = kind
    }

    private func resolve(_ kinds: ProblemKind...) {
        if let problemKind, kinds.contains(problemKind) { dismissProblem() }
    }
}
