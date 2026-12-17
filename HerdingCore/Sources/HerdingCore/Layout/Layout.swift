/// A random ID with a two-letter prefix and 12 hex chars, stored as a plain string.
public protocol PrefixedID: Hashable, Codable, Sendable {
    static var prefix: String { get }
    var raw: String { get }
    init(raw: String)
}

extension PrefixedID {
    public static func random() -> Self {
        Self(raw: prefix + (0..<12).map { _ in String(Int.random(in: 0..<16), radix: 16) }.joined())
    }

    public init(from decoder: Decoder) throws {
        self.init(raw: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(raw)
    }
}

public struct SpaceID: PrefixedID {
    public static let prefix = "sp"
    public let raw: String
    public init(raw: String) { self.raw = raw }
}

public struct TabID: PrefixedID {
    public static let prefix = "tb"
    public let raw: String
    public init(raw: String) { self.raw = raw }
}

/// The window's Spaces, Tabs and split trees: the value stored in the layout doc.
public struct Layout: Codable, Sendable, Equatable {
    public var spaces: [Space]
    public var focusedSpace: SpaceID?

    public init(spaces: [Space] = [], focusedSpace: SpaceID? = nil) {
        self.spaces = spaces
        self.focusedSpace = focusedSpace
    }
}

public struct Space: Codable, Sendable, Equatable, Identifiable {
    public let id: SpaceID
    /// nil for the local Mac.
    public var machine: String?
    public var name: String?
    public var tabs: [Tab]
    public var focusedTab: TabID
}

public struct Tab: Codable, Sendable, Equatable, Identifiable {
    public let id: TabID
    public var name: String?
    public var root: SplitNode
    public var focusedTerminal: String
}

extension Layout {
    public var allTerminals: Set<String> {
        Set(spaces.flatMap { $0.tabs.flatMap(\.root.terminals) })
    }

    public var focusedTab: Tab? {
        guard let space = spaces.first(where: { $0.id == focusedSpace }) else { return nil }
        return space.tabs.first { $0.id == space.focusedTab }
    }

    public func locate(terminal: String) -> (SpaceID, TabID)? {
        for space in spaces {
            if let tab = space.tabs.first(where: { $0.root.terminals.contains(terminal) }) {
                return (space.id, tab.id)
            }
        }
        return nil
    }

    /// The Pane next to `terminal` in its Tab, by position on screen; when several touch that side, the top or leftmost.
    public func neighbor(of terminal: String, _ direction: Direction) -> String? {
        guard let (spaceID, tabID) = locate(terminal: terminal),
              let tab = spaces.first(where: { $0.id == spaceID })?.tabs.first(where: { $0.id == tabID })
        else { return nil }
        let frames = tab.root.frames(in: Rect(x: 0, y: 0, width: 1, height: 1))
        guard let origin = frames.first(where: { $0.terminal == terminal })?.rect else { return nil }
        let epsilon = 1e-9
        let candidates = frames.filter { frame in
            let rect = frame.rect
            switch direction {
            case .left: return abs(rect.maxX - origin.x) < epsilon && rect.overlapsVertically(origin)
            case .right: return abs(rect.x - origin.maxX) < epsilon && rect.overlapsVertically(origin)
            case .up: return abs(rect.maxY - origin.y) < epsilon && rect.overlapsHorizontally(origin)
            case .down: return abs(rect.y - origin.maxY) < epsilon && rect.overlapsHorizontally(origin)
            }
        }
        return candidates.min { ($0.rect.y, $0.rect.x) < ($1.rect.y, $1.rect.x) }?.terminal
    }
}
