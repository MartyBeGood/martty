import Testing
@testable import MarttyCore

struct PaletteTests {
    private func sections() -> [SidebarSection] {
        let layout = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .addTab(space: s1, tab: b2, terminal: "t2"),
            .renameSpace(s1, "app"),
            .renameTab(b2, "tests")
        )
        var store = TerminalStore()
        var stray = terminal("t9")
        stray.title = "stray"
        _ = store.apply(.snapshot([terminal("t1"), terminal("t2"), stray]))
        return sidebar(layout: layout, store: store, machines: [], home: "/Users/me", isRepoRoot: { _ in false })
    }

    private func titles(_ query: String) -> [String] {
        filter(paletteItems(sections: [], keys: AppConfig.defaults.keys), query: query).map(\.title)
    }

    @Test func itemsCoverActionsSpacesTabsAndUnsortedTerminals() {
        let keys = AppConfig.defaults.keys
        let items = paletteItems(sections: sections(), keys: keys)

        let actions = items.filter { if case .action = $0.target { true } else { false } }
        #expect(actions.map(\.target) == Action.allCases.map { .action($0) })
        #expect(actions.map(\.title) == Action.allCases.map(\.title))
        #expect(actions.first { $0.target == .action(.newTab) }?.detail == "⌘T")

        #expect(items.contains { $0.target == .space(s1) && $0.title == "app" })
        #expect(items.contains { $0.target == .tab(b1) && $0.title == "app › /bin/sh" && $0.detail == "/tmp" })
        #expect(items.contains { $0.target == .tab(b2) && $0.title == "app › tests" })
        #expect(items.contains { $0.target == .terminal("t9") && $0.title == "stray" && $0.detail == "/tmp" })
        #expect(Set(items.map(\.id)).count == items.count)
    }

    @Test func filterMatchesATabsDirectoryButNotAnActionsShortcut() {
        let tab = PaletteItem(id: "tab:1", title: "app › zsh", detail: "~/src/martty", target: .tab(b1))
        let action = PaletteItem(id: "action:x", title: "New Tab", detail: "⌘T", target: .action(.newTab))
        #expect(filter([tab, action], query: "martty") == [tab])
        #expect(filter([tab, action], query: "⌘").isEmpty)
    }

    @Test func titleMatchesRankAboveDirectoryOnlyMatches() {
        let tab = PaletteItem(id: "tab:1", title: "a › zsh", detail: "/tmp/new tab", target: .tab(b1))
        let action = PaletteItem(id: "action:x", title: "New Tab", detail: "⌘T", target: .action(.newTab))
        #expect(filter([tab, action], query: "new tab") == [action, tab])
    }

    @Test func itemsWithoutADirectoryMatchOnTheirTitleAlone() {
        let space = PaletteItem(id: "space:1", title: "app", detail: nil, target: .space(s1))
        let tab = PaletteItem(id: "tab:1", title: "app › zsh", detail: nil, target: .tab(b1))
        #expect(filter([space, tab], query: "app ") == [tab])
        #expect(filter([space], query: " ").isEmpty)
    }

    @Test func unboundActionsHaveNoDetail() {
        var keys = AppConfig.defaults.keys
        keys[.newTab] = nil
        let item = paletteItems(sections: [], keys: keys).first { $0.target == .action(.newTab) }
        #expect(item?.detail == nil)
    }

    @Test func filterMatchesASubsequence() {
        let result = titles("newt")
        #expect(result.contains("New Tab"))
        #expect(!result.contains("New Space"))
    }

    @Test func filterIgnoresCase() {
        #expect(titles("SPL").prefix(2) == ["Split Down", "Split Right"])
    }

    @Test func filterRanksLongerRunsThenShorterTitles() {
        let result = titles("tab")
        #expect(result.prefix(2) == ["New Tab", "Next Tab"])
        #expect(result.firstIndex(of: "New Tab")! < result.firstIndex(of: "Rename Tab")!)
    }

    @Test func filterPrefersAContiguousRunOverAScatteredMatch() {
        let items = [
            PaletteItem(id: "a", title: "s p l x", detail: nil, target: .action(.newTab)),
            PaletteItem(id: "b", title: "a long title with split", detail: nil, target: .action(.splitRight)),
        ]
        #expect(filter(items, query: "spl").map(\.id) == ["b", "a"])
    }

    @Test func nonMatchingQueryReturnsNothing() {
        #expect(titles("zzz").isEmpty)
    }

    @Test func emptyQueryReturnsAllInOriginalOrder() {
        let items = paletteItems(sections: sections(), keys: AppConfig.defaults.keys)
        #expect(filter(items, query: "") == items)
    }
}
