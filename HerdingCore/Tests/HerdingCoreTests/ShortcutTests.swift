import Testing
@testable import HerdingCore

struct ShortcutTests {
    @Test func parsesModifiersAndKey() throws {
        let shortcut = try Shortcut(parsing: "cmd+shift+]")
        #expect(shortcut.key == .char("]"))
        #expect(shortcut.modifiers == [.cmd, .shift])
        #expect(shortcut.display == "⇧⌘]")
    }

    @Test func parsesNamedKeys() throws {
        #expect(try Shortcut(parsing: "ctrl+cmd+down") == Shortcut(key: .down, modifiers: [.ctrl, .cmd]))
        #expect(try Shortcut(parsing: "cmd+alt+left").display == "⌥⌘←")
        #expect(try Shortcut(parsing: "cmd+shift+backspace").key == .backspace)
        #expect(try Shortcut(parsing: "ctrl+tab").key == .tab)
        #expect(try Shortcut(parsing: "cmd+enter").key == .enter)
        #expect(try Shortcut(parsing: "esc").key == .esc)
        #expect(try Shortcut(parsing: "cmd+7").display == "⌘7")
        #expect(try Shortcut(parsing: "cmd+k").display == "⌘K")
    }

    @Test(arguments: ["hyper+x", "cmd+", "", "cmd+shift", "cmd+F", "cmd+=", "cmd+pageup"])
    func rejectsInvalid(_ text: String) {
        #expect(throws: (any Error).self) { try Shortcut(parsing: text) }
    }
}
