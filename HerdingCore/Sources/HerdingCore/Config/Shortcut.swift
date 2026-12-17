public enum Modifier: Hashable, Sendable {
    case cmd, ctrl, alt, shift
}

public enum Key: Hashable, Sendable {
    case char(Character)
    case left, right, up, down, tab, enter, esc, backspace
}

/// A key with modifiers, written `cmd+shift+]` in config.toml.
public struct Shortcut: Hashable, Sendable {
    public struct ParseError: Error, Equatable, Sendable {
        public let message: String
    }

    public let key: Key
    public let modifiers: Set<Modifier>

    public init(key: Key, modifiers: Set<Modifier>) {
        self.key = key
        self.modifiers = modifiers
    }

    /// Modifiers `cmd`, `ctrl`, `alt`, `shift` joined by `+`, then a key: `a`-`z`, `0`-`9`, `[`, `]`, `left`, `right`, `up`, `down`, `tab`, `enter`, `esc`, `backspace`.
    public init(parsing text: String) throws(ParseError) {
        var parts = text.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        let keyName = parts.removeLast()
        var modifiers: Set<Modifier> = []
        for part in parts {
            switch part {
            case "cmd": modifiers.insert(.cmd)
            case "ctrl": modifiers.insert(.ctrl)
            case "alt": modifiers.insert(.alt)
            case "shift": modifiers.insert(.shift)
            default: throw ParseError(message: "unknown modifier \"\(part)\" in \"\(text)\"")
            }
        }
        let key: Key
        switch keyName {
        case "left": key = .left
        case "right": key = .right
        case "up": key = .up
        case "down": key = .down
        case "tab": key = .tab
        case "enter": key = .enter
        case "esc": key = .esc
        case "backspace": key = .backspace
        default:
            guard keyName.count == 1, let char = keyName.first, ("a"..."z").contains(char) || ("0"..."9").contains(char) || char == "[" || char == "]" else {
                throw ParseError(message: "unknown key \"\(keyName)\" in \"\(text)\"")
            }
            key = .char(char)
        }
        self.init(key: key, modifiers: modifiers)
    }

    /// As macOS menus show it: ⌃⌥⇧⌘ then the key.
    public var display: String {
        let symbols: [(Modifier, String)] = [(.ctrl, "⌃"), (.alt, "⌥"), (.shift, "⇧"), (.cmd, "⌘")]
        let prefix = symbols.filter { modifiers.contains($0.0) }.map(\.1).joined()
        let keySymbol = switch key {
        case .char(let char): char.uppercased()
        case .left: "←"
        case .right: "→"
        case .up: "↑"
        case .down: "↓"
        case .tab: "⇥"
        case .enter: "↩"
        case .esc: "⎋"
        case .backspace: "⌫"
        }
        return prefix + keySymbol
    }
}
