import MarttyCore
import SwiftUI
import Testing
@testable import Martty

@MainActor
struct SidebarToggleTests {
    private static let runtime = Result { try GhosttyRuntime(configFiles: []) }

    @Test func sidebarActionsGiveWayToTheTitle() async throws {
        let model = AppModel()
        let url = URL(filePath: "/usr/bin/false")
        let controller = WorkspaceController(session: HcSession(hcPath: url), config: .defaults, home: "/", isRepoRoot: { _ in false })
        let cache = SurfaceCache(runtime: try Self.runtime.get(), hcPath: url, controller: controller, isAppShortcut: { _ in false })
        let view = WorkspaceView(model: model, controller: controller, cache: cache)
            .environment(\.accessibilityEnabled, true)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.setContentSize(NSSize(width: 1200, height: 700))
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        func frame(_ label: String) -> CGRect? {
            for element in window.contentView?.accessibilityChildrenInNavigationOrder() ?? [] {
                let object = element as AnyObject
                let name: String? = object.accessibilityLabel?()
                let value: Any? = object.accessibilityValue?()
                if name == label || (value as? String) == label { return element.accessibilityFrame() }
            }
            return nil
        }

        for visibility in [NavigationSplitViewVisibility.all, .detailOnly, .all] {
            withAnimation(.easeInOut(duration: 0.25)) { model.columnVisibility = visibility }
            try await Task.sleep(for: .milliseconds(500))
            let collapsed = visibility == .detailOnly
            let toggle = try #require(frame(collapsed ? "Show Sidebar" : "Hide Sidebar"))
            let title = try #require(frame("Martty"))
            let changes = try #require(frame("Changes"))
            let splitRight = try #require(frame("Split Right"))
            let splitDown = try #require(frame("Split Down"))
            let close = try #require(frame("Close Pane"))
            #expect(toggle.maxX <= title.minX)
            #expect(title.maxX <= splitRight.minX)
            #expect(splitRight.maxX <= splitDown.minX)
            #expect(splitDown.maxX <= close.minX)
            #expect(close.maxX <= changes.minX)
            #expect((0..<20).contains(window.frame.maxX - changes.maxX))
            #expect(abs(toggle.midY - changes.midY) < 2)
            #expect(frame("Command Palette") == nil)
            if collapsed {
                #expect(frame("New Tab") == nil)
                #expect(title.minX - toggle.maxX < 30)
            } else {
                let newTab = try #require(frame("New Tab"))
                #expect(toggle.maxX <= newTab.minX)
                #expect(newTab.maxX <= title.minX)
                #expect(abs(title.minX - window.frame.minX - model.config.sidebarWidth) < 40)
            }
        }

        withAnimation(.easeInOut(duration: 0.25)) { model.columnVisibility = .detailOnly }
        try await Task.sleep(for: .milliseconds(50))
        withAnimation(.easeInOut(duration: 0.25)) { model.columnVisibility = .all }
        try await Task.sleep(for: .milliseconds(500))
        let split = try #require(window.contentView?.accessibilityChildren()?.compactMap { $0 as? NSSplitView }.first)
        split.setPosition(160, ofDividerAt: 0)
        try await Task.sleep(for: .milliseconds(300))
        let toggle = try #require(frame("Hide Sidebar"))
        let newTab = try #require(frame("New Tab"))
        let zoom = try #require(window.standardWindowButton(.zoomButton))
        let divider = window.frame.minX + split.arrangedSubviews[0].frame.maxX
        #expect(abs(divider - window.frame.minX - 160) < 2)
        #expect(!zoom.isHidden)
        #expect(abs(toggle.midY - zoom.accessibilityFrame().midY) < 2)
        #expect(toggle.minX >= zoom.accessibilityFrame().maxX + 4)
        #expect(newTab.maxX <= divider)
        let title = try #require(frame("Martty"))
        #expect((0..<40).contains(title.minX - divider))

        window.setContentSize(NSSize(width: 600, height: 400))
        split.setPosition(480, ofDividerAt: 0)
        try await Task.sleep(for: .milliseconds(300))
        let changes = try #require(frame("Changes"))
        #expect(window.frame.contains(changes))
        let plus = try #require(frame("New Tab"))
        let right = try #require(frame("Split Right"))
        #expect(plus.maxX <= right.minX)
    }
}
