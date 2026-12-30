import Foundation
import TOMLKit

public enum Action: String, CaseIterable, Sendable {
    case newSpace = "new_space", newTab = "new_tab", splitRight = "split_right", splitDown = "split_down"
    case closePane = "close_pane", detachPane = "detach_pane", closeSpace = "close_space"
    case nextTab = "next_tab", prevTab = "prev_tab", nextSpace = "next_space", prevSpace = "prev_space"
    case focusLeft = "focus_left", focusRight = "focus_right", focusUp = "focus_up", focusDown = "focus_down"
    case renameTab = "rename_tab", renameSpace = "rename_space", commandPalette = "command_palette", toggleSidebar = "toggle_sidebar"
    case pinTab = "pin_tab", toggleChanges = "toggle_changes"

    /// The name in menus and the command palette.
    public var title: String {
        switch self {
        case .newSpace: "New Space"
        case .newTab: "New Tab"
        case .splitRight: "Split Right"
        case .splitDown: "Split Down"
        case .closePane: "Close Pane"
        case .detachPane: "Detach Pane"
        case .closeSpace: "Close Space"
        case .nextTab: "Next Tab"
        case .prevTab: "Previous Tab"
        case .nextSpace: "Next Space"
        case .prevSpace: "Previous Space"
        case .focusLeft: "Focus Left Pane"
        case .focusRight: "Focus Right Pane"
        case .focusUp: "Focus Pane Above"
        case .focusDown: "Focus Pane Below"
        case .renameTab: "Rename Tab"
        case .renameSpace: "Rename Space"
        case .commandPalette: "Command Palette"
        case .toggleSidebar: "Toggle Sidebar"
        case .pinTab: "Pin or Unpin Tab"
        case .toggleChanges: "Toggle Changes Panel"
        }
    }
}

public struct ConfigError: Error, Equatable, Sendable {
    public let file: String
    public let line: Int?
    public let message: String
}

/// The app-wide settings in config.toml.
public struct AppConfig: Equatable, Sendable {
    /// argv for new Terminals; empty runs the Machine's shell.
    public var newTabCommand: [String]
    public var notifications: Bool
    public var sidebarWidth: Double
    /// Slide duration for both sidebars in milliseconds. Zero disables animation.
    public var sidebarAnimationMilliseconds: Double
    public var keys: [Action: Shortcut]

    public static let defaults: AppConfig = {
        let keys: [Action: String] = [
            .newSpace: "cmd+shift+n", .newTab: "cmd+t", .splitRight: "cmd+d", .splitDown: "cmd+shift+d",
            .closePane: "cmd+w", .detachPane: "cmd+shift+w", .closeSpace: "cmd+shift+backspace",
            .nextTab: "cmd+shift+]", .prevTab: "cmd+shift+[", .nextSpace: "ctrl+cmd+down", .prevSpace: "ctrl+cmd+up",
            .focusLeft: "cmd+alt+left", .focusRight: "cmd+alt+right", .focusUp: "cmd+alt+up", .focusDown: "cmd+alt+down",
            .renameTab: "cmd+shift+r", .renameSpace: "cmd+shift+e", .commandPalette: "cmd+k", .toggleSidebar: "cmd+b",
            .pinTab: "cmd+shift+p", .toggleChanges: "cmd+shift+g",
        ]
        return AppConfig(newTabCommand: [], notifications: true, sidebarWidth: 312, sidebarAnimationMilliseconds: 250, keys: keys.mapValues { try! Shortcut(parsing: $0) })
    }()

    /// Reads config.toml; settings it leaves out keep their defaults and a shortcut of `""` unbinds its action.
    public static func parse(_ toml: String, file: String) throws(ConfigError) -> AppConfig {
        func fail(_ message: String, key: String? = nil, table: String? = nil) -> ConfigError {
            ConfigError(file: file, line: key.flatMap { line(of: $0, table: table, in: toml) }, message: message)
        }

        let table: TOMLTable
        do {
            table = try TOMLTable(string: toml)
        } catch let error as TOMLParseError {
            throw ConfigError(file: file, line: error.source.begin.line, message: error.description)
        } catch {
            throw ConfigError(file: file, line: nil, message: String(describing: error))
        }

        var config = defaults
        if let value = table["new_tab_command"] {
            guard let array = value.array, case let strings = array.compactMap(\.string), strings.count == array.count else {
                throw fail("new_tab_command must be a list of strings", key: "new_tab_command")
            }
            config.newTabCommand = strings
        }
        if let value = table["notifications"] {
            guard let bool = value.bool else { throw fail("notifications must be true or false", key: "notifications") }
            config.notifications = bool
        }
        if let value = table["sidebar_width"] {
            guard let width = value.double ?? value.int.map(Double.init) else { throw fail("sidebar_width must be a number", key: "sidebar_width") }
            config.sidebarWidth = width
        }
        if let value = table["sidebar_animations"] {
            guard let milliseconds = value.double ?? value.int.map(Double.init), milliseconds.isFinite, milliseconds >= 0 else {
                throw fail("sidebar_animations must be a nonnegative finite number of milliseconds", key: "sidebar_animations")
            }
            config.sidebarAnimationMilliseconds = milliseconds
        }
        if let value = table["keys"] {
            guard let keys = value.table else { throw fail("keys must be a table", key: "keys") }
            var userBound: Set<Action> = []
            for name in keys.keys {
                guard let action = Action(rawValue: name) else { throw fail("unknown action \(name)", key: name, table: "keys") }
                guard let text = keys[name]?.string else { throw fail("\(name) must be a string", key: name, table: "keys") }
                if text.isEmpty {
                    config.keys[action] = nil
                    continue
                }
                do {
                    config.keys[action] = try Shortcut(parsing: text)
                } catch {
                    throw fail("\(name): \(error.message)", key: name, table: "keys")
                }
                userBound.insert(action)
            }
            let byShortcut = Dictionary(grouping: config.keys.keys, by: { config.keys[$0]! })
            for (shortcut, actions) in byShortcut where actions.count > 1 {
                let names = Action.allCases.filter(actions.contains).map(\.rawValue)
                let lines = actions.filter(userBound.contains).compactMap { line(of: $0.rawValue, table: "keys", in: toml) }
                throw ConfigError(file: file, line: lines.max(), message: "\(shortcut.display) is bound to both \(names.joined(separator: " and "))")
            }
        }
        return config
    }

    /// The 1-based line where `key` is set in `table` (nil: top level).
    private static func line(of key: String, table: String?, in toml: String) -> Int? {
        var current: String?
        for (index, raw) in toml.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                current = String(line.dropFirst().prefix { $0 != "]" }).trimmingCharacters(in: .whitespaces)
                continue
            }
            guard current == table, let name = line.split(separator: "=", maxSplits: 1).first else { continue }
            if name.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) == key { return index + 1 }
        }
        return nil
    }
}
