import Foundation
import Testing
@testable import MarttyCore

private func statusFixture(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: "git-status-\(name)", withExtension: "bin", subdirectory: "Fixtures"))
    return String(decoding: try Data(contentsOf: url), as: UTF8.self)
}

/// The argv the model runs for `args` in `directory`.
private func git(_ directory: String, _ args: [String]) -> [String] {
    ["git", "-C", directory, "-c", "core.quotepath=off"] + args
}

private func git(_ directory: String, _ args: String...) -> [String] {
    git(directory, args)
}

private let statusArgs = ["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"]

struct ChangeListTests {
    @Test func parsesEveryKindOfEntry() throws {
        let list = ChangeList.parse(porcelainV2: try statusFixture("mixed"))
        #expect(list.branch == "main")
        #expect(list.staged == [
            FileChange(path: "added.txt", originalPath: nil, kind: .added),
            FileChange(path: "both.txt", originalPath: nil, kind: .modified),
            FileChange(path: "new name.txt", originalPath: "old.txt", kind: .renamed),
        ])
        #expect(list.unstaged == [
            FileChange(path: "both.txt", originalPath: nil, kind: .modified),
            FileChange(path: "gone.txt", originalPath: nil, kind: .deleted),
            FileChange(path: "clash.txt", originalPath: nil, kind: .conflicted),
        ])
        #expect(list.untracked == [
            FileChange(path: "sub/ünïcode.md", originalPath: nil, kind: .added),
            FileChange(path: "untracked dir with späce.txt", originalPath: nil, kind: .added),
        ])
        #expect(!list.isEmpty)
        #expect(list[.staged] == list.staged && list[.unstaged] == list.unstaged && list[.untracked] == list.untracked)
    }

    @Test func detachedHeadHasNoBranch() throws {
        let list = ChangeList.parse(porcelainV2: try statusFixture("detached"))
        #expect(list.branch == nil)
        #expect(list.unstaged == [FileChange(path: "link.txt", originalPath: nil, kind: .typeChanged)])
        #expect(list.staged.isEmpty && list.untracked.isEmpty)
    }

    @Test func aCleanRepoIsEmpty() throws {
        let list = ChangeList.parse(porcelainV2: try statusFixture("clean"))
        #expect(list.branch == "trunk")
        #expect(list.isEmpty)
    }

    @Test func copiesAndWorktreeRenamesKeepTheirOrigin() {
        let output = "2 C. N... 100644 100644 100644 a b C75 copy.txt\0orig.txt\0" + "2 .R N... 100644 100644 100644 a b R100 moved.txt\0was.txt\0"
        let list = ChangeList.parse(porcelainV2: output)
        #expect(list.staged == [FileChange(path: "copy.txt", originalPath: "orig.txt", kind: .copied)])
        #expect(list.unstaged == [FileChange(path: "moved.txt", originalPath: "was.txt", kind: .renamed)])
    }
}

struct DiffLineTests {
    @Test func classifiesEachLine() {
        let text = """
        diff --git a/f.txt b/f.txt
        index 7898192..7f29165 100644
        --- a/f.txt
        +++ b/f.txt
        @@ -1,3 +1,3 @@ heading
         kept
        -gone
        +new
        --- a removed line that looks like a header
        \\ No newline at end of file
        diff --git a/img.png b/img.png
        Binary files a/img.png and b/img.png differ

        """
        #expect(DiffLine.parse(text).map(\.kind) == [
            .fileHeader, .fileHeader, .fileHeader, .fileHeader, .hunkHeader,
            .context, .removed, .added, .removed, .other,
            .fileHeader, .other,
        ])
        #expect(DiffLine.parse(text)[6].text == "-gone")
    }

    @Test func emptyTextHasNoLines() {
        #expect(DiffLine.parse("").isEmpty)
    }
}

@MainActor
struct ChangesModelTests {
    private let here = ChangesTarget(machine: nil, directory: "/src/app/lib", connected: true)

