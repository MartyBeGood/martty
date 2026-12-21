import AppKit
import MarttyCore
import Testing
@testable import Martty

@MainActor
struct KeyRouterTests {
    private func key(_ characters: String, ignoringModifiers: String, keyCode: UInt16, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: ignoringModifiers, isARepeat: false, keyCode: keyCode
        ))
    }

    private let keys = AppConfig.defaults.keys

    @Test func commandTIsNewTab() throws {
        #expect(KeyRouter.match(try key("t", ignoringModifiers: "t", keyCode: 17, .command), keys: keys) == .newTab)
    }

    @Test func shiftedBracketIsNextTab() throws {
        // US layout: shift+] types }, while charactersIgnoringModifiers stays ].
        #expect(KeyRouter.match(try key("}", ignoringModifiers: "]", keyCode: 30, [.command, .shift]), keys: keys) == .nextTab)
        #expect(KeyRouter.match(try key("}", ignoringModifiers: "}", keyCode: 30, [.command, .shift]), keys: keys) == .nextTab)
    }

    @Test func controlCommandDownIsNextSpace() throws {
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        #expect(KeyRouter.match(try key(down, ignoringModifiers: down, keyCode: 125, [.control, .command, .numericPad, .function]), keys: keys) == .nextSpace)
    }

    @Test func shiftedLetterAndBackspace() throws {
        #expect(KeyRouter.match(try key("N", ignoringModifiers: "N", keyCode: 45, [.command, .shift]), keys: keys) == .newSpace)
        #expect(KeyRouter.match(try key("\u{7F}", ignoringModifiers: "\u{7F}", keyCode: 51, [.command, .shift]), keys: keys) == .closeSpace)
    }

    @Test func unboundReturnsNil() throws {
        #expect(KeyRouter.match(try key("j", ignoringModifiers: "j", keyCode: 38, .command), keys: keys) == nil)
        #expect(KeyRouter.match(try key("t", ignoringModifiers: "t", keyCode: 17, []), keys: keys) == nil)
        var unbound = keys
        unbound[.newTab] = nil
        #expect(KeyRouter.match(try key("t", ignoringModifiers: "t", keyCode: 17, .command), keys: unbound) == nil)
    }

    @Test func sidebarKeepsOnlyItsBindings() {
        for key in [Key.up, .down, .enter, .esc] {
            #expect(KeyRouter.staysInSidebar(Shortcut(key: key, modifiers: [])))
        }
        #expect(!KeyRouter.staysInSidebar(Shortcut(key: .left, modifiers: [])))
        #expect(!KeyRouter.staysInSidebar(Shortcut(key: .char("a"), modifiers: [])))
        #expect(!KeyRouter.staysInSidebar(Shortcut(key: .tab, modifiers: [])))
        #expect(!KeyRouter.staysInSidebar(Shortcut(key: .up, modifiers: [.shift])))
        #expect(!KeyRouter.staysInSidebar(Shortcut(key: .char("k"), modifiers: [.cmd])))
    }
}
