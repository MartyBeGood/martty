/// An Agent's status word as the sidebar shows it.
public enum AgentStatus: Sendable, Equatable {
    case working, blocked, done, idle, error

    init?(_ word: String?) {
        switch word {
        case "working": self = .working
        case "blocked": self = .blocked
        case "done": self = .done
        case "idle": self = .idle
        case "error": self = .error
        default: return nil
        }
    }

    /// Higher is more urgent: error > blocked > done > working > idle.
    var urgency: Int {
        switch self {
        case .idle: 0
        case .working: 1
        case .done: 2
        case .blocked: 3
        case .error: 4
        }
    }
}

public struct SidebarSection: Sendable, Equatable, Identifiable {
    public let id: String
    public let space: SpaceID?
    public let title: String
    public let machine: String?
    public let isDisconnected: Bool
    public let isUnsorted: Bool
    public let rows: [SidebarRow]
    public let agentCount: Int
}

/// Space sections in display order. Unsorted can contain terminals from several machines and stays separate.
public struct SidebarMachine: Identifiable, Sendable {
    public let id: String?
    public let sections: [SidebarSection]

    public static func groups(in sections: [SidebarSection]) -> [Self] {
        let grouped = Dictionary(grouping: sections.filter { $0.space != nil }, by: \.machine)
        return grouped.keys.sorted { ($0 ?? "") < ($1 ?? "") }.map {
            Self(id: $0, sections: grouped[$0]!)
        }
    }
}

public enum SidebarIcon: Sendable, Equatable {
    case terminal, neovim, openAI, claude, agent

    init(_ info: TerminalInfo?) {
        let program = info?.foregroundName ?? info?.argv.first
        let name = info?.status?.app ?? program?.split(separator: "/").last.map(String.init)
        switch name?.lowercased() {
        case "nvim", "neovim": self = .neovim
        case "codex", "codex-cli", "chatgpt": self = .openAI
        case "claude", "claude-code": self = .claude
        default: self = info?.status == nil ? .terminal : .agent
        }
    }
}

public struct SidebarRow: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case tab(TabID)
        case child(terminal: String, parentTab: TabID)
        case unsorted(terminal: String)
        /// An Agent in the Agents group.
        case agent(terminal: String)
    }

    public let id: String
    public let kind: Kind
    public let title: String
    public let status: AgentStatus?
    public let depth: Int
    public let isFocused: Bool
    public var icon: SidebarIcon = .terminal
    public var paneCount: Int = 1
    /// The row's Terminal's directory, shown after the title (`Naming.rowDirectory`); nil for Agents and Agent rows.
    public var directory: String? = nil
    /// Where an Agent row's Terminal lives ("Space › Tab" or "Unsorted"); nil for other rows.
    public var subtitle: String? = nil
    /// The Tab an Agent row's Terminal is a Child of; nil for other rows.
    public var childTab: TabID? = nil
}

/// Whether a Terminal is a Child: live, with a parent, and not placed in a Pane.
public func isChild(_ address: String, layout: Layout, store: TerminalStore) -> Bool {
    guard let info = store.terminals[address] else { return false }
    return info.state == "live" && info.parent != nil && !layout.allTerminals.contains(address)
}

/// What closing `roots` ends. `kill` is the roots plus their live unplaced descendants at any depth. `alsoEnds` is the live placed descendants outside the roots that hc ends with them, reached through `dieWithParent` links only; ones with `dieWithParent == false` survive and are in none of the lists. `endsBelow` is the live unplaced Terminals below those that hc ends with them, which close does not kill itself.
public func family(of roots: [String], layout: Layout, store: TerminalStore) -> (kill: [String], alsoEnds: [String], endsBelow: [String]) {
    let placed = layout.allTerminals
    let ordered = store.terminals.values.sorted { ($0.address.count, $0.address) < ($1.address.count, $1.address) }
    var children: [String: [TerminalInfo]] = [:]
    for info in ordered where info.state == "live" {
        if let parent = info.parent { children[parent, default: []].append(info) }
    }
    var kill: [String] = []
    var alsoEnds: [String] = []
    var endsBelow: [String] = []
    var visited = Set(roots)
    // Below a placed terminal that only hc ends, just `dieWithParent` links lead to more that end.
    func descend(_ address: String, killing: Bool) {
        for child in children[address] ?? [] where visited.insert(child.address).inserted {
            let isPlaced = placed.contains(child.address)
            if killing && !isPlaced {
                kill.append(child.address)
                descend(child.address, killing: true)
            } else if child.dieWithParent {
                if isPlaced { alsoEnds.append(child.address) } else { endsBelow.append(child.address) }
                descend(child.address, killing: false)
            }
        }
    }
    for root in roots {
        kill.append(root)
        descend(root, killing: true)
    }
    return (kill, alsoEnds, endsBelow)
}

