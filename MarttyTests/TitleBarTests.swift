import MarttyCore
import SwiftUI
import Testing
@testable import Martty

@MainActor
struct TitleBarTests {
    private static let runtime = Result { try GhosttyRuntime(configFiles: []) }

    /// One connected core with a Tab holding t1 beside t2 above t3, t1 focused.
    actor Core: HcAPI, SessionSource {
        private(set) var ran = 0
        private(set) var killed: [String] = []
        private var feed: AsyncThrowingStream<FeedMessage, Error>.Continuation?
        private var version: UInt64 = 1
        private var layout: JSONValue
        private let terminals: [TerminalInfo]

        init() throws {
            func pane(_ terminal: String) -> String { #"{"pane":{"terminal":"\#(terminal)"}}"# }
            func split(_ axis: String, _ first: String, _ second: String) -> String {
                #"{"split":{"axis":"\#(axis)","ratio":0.5,"first":\#(first),"second":\#(second)}}"#
            }
            let root = split("horizontal", pane("t1"), split("vertical", pane("t2"), pane("t3")))
            layout = try JSONDecoder().decode(JSONValue.self, from: Data("""
            {"focusedSpace":"sp1","spaces":[{"id":"sp1","focusedTab":"tb1","tabs":[{"id":"tb1","focusedTerminal":"t1","root":\(root)}]}]}
            """.utf8))
            terminals = try JSONDecoder().decode([TerminalInfo].self, from: Data("""
            [\(["t1", "t2", "t3"].map { #"{"address":"\#($0)","argv":["zsh"],"state":"live","title":"title \#($0)","pid":1,"foreground":{"pid":1,"name":"zsh"}}"# }.joined(separator: ","))]
            """.utf8))
        }

        func next() async throws -> (api: HcAPI, feed: AsyncThrowingStream<FeedMessage, Error>) {
            if feed != nil { try await Task.sleep(for: .seconds(3600)) }
            let (stream, continuation) = AsyncThrowingStream<FeedMessage, Error>.makeStream()
            feed = continuation
            continuation.yield(.snapshot(terminals))
            return (self, stream)
        }

        func run(on: String?, argv: [String], cwd: String?, labels: [String: String]) async throws -> String {
            ran += 1
            return "new\(ran)"
        }
        func kill(_ address: String) async throws {
            killed.append(address)
            feed?.yield(.event(.finished(terminal: address)))
        }
        func label(_ address: String, _ labels: [String: String]) async throws {}
        func docGet(_ name: String) async throws -> (value: JSONValue?, version: UInt64) { (layout, version) }
        func docSet(_ name: String, _ value: JSONValue?, version: UInt64) async throws -> UInt64 {
            layout = value ?? .null
            self.version += 1
            return self.version
        }
        func machines() async throws -> [Machine] { [] }
        func list() async throws -> [TerminalInfo] { terminals }
        func exec(on: String?, argv: [String], cwd: String?) async throws -> ExecOutput { ExecOutput(code: 1) }
    }

    final class TestWindow: NSWindow {
        var startedDrag = false
        override func performDrag(with event: NSEvent) { startedDrag = true }
    }

    /// A shown workspace whose controls are found by accessibility label.
    @MainActor
    final class Host {
        let model = AppModel()
        let controller: WorkspaceController
        let window: TestWindow
        private var session: Task<Void, Never>?

        init(core: Core? = nil) throws {
            let url = URL(filePath: "/usr/bin/false")
            let source: any SessionSource = core ?? HcSession(hcPath: url)
            controller = WorkspaceController(session: source, config: .defaults, home: "/", isRepoRoot: { _ in false })
            let cache = SurfaceCache(runtime: try TitleBarTests.runtime.get(), hcPath: url, controller: controller, isAppShortcut: { _ in false })
            model.startup = .running(controller, cache)
            window = TestWindow(contentViewController: NSHostingController(rootView: WorkspaceView(model: model, controller: controller, cache: cache).environment(\.accessibilityEnabled, true)))
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            window.setContentSize(NSSize(width: 1200, height: 700))
            window.orderBack(nil)
            if core != nil { session = Task { [controller] in await controller.run() } }
        }

        func close() {
            session?.cancel()
            window.orderOut(nil)
        }

        /// The frames of the elements called `label`, left to right, then top to bottom.
        func frames(_ label: String) -> [CGRect] {
            var found: [CGRect] = []
            func visit(_ element: AnyObject) {
                let name: String? = element.accessibilityLabel?()
                let value: Any? = element.accessibilityValue?()
                if name == label || (value as? String) == label, let frame = element.accessibilityFrame?() { found.append(frame) }
                for child in (element.accessibilityChildren?() ?? nil) ?? [] { visit(child as AnyObject) }
            }
            if let content = window.contentView { visit(content) }
            return found.sorted { ($0.minX.rounded(), -$0.minY) < ($1.minX.rounded(), -$1.minY) }
        }

        func click(_ frame: CGRect) {
            let location = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                NSApp.sendEvent(event)
            }
        }

        func startsWindowDrag(_ frame: CGRect) -> Bool {
            window.startedDrag = false
            click(frame)
            return window.startedDrag
        }

        func wait(until condition: () async -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while ContinuousClock.now < deadline, await !condition() { try await Task.sleep(for: .milliseconds(20)) }
        }
    }

