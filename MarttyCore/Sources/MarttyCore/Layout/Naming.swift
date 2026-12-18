/// Herdr.app's automatic names for Spaces and Tabs.
public enum Naming {
    /// The explicit name, else from the first Pane's Terminal (`foregroundCwd ?? cwd`): the enclosing repo's folder for a local Space, else the folder; `~` at home.
    public static func spaceName(_ space: Space, terminals: [String: TerminalInfo], home: String, isRepoRoot: (String) -> Bool) -> String {
        if let name = space.name { return name }
        guard let first = space.tabs.first?.root.terminals.first else { return "" }
        guard let info = terminals[first], let path = info.foregroundCwd ?? info.cwd else { return first }
        // TODO: remote Space names use the folder name; upgrade path: ask the Machine via machine.exec git rev-parse --show-toplevel and cache it
        if space.machine == nil {
            var candidate = path
            while candidate.count > 1 {
                if isRepoRoot(candidate) { return lastComponent(candidate) }
                candidate = parent(of: candidate)
            }
            if path == home { return "~" }
        }
        return lastComponent(path)
    }

    /// The explicit name, else its focused Terminal's row title, else that Terminal's address.
    public static func tabName(_ tab: Tab, terminals: [String: TerminalInfo]) -> String {
        if let name = tab.name { return name }
        return terminals[tab.focusedTerminal].map(terminalRowTitle) ?? tab.focusedTerminal
    }

    /// A program's title without the status glyphs an agent puts in front of it (Claude Code's "✳ " or its spinner): rows show status at their trailing edge instead.
    public static func terminalTitle(_ title: String) -> String {
        let glyphs = title.prefix { $0 == "·" || $0.unicodeScalars.allSatisfy { $0.properties.generalCategory == .otherSymbol } }
        let rest = title.dropFirst(glyphs.count)
        guard !glyphs.isEmpty, rest.first?.isWhitespace == true else { return title }
        let trimmed = rest.drop { $0.isWhitespace }
        return trimmed.isEmpty ? title : String(trimmed)
    }

    /// A Terminal's own name for a row or title strip: its status title, else its title, else its foreground program's name, else its command, else its address.
    public static func terminalRowTitle(_ info: TerminalInfo) -> String {
        if let title = info.status?.title, !title.isEmpty { return terminalTitle(title) }
        if let title = info.title, !title.isEmpty { return terminalTitle(title) }
        if let name = info.foregroundName, !name.isEmpty { return name }
        return info.argv.isEmpty ? info.address : info.argv.joined(separator: " ")
    }

    /// The directory a row shows after its title (`foregroundCwd ?? cwd`), with `~` for `home`, the home of the Terminal's Machine when known; nil for an Agent, whose row shows its session title alone.
    public static func rowDirectory(_ info: TerminalInfo, home: String?) -> String? {
        guard info.status == nil, let path = info.foregroundCwd ?? info.cwd else { return nil }
        guard let home else { return path }
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    private static func lastComponent(_ path: String) -> String {
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        return trimmed.split(separator: "/").last.map(String.init) ?? trimmed
    }

    private static func parent(of path: String) -> String {
        guard let slash = path.dropLast().lastIndex(of: "/") else { return "/" }
        return slash == path.startIndex ? "/" : String(path[..<slash])
    }
}
