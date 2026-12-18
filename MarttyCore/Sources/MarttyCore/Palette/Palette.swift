/// One entry in the command palette.
public struct PaletteItem: Identifiable, Equatable, Sendable {
    public enum Target: Equatable, Sendable {
        case action(Action), space(SpaceID), tab(TabID), terminal(String)
    }

    public let id: String
    public let title: String
    /// An action's shortcut, as menus show it; a Tab's or Terminal's directory, which search also matches.
    public let detail: String?
    public let target: Target
}

/// Every Action, then every Space with its Tabs ("Space › Tab"), then every unsorted Terminal.
public func paletteItems(sections: [SidebarSection], keys: [Action: Shortcut]) -> [PaletteItem] {
    var items = Action.allCases.map { action in
        PaletteItem(id: "action:\(action.rawValue)", title: action.title, detail: keys[action]?.display, target: .action(action))
    }
    for section in sections {
        if let space = section.space {
            items.append(PaletteItem(id: "space:\(space.raw)", title: section.title, detail: nil, target: .space(space)))
        }
        for row in section.rows {
            switch row.kind {
            case .tab(let tab):
                items.append(PaletteItem(id: "tab:\(tab.raw)", title: "\(section.title) › \(row.title)", detail: row.directory, target: .tab(tab)))
            case .unsorted(let terminal):
                items.append(PaletteItem(id: "terminal:\(terminal)", title: row.title, detail: row.directory, target: .terminal(terminal)))
            case .child, .agent:
                break
            }
        }
    }
    return items
}

/// Items whose title (plus directory, for non-actions) contains `query` as a case-insensitive subsequence. Title matches come first, then directory-only ones; each ranked by the longest run of the query found contiguously in the matched text, then shorter title, then original order.
public func filter(_ items: [PaletteItem], query: String) -> [PaletteItem] {
    let query = Array(query.lowercased())
    guard !query.isEmpty else { return items }
    let ranked: [(item: PaletteItem, directoryOnly: Int, run: Int, index: Int)] = items.enumerated().compactMap { index, item in
        let title = item.title.lowercased()
        if isSubsequence(query, of: title) { return (item, 0, longestRun(of: query, in: title), index) }
        if case .action = item.target { return nil }
        guard let directory = item.detail, !directory.isEmpty else { return nil }
        let text = "\(title) \(directory.lowercased())"
        return isSubsequence(query, of: text) ? (item, 1, longestRun(of: query, in: text), index) : nil
    }
    return ranked.sorted { a, b in
        (a.directoryOnly, -a.run, a.item.title.count, a.index) < (b.directoryOnly, -b.run, b.item.title.count, b.index)
    }.map(\.item)
}

private func isSubsequence(_ query: [Character], of title: String) -> Bool {
    var remaining = query[...]
    for char in title where char == remaining.first {
        remaining = remaining.dropFirst()
        if remaining.isEmpty { return true }
    }
    return remaining.isEmpty
}

/// The length of the longest substring of `query` that occurs in `title`.
private func longestRun(of query: [Character], in title: String) -> Int {
    for length in stride(from: query.count, to: 0, by: -1) {
        for start in 0...(query.count - length) where title.contains(String(query[start..<(start + length)])) {
            return length
        }
    }
    return 0
}
