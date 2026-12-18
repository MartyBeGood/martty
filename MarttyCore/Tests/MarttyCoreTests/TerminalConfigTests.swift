import Foundation
import Testing
@testable import MarttyCore

struct TerminalConfigTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "hg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func filesOrderBaseUserForced() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let user = root.appending(path: "terminal.conf")
        try "font-size = 13\n".write(to: user, atomically: true, encoding: .utf8)
        let support = root.appending(path: "support")

        let files = try TerminalConfig.files(userConfig: user, support: support)
        #expect(files == [support.appending(path: "terminal.base.conf"), user, support.appending(path: "terminal.forced.conf")])
        #expect(try String(contentsOf: files[0], encoding: .utf8) == TerminalConfig.base)
        #expect(try String(contentsOf: files[2], encoding: .utf8) == TerminalConfig.forced)
    }

    @Test func baseKeepsGhosttysTextEditingKeys() {
        for binding in [
            "super+arrow_left=text:\\x01", "super+arrow_right=text:\\x05", "super+backspace=text:\\x15",
            "alt+arrow_left=esc:b", "alt+arrow_right=esc:f",
        ] {
            #expect(TerminalConfig.base.contains("keybind = \(binding)\n"), "\(binding)")
        }
    }

    @Test func missingUserFileIsSkipped() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try TerminalConfig.files(userConfig: root.appending(path: "absent.conf"), support: root)
        #expect(files.map(\.lastPathComponent) == ["terminal.base.conf", "terminal.forced.conf"])
        #expect(try TerminalConfig.files(userConfig: nil, support: root).count == 2)
    }

    @Test func baseClearsThenBindsTerminalKeys() {
        let lines = TerminalConfig.base.split(separator: "\n")
        #expect(lines.first == "keybind = clear")
        for action in ["copy_to_clipboard", "paste_from_clipboard", "select_all", "increase_font_size", "decrease_font_size", "reset_font_size", "scroll_page_up", "scroll_page_down", "clear_screen"] {
            #expect(TerminalConfig.base.contains(action), "\(action)")
        }
    }

    @Test func forcedClearsInitialCommandAndCloseBehaviour() {
        #expect(TerminalConfig.forced.split(separator: "\n") == ["initial-command =", "confirm-close-surface = false", "quit-after-last-window-closed = false"])
    }

    @Test func directoryHonoursXdgConfigHome() {
        #expect(ConfigPaths.directory(env: ["XDG_CONFIG_HOME": "/xdg"], home: "/Users/me").path == "/xdg/martty")
        #expect(ConfigPaths.directory(env: [:], home: "/Users/me").path == "/Users/me/.config/martty")
        #expect(ConfigPaths.directory(env: ["XDG_CONFIG_HOME": ""], home: "/Users/me").path == "/Users/me/.config/martty")
        #expect(ConfigPaths.support().path.hasSuffix("Library/Application Support/Martty"))
    }
}
