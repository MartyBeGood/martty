import Testing
@testable import MarttyCore

struct NamingTests {
    private let home = "/Users/me"
    private let repos: Set<String> = ["/Users/me/src/app"]

    private func space(machine: String? = nil, name: String? = nil, terminal: String = "t1") -> Space {
        Space(id: s1, machine: machine, name: name, tabs: [Tab(id: b1, name: nil, root: .pane(terminal: terminal), focusedTerminal: terminal)], focusedTab: b1)
    }

    private func info(_ address: String = "t1", cwd: String?, foreground: String? = nil, title: String? = "", status: String? = nil) -> [String: TerminalInfo] {
        var info = terminal(address)
        info.cwd = cwd
        info.foregroundCwd = foreground
        info.title = title
        info.status = status.map { TerminalInfo.Status(app: "claude", state: "working", msg: nil, title: $0, kind: nil) }
        return [address: info]
    }

    private func spaceName(_ space: Space, _ terminals: [String: TerminalInfo]) -> String {
        Naming.spaceName(space, terminals: terminals, home: home, isRepoRoot: repos.contains)
    }

    @Test func namedSpaceKeepsItsName() {
        #expect(spaceName(space(name: "work"), info(cwd: "/Users/me/src/app")) == "work")
    }

    @Test func repoRootNamesTheSpace() {
        #expect(spaceName(space(), info(cwd: "/tmp", foreground: "/Users/me/src/app/Sources/Core")) == "app")
    }

    @Test func plainFolderNamesTheSpace() {
        #expect(spaceName(space(), info(cwd: "/Users/me/notes/2026")) == "2026")
    }

    @Test func homeIsTilde() {
        #expect(spaceName(space(), info(cwd: "/Users/me")) == "~")
    }

    @Test func remoteSpaceUsesTheFolderName() {
        let remote = space(machine: "devbox", terminal: "devbox/t1")
        #expect(spaceName(remote, info("devbox/t1", cwd: "/Users/me/src/app/Sources")) == "Sources")
    }

    @Test func unknownTerminalFallsBackToItsAddress() {
        #expect(spaceName(space(), [:]) == "t1")
    }

    @Test func renameToEmptyRestoresAutomaticName() {
        var result = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .renameSpace(s1, "work"))
        result.apply(.renameSpace(s1, ""))
        #expect(spaceName(result.spaces[0], info(cwd: "/Users/me/src/app")) == "app")
        result.apply(.renameTab(b1, "build"))
        #expect(Naming.tabName(result.spaces[0].tabs[0], terminals: [:]) == "build")
        result.apply(.renameTab(b1, ""))
        #expect(Naming.tabName(result.spaces[0].tabs[0], terminals: [:]) == "t1")
    }

    @Test func tabIsNamedLikeItsFocusedTerminalsRow() {
        let tab = space().tabs[0]
        #expect(Naming.tabName(tab, terminals: info(cwd: nil, title: "zsh", status: "fix login")) == "fix login")
        #expect(Naming.tabName(tab, terminals: info(cwd: nil, title: "zsh", status: "")) == "zsh")
        #expect(Naming.tabName(tab, terminals: info(cwd: nil, title: "")) == "/bin/sh")
        var shell = info(cwd: nil, title: "")
        shell["t1"]?.foregroundName = "zsh"
        #expect(Naming.tabName(tab, terminals: shell) == "zsh")
        #expect(Naming.tabName(tab, terminals: [:]) == "t1")
    }

    @Test func namedTabKeepsItsName() {
        var tab = space().tabs[0]
        tab.name = "build"
        #expect(Naming.tabName(tab, terminals: info(cwd: nil, title: "zsh", status: "fix login")) == "build")
    }

    @Test(arguments: [
        ("✳ Claude Code", "Claude Code"),
        ("⠂ Fix the parser", "Fix the parser"),
        ("· Thinking", "Thinking"),
        ("✶✻  two glyphs", "two glyphs"),
        ("✳", "✳"),
        ("vim notes.md", "vim notes.md"),
        ("~ dotfiles", "~ dotfiles"),
        ("✳Claude", "✳Claude"),
    ])
    func terminalTitleDropsALeadingStatusGlyph(_ title: String, _ shown: String) {
        #expect(Naming.terminalTitle(title) == shown)
    }

    @Test func tabNameDropsTheTitlesStatusGlyph() {
        let tab = Tab(id: b1, name: nil, root: .pane(terminal: "t1"), focusedTerminal: "t1")
        #expect(Naming.tabName(tab, terminals: info(cwd: nil, title: "✳ Claude Code")) == "Claude Code")
        #expect(Naming.tabName(tab, terminals: info(cwd: nil, status: "⠐ Fixing it")) == "Fixing it")
    }

    // MARK: Row directory

    private func directory(_ address: String = "t1", cwd: String?, foreground: String? = nil, status: String? = nil, home: String? = "/Users/me") -> String? {
        Naming.rowDirectory(info(address, cwd: cwd, foreground: foreground, status: status)[address]!, home: home)
    }

    @Test func rowDirectoryPrefersTheForegroundsDirectory() {
        #expect(directory(cwd: "/tmp", foreground: "/opt/src") == "/opt/src")
        #expect(directory(cwd: "/tmp") == "/tmp")
        #expect(directory(cwd: nil) == nil)
    }

    @Test func rowDirectoryAbbreviatesTheLocalHome() {
        #expect(directory(cwd: "/Users/me") == "~")
        #expect(directory(cwd: "/Users/me/src/app") == "~/src/app")
        #expect(directory(cwd: "/Users/meg/src") == "/Users/meg/src")
    }

    @Test func rowDirectoryWithoutAKnownHomeIsShownInFull() {
        #expect(directory("devbox/t1", cwd: "/home/me/src", home: nil) == "/home/me/src")
        #expect(directory("devbox/t1", cwd: "/home/me/src", home: "/home/me") == "~/src")
    }

    @Test func agentsShowNoRowDirectory() {
        #expect(directory(cwd: "/tmp", status: "") == nil)
    }
}