    /// A fake whose `rev-parse` in `directory` answers `root` and whose status there is the mixed fixture.
    private func repo(_ api: FakeHcAPI, directory: String = "/src/app/lib", root: String = "/src/app", status: String? = nil) async throws {
        await api.set(exec: git(directory, "rev-parse", "--show-toplevel"), ExecOutput(code: 0, stdout: Data("\(root)\n".utf8)))
        await api.set(exec: git(root, statusArgs), ExecOutput(code: 0, stdout: Data((try status ?? statusFixture("mixed")).utf8)))
    }

    @Test func noTargetIsNoPane() async {
        let model = ChangesModel()
        await model.refresh(nil, api: FakeHcAPI())
        #expect(model.state == .noPane)
    }

    @Test func loadsTheStatusAtTheRepositoryRootOnTheTargetsMachine() async throws {
        let api = FakeHcAPI()
        let devbox = ChangesTarget(machine: "devbox", directory: "/src/app/lib", connected: true)
        try await repo(api)
        let model = ChangesModel()
        await model.refresh(devbox, api: api)

        #expect(model.state == .loaded(root: "/src/app", ChangeList.parse(porcelainV2: try statusFixture("mixed"))))
        #expect(await api.execCalls == [
            .init(on: "devbox", argv: git("/src/app/lib", "rev-parse", "--show-toplevel"), cwd: nil),
            .init(on: "devbox", argv: git("/src/app", statusArgs), cwd: nil),
        ])
    }

    @Test func nonzeroRevParseIsNotARepositoryAndDropsTheOldList() async throws {
        let api = FakeHcAPI()
        try await repo(api)
        let model = ChangesModel()
        await model.refresh(here, api: api)
        await model.select(list: .unstaged, path: "both.txt")

        let elsewhere = ChangesTarget(machine: nil, directory: "/tmp", connected: true)
        await api.set(exec: git("/tmp", "rev-parse", "--show-toplevel"), ExecOutput(code: 128, stderr: Data("fatal: not a git repository".utf8)))
        await model.refresh(elsewhere, api: api)
        #expect(model.state == .notRepository)
        #expect(model.selection == nil)
        #expect(model.diff == nil)
    }

    @Test func aDisconnectedMachineGivesAMessageWithoutRunningGit() async throws {
        let api = FakeHcAPI()
        try await repo(api)
        let model = ChangesModel()
        await model.refresh(here, api: api)
        let calls = await api.execCalls.count

        await model.refresh(ChangesTarget(machine: "devbox", directory: "/src/app/lib", connected: false), api: api)
        #expect(model.state == .disconnected("devbox"))
        #expect(await api.execCalls.count == calls)
    }

    @Test(arguments: ["unavailable", "machine_unknown"])
    func anUnreachableMachineIsDisconnected(_ kind: String) async {
        let api = FakeHcAPI()
        await api.set(execError: HcError(code: -32000, kind: kind, message: kind))
        let model = ChangesModel()
        await model.refresh(ChangesTarget(machine: "devbox", directory: "/src", connected: true), api: api)
        #expect(model.state == .disconnected("devbox"))
    }

    @Test func otherFailuresShowTheirText() async throws {
        let api = FakeHcAPI()
        let model = ChangesModel()
        await model.refresh(here, api: nil)
        #expect(model.state == .failed("Not connected to hc."))

        await api.set(exec: git("/src/app/lib", "rev-parse", "--show-toplevel"), ExecOutput(code: 0, stdout: Data("/src/app\n".utf8)))
        await api.set(exec: git("/src/app", statusArgs), ExecOutput(code: 128, stderr: Data("fatal: index file corrupt\n".utf8)))
        await model.refresh(here, api: api)
        #expect(model.state == .failed("fatal: index file corrupt"))

        await api.set(exec: git("/src/app", statusArgs), ExecOutput(code: nil, timedOut: true))
        await model.refresh(here, api: api)
        #expect(model.state == .failed("git did not finish in time."))
    }

    @Test func selectingLoadsTheRightDiff() async throws {
        let api = FakeHcAPI()
        try await repo(api)
        let staged = git("/src/app", "diff", "--no-color", "--cached", "-M", "--", "old.txt", "new name.txt")
        let unstaged = git("/src/app", "diff", "--no-color", "--", "both.txt")
        let untracked = git("/src/app", "diff", "--no-color", "--no-index", "--", "/dev/null", "sub/ünïcode.md")
        await api.set(exec: staged, ExecOutput(code: 0, stdout: Data("diff --git old.txt new name.txt\nsimilarity index 100%\n".utf8)))
        await api.set(exec: unstaged, ExecOutput(code: 0, stdout: Data("@@ -1 +1,2 @@\n a\n+b\n".utf8)))
        await api.set(exec: untracked, ExecOutput(code: 1, stdout: Data("@@ -0,0 +1 @@\n+v\n".utf8)))
        let model = ChangesModel()
        await model.refresh(here, api: api)

        await model.select(list: .staged, path: "new name.txt")
        #expect(model.selection == ChangeSelection(list: .staged, path: "new name.txt"))
        #expect(model.diff?.map(\.kind) == [.fileHeader, .fileHeader])
        await model.select(list: .unstaged, path: "both.txt")
        #expect(model.diff?.map(\.kind) == [.hunkHeader, .context, .added])
        await model.select(list: .untracked, path: "sub/ünïcode.md")
        #expect(model.diff?.map(\.kind) == [.hunkHeader, .added])
    }

    @Test func refreshKeepsASelectionThatIsStillListedAndReloadsItsDiff() async throws {
        let api = FakeHcAPI()
        try await repo(api)
        let unstaged = git("/src/app", "diff", "--no-color", "--", "both.txt")
        await api.set(exec: unstaged, ExecOutput(code: 0, stdout: Data("@@ -1 +1 @@\n+one\n".utf8)))
        let model = ChangesModel()
        await model.refresh(here, api: api)
        await model.select(list: .unstaged, path: "both.txt")

        await api.set(exec: unstaged, ExecOutput(code: 0, stdout: Data("@@ -1 +1 @@\n+two\n".utf8)))
        await model.refresh(here, api: api)
        #expect(model.selection == ChangeSelection(list: .unstaged, path: "both.txt"))
        #expect(model.diff?.last?.text == "+two")

        // both.txt is no longer unstaged.
        try await repo(api, status: "1 M. N... 100644 100644 100644 a b both.txt\0")
        await model.refresh(here, api: api)
        #expect(model.selection == nil)
        #expect(model.diff == nil)
    }

    @Test func refreshesRunOneAtATimeAndDropStaleResults() async throws {
        let api = FakeHcAPI()
        for name in ["a", "b", "c", "d"] {
            try await repo(api, directory: "/\(name)", root: "/\(name)", status: "# branch.head \(name)\0")
        }
        let model = ChangesModel()
        func target(_ name: String) -> ChangesTarget { ChangesTarget(machine: nil, directory: "/\(name)", connected: true) }

        await api.set(held: true)
        let first = Task { await model.refresh(target("a"), api: api) }
        #expect(await eventually { await api.execCalls.count == 1 })
        let later = ["b", "c", "d"].map { name in Task { await model.refresh(target(name), api: api) } }
        for _ in 0..<20 { await Task.yield() }
        await api.set(held: false)
        await first.value
        for task in later { await task.value }

        #expect(await api.maxInFlight == 1)
        // a's rev-parse was in flight; b and c were replaced in the queue by d; a's result was dropped before its status ran.
        #expect(await api.execCalls.map(\.argv) == [
            git("/a", "rev-parse", "--show-toplevel"),
            git("/d", "rev-parse", "--show-toplevel"),
            git("/d", statusArgs),
        ])
        #expect(model.state == .loaded(root: "/d", ChangeList(branch: "d")))
    }
}

