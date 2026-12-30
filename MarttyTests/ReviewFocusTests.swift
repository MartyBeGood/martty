import SwiftUI
import Testing
import WebKit
@testable import Martty

@MainActor
struct ReviewFocusTests {
    private static let runtime = Result { try GhosttyRuntime(configFiles: []) }

    struct Host: View {
        let surface: TerminalSurfaceView
        let model: ReviewPanelModel
        var wantsFocus = true
        var body: some View {
            TerminalSurface(view: surface, wantsFocus: wantsFocus)
                .inspector(isPresented: .constant(true)) {
                    VStack {
                        Text(model.editing ? "Editing" : "Review")
                        ReviewBrowser(model: model)
                    }.inspectorColumnWidth(500)
                }
        }
    }

    @Test func commentKeepsTypingFocus() async throws {
        let surface = try Self.runtime.get().makeSurface(command: "/bin/sleep 30", workingDirectory: nil)
        let model = ReviewPanelModel()
        model.focusOnOpen = true
        let host = NSHostingController(rootView: Host(surface: surface, model: model))
        let window = NSWindow(contentViewController: host)
        window.setContentSize(NSSize(width: 1000, height: 600))
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); surface.free() }
        func find(_ view: NSView) -> WKWebView? {
            if let web = view as? WKWebView { return web }
            for child in view.subviews { if let match = find(child) { return match } }
            return nil
        }
        let key = ReviewKey(machine: nil, root: UUID().uuidString, branch: "topic")
        let patch = "diff --git a/a.swift b/a.swift\n--- a/a.swift\n+++ b/a.swift\n@@ -1 +1 @@\n-old\n+new\n"
        let file = ReviewFile(path: "a.swift", added: 1, deleted: 1, patch: patch)
        try model.display(ReviewSnapshot(key: key, defaultBranch: "main", base: "HEAD", files: [file], review: Review()))
        try await Task.sleep(for: .milliseconds(500))
        let web = try #require(find(window.contentView!))
        for _ in 0..<100 {
            if try await web.evaluateJavaScript("!!document.querySelector('diffs-container')") as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let script = """
        const root = document.querySelector('diffs-container').shadowRoot
        const node = root.querySelectorAll('[data-column-number]')[1]
        const rect = node.getBoundingClientRect()
        node.dispatchEvent(new PointerEvent('pointermove',{pointerType:'mouse',clientX:rect.right-6,clientY:rect.top+9,bubbles:true,composed:true}))
        await new Promise(resolve=>requestAnimationFrame(resolve))
        const plus = root.querySelector('[data-gutter-utility-slot] button').getBoundingClientRect()
        return [plus.x+plus.width/2,plus.y+plus.height/2]
        """
        let location = try await web.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        let xy = try #require(location as? [Double])
        let point = web.convert(NSPoint(x: xy[0], y: web.isFlipped ? xy[1] : web.bounds.height - xy[1]), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let mouse = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            )!
            if type == .leftMouseDown { web.mouseDown(with: mouse) } else { web.mouseUp(with: mouse) }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(model.editing)
        let app = AppModel()
        for (code, letter) in [(0, "a"), (1, "s"), (2, "d")] {
            // A stale SwiftUI sidebar focus flag must never override the editor's actual first responder.
            if code == 1 { app.sidebarHasKeys = true }
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: UInt16(code))!
                if type == .keyDown && app.releaseSidebarForTyping(event) { window.makeFirstResponder(surface) }
                window.sendEvent(event)
            }
            try await Task.sleep(for: .milliseconds(100))
            model.refresh()
            host.rootView = Host(surface: surface, model: model, wantsFocus: false)
            try await Task.sleep(for: .milliseconds(50))
            host.rootView = Host(surface: surface, model: model)
            try await Task.sleep(for: .milliseconds(150))
        }
        #expect(try await web.evaluateJavaScript("document.querySelector('textarea').value") as? String == "asd")
        #expect(window.hasTextOrReviewFocus)
        let click = NSEvent.mouseEvent(
            with: .leftMouseDown, location: .init(x: 25, y: 25), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 2, clickCount: 1, pressure: 1
        )!
        surface.mouseDown(with: click)
        #expect(window.firstResponder === surface)
        #expect(!window.hasTextOrReviewFocus)
    }
}