    @Test func sidebarControlsStayBesideTheWindowControls() async throws {
        let host = try Host()
        defer { host.close() }
        let (model, window) = (host.model, host.window)
        for visibility in [NavigationSplitViewVisibility.all, .detailOnly, .all] {
            withAnimation(.easeInOut(duration: 0.25)) { model.columnVisibility = visibility }
            try await Task.sleep(for: .milliseconds(500))
            let collapsed = visibility == .detailOnly
            #expect(host.frames(collapsed ? "Show Sidebar" : "Hide Sidebar").count == 1)
            #expect(host.frames("New Tab").count == (collapsed ? 0 : 1))
            // Without a Pane there is nothing to split or close.
            for label in ["Changes", "Split Right", "Split Down", "Close Pane"] { #expect(host.frames(label).isEmpty) }
        }

        withAnimation(.easeInOut(duration: 0.25)) { model.columnVisibility = .detailOnly }
        try await Task.sleep(for: .milliseconds(50))
        withAnimation(.easeInOut(duration: 0.25)) { model.columnVisibility = .all }
        try await Task.sleep(for: .milliseconds(500))
        let split = try #require(window.contentView?.accessibilityChildren()?.compactMap { $0 as? NSSplitView }.first)
        split.setPosition(160, ofDividerAt: 0)
        try await Task.sleep(for: .milliseconds(300))
        let toggle = try #require(host.frames("Hide Sidebar").first)
        let newTab = try #require(host.frames("New Tab").first)
        let zoom = try #require(window.standardWindowButton(.zoomButton))
        let divider = window.frame.minX + split.arrangedSubviews[0].frame.maxX
        #expect(abs(divider - window.frame.minX - 160) < 2)
        #expect(!zoom.isHidden)
        #expect(abs(toggle.midY - zoom.accessibilityFrame().midY) < 2)
        #expect(toggle.minX >= zoom.accessibilityFrame().maxX + 4)
        #expect(newTab.maxX <= divider)
    }

    @Test func eachPaneHasItsOwnBar() async throws {
        let host = try Host(core: Core())
        defer { host.close() }
        let window = host.window
        try await host.wait { host.frames("Close Pane").count == 3 }
        try await Task.sleep(for: .milliseconds(300))

        for collapsed in [false, true] {
            host.model.columnVisibility = collapsed ? .detailOnly : .all
            try await Task.sleep(for: .milliseconds(500))
            let toggle = try #require(host.frames(collapsed ? "Show Sidebar" : "Hide Sidebar").first)
            let rights = host.frames("Split Right"), downs = host.frames("Split Down"), closes = host.frames("Close Pane")
            try #require(rights.count == 3 && downs.count == 3 && closes.count == 3)
            for pane in 0..<3 {
                let title = try #require(host.frames("title t\(pane + 1)").first { $0.minX > window.frame.minX + (collapsed ? 0 : host.model.config.sidebarWidth - 20) })
                #expect(title.maxX <= rights[pane].minX)
                #expect(rights[pane].maxX <= downs[pane].minX)
                #expect(downs[pane].maxX <= closes[pane].minX)
                #expect(abs(title.midY - closes[pane].midY) < 2)
                if pane == 0 { #expect(title.minX >= toggle.maxX) }
            }
            // The upper Panes' bars are the window's top row; the lower one's is inside.
            #expect(abs(closes[0].midY - toggle.midY) < 2)
            #expect(abs(closes[1].midY - toggle.midY) < 2)
            #expect(closes[2].midY < toggle.midY - 200)
            #expect((0..<20).contains(window.frame.maxX - closes[1].maxX))
        }
    }

    @Test func barButtonsActOnTheirOwnPane() async throws {
        let core = try Core()
        let host = try Host(core: core)
        defer { host.close() }
        try await host.wait { host.frames("Close Pane").count == 3 }
        try await Task.sleep(for: .milliseconds(300))
        try #require(host.controller.visibleTerminal == "t1")

        host.click(try #require(host.frames("Close Pane").last))
        try await host.wait { await !core.killed.isEmpty }
        #expect(await core.killed == ["t3"])
        try await host.wait { host.frames("Close Pane").count == 2 }
        #expect(host.controller.visibleTerminal == "t1")

        host.click(try #require(host.frames("Split Down").dropFirst().first))
        try await host.wait { await core.ran == 1 && host.controller.visibleTerminal == "new1" }
        guard case .split(_, _, .pane("t1"), .split(.vertical, _, let above, let below)) = host.controller.layout.focusedTab?.root else {
            Issue.record("t2 was not split: \(String(describing: host.controller.layout.focusedTab?.root))")
            return
        }
        #expect(above == .pane(terminal: "t2") && below == .pane(terminal: "new1"))
    }

    /// macOS drags the window from its title bar area on its own, beside any SwiftUI drag that starts there.
    @Test func draggingAPaneTitleLeavesTheWindow() async throws {
        let core = try Core()
        let host = try Host(core: core)
        defer { host.close() }
        try await host.wait { host.frames("Close Pane").count == 3 }
        host.model.columnVisibility = .detailOnly
        try await Task.sleep(for: .milliseconds(500))
        // Hide the hosted window's native title so it doesn't intercept clicks.
        host.window.title = ""
        host.window.titleVisibility = .hidden
        for address in ["t1", "t2"] {
            let title = try #require(host.frames("title \(address)").last)
            #expect(!host.startsWindowDrag(title))
            try await host.wait { host.window.isMovable }
            #expect(host.startsWindowDrag(CGRect(x: title.maxX + 60, y: title.midY, width: 1, height: 1)))
        }

        // A lone Pane has nowhere to go, so its title drags the window.
        host.click(try #require(host.frames("Close Pane").last))
        try await host.wait { host.frames("Close Pane").count == 2 }
        host.click(try #require(host.frames("Close Pane").last))
        try await host.wait { host.frames("Close Pane").count == 1 }
        try await Task.sleep(for: .milliseconds(100))
        try #require(host.frames("Close Pane").count == 1)
        host.window.title = ""
        #expect(host.startsWindowDrag(try #require(host.frames("title t1").last)))
    }
}
