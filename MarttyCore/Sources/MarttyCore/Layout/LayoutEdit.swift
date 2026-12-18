/// One change to the layout. Every edit names its targets, so replaying it on a fresher layout never makes new IDs.
public enum LayoutEdit: Codable, Sendable, Equatable {
    case addSpace(id: SpaceID, machine: String?, tab: TabID, terminal: String)
    case addTab(space: SpaceID, tab: TabID, terminal: String)
    case split(target: String, axis: Axis, newTerminal: String)
    case remove(terminal: String)
    case removeSpace(SpaceID)
    case focusTerminal(String)
    case focusTab(TabID)
    case focusSpace(SpaceID)
    case renameSpace(SpaceID, String)
    case renameTab(TabID, String)
    /// Names the target index (clamped), not "up one", so replaying it is idempotent.
    case moveSpace(SpaceID, to: Int)
    /// The index is within the Tab's own Space.
    case moveTab(TabID, to: Int)
    case setRatio(tab: TabID, path: [SplitStep], ratio: Double)
    /// Names the value, not a toggle, so replaying it after a version conflict is idempotent.
    case setPinned(tab: TabID, pinned: Bool)
    /// Removes Panes whose Terminal is not in `keeping`, only in Spaces whose Machine is in `machines` (those whose snapshot is authoritative).
    case prune(keeping: Set<String>, machines: Set<String?>)
    /// Shows the unplaced `terminal` in place of `tab`, its placed ancestor's Tab, and focuses that Tab's Space.
    case viewChild(terminal: String, tab: TabID)
    /// Stops viewing `terminal` in whichever Space views it.
    case endView(String)
    /// Places the unplaced `terminal` as a new Tab right after `after`, wherever that Tab is by then.
    case placeChildAsTab(terminal: String, after: TabID, tab: TabID)
    /// Exchanges two Panes of one Tab; applies only while `first` precedes `second` in the tree, so a replay is a no-op.
    case swapPanes(first: String, second: String)
    /// Takes `terminal`'s Pane out (collapsing its split) and splits `onto` with it on `edge`, then removes an emptied source Tab or Space and focuses it. Same Machine only.
    case movePane(terminal: String, onto: String, edge: DropEdge)
    /// Makes `terminal`'s Pane a new Tab at `index` (clamped) of `space`'s Tab order before the move, then removes an emptied source Tab or Space and focuses it. Same Machine only.
    case movePaneToNewTab(terminal: String, space: SpaceID, tab: TabID, index: Int)
}