/// The status the sidebar shows for a Terminal. A seen done reads as idle, and so does a Child's; a Child's error reads as blocked.
public func shownStatus(_ info: TerminalInfo, isChild: Bool) -> AgentStatus? {
    let status = AgentStatus(info.status?.state)
    if info.isSeen { return .idle }
    guard isChild else { return status }
    switch status {
    case .done: return .idle
    case .error: return .blocked
    default: return status
    }
}

/// The focused Space's viewed Child while it is a live Child whose placed ancestor is in that Space; else nil, as for a stale doc.
public func viewedChild(layout: Layout, store: TerminalStore) -> String? {
    guard let space = layout.spaces.first(where: { $0.id == layout.focusedSpace }), let child = space.viewedChild,
          isChild(child, layout: layout, store: store),
          let tab = placedAncestorTab(of: child, layout: layout, store: store), space.tabs.contains(where: { $0.id == tab })
    else { return nil }
    return child
}

/// The Tab of the nearest placed ancestor (following `parent`) of an unplaced Terminal.
public func placedAncestorTab(of terminal: String, layout: Layout, store: TerminalStore) -> TabID? {
    var visited: Set<String> = [terminal]
    var current = store.terminals[terminal]?.parent
    while let address = current, visited.insert(address).inserted {
        if let (_, tab) = layout.locate(terminal: address) { return tab }
        current = store.terminals[address]?.parent
    }
    return nil
}

/// One section per Space in layout order, with its Tabs and their unplaced descendants, then "Unsorted" when any live Terminal has no placed ancestor.
/// `home` is the local Mac's; `machineHomes` has the other Machines' homes that are known.
public func sidebar(
    layout: Layout, store: TerminalStore, machines: [Machine], home: String, machineHomes: [String: String] = [:], isRepoRoot: (String) -> Bool
) -> [SidebarSection] {
    let placed = layout.allTerminals
    // Address order is creation order: hc counts in base 36, so shorter comes first.
    let ordered = store.terminals.values.sorted { ($0.address.count, $0.address) < ($1.address.count, $1.address) }
    var children: [String: [TerminalInfo]] = [:]
    for info in ordered {
        if let parent = info.parent { children[parent, default: []].append(info) }
    }
    func status(_ address: String) -> AgentStatus? {
        store.terminals[address].flatMap { shownStatus($0, isChild: false) }
    }
    let viewed = viewedChild(layout: layout, store: store)
    func directory(_ info: TerminalInfo) -> String? {
        Naming.rowDirectory(info, home: info.machine.map { machineHomes[$0] } ?? home)
    }

    var sections = layout.spaces.map { space in
        var rows: [SidebarRow] = []
        var agents = 0
        for tab in space.tabs {
            let tabTerminals = tab.root.terminals
            let statuses = tabTerminals.compactMap(status)
            agents += statuses.count
            rows.append(SidebarRow(
                id: "tab:\(tab.id.raw)", kind: .tab(tab.id),
                title: Naming.tabName(tab, terminals: store.terminals),
                status: statuses.max { $0.urgency < $1.urgency }, depth: 0,
                isFocused: layout.focusedSpace == space.id && space.focusedTab == tab.id && viewed == nil,
                icon: SidebarIcon(store.terminals[tab.focusedTerminal]), paneCount: tabTerminals.count,
                directory: tab.name == nil ? store.terminals[tab.focusedTerminal].flatMap(directory) : nil
            ))
            var visited = Set(tabTerminals)
            func descend(_ address: String, depth: Int) {
                for child in children[address] ?? [] where !placed.contains(child.address) && visited.insert(child.address).inserted {
                    if child.state == "live" {
                        let childStatus = shownStatus(child, isChild: true)
                        if childStatus != nil { agents += 1 }
                        rows.append(SidebarRow(
                            id: "child:\(child.address)", kind: .child(terminal: child.address, parentTab: tab.id),
                            title: Naming.terminalRowTitle(child), status: childStatus, depth: depth, isFocused: child.address == viewed,
                            icon: SidebarIcon(child), directory: directory(child)
                        ))
                    }
                    descend(child.address, depth: depth + 1)
                }
            }
            for address in tabTerminals { descend(address, depth: 1) }
        }
        return SidebarSection(
            id: space.id.raw, space: space.id,
            title: Naming.spaceName(space, terminals: store.terminals, home: home, isRepoRoot: isRepoRoot),
            machine: space.machine,
            isDisconnected: space.machine.map { name in machines.first { $0.name == name }?.state != "connected" } ?? false,
            isUnsorted: false, rows: rows, agentCount: agents
        )
    }

    let unsorted = ordered.filter { info in
        info.state == "live" && !placed.contains(info.address) && placedAncestorTab(of: info.address, layout: layout, store: store) == nil
    }
    if !unsorted.isEmpty {
        let unsortedAddresses = Set(unsorted.map(\.address))
        var rows: [SidebarRow] = []
        var visited: Set<String> = []
        func add(_ info: TerminalInfo, depth: Int) {
            guard visited.insert(info.address).inserted else { return }
            rows.append(SidebarRow(
                id: "unsorted:\(info.address)", kind: .unsorted(terminal: info.address), title: Naming.terminalRowTitle(info),
                status: shownStatus(info, isChild: isChild(info.address, layout: layout, store: store)), depth: depth, isFocused: false,
                icon: SidebarIcon(info), directory: directory(info)
            ))
            for child in children[info.address] ?? [] where unsortedAddresses.contains(child.address) { add(child, depth: depth + 1) }
        }
        for info in unsorted where !(info.parent.map(unsortedAddresses.contains) ?? false) { add(info, depth: 0) }
        sections.append(SidebarSection(
            id: "unsorted", space: nil, title: "Unsorted", machine: nil, isDisconnected: false, isUnsorted: true,
            rows: rows, agentCount: rows.count { $0.status != nil }
        ))
    }
    return sections
}

