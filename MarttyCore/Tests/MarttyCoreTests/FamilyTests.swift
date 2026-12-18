import Testing
@testable import MarttyCore

struct FamilyTests {
    private func store(_ infos: TerminalInfo...) -> TerminalStore {
        var store = TerminalStore()
        _ = store.apply(.snapshot(infos))
        return store
    }

    private func child(_ address: String, parent: String, dieWithParent: Bool = false, state: String = "live") -> TerminalInfo {
        var info = terminal(address, state: state)
        info.parent = parent
        info.dieWithParent = dieWithParent
        return info
    }

    @Test func familyKillsUnplacedDescendants() {
        let layout = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "p1"))
        let store = store(terminal("p1"), child("c1", parent: "p1"), child("c2", parent: "c1"), terminal("other"))
        let family = family(of: ["p1"], layout: layout, store: store)
        #expect(Set(family.kill) == ["p1", "c1", "c2"])
        #expect(family.alsoEnds.isEmpty)
    }

    @Test func familyIgnoresFinishedDescendants() {
        let layout = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "p1"))
        let store = store(terminal("p1"), child("c1", parent: "p1", state: "finished"))
        #expect(family(of: ["p1"], layout: layout, store: store).kill == ["p1"])
    }

    @Test func placedDescendantDyingWithParentIsNamed() {
        let layout = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "p1"), .addTab(space: s1, tab: b2, terminal: "c3"))
        let dying = store(terminal("p1"), child("c3", parent: "p1", dieWithParent: true))
        let family = family(of: ["p1"], layout: layout, store: dying)
        #expect(family.kill == ["p1"])
        #expect(family.alsoEnds == ["c3"])

        let surviving = store(terminal("p1"), child("c3", parent: "p1", dieWithParent: false))
        let spared = MarttyCore.family(of: ["p1"], layout: layout, store: surviving)
        #expect(spared.kill == ["p1"])
        #expect(spared.alsoEnds.isEmpty)
    }

    @Test func aPlacedDescendantInTheRootsIsNotNamed() {
        let layout = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "p1"), .split(target: "p1", axis: .horizontal, newTerminal: "p2"))
        let store = store(terminal("p1"), child("p2", parent: "p1", dieWithParent: true))
        let family = family(of: ["p1", "p2"], layout: layout, store: store)
        #expect(family.kill == ["p1", "p2"])
        #expect(family.alsoEnds.isEmpty)
    }

    @Test func descendantsBeyondASurvivingPlacedChildAreLeftAlone() {
        let layout = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "p1"), .addTab(space: s1, tab: b2, terminal: "c3"))
        let store = store(terminal("p1"), child("c3", parent: "p1"), child("g1", parent: "c3"))
        let family = family(of: ["p1"], layout: layout, store: store)
        #expect(family.kill == ["p1"])
        #expect(family.alsoEnds.isEmpty)
    }

    @Test func unplacedDescendantsBelowAPlacedOneDyingWithTheParentAreListedSeparately() {
        let layout = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "p1"), .addTab(space: s1, tab: b2, terminal: "c3"))
        let dying = store(terminal("p1"), child("c3", parent: "p1", dieWithParent: true), child("g1", parent: "c3", dieWithParent: true))
        let family = family(of: ["p1"], layout: layout, store: dying)
        #expect(family.kill == ["p1"])
        #expect(family.alsoEnds == ["c3"])
        #expect(family.endsBelow == ["g1"])

        let surviving = store(terminal("p1"), child("c3", parent: "p1", dieWithParent: true), child("g1", parent: "c3", dieWithParent: false))
        #expect(MarttyCore.family(of: ["p1"], layout: layout, store: surviving).endsBelow.isEmpty)
    }
}
