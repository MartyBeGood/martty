/// A Tab's split tree. `horizontal` places `first` left of `second`; `vertical` places `first` above `second`. `ratio` is `first`'s share.
public indirect enum SplitNode: Codable, Sendable, Equatable {
    case pane(terminal: String)
    case split(axis: Axis, ratio: Double, first: SplitNode, second: SplitNode)
}

public enum Axis: String, Codable, Sendable {
    case horizontal, vertical
}

/// One step from a split to its child, for addressing a split by path from the root.
public enum SplitStep: String, Codable, Sendable {
    case first, second
}

/// The side of a Pane a dragged Pane is dropped on.
public enum DropEdge: String, Codable, Sendable {
    case left, right, top, bottom
}

public enum Direction: Sendable {
    case left, right, up, down
}

struct Rect: Equatable {
    var x, y, width, height: Double
    var maxX: Double { x + width }
    var maxY: Double { y + height }

    func overlapsVertically(_ other: Rect) -> Bool { y < other.maxY && other.y < maxY }
    func overlapsHorizontally(_ other: Rect) -> Bool { x < other.maxX && other.x < maxX }
}

extension SplitNode {
    /// Its Terminals, first to second.
    public var terminals: [String] {
        switch self {
        case .pane(let terminal): [terminal]
        case .split(_, _, let first, let second): first.terminals + second.terminals
        }
    }

    func frames(in rect: Rect) -> [(terminal: String, rect: Rect)] {
        switch self {
        case .pane(let terminal):
            return [(terminal, rect)]
        case .split(.horizontal, let ratio, let first, let second):
            let width = rect.width * ratio
            return first.frames(in: Rect(x: rect.x, y: rect.y, width: width, height: rect.height))
                + second.frames(in: Rect(x: rect.x + width, y: rect.y, width: rect.width - width, height: rect.height))
        case .split(.vertical, let ratio, let first, let second):
            let height = rect.height * ratio
            return first.frames(in: Rect(x: rect.x, y: rect.y, width: rect.width, height: height))
                + second.frames(in: Rect(x: rect.x, y: rect.y + height, width: rect.width, height: rect.height - height))
        }
    }

    /// The tree with `terminal`'s Pane replaced by `node`.
    func replacing(_ terminal: String, with node: SplitNode) -> SplitNode {
        switch self {
        case .pane(terminal): node
        case .pane: self
        case .split(let axis, let ratio, let first, let second):
            .split(axis: axis, ratio: ratio, first: first.replacing(terminal, with: node), second: second.replacing(terminal, with: node))
        }
    }

    /// The tree with the Panes of `a` and `b` exchanged.
    func swapping(_ a: String, _ b: String) -> SplitNode {
        switch self {
        case .pane(a): .pane(terminal: b)
        case .pane(b): .pane(terminal: a)
        case .pane: self
        case .split(let axis, let ratio, let first, let second):
            .split(axis: axis, ratio: ratio, first: first.swapping(a, b), second: second.swapping(a, b))
        }
    }

    /// Whether some split along `axis` holds exactly the Panes `first` then `second`.
    func hasSplit(_ axis: Axis, _ first: String, _ second: String) -> Bool {
        guard case .split(let splitAxis, _, let a, let b) = self else { return false }
        if splitAxis == axis, a == .pane(terminal: first), b == .pane(terminal: second) { return true }
        return a.hasSplit(axis, first, second) || b.hasSplit(axis, first, second)
    }

    /// The tree without `terminal`'s Pane (its sibling takes the parent split's place) and that sibling; nil when the tree was only that Pane.
    func removing(_ terminal: String) -> (tree: SplitNode, sibling: SplitNode)? {
        guard case .split(let axis, let ratio, let first, let second) = self else { return nil }
        if first == .pane(terminal: terminal) { return (second, second) }
        if second == .pane(terminal: terminal) { return (first, first) }
        if first.terminals.contains(terminal), let removed = first.removing(terminal) {
            return (.split(axis: axis, ratio: ratio, first: removed.tree, second: second), removed.sibling)
        }
        if second.terminals.contains(terminal), let removed = second.removing(terminal) {
            return (.split(axis: axis, ratio: ratio, first: first, second: removed.tree), removed.sibling)
        }
        return nil
    }

    /// The tree with the split at `path` given `ratio`; unchanged when `path` doesn't end at a split.
    func settingRatio(_ ratio: Double, at path: ArraySlice<SplitStep>) -> SplitNode {
        guard case .split(let axis, let current, let first, let second) = self else { return self }
        switch path.first {
        case nil: return .split(axis: axis, ratio: ratio, first: first, second: second)
        case .first: return .split(axis: axis, ratio: current, first: first.settingRatio(ratio, at: path.dropFirst()), second: second)
        case .second: return .split(axis: axis, ratio: current, first: first, second: second.settingRatio(ratio, at: path.dropFirst()))
        }
    }
}
