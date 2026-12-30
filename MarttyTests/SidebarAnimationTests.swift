import SwiftUI
import Testing
@testable import Martty

@MainActor
struct SidebarAnimationTests {
    @Test func bothNativeColumnsPickUpDurationChanges() async throws {
        struct Columns: View {
            let milliseconds: Double

            var body: some View {
                NavigationSplitView {
                    Text("Spaces")
                } detail: {
                    Color.clear
                        .background(SidebarAnimations(milliseconds: milliseconds))
                        .inspector(isPresented: .constant(false)) { Text("Changes") }
                }
            }
        }

        let host = NSHostingController(rootView: Columns(milliseconds: 800))
        let window = NSWindow(contentViewController: host)
        window.setContentSize(NSSize(width: 1100, height: 500))
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()

        func items(in view: NSView) -> [NSSplitViewItem] {
            let controller = (view as? NSSplitView)?.delegate as? NSSplitViewController
            return (controller?.splitViewItems ?? []) + view.subviews.flatMap { items(in: $0) }
        }

        for milliseconds in [800.0, 0.0] {
            host.rootView = Columns(milliseconds: milliseconds)
            let deadline = ContinuousClock.now + .seconds(2)
            for behavior in [NSSplitViewItem.Behavior.sidebar, .inspector] {
                func duration() -> Double? {
                    let item = items(in: content).first { $0.behavior == behavior }
                    return (item?.animations["collapsed"] as? CAAnimation)?.duration
                }
                while duration() != milliseconds / 1000, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(10))
                }
                #expect(duration() == milliseconds / 1000)
            }
        }
    }
}
