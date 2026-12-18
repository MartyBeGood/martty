import Foundation

/// The Ghostty config files around the user's terminal.conf.
public enum TerminalConfig {
    /// Loaded first: clears Ghostty's default bindings and binds the terminal-level keys, keeping Ghostty's macOS text-editing ones (line start/end, delete line, word back/forward).
    public static let base = """
    keybind = clear
    keybind = super+arrow_left=text:\\x01
    keybind = super+arrow_right=text:\\x05
    keybind = super+backspace=text:\\x15
    keybind = alt+arrow_left=esc:b
    keybind = alt+arrow_right=esc:f
    keybind = super+c=copy_to_clipboard
    keybind = super+v=paste_from_clipboard
    keybind = super+a=select_all
    keybind = super+equal=increase_font_size:1
    keybind = super+minus=decrease_font_size:1
    keybind = super+digit_0=reset_font_size
    keybind = super+page_up=scroll_page_up
    keybind = super+page_down=scroll_page_down
    keybind = super+k=clear_screen

    """

    /// Loaded last: settings the app depends on. An empty `initial-command` resets it to its default (none).
    public static let forced = """
    initial-command =
    confirm-close-surface = false
    quit-after-last-window-closed = false

    """

    /// Writes `base` and `forced` into `support` and returns the load order: base, the user's file when it exists, forced.
    public static func files(userConfig: URL?, support: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let baseFile = support.appending(path: "terminal.base.conf")
        let forcedFile = support.appending(path: "terminal.forced.conf")
        try base.write(to: baseFile, atomically: true, encoding: .utf8)
        try forced.write(to: forcedFile, atomically: true, encoding: .utf8)
        let user = userConfig.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        return [baseFile] + (user.map { [$0] } ?? []) + [forcedFile]
    }
}

public enum ConfigPaths {
    /// `$XDG_CONFIG_HOME/martty`, else `~/.config/martty`.
    public static func directory(env: [String: String], home: String) -> URL {
        let configHome = env["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.config"
        return URL(filePath: configHome).appending(path: "martty")
    }

    /// ~/Library/Application Support/Martty
    public static func support() -> URL {
        URL.applicationSupportDirectory.appending(path: "Martty")
    }
}
