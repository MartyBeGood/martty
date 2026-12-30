import MarttyCore
import SwiftUI
import Testing
@testable import Martty

@MainActor
struct ReviewWidthTests {
    private static let runtime = Result { try GhosttyRuntime(configFiles: []) }

    @Test func inspectorDrag() async throws {
        let model = AppModel()
        let url = URL(filePath: "/usr/bin/false")
        let controller = WorkspaceController(session: HcSession(hcPath: url), config: .defaults, home: "/", isRepoRoot: { _ in false })
        let cache = SurfaceCache(runtime: try Self.runtime.get(), hcPath: url, controller: controller, isAppShortcut: { _ in false })
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let view = WorkspaceView(model: model, controller: controller, cache: cache).defaultAppStorage(defaults)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.setContentSize(NSSize(width: 1200, height: 700))
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(350))
        model.changesVisible = true
        try await Task.sleep(for: .milliseconds(550))
        func inspector(_ view: NSView) -> NSSplitView? {
            if let split = view as? NSSplitView, let c = split.delegate as? NSSplitViewController,
               c.splitViewItems.last?.behavior == .inspector { return split }
            for child in view.subviews { if let match = inspector(child) { return match } }
            return nil
        }
        let split = try #require(inspector(window.contentView!))
        let pane = try #require(split.arrangedSubviews.last)
        let start = pane.frame.width
        #expect(abs(start - (split.bounds.width - model.config.sidebarWidth) / 2) < 20)
        let point = split.convert(NSPoint(x: pane.frame.minX - 0.5, y: 260), to: nil)
        func event(_ type: NSEvent.EventType, _ delta: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: NSPoint(x: point.x + delta, y: point.y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            )!
        }
        // The first drag crosses the tracking threshold. AppKit consumes the remaining events inside mouseDown.
        NSApp.postEvent(event(.leftMouseUp, -120), atStart: true)
        NSApp.postEvent(event(.leftMouseDragged, -120), atStart: true)
        NSApp.postEvent(event(.leftMouseDragged, -8), atStart: true)
        window.sendEvent(event(.leftMouseDown, 0))
        try await Task.sleep(for: .milliseconds(400))
        #expect(pane.frame.width > start + 90)
        #expect(abs(defaults.double(forKey: "review.width") - pane.frame.width) < 2)
    }
}
