import AppKit
import MarttyCore

/// Matches a key event against the configured app shortcuts.
enum KeyRouter {
    static func match(_ event: NSEvent, keys: [Action: Shortcut]) -> Action? {
        guard let shortcut = shortcut(for: event) else { return nil }
        return keys.first { $0.value == shortcut }?.key
    }

    /// Whether the sidebar keeps a key while it has the keys: its bindings are the bare arrows up and down, Return and Escape.
    static func staysInSidebar(_ shortcut: Shortcut) -> Bool {
        shortcut.modifiers.isEmpty && [.up, .down, .enter, .esc].contains(shortcut.key)
    }

    /// The event as a Shortcut: named keys by key code, others by `charactersIgnoringModifiers`, lowercased, with shifted brackets taken as brackets.
    static func shortcut(for event: NSEvent) -> Shortcut? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: Set<Modifier> = []
        if flags.contains(.command) { modifiers.insert(.cmd) }
        if flags.contains(.control) { modifiers.insert(.ctrl) }
        if flags.contains(.option) { modifiers.insert(.alt) }
        if flags.contains(.shift) { modifiers.insert(.shift) }

        let key: Key
        switch event.keyCode {
        case 123: key = .left
        case 124: key = .right
        case 125: key = .down
        case 126: key = .up
        case 48: key = .tab
        case 36, 76: key = .enter
        case 53: key = .esc
        case 51: key = .backspace
        default:
            guard let characters = event.charactersIgnoringModifiers?.lowercased(), characters.count == 1, var char = characters.first else { return nil }
            if char == "{" { char = "[" }
            if char == "}" { char = "]" }
            key = .char(char)
        }
        return Shortcut(key: key, modifiers: modifiers)
    }
}