/// The groups above the Space sections. "Pinned" (when any Tab is pinned) has one row per pinned Tab in layout order titled "Space › Tab", with the status and focus of the Tab's row in `sections`. "Agents" (when any live Terminal shows error, blocked, working or done) has one row per such Terminal, most urgent first and otherwise in sidebar order: per Tab its Panes, then its children, then Unsorted.
public func sidebarGroups(layout: Layout, store: TerminalStore, sections: [SidebarSection]) -> [SidebarSection] {
    var groups: [SidebarSection] = []
    var pinned: [SidebarRow] = []
    // Each Terminal the sidebar shows, in sidebar order, with where it lives.
    var shown: [(terminal: String, place: String, childTab: TabID?)] = []
    for section in sections {
        for row in section.rows {
            switch row.kind {
            case .tab(let id):
                guard let tab = layout.spaces.lazy.flatMap(\.tabs).first(where: { $0.id == id }) else { continue }
                let place = "\(section.title) › \(row.title)"
                if tab.pinned {
                    pinned.append(SidebarRow(
                        id: "pinned:\(id.raw)", kind: .tab(id), title: place, status: row.status, depth: 0, isFocused: row.isFocused,
                        icon: row.icon, paneCount: row.paneCount, directory: row.directory
                    ))
                }
                shown += tab.root.terminals.map { ($0, place, nil) }
            case .child(let terminal, let parentTab):
                let parent = section.rows.first { $0.kind == .tab(parentTab) }?.title ?? ""
                shown.append((terminal, "\(section.title) › \(parent)", parentTab))
            case .unsorted(let terminal):
                shown.append((terminal, section.title, nil))
            case .agent:
                continue
            }
        }
    }
    if !pinned.isEmpty {
        groups.append(SidebarSection(
            id: "pinned", space: nil, title: "Pinned", machine: nil, isDisconnected: false, isUnsorted: false,
            rows: pinned, agentCount: pinned.count { $0.status != nil }
        ))
    }

    let agents = shown.enumerated().compactMap { index, entry -> (row: SidebarRow, index: Int)? in
        guard let info = store.terminals[entry.terminal], info.state == "live",
              let status = shownStatus(info, isChild: isChild(info.address, layout: layout, store: store)), status != .idle
        else { return nil }
        let row = SidebarRow(
            id: "agent:\(info.address)", kind: .agent(terminal: info.address), title: Naming.terminalRowTitle(info),
            status: status, depth: 0, isFocused: false, icon: SidebarIcon(info), subtitle: entry.place, childTab: entry.childTab
        )
        return (row, index)
    }
    .sorted { ($1.row.status!.urgency, $0.index) < ($0.row.status!.urgency, $1.index) }
    .map(\.row)
    if !agents.isEmpty {
        groups.append(SidebarSection(
            id: "agents", space: nil, title: "Agents", machine: nil, isDisconnected: false, isUnsorted: false,
            rows: agents, agentCount: agents.count
        ))
    }
    return groups
}

extension SidebarRow {
    /// Whether the row shows the focus: its own `isFocused`, or for an Agent row, whether its Terminal is the visible one.
    public func showsFocus(visibleTerminal: String?) -> Bool {
        if case .agent(let terminal) = kind { return terminal == visibleTerminal }
        return isFocused
    }

    /// The Terminal an Unsorted row, or an Agent row whose Terminal is Unsorted, would open; nil for any other row.
    public func unsortedTerminal(in sections: [SidebarSection]) -> String? {
        switch kind {
        case .unsorted(let terminal):
            return terminal
        case .agent(let terminal):
            return sections.contains { $0.rows.contains { $0.id == "unsorted:\(terminal)" } } ? terminal : nil
        default:
            return nil
        }
    }
}

/// The sidebar's selected row id: `chosen` while a row with that id exists, else the Space section's focused row, else nil.
public func sidebarSelection(chosen: String?, groups: [SidebarSection], sections: [SidebarSection]) -> String? {
    if let chosen, (groups + sections).contains(where: { $0.rows.contains { $0.id == chosen } }) { return chosen }
    return sections.lazy.flatMap(\.rows).first(where: \.isFocused)?.id
}
