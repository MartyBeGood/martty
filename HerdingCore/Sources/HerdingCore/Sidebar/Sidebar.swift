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

    /// Higher is more urgent: error > blocked > working > done > idle.
    var urgency: Int {
        switch self {
        case .idle: 0
        case .done: 1
        case .working: 2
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

public struct SidebarRow: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case tab(TabID)
        case child(terminal: String, parentTab: TabID)
        case unsorted(terminal: String)
    }

    public let id: String
    public let kind: Kind
    public let title: String
    public let status: AgentStatus?
    public let depth: Int
    public let isFocused: Bool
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
public func sidebar(layout: Layout, store: TerminalStore, machines: [Machine], home: String, isRepoRoot: (String) -> Bool) -> [SidebarSection] {
    let placed = layout.allTerminals
    // Address order is creation order: hc counts in base 36, so shorter comes first.
    let ordered = store.terminals.values.sorted { ($0.address.count, $0.address) < ($1.address.count, $1.address) }
    var children: [String: [TerminalInfo]] = [:]
    for info in ordered {
        if let parent = info.parent { children[parent, default: []].append(info) }
    }
    func status(_ address: String) -> AgentStatus? {
        AgentStatus(store.terminals[address]?.status?.state)
    }

    var sections = layout.spaces.map { space in
        var rows: [SidebarRow] = []
        var agents = 0
        for (index, tab) in space.tabs.enumerated() {
            let tabTerminals = tab.root.terminals
            let statuses = tabTerminals.compactMap(status)
            agents += statuses.count
            rows.append(SidebarRow(
                id: "tab:\(tab.id.raw)", kind: .tab(tab.id),
                title: Naming.tabName(tab, position: index + 1, terminals: store.terminals),
                status: statuses.max { $0.urgency < $1.urgency }, depth: 0,
                isFocused: layout.focusedSpace == space.id && space.focusedTab == tab.id
            ))
            var visited = Set(tabTerminals)
            func descend(_ address: String, depth: Int) {
                for child in children[address] ?? [] where !placed.contains(child.address) && visited.insert(child.address).inserted {
                    if child.state == "live" {
                        let childStatus = status(child.address)
                        if childStatus != nil { agents += 1 }
                        rows.append(SidebarRow(
                            id: "child:\(child.address)", kind: .child(terminal: child.address, parentTab: tab.id),
                            title: title(child), status: childStatus, depth: depth, isFocused: false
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
        sections.append(SidebarSection(
            id: "unsorted", space: nil, title: "Unsorted", machine: nil, isDisconnected: false, isUnsorted: true,
            rows: unsorted.map { info in
                SidebarRow(id: "unsorted:\(info.address)", kind: .unsorted(terminal: info.address), title: title(info), status: status(info.address), depth: 0, isFocused: false)
            },
            agentCount: unsorted.count { status($0.address) != nil }
        ))
    }
    return sections
}

/// The groups above the Space sections: "Pinned" (when any Tab is pinned), one row per pinned Tab in layout order titled "Space › Tab". Titles, status and focus come from the Tab's row in `sections`.
public func sidebarGroups(layout: Layout, store: TerminalStore, sections: [SidebarSection]) -> [SidebarSection] {
    var pinned: [SidebarRow] = []
    for space in layout.spaces {
        guard let section = sections.first(where: { $0.space == space.id }) else { continue }
        for tab in space.tabs where tab.pinned {
            guard let row = section.rows.first(where: { $0.kind == .tab(tab.id) }) else { continue }
            pinned.append(SidebarRow(
                id: "pinned:\(tab.id.raw)", kind: .tab(tab.id), title: "\(section.title) › \(row.title)",
                status: row.status, depth: 0, isFocused: row.isFocused
            ))
        }
    }
    guard !pinned.isEmpty else { return [] }
    return [SidebarSection(
        id: "pinned", space: nil, title: "Pinned", machine: nil, isDisconnected: false, isUnsorted: false,
        rows: pinned, agentCount: pinned.count { $0.status != nil }
    )]
}

/// A Terminal's own name for a row: its status title, else its title, else its command, else its address.
private func title(_ info: TerminalInfo) -> String {
    if let title = info.status?.title, !title.isEmpty { return Naming.terminalTitle(title) }
    if let title = info.title, !title.isEmpty { return Naming.terminalTitle(title) }
    return info.argv.isEmpty ? info.address : info.argv.joined(separator: " ")
}