@MainActor
struct ChangesTargetTests {
    @Test func targetIsTheFocusedPanesDirectoryOnItsMachine() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .split(target: "t1", axis: .horizontal, newTerminal: "t2"),
            .addSpace(id: s2, machine: "devbox", tab: b2, terminal: "devbox/t3"),
            .focusTerminal("t1")
        )
        try await harness.start(
            doc: doc, machines: [Machine(name: "devbox", state: "connected")],
            snapshot: [live("t1", cwd: "/start", foreground: "/src/app"), live("t2", cwd: "/other"), live("devbox/t3", cwd: "/home/me")]
        )
        let controller = harness.controller
        #expect(controller.changesTarget == ChangesTarget(machine: nil, directory: "/src/app", connected: true))

        controller.focus(terminal: "t2")
        #expect(controller.changesTarget == ChangesTarget(machine: nil, directory: "/other", connected: true))

        controller.focus(terminal: "devbox/t3")
        #expect(controller.changesTarget == ChangesTarget(machine: "devbox", directory: "/home/me", connected: true))
    }

    @Test func aDisconnectedMachineIsMarked() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(
            doc: layout(.addSpace(id: s2, machine: "devbox", tab: b2, terminal: "devbox/t3")),
            machines: [Machine(name: "devbox", state: "unreachable")],
            snapshot: [live("devbox/t3", cwd: "/home/me")]
        )
        #expect(harness.controller.changesTarget == ChangesTarget(machine: "devbox", directory: "/home/me", connected: false))
    }

    @Test func noFocusedPaneHasNoTarget() async throws {
        let harness = Harness()
        defer { harness.stop() }
        try await harness.start(snapshot: [])
        #expect(harness.controller.changesTarget == nil)
    }

    @Test func triggerChangesWithTheTargetAndTheFocusedTabsStatuses() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .split(target: "t1", axis: .horizontal, newTerminal: "t2"),
            .addTab(space: s1, tab: b2, terminal: "t3"),
            .focusTerminal("t1")
        )
        try await harness.start(doc: doc, snapshot: [live("t1", cwd: "/src"), live("t2"), live("t3")])
        let controller = harness.controller
        let before = controller.changesTrigger

        await harness.send(.status(terminal: "t3", TerminalInfo.Status(app: "claude", state: "done", msg: nil, title: nil, kind: nil)))
        #expect(controller.changesTrigger == before)

        await harness.send(.status(terminal: "t2", TerminalInfo.Status(app: "claude", state: "done", msg: nil, title: nil, kind: nil)))
        #expect(controller.changesTrigger != before)
        let afterStatus = controller.changesTrigger

        await harness.send(.foreground(terminal: "t1", pid: 1, name: "zsh", cwd: "/src/sub"))
        #expect(controller.changesTrigger != afterStatus)
        #expect(controller.changesTrigger.target?.directory == "/src/sub")
    }

    @Test func triggerChangesWhenACommandFinishesInTheFocusedTab() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .split(target: "t1", axis: .horizontal, newTerminal: "t2"),
            .addTab(space: s1, tab: b2, terminal: "t3"),
            .focusTerminal("t1")
        )
        try await harness.start(doc: doc, snapshot: [live("t1", cwd: "/src"), live("t2"), live("t3")])
        let controller = harness.controller
        let before = controller.changesTrigger

        controller.commandFinished(terminal: "t3")
        #expect(controller.changesTrigger == before)

        controller.commandFinished(terminal: "t2")
        let afterFirst = controller.changesTrigger
        #expect(afterFirst != before)

        controller.commandFinished(terminal: "t2")
        #expect(controller.changesTrigger != afterFirst)
    }

    @Test func viewingAChildTargetsAndTriggersOnTheChild() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let doc = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .addSpace(id: s2, machine: "devbox", tab: b2, terminal: "devbox/t3"),
            .focusTerminal("t1")
        )
        try await harness.start(
            doc: doc, machines: [Machine(name: "devbox", state: "connected")],
            snapshot: [live("t1", cwd: "/src"), live("devbox/t3", cwd: "/home/me"), live("devbox/c4", cwd: "/start", foreground: "/home/me/app", parent: "devbox/t3")]
        )
        let controller = harness.controller
        controller.view(child: "devbox/c4")
        #expect(controller.changesTarget == ChangesTarget(machine: "devbox", directory: "/home/me/app", connected: true))

        // The Child's status changes the trigger; its parent Pane's no longer does.
        let before = controller.changesTrigger
        await harness.send(.status(terminal: "devbox/t3", TerminalInfo.Status(app: "claude", state: "done", msg: nil, title: nil, kind: nil)))
        #expect(controller.changesTrigger == before)
        await harness.send(.status(terminal: "devbox/c4", TerminalInfo.Status(app: "claude", state: "done", msg: nil, title: nil, kind: nil)))
        #expect(controller.changesTrigger != before)
    }
}
