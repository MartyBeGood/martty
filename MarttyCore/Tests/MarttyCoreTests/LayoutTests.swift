import Foundation
import Testing
@testable import MarttyCore

let s1 = SpaceID(raw: "sp000000000001")
let s2 = SpaceID(raw: "sp000000000002")
let s3 = SpaceID(raw: "sp000000000003")
let b1 = TabID(raw: "tb000000000001")
let b2 = TabID(raw: "tb000000000002")
let b3 = TabID(raw: "tb000000000003")

/// A layout built by edits, as the controller builds it.
func layout(_ edits: LayoutEdit...) -> Layout {
    var layout = Layout()
    for edit in edits { layout.apply(edit) }
    return layout
}

struct LayoutTests {
    @Test func idsAreRandomWithPrefix() {
        let id = SpaceID.random()
        #expect(id.raw.hasPrefix("sp"))
        #expect(id.raw.count == 14)
        #expect(id.raw.dropFirst(2).allSatisfy { $0.isHexDigit })
        #expect(id != SpaceID.random())
        #expect(TabID.random().raw.hasPrefix("tb"))
    }

    @Test func roundTripsThroughCodable() throws {
        var original = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .split(target: "t1", axis: .horizontal, newTerminal: "t2"),
            .addSpace(id: s2, machine: "devbox", tab: b2, terminal: "devbox/t1"),
            .renameSpace(s2, "remote")
        )
        original.apply(.setRatio(tab: b1, path: [], ratio: 0.3))
        let data = try JSONEncoder().encode(original)
        #expect(try JSONDecoder().decode(Layout.self, from: data) == original)
        // IDs are stored as plain strings.
        #expect(String(decoding: data, as: UTF8.self).contains(#""sp000000000001""#))
    }

    @Test func editsRoundTripThroughCodable() throws {
        let edits: [LayoutEdit] = [
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .removeSpace(s1),
            .setRatio(tab: b1, path: [.second, .first], ratio: 0.4),
            .prune(keeping: ["t1"], machines: [nil, "devbox"]),
        ]
        #expect(try JSONDecoder().decode([LayoutEdit].self, from: JSONEncoder().encode(edits)) == edits)
    }

    @Test func addSpaceFocusesIt() {
        let result = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        #expect(result.focusedSpace == s1)
        #expect(result.focusedTab?.id == b1)
        #expect(result.focusedTab?.focusedTerminal == "t1")
        #expect(result.allTerminals == ["t1"])
    }

    @Test func splitThenRemoveRestoresTheTree() {
        let original = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        var edited = original
        edited.apply(.split(target: "t1", axis: .vertical, newTerminal: "t2"))
        #expect(edited.focusedTab?.root == .split(axis: .vertical, ratio: 0.5, first: .pane(terminal: "t1"), second: .pane(terminal: "t2")))
        #expect(edited.focusedTab?.focusedTerminal == "t2")
        edited.apply(.remove(terminal: "t2"))
        #expect(edited == original)
    }

    @Test func removingTheLastPaneRemovesTabThenSpace() {
        var result = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .addSpace(id: s2, machine: nil, tab: b2, terminal: "t2"),
            .addTab(space: s2, tab: b3, terminal: "t3")
        )
        result.apply(.remove(terminal: "t3"))
        #expect(result.spaces.map(\.id) == [s1, s2])
        #expect(result.spaces[1].tabs.map(\.id) == [b2])
        #expect(result.spaces[1].focusedTab == b2)

        result.apply(.remove(terminal: "t2"))
        #expect(result.spaces.map(\.id) == [s1])
        #expect(result.focusedSpace == s1)
    }

    @Test func removingFocusedSpaceFocusesThePreviousOne() {
        var result = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .addSpace(id: s2, machine: nil, tab: b2, terminal: "t2"),
            .addSpace(id: s3, machine: nil, tab: b3, terminal: "t3"),
            .focusSpace(s2)
        )
        result.apply(.removeSpace(s2))
        #expect(result.focusedSpace == s1)
        result.apply(.removeSpace(s1))
        #expect(result.focusedSpace == s3)
        result.apply(.removeSpace(s3))
        #expect(result.focusedSpace == nil)
        #expect(result.focusedTab == nil)
    }

    @Test func removingAFocusedPaneFocusesItsNeighbor() {
        var result = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "a"),
            .split(target: "a", axis: .horizontal, newTerminal: "b"),
            .split(target: "b", axis: .vertical, newTerminal: "c")
        )
        #expect(result.focusedTab?.focusedTerminal == "c")
        result.apply(.remove(terminal: "c"))
        #expect(result.focusedTab?.focusedTerminal == "b")
    }

    @Test func neighborFollowsGeometry() {
        // [a | [b / c]]
        let result = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "a"),
            .split(target: "a", axis: .horizontal, newTerminal: "b"),
            .split(target: "b", axis: .vertical, newTerminal: "c")
        )
        #expect(result.neighbor(of: "a", .right) == "b")
        #expect(result.neighbor(of: "c", .left) == "a")
        #expect(result.neighbor(of: "b", .down) == "c")
        #expect(result.neighbor(of: "c", .up) == "b")
        #expect(result.neighbor(of: "a", .left) == nil)
        #expect(result.neighbor(of: "b", .right) == nil)
        #expect(result.neighbor(of: "missing", .right) == nil)
    }

    @Test func setRatioFollowsThePathAndClamps() {
        var result = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "a"),
            .split(target: "a", axis: .horizontal, newTerminal: "b"),
            .split(target: "b", axis: .vertical, newTerminal: "c")
        )
        result.apply(.setRatio(tab: b1, path: [.second], ratio: 0.25))
        result.apply(.setRatio(tab: b1, path: [], ratio: 0.95))
        #expect(result.focusedTab?.root == .split(
            axis: .horizontal, ratio: 0.9, first: .pane(terminal: "a"),
            second: .split(axis: .vertical, ratio: 0.25, first: .pane(terminal: "b"), second: .pane(terminal: "c"))
        ))
        result.apply(.setRatio(tab: b1, path: [.second], ratio: 0.01))
        guard case .split(_, _, _, .split(_, let ratio, _, _)) = result.focusedTab?.root else {
            Issue.record("tree changed shape")
            return
        }
        #expect(ratio == 0.1)
        let before = result
        result.apply(.setRatio(tab: b1, path: [.first], ratio: 0.5)) // a pane, not a split
        #expect(result == before)
    }

    @Test func pruneOnlyTouchesAuthoritativeMachines() {
        var result = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .split(target: "t1", axis: .horizontal, newTerminal: "t2"),
            .addSpace(id: s2, machine: "devbox", tab: b2, terminal: "devbox/t1")
        )
        result.apply(.prune(keeping: ["t1"], machines: [nil]))
        #expect(result.allTerminals == ["t1", "devbox/t1"])
        result.apply(.prune(keeping: ["t1"], machines: [nil, "devbox"]))
        #expect(result.allTerminals == ["t1"])
        #expect(result.spaces.map(\.id) == [s1])
    }

    @Test func replayingAddTabWithoutItsSpaceIsANoOp() {
        var result = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        let before = result
        result.apply(.addTab(space: s2, tab: b2, terminal: "t2"))
        #expect(result == before)
        result.apply(.addTab(space: s1, tab: b1, terminal: "t2")) // tab id already used
        #expect(result == before)
        result.apply(.split(target: "missing", axis: .horizontal, newTerminal: "t3"))
        result.apply(.remove(terminal: "missing"))
        result.apply(.focusTab(b3))
        result.apply(.renameTab(b3, "x"))
        #expect(result == before)
    }

    @Test func focusEditsMoveFocus() throws {
        var result = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .addTab(space: s1, tab: b2, terminal: "t2"),
            .addSpace(id: s2, machine: nil, tab: b3, terminal: "t3")
        )
        result.apply(.focusTerminal("t1"))
        #expect(result.focusedSpace == s1)
        #expect(result.focusedTab?.id == b1)
        result.apply(.focusTab(b2))
        #expect(result.focusedTab?.id == b2)
        result.apply(.focusSpace(s2))
        #expect(result.focusedTab?.id == b3)
        let located = try #require(result.locate(terminal: "t2"))
        #expect(located.0 == s1)
        #expect(located.1 == b2)
    }

    @Test func emptyNamesBecomeNil() {
        var result = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        result.apply(.renameSpace(s1, "work"))
        result.apply(.renameTab(b1, "build"))
        #expect(result.spaces[0].name == "work")
        #expect(result.spaces[0].tabs[0].name == "build")
        result.apply(.renameSpace(s1, ""))
        result.apply(.renameTab(b1, ""))
        #expect(result.spaces[0].name == nil)
        #expect(result.spaces[0].tabs[0].name == nil)
    }

    // MARK: Moving

    @Test func moveSpaceToIndex() {
        var result = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .addSpace(id: s2, machine: nil, tab: b2, terminal: "t2"),
            .addSpace(id: s3, machine: nil, tab: b3, terminal: "t3")
        )
        result.apply(.moveSpace(s1, to: 2))
        #expect(result.spaces.map(\.id) == [s2, s3, s1])
        result.apply(.moveSpace(s1, to: 2))
        #expect(result.spaces.map(\.id) == [s2, s3, s1])
        result.apply(.moveSpace(s1, to: 0))
        #expect(result.spaces.map(\.id) == [s1, s2, s3])
        result.apply(.moveSpace(s1, to: 99))
        #expect(result.spaces.map(\.id) == [s2, s3, s1])
        result.apply(.moveSpace(s1, to: -5))
        #expect(result.spaces.map(\.id) == [s1, s2, s3])
    }

    @Test func moveTabStaysInItsSpace() {
        var result = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .addTab(space: s1, tab: b2, terminal: "t2"),
            .addTab(space: s1, tab: b3, terminal: "t3"),
            .addSpace(id: s2, machine: nil, tab: TabID(raw: "tb000000000004"), terminal: "t4")
        )
        result.apply(.moveTab(b3, to: 0))
        #expect(result.spaces[0].tabs.map(\.id) == [b3, b1, b2])
        result.apply(.moveTab(b3, to: 0))
        #expect(result.spaces[0].tabs.map(\.id) == [b3, b1, b2])
        result.apply(.moveTab(b3, to: 99))
        #expect(result.spaces[0].tabs.map(\.id) == [b1, b2, b3])
        #expect(result.spaces[1].tabs.count == 1)
    }

    @Test func moveMissingIsNoOp() {
        var result = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        let before = result
        result.apply(.moveSpace(s2, to: 0))
        result.apply(.moveTab(b2, to: 0))
        #expect(result == before)
    }

    @Test func movesLeaveFocusAlone() {
        var result = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .addTab(space: s1, tab: b2, terminal: "t2"),
            .addSpace(id: s2, machine: nil, tab: b3, terminal: "t3"),
            .focusTab(b1)
        )
        let before = result
        result.apply(.moveSpace(s2, to: 0))
        result.apply(.moveTab(b2, to: 0))
        #expect(result.focusedSpace == before.focusedSpace)
        #expect(result.focusedTab?.id == b1)
        #expect(result.focusedTab?.focusedTerminal == "t1")
    }

    // MARK: Dragging a split

    /// s1: b1 = t1 | t2, b2 = t3; s2: b3 = t4.
    private let dragLayout = layout(
        .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
        .split(target: "t1", axis: .horizontal, newTerminal: "t2"),
        .addTab(space: s1, tab: b2, terminal: "t3"),
        .addSpace(id: s2, machine: nil, tab: b3, terminal: "t4"),
        .focusTerminal("t1")
    )

    private func tab(_ layout: Layout, _ id: TabID) -> Tab? {
        layout.spaces.lazy.flatMap(\.tabs).first { $0.id == id }
    }

    @Test func swapExchangesPanes() {
        var result = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .split(target: "t1", axis: .horizontal, newTerminal: "t2"),
            .split(target: "t2", axis: .vertical, newTerminal: "t3")
        )
        result.apply(.swapPanes(first: "t1", second: "t3"))
        let swapped = SplitNode.split(axis: .horizontal, ratio: 0.5, first: .pane(terminal: "t3"), second: .split(axis: .vertical, ratio: 0.5, first: .pane(terminal: "t2"), second: .pane(terminal: "t1")))
        #expect(result.spaces[0].tabs[0].root == swapped)
        // Applying it twice equals once: `first` no longer precedes `second`.
        result.apply(.swapPanes(first: "t1", second: "t3"))
        #expect(result.spaces[0].tabs[0].root == swapped)
    }

    @Test func swapAcrossTabsOrWithMissingIsNoOp() {
        var result = dragLayout
        result.apply(.swapPanes(first: "t1", second: "t3"))
        result.apply(.swapPanes(first: "t1", second: "t9"))
        result.apply(.swapPanes(first: "t1", second: "t1"))
        #expect(result == dragLayout)
    }

    @Test func edgeDropSplitsTarget() {
        let expected: [(DropEdge, SplitNode)] = [
            (.left, .split(axis: .horizontal, ratio: 0.5, first: .pane(terminal: "t3"), second: .pane(terminal: "t1"))),
            (.right, .split(axis: .horizontal, ratio: 0.5, first: .pane(terminal: "t1"), second: .pane(terminal: "t3"))),
            (.top, .split(axis: .vertical, ratio: 0.5, first: .pane(terminal: "t3"), second: .pane(terminal: "t1"))),
            (.bottom, .split(axis: .vertical, ratio: 0.5, first: .pane(terminal: "t1"), second: .pane(terminal: "t3"))),
        ]
        for (edge, node) in expected {
            var result = layout(
                .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
                .split(target: "t1", axis: .horizontal, newTerminal: "t2"),
                .split(target: "t2", axis: .vertical, newTerminal: "t3")
            )
            result.apply(.movePane(terminal: "t3", onto: "t1", edge: edge))
            // t3's split collapsed into t2; t1's Pane became the new split.
            #expect(result.spaces[0].tabs[0].root == .split(axis: .horizontal, ratio: 0.5, first: node, second: .pane(terminal: "t2")), "\(edge)")
            #expect(result.focusedTab?.focusedTerminal == "t3")
        }
    }

    @Test func moveAcrossTabsSplitsTargetAndFocusesMoved() {
        var result = dragLayout
        result.apply(.movePane(terminal: "t2", onto: "t3", edge: .bottom))
        #expect(tab(result, b1)?.root == .pane(terminal: "t1"))
        #expect(tab(result, b1)?.focusedTerminal == "t1")
        #expect(tab(result, b2)?.root == .split(axis: .vertical, ratio: 0.5, first: .pane(terminal: "t3"), second: .pane(terminal: "t2")))
        #expect(result.focusedTab?.id == b2)
        #expect(result.focusedTab?.focusedTerminal == "t2")
    }

    @Test func movingLastPaneClosesItsTab() {
        var result = dragLayout
        result.apply(.movePane(terminal: "t3", onto: "t2", edge: .right))
        #expect(result.spaces[0].tabs.map(\.id) == [b1])
        #expect(tab(result, b1)?.root.terminals == ["t1", "t2", "t3"])
        // Review Focus 5: focus stays on the moved Pane.
        #expect(result.focusedSpace == s1)
        #expect(result.focusedTab?.id == b1)
        #expect(result.focusedTab?.focusedTerminal == "t3")
    }

    @Test func movingLastPaneClosesItsSpace() {
        var result = dragLayout
        result.apply(.movePane(terminal: "t4", onto: "t1", edge: .left))
        #expect(result.spaces.map(\.id) == [s1])
        #expect(tab(result, b1)?.root.terminals == ["t4", "t1", "t2"])
        #expect(result.focusedSpace == s1)
        #expect(result.focusedTab?.focusedTerminal == "t4")
    }

    @Test func dropOnSelfIsNoOp() {
        var result = dragLayout
        for edge in [DropEdge.left, .right, .top, .bottom] {
            result.apply(.movePane(terminal: "t1", onto: "t1", edge: edge))
        }
        // Already in that position: t1 is left of t2.
        result.apply(.movePane(terminal: "t1", onto: "t2", edge: .left))
        result.apply(.movePane(terminal: "t9", onto: "t1", edge: .left))
        result.apply(.movePane(terminal: "t1", onto: "t9", edge: .left))
        #expect(result == dragLayout)
    }

    @Test func moveAcrossMachinesIsRefused() {
        var result = dragLayout
        result.apply(.addSpace(id: s3, machine: "devbox", tab: TabID(raw: "tb000000000004"), terminal: "devbox/t5"))
        let before = result
        result.apply(.movePane(terminal: "devbox/t5", onto: "t1", edge: .left))
        result.apply(.movePaneToNewTab(terminal: "t1", space: s3, tab: TabID(raw: "tb000000000009"), index: 0))
        #expect(result == before)
    }

    @Test func movePaneToNewTabAtIndex() {
        let b9 = TabID(raw: "tb000000000009")
        // s1 tabs before: [b1, b2]. Into the earlier gap (0) and the later gap (2).
        for (index, order) in [(0, [b9, b1, b2]), (2, [b1, b2, b9])] {
            var result = dragLayout
            result.apply(.movePaneToNewTab(terminal: "t2", space: s1, tab: b9, index: index))
            #expect(result.spaces[0].tabs.map(\.id) == order, "\(index)")
            #expect(tab(result, b1)?.root == .pane(terminal: "t1"))
            #expect(tab(result, b9)?.root == .pane(terminal: "t2"))
            #expect(result.focusedTab?.id == b9)
            #expect(result.focusedTab?.focusedTerminal == "t2")
        }
    }

    @Test func movingLastPaneToNewTabRightWhereItWasKeepsFocus() {
        let b9 = TabID(raw: "tb000000000009")
        var result = dragLayout
        // b2 (only t3) is at index 1; the gap before it is index 1.
        result.apply(.movePaneToNewTab(terminal: "t3", space: s1, tab: b9, index: 1))
        #expect(result.spaces[0].tabs.map(\.id) == [b1, b9])
        #expect(tab(result, b9)?.root == .pane(terminal: "t3"))
        #expect(result.focusedTab?.id == b9)
        #expect(result.focusedTab?.focusedTerminal == "t3")
    }

    @Test func movingOnlyPaneToNewTabInOwnSpaceKeepsSpace() {
        let b9 = TabID(raw: "tb000000000009")
        var result = dragLayout
        result.apply(.movePaneToNewTab(terminal: "t4", space: s2, tab: b9, index: 0))
        #expect(result.spaces.map(\.id) == [s1, s2])
        #expect(result.spaces[1].tabs.map(\.id) == [b9])
        #expect(result.spaces[1].focusedTab == b9)
        #expect(result.focusedSpace == s2)
        #expect(result.focusedTab?.focusedTerminal == "t4")
    }

    @Test func movePaneToNewTabInAnotherSpaceClosesEmptiedSpace() {
        let b9 = TabID(raw: "tb000000000009")
        var result = dragLayout
        result.apply(.movePaneToNewTab(terminal: "t4", space: s1, tab: b9, index: 1))
        #expect(result.spaces.map(\.id) == [s1])
        #expect(result.spaces[0].tabs.map(\.id) == [b1, b9, b2])
        #expect(result.focusedTab?.focusedTerminal == "t4")
    }

    @Test func movePaneToNewTabIsNoOpWhenTabExistsOrTargetsMissing() {
        var result = dragLayout
        result.apply(.movePaneToNewTab(terminal: "t2", space: s1, tab: b3, index: 0))
        result.apply(.movePaneToNewTab(terminal: "t9", space: s1, tab: TabID(raw: "tb000000000009"), index: 0))
        result.apply(.movePaneToNewTab(terminal: "t2", space: s3, tab: TabID(raw: "tb000000000009"), index: 0))
        #expect(result == dragLayout)
    }

    @Test func dragEditsReplayIdempotently() throws {
        let b9 = TabID(raw: "tb000000000009")
        let edits: [LayoutEdit] = [
            .swapPanes(first: "t1", second: "t2"),
            .movePane(terminal: "t3", onto: "t2", edge: .top),
            .movePane(terminal: "t4", onto: "t1", edge: .right),
            .movePaneToNewTab(terminal: "t1", space: s1, tab: b9, index: 0),
        ]
        // Each edit applied twice gives what it gave once.
        var result = dragLayout
        for edit in edits {
            result.apply(edit)
            let once = result
            result.apply(edit)
            #expect(result == once, "\(edit)")
        }
        #expect(result.spaces.map(\.id) == [s1])
        #expect(result.spaces[0].tabs.map(\.id) == [b9, b1])
        #expect(tab(result, b1)?.root.terminals == ["t3", "t2", "t4"])
        #expect(try JSONDecoder().decode([LayoutEdit].self, from: JSONEncoder().encode(edits)) == edits)
    }

    // MARK: Pinning

    @Test func aV1DocDecodesAsUnpinned() throws {
        let doc = #"{"spaces":[{"id":"sp000000000001","tabs":[{"id":"tb000000000001","root":{"pane":{"terminal":"t1"}},"focusedTerminal":"t1"}],"focusedTab":"tb000000000001"}],"focusedSpace":"sp000000000001"}"#
        let decoded = try JSONDecoder().decode(Layout.self, from: Data(doc.utf8))
        #expect(decoded == layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1")))
        #expect(decoded.spaces[0].tabs[0].pinned == false)
    }

    @Test func pinnedRoundTripsThroughCodable() throws {
        let original = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .setPinned(tab: b1, pinned: true))
        #expect(try JSONDecoder().decode(Layout.self, from: JSONEncoder().encode(original)) == original)
        let edit = LayoutEdit.setPinned(tab: b1, pinned: true)
        #expect(try JSONDecoder().decode(LayoutEdit.self, from: JSONEncoder().encode(edit)) == edit)
    }

    @Test func setPinnedSetsTheFlagAndIsIdempotent() {
        var pinned = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"), .addTab(space: s1, tab: b2, terminal: "t2"))
        pinned.apply(.setPinned(tab: b1, pinned: true))
        #expect(pinned.spaces[0].tabs.map(\.pinned) == [true, false])
        var twice = pinned
        twice.apply(.setPinned(tab: b1, pinned: true))
        #expect(twice == pinned)
        pinned.apply(.setPinned(tab: b1, pinned: false))
        #expect(pinned.spaces[0].tabs.map(\.pinned) == [false, false])
    }

    @Test func setPinnedOnAMissingTabIsANoOp() {
        let original = layout(.addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"))
        var edited = original
        edited.apply(.setPinned(tab: b2, pinned: true))
        #expect(edited == original)
    }

    // MARK: Viewing a Child

    private let viewLayout = layout(
        .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
        .addTab(space: s1, tab: b2, terminal: "t2"),
        .addSpace(id: s2, machine: nil, tab: b3, terminal: "t3")
    )

    @Test func viewChildFocusesItsTabAndSpace() {
        var result = viewLayout
        result.apply(.viewChild(terminal: "c1", tab: b1))
        #expect(result.focusedSpace == s1)
        #expect(result.focusedTab?.id == b1)
        #expect(result.spaces[0].viewedChild == "c1")
        #expect(result.spaces[1].viewedChild == nil)
    }

    @Test func viewChildPersistsAcrossSpaceSwitch() {
        var result = viewLayout
        result.apply(.viewChild(terminal: "c1", tab: b1))
        result.apply(.focusSpace(s2))
        #expect(result.focusedSpace == s2)
        result.apply(.focusSpace(s1))
        #expect(result.spaces[0].viewedChild == "c1")
        #expect(result.focusedTab?.id == b1)
    }

    @Test func focusTabEndsView() {
        var result = viewLayout
        result.apply(.viewChild(terminal: "c1", tab: b1))
        result.apply(.focusTab(b1))
        #expect(result.spaces[0].viewedChild == nil)
    }

    @Test func focusingOrAddingInASpaceEndsItsView() {
        let viewing = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .addTab(space: s1, tab: b2, terminal: "t2"),
            .addSpace(id: s2, machine: nil, tab: b3, terminal: "t3"),
            .viewChild(terminal: "c1", tab: b1),
            .viewChild(terminal: "c3", tab: b3)
        )
        let edits: [LayoutEdit] = [
            .focusTerminal("t2"),
            .addTab(space: s1, tab: TabID(raw: "tb000000000009"), terminal: "t9"),
            .split(target: "t1", axis: .horizontal, newTerminal: "t9"),
        ]
        for edit in edits {
            var result = viewing
            result.apply(edit)
            #expect(result.spaces[0].viewedChild == nil, "\(edit)")
            // Another Space's view stays.
            #expect(result.spaces[1].viewedChild == "c3", "\(edit)")
        }
    }

    @Test func endViewClearsOnlyThatChild() {
        var result = layout(
            .addSpace(id: s1, machine: nil, tab: b1, terminal: "t1"),
            .addSpace(id: s2, machine: nil, tab: b2, terminal: "t2"),
            .viewChild(terminal: "c1", tab: b1),
            .viewChild(terminal: "c2", tab: b2)
        )
        result.apply(.endView("c1"))
        #expect(result.spaces.map(\.viewedChild) == [nil, "c2"])
        // Focus stays on the Space that showed it.
        #expect(result.focusedSpace == s2)
    }

    @Test func viewingAPlacedTerminalOrMissingTabIsANoOp() {
        var result = viewLayout
        result.apply(.viewChild(terminal: "t2", tab: b1))
        result.apply(.viewChild(terminal: "c1", tab: TabID(raw: "tb000000000009")))
        #expect(result == viewLayout)
    }

    @Test func placeChildAsTabInsertsAfterAndFocuses() {
        let b9 = TabID(raw: "tb000000000009")
        var result = viewLayout
        result.apply(.viewChild(terminal: "c1", tab: b1))
        result.apply(.placeChildAsTab(terminal: "c1", after: b1, tab: b9))
        #expect(result.spaces[0].tabs.map(\.id) == [b1, b9, b2])
        #expect(result.spaces[0].tabs[1].root == .pane(terminal: "c1"))
        #expect(result.spaces[0].viewedChild == nil)
        #expect(result.focusedTab?.id == b9)
        #expect(result.focusedTab?.focusedTerminal == "c1")
    }

    @Test func placeChildAsTabIsANoOpWhenAfterIsGoneOrPlaced() {
        let b9 = TabID(raw: "tb000000000009")
        var result = viewLayout
        result.apply(.placeChildAsTab(terminal: "c1", after: TabID(raw: "tb00000000000a"), tab: b9))
        result.apply(.placeChildAsTab(terminal: "t2", after: b1, tab: b9))
        result.apply(.placeChildAsTab(terminal: "c1", after: b1, tab: b2))
        #expect(result == viewLayout)
    }

    @Test func viewEditsReplayIdempotently() throws {
        let b9 = TabID(raw: "tb000000000009")
        let edits: [LayoutEdit] = [
            .viewChild(terminal: "c1", tab: b1),
            .endView("c1"),
            .viewChild(terminal: "c2", tab: b2),
            .placeChildAsTab(terminal: "c2", after: b2, tab: b9),
        ]
        // Each edit applied twice gives what it gave once.
        var result = viewLayout
        for edit in edits {
            result.apply(edit)
            let once = result
            result.apply(edit)
            #expect(result == once, "\(edit)")
        }
        #expect(result.spaces[0].tabs.map(\.id) == [b1, b2, b9])
        #expect(try JSONDecoder().decode([LayoutEdit].self, from: JSONEncoder().encode(edits)) == edits)
    }

    @Test func oldDocWithoutViewedChildDecodes() throws {
        let doc = #"{"spaces":[{"id":"sp000000000001","tabs":[{"id":"tb000000000001","root":{"pane":{"terminal":"t1"}},"focusedTerminal":"t1"}],"focusedTab":"tb000000000001"}],"focusedSpace":"sp000000000001"}"#
        let decoded = try JSONDecoder().decode(Layout.self, from: Data(doc.utf8))
        #expect(decoded.spaces[0].viewedChild == nil)
        var viewing = decoded
        viewing.apply(.viewChild(terminal: "c1", tab: b1))
        #expect(try JSONDecoder().decode(Layout.self, from: JSONEncoder().encode(viewing)) == viewing)
    }
}
