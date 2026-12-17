import Testing
@testable import HerdingCore

struct NotificationRuleTests {
    private func note(_ state: String?, msg: String? = nil, from previous: String? = "working", appActive: Bool = false, enabled: Bool = true) -> (title: String, body: String)? {
        var info = terminal("t1", status: state)
        info.status?.msg = msg
        return notification(for: info, from: previous, appActive: appActive, enabled: enabled, place: "app / 1")
    }

    @Test func blockedWithMessage() {
        let result = note("blocked", msg: "Allow Bash?")
        #expect(result?.title == "app / 1")
        #expect(result?.body == "Allow Bash?")
    }

    @Test func doneAndBlockedFallBackToTheirWord() {
        #expect(note("done")?.body == "Done")
        #expect(note("blocked")?.body == "Blocked")
        #expect(note("done", msg: "")?.body == "Done")
    }

    @Test func otherStatesDoNotNotify() {
        #expect(note("working", from: "idle") == nil)
        #expect(note("idle") == nil)
        #expect(note("error") == nil)
        #expect(note(nil) == nil)
    }

    @Test func unchangedStateDoesNotNotify() {
        #expect(note("done", from: "done") == nil)
    }

    @Test func noPreviousStatusNotifies() {
        #expect(note("done", from: nil) != nil)
    }

    @Test func activeAppDoesNotNotify() {
        #expect(note("done", appActive: true) == nil)
    }

    @Test func disabledDoesNotNotify() {
        #expect(note("done", enabled: false) == nil)
    }
}
