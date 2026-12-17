import Testing
@testable import HerdingCore

@MainActor
struct LayoutSaverTests {
    @Test func loadsAnUnwrittenDocAsEmpty() async throws {
        let saver = LayoutSaver(api: FakeHcAPI(), name: "herding-ghosts.layout")
        #expect(try await saver.load() == Layout())
    }

    @Test func savesEachEditWithTheReturnedVersion() async throws {
        let api = FakeHcAPI()
        let saver = LayoutSaver(api: api, name: "herding-ghosts.layout")
        _ = try await saver.load()

        saver.record(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        saver.record(.renameSpace(s1, "work"))
        await saver.waitUntilIdle()
        saver.record(.split(target: "t1", axis: .horizontal, newTerminal: "t2"))
        await saver.waitUntilIdle()

        #expect(try await api.savedLayout == layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .renameSpace(s1, "work"),
            .split(target: "t1", axis: .horizontal, newTerminal: "t2")
        ))
        #expect(await api.docVersion == UInt64(await api.docSetCalls))
    }

    @Test func docConflictReplaysUnsavedEdits() async throws {
        let api = FakeHcAPI()
        let saver = LayoutSaver(api: api, name: "herding-ghosts.layout")
        var reloaded: [Layout] = []
        saver.onReload = { reloaded.append($0) }
        _ = try await saver.load()

        let theirs = layout(.addSpace(id: s2, machine: nil, tab: b2, terminal: "t2"))
        try await api.writeBehindTheBack(theirs)
        saver.record(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        await saver.waitUntilIdle()

        let merged = layout(.addSpace(id: s2, machine: nil, tab: b2, terminal: "t2"), .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        #expect(reloaded == [merged])
        #expect(try await api.savedLayout == merged)
    }

    @Test func threeConflictsInARowReportAProblem() async throws {
        let api = FakeHcAPI()
        let saver = LayoutSaver(api: api, name: "herding-ghosts.layout")
        var problems: [String] = []
        saver.onProblem = { problems.append($0) }
        _ = try await saver.load()
        await api.set(alwaysConflict: true)

        saver.record(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        await saver.waitUntilIdle()
        #expect(await api.docSetCalls == 3)
        #expect(problems.count == 1)
    }

    @Test func failedSaveKeepsItsEditsForTheNextSave() async throws {
        let api = FakeHcAPI()
        let saver = LayoutSaver(api: api, name: "herding-ghosts.layout")
        var problems: [String] = []
        saver.onProblem = { problems.append($0) }
        _ = try await saver.load()

        await api.set(docSetError: HcClosed())
        saver.record(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        await saver.waitUntilIdle()
        #expect(problems.count == 1)
        #expect(await api.docSetCalls == 1)

        await api.set(docSetError: nil)
        saver.record(.renameSpace(s1, "work"))
        await saver.waitUntilIdle()
        #expect(try await api.savedLayout == layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .renameSpace(s1, "work")))
    }

    @Test func onSavedFiresAfterEachSuccessfulSaveOnly() async throws {
        let api = FakeHcAPI()
        let saver = LayoutSaver(api: api, name: "herding-ghosts.layout")
        var saved = 0
        saver.onSaved = { saved += 1 }
        _ = try await saver.load()

        saver.record(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        await saver.waitUntilIdle()
        #expect(saved == 1)

        await api.set(docSetError: HcClosed())
        saver.record(.renameSpace(s1, "work"))
        await saver.waitUntilIdle()
        #expect(saved == 1)

        await api.set(docSetError: nil)
        saver.record(.renameSpace(s1, "play"))
        await saver.waitUntilIdle()
        #expect(saved == 2)
    }

    @Test func conflictReplayKeepsPins() async throws {
        let api = FakeHcAPI()
        let saver = LayoutSaver(api: api, name: "herding-ghosts.layout")
        let start = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .addTab(space: s1, tab: b2, terminal: "t2"))
        try await api.writeBehindTheBack(start)
        _ = try await saver.load()

        // Another client pins both Tabs; this one unpins b1 and pins b2 again.
        var theirs = start
        theirs.apply(.setPinned(tab: b1, pinned: true))
        theirs.apply(.setPinned(tab: b2, pinned: true))
        try await api.writeBehindTheBack(theirs)
        saver.record(.setPinned(tab: b1, pinned: false))
        saver.record(.setPinned(tab: b2, pinned: true))
        await saver.waitUntilIdle()

        #expect(try await api.savedLayout?.spaces[0].tabs.map(\.pinned) == [false, true])
    }
}
