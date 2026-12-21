import MarttyCore
import SwiftUI

/// The Space, Tab, Pane and View menus: one item per Action with its configured shortcut.
struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        // File > New and Close would take cmd+n and cmd+w.
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .saveItem) {}
        CommandMenu("Space") {
            items([.newSpace, .renameSpace, .closeSpace, .nextSpace, .prevSpace])
        }
        CommandMenu("Tab") {
            items([.newTab, .renameTab, .pinTab, .nextTab, .prevTab])
        }
        CommandMenu("Pane") {
            items([.splitRight, .splitDown, .focusLeft, .focusRight, .focusUp, .focusDown, .detachPane, .closePane])
        }
        CommandGroup(replacing: .sidebar) {
            items([.commandPalette, .toggleSidebar, .toggleChanges])
        }
    }

    private func items(_ actions: [Action]) -> some View {
        ForEach(actions, id: \.self) { action in
            let button = Button(action.title) { model.trigger(action) }
                .disabled(model.controller == nil || model.renaming != nil || model.paletteOpen)
            if let shortcut = model.config.keys[action] {
                button.keyboardShortcut(shortcut.keyboardShortcut)
            } else {
                button
            }
        }
    }
}

extension Shortcut {
    var keyboardShortcut: KeyboardShortcut {
        let equivalent: KeyEquivalent = switch key {
        case .char(let char): KeyEquivalent(char)
        case .left: .leftArrow
        case .right: .rightArrow
        case .up: .upArrow
        case .down: .downArrow
        case .tab: .tab
        case .enter: .return
        case .esc: .escape
        case .backspace: .delete
        }
        var eventModifiers: EventModifiers = []
        if modifiers.contains(.cmd) { eventModifiers.insert(.command) }
        if modifiers.contains(.ctrl) { eventModifiers.insert(.control) }
        if modifiers.contains(.alt) { eventModifiers.insert(.option) }
        if modifiers.contains(.shift) { eventModifiers.insert(.shift) }
        return KeyboardShortcut(equivalent, modifiers: eventModifiers)
    }
}
