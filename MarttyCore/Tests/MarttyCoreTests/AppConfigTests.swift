import Testing
@testable import MarttyCore

struct AppConfigTests {
    private func parse(_ toml: String) throws(ConfigError) -> AppConfig {
        try AppConfig.parse(toml, file: "/cfg/config.toml")
    }

    private func error(_ toml: String) -> ConfigError? {
        do {
            _ = try parse(toml)
            return nil
        } catch {
            return error
        }
    }

    @Test func emptyFileGivesDefaults() throws {
        #expect(try parse("") == AppConfig.defaults)
    }

    @Test func defaultsMatchTheSpec() throws {
        let defaults = AppConfig.defaults
        #expect(defaults.newTabCommand == [])
        #expect(defaults.notifications)
        #expect(defaults.sidebarWidth == 312)
        #expect(defaults.sidebarAnimationMilliseconds == 250)
        #expect(defaults.keys.count == Action.allCases.count)
        #expect(defaults.keys[.closeSpace] == (try Shortcut(parsing: "cmd+shift+backspace")))
        #expect(defaults.keys[.nextSpace] == (try Shortcut(parsing: "ctrl+cmd+down")))
        #expect(defaults.keys[.commandPalette] == (try Shortcut(parsing: "cmd+k")))
        #expect(Action.newSpace.title == "New Space")
    }

    @Test func overridingOneKeyKeepsTheOthers() throws {
        let config = try parse("""
        [keys]
        new_tab = "cmd+shift+t"
        """)
        #expect(config.keys[.newTab] == (try Shortcut(parsing: "cmd+shift+t")))
        #expect(config.keys[.splitRight] == AppConfig.defaults.keys[.splitRight])
    }

    @Test func emptyStringUnbinds() throws {
        let config = try parse("""
        [keys]
        toggle_sidebar = ""
        """)
        #expect(config.keys[.toggleSidebar] == nil)
        #expect(config.keys.count == Action.allCases.count - 1)
    }

    @Test func settingsParse() throws {
        let config = try parse("""
        new_tab_command = ["claude"]
        notifications = false
        sidebar_width = 300.5
        """)
        #expect(config.newTabCommand == ["claude"])
        #expect(!config.notifications)
        #expect(config.sidebarWidth == 300.5)
        #expect(try parse("sidebar_width = 200").sidebarWidth == 200)
    }

    @Test func sidebarAnimationDuration() throws {
        #expect(try parse("sidebar_animations = 0").sidebarAnimationMilliseconds == 0)
        #expect(try parse("sidebar_animations = 400").sidebarAnimationMilliseconds == 400)
        #expect(try parse("sidebar_animations = 125.5").sidebarAnimationMilliseconds == 125.5)
    }

    @Test(arguments: ["-1", "nan", "inf", "true", #""fast""#])
    func invalidSidebarAnimationDuration(value: String) {
        let problem = error("notifications = false\nsidebar_animations = \(value)")
        #expect(problem?.line == 2)
        #expect(problem?.message.contains("sidebar_animations") == true)
    }

    @Test func badShortcutNamesItsLine() {
        let error = error("""
        notifications = true

        [keys]
        new_tab = "cmd+t"
        split_right = "hyper+x"
        """)
        #expect(error?.file == "/cfg/config.toml")
        #expect(error?.line == 5)
        #expect(error?.message.contains("hyper") == true)
    }

    @Test func unknownActionIsNamed() {
        let error = error("""
        [keys]
        open_window = "cmd+o"
        """)
        #expect(error?.line == 2)
        #expect(error?.message.contains("open_window") == true)
    }

    @Test func oneShortcutForTwoActionsNamesBoth() {
        let error = error("""
        [keys]
        split_right = "cmd+t"
        """)
        #expect(error?.line == 2)
        #expect(error?.message.contains("new_tab") == true)
        #expect(error?.message.contains("split_right") == true)
    }

    @Test func syntaxErrorHasALine() {
        let error = error("""
        notifications = true
        sidebar_width = = 3
        """)
        #expect(error?.line == 2)
    }

    @Test func wrongTypeNamesTheSetting() {
        let error = error("""

        notifications = "yes"
        """)
        #expect(error?.line == 2)
        #expect(error?.message.contains("notifications") == true)
        #expect(self.error("new_tab_command = [1]")?.line == 1)
    }

    @Test func pinTabDefaults() throws {
        #expect(Action.pinTab.rawValue == "pin_tab")
        #expect(Action.pinTab.title == "Pin or Unpin Tab")
        #expect(AppConfig.defaults.keys[.pinTab] == (try Shortcut(parsing: "cmd+shift+p")))
    }

    @Test func toggleChangesDefaults() throws {
        #expect(Action.toggleChanges.rawValue == "toggle_changes")
        #expect(Action.toggleChanges.title == "Toggle Changes Panel")
        #expect(AppConfig.defaults.keys[.toggleChanges] == (try Shortcut(parsing: "cmd+shift+g")))
    }

    @Test func defaultsBindNoShortcutTwice() {
        let shortcuts = Array(AppConfig.defaults.keys.values)
        #expect(Set(shortcuts).count == shortcuts.count)
    }
}