extension Layout {
    /// Applies `edit`, keeping the invariants: no empty Tab or Space, focus on existing items. A no-op when its targets are missing.
    public mutating func apply(_ edit: LayoutEdit) {
        switch edit {
        case .addSpace(let id, let machine, let tab, let terminal):
            guard !spaces.contains(where: { $0.id == id }), !hasTab(tab), !allTerminals.contains(terminal) else { return }
            spaces.append(Space(id: id, machine: machine, name: nil, tabs: [Tab(id: tab, name: nil, root: .pane(terminal: terminal), focusedTerminal: terminal)], focusedTab: tab))
            focusedSpace = id
        case .addTab(let spaceID, let tab, let terminal):
            guard let s = spaces.firstIndex(where: { $0.id == spaceID }), !hasTab(tab), !allTerminals.contains(terminal) else { return }
            spaces[s].tabs.append(Tab(id: tab, name: nil, root: .pane(terminal: terminal), focusedTerminal: terminal))
            spaces[s].focusedTab = tab
            spaces[s].viewedChild = nil
            focusedSpace = spaceID
        case .split(let target, let axis, let newTerminal):
            guard let (s, t) = indices(of: target), !allTerminals.contains(newTerminal) else { return }
            spaces[s].tabs[t].root = spaces[s].tabs[t].root.replacing(target, with: .split(axis: axis, ratio: 0.5, first: .pane(terminal: target), second: .pane(terminal: newTerminal)))
            spaces[s].tabs[t].focusedTerminal = newTerminal
            spaces[s].viewedChild = nil
        case .remove(let terminal):
            remove(terminal)
        case .removeSpace(let id):
            guard let s = spaces.firstIndex(where: { $0.id == id }) else { return }
            removeSpace(at: s)
        case .focusTerminal(let terminal):
            guard let (s, t) = indices(of: terminal) else { return }
            spaces[s].tabs[t].focusedTerminal = terminal
            spaces[s].focusedTab = spaces[s].tabs[t].id
            spaces[s].viewedChild = nil
            focusedSpace = spaces[s].id
        case .focusTab(let tab):
            guard let s = spaces.firstIndex(where: { $0.tabs.contains { $0.id == tab } }) else { return }
            spaces[s].focusedTab = tab
            spaces[s].viewedChild = nil
            focusedSpace = spaces[s].id
        case .focusSpace(let id):
            guard spaces.contains(where: { $0.id == id }) else { return }
            focusedSpace = id
        case .renameSpace(let id, let name):
            guard let s = spaces.firstIndex(where: { $0.id == id }) else { return }
            spaces[s].name = name.isEmpty ? nil : name
        case .renameTab(let tab, let name):
            guard let (s, t) = indices(of: tab) else { return }
            spaces[s].tabs[t].name = name.isEmpty ? nil : name
        case .moveSpace(let id, let index):
            guard let s = spaces.firstIndex(where: { $0.id == id }) else { return }
            spaces.insert(spaces.remove(at: s), at: min(max(index, 0), spaces.count))
        case .moveTab(let tab, let index):
            guard let (s, t) = indices(of: tab) else { return }
            spaces[s].tabs.insert(spaces[s].tabs.remove(at: t), at: min(max(index, 0), spaces[s].tabs.count))
        case .setRatio(let tab, let path, let ratio):
            guard let (s, t) = indices(of: tab) else { return }
            spaces[s].tabs[t].root = spaces[s].tabs[t].root.settingRatio(min(max(ratio, 0.1), 0.9), at: path[...])
        case .setPinned(let tab, let pinned):
            guard let (s, t) = indices(of: tab) else { return }
            spaces[s].tabs[t].pinned = pinned
        case .prune(let keeping, let machines):
            let doomed = spaces.filter { machines.contains($0.machine) }.flatMap { $0.tabs.flatMap(\.root.terminals) }.filter { !keeping.contains($0) }
            for terminal in doomed { remove(terminal) }
        case .viewChild(let terminal, let tab):
            guard let (s, _) = indices(of: tab), !allTerminals.contains(terminal) else { return }
            spaces[s].focusedTab = tab
            spaces[s].viewedChild = terminal
            focusedSpace = spaces[s].id
        case .endView(let terminal):
            for s in spaces.indices where spaces[s].viewedChild == terminal {
                spaces[s].viewedChild = nil
            }
        case .placeChildAsTab(let terminal, let after, let tab):
            guard let (s, t) = indices(of: after), !hasTab(tab), !allTerminals.contains(terminal) else { return }
            spaces[s].tabs.insert(Tab(id: tab, name: nil, root: .pane(terminal: terminal), focusedTerminal: terminal), at: t + 1)
            spaces[s].focusedTab = tab
            spaces[s].viewedChild = nil
            focusedSpace = spaces[s].id
        case .swapPanes(let first, let second):
            guard let (s, t) = indices(of: first) else { return }
            let order = spaces[s].tabs[t].root.terminals
            guard let a = order.firstIndex(of: first), let b = order.firstIndex(of: second), a < b else { return }
            spaces[s].tabs[t].root = spaces[s].tabs[t].root.swapping(first, second)
        case .movePane(let terminal, let target, let edge):
            guard terminal != target, let (s, t) = indices(of: terminal), let (ts, tt) = indices(of: target),
                  spaces[s].machine == spaces[ts].machine
            else { return }
            let axis: Axis = edge == .left || edge == .right ? .horizontal : .vertical
            let (first, second) = edge == .left || edge == .top ? (terminal, target) : (target, terminal)
            guard !spaces[ts].tabs[tt].root.hasSplit(axis, first, second) else { return }
            let alone = spaces[s].tabs[t].root == .pane(terminal: terminal)
            if !alone { remove(terminal, s, t) }
            spaces[ts].tabs[tt].root = spaces[ts].tabs[tt].root.replacing(target, with: .split(axis: axis, ratio: 0.5, first: .pane(terminal: first), second: .pane(terminal: second)))
            // Tab indices are unchanged so far: only trees changed.
            if alone { remove(terminal, s, t) }
            apply(.focusTerminal(terminal))
        case .movePaneToNewTab(let terminal, let spaceID, let tab, let index):
            guard !hasTab(tab), let (s, t) = indices(of: terminal), let ds = spaces.firstIndex(where: { $0.id == spaceID }),
                  spaces[s].machine == spaces[ds].machine
            else { return }
            let source = spaces[s].tabs[t].id
            spaces[ds].tabs.insert(Tab(id: tab, name: nil, root: .pane(terminal: terminal), focusedTerminal: terminal), at: min(max(index, 0), spaces[ds].tabs.count))
            // The insert may have shifted the source Tab.
            guard let (ss, st) = indices(of: source) else { return }
            remove(terminal, ss, st)
            apply(.focusTerminal(terminal))
        }
    }

    private func hasTab(_ id: TabID) -> Bool {
        spaces.contains { $0.tabs.contains { $0.id == id } }
    }

    private func indices(of terminal: String) -> (Int, Int)? {
        for (s, space) in spaces.enumerated() {
            if let t = space.tabs.firstIndex(where: { $0.root.terminals.contains(terminal) }) { return (s, t) }
        }
        return nil
    }

    private func indices(of tab: TabID) -> (Int, Int)? {
        for (s, space) in spaces.enumerated() {
            if let t = space.tabs.firstIndex(where: { $0.id == tab }) { return (s, t) }
        }
        return nil
    }

    private mutating func remove(_ terminal: String) {
        guard let (s, t) = indices(of: terminal) else { return }
        remove(terminal, s, t)
    }

    /// Removes `terminal`'s Pane from the Tab at `s`, `t`, and that Tab (and its Space) when it was the only Pane.
    private mutating func remove(_ terminal: String, _ s: Int, _ t: Int) {
        if let removed = spaces[s].tabs[t].root.removing(terminal) {
            spaces[s].tabs[t].root = removed.tree
            if spaces[s].tabs[t].focusedTerminal == terminal {
                spaces[s].tabs[t].focusedTerminal = removed.sibling.terminals[0]
            }
            return
        }
        if spaces[s].tabs.count == 1 {
            removeSpace(at: s)
            return
        }
        let removedTab = spaces[s].tabs.remove(at: t)
        if spaces[s].focusedTab == removedTab.id {
            spaces[s].focusedTab = spaces[s].tabs[max(t - 1, 0)].id
        }
    }

    private mutating func removeSpace(at s: Int) {
        let removed = spaces.remove(at: s)
        guard focusedSpace == removed.id else { return }
        focusedSpace = spaces.isEmpty ? nil : spaces[max(s - 1, 0)].id
    }
}
