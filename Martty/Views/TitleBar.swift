import MarttyCore
import SwiftUI

/// The height every column's top row shares, so they line up with the window controls.
enum TitleBar {
    static let height: CGFloat = 32
    static let windowControlsWidth: CGFloat = 80
    /// What the window controls and the sidebar toggle cover at the window's top left while the sidebar is collapsed.
    static let collapsedInset: CGFloat = 114
}

extension View {
    /// Dragging where nothing in front takes the mouse moves the window.
    func dragsWindow() -> some View {
        background(Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()))
    }

    /// Let the content handle drags even inside the window's native title bar.
    func keepsWindowStill() -> some View {
        background(WindowDragBlocker().allowsHitTesting(false))
    }
}

private struct WindowDragBlocker: NSViewRepresentable {
    final class BlockerView: NSView {
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window, window.isMovable,
                      self.bounds.intersection(self.visibleRect).contains(self.convert(event.locationInWindow, from: nil)) else { return event }
                // AppKit decides whether to start a title bar drag while dispatching mouse-down.
                window.isMovable = false
                DispatchQueue.main.async { window.isMovable = true }
                return event
            }
        }
    }

    func makeNSView(context: Context) -> BlockerView { BlockerView() }
    func updateNSView(_ view: BlockerView, context: Context) {}
}

/// The sidebar toggle and New Tab, beside the window controls. It lies over the window so the toggle stays put while the sidebar slides.
struct SidebarTitleBar: View {
    let model: AppModel
    let sidebarWidth: CGFloat

    var body: some View {
        let collapsed = model.columnVisibility == .detailOnly
        HStack(spacing: 0) {
            TitleBarButton(collapsed ? "Show Sidebar" : "Hide Sidebar", icon: "sidebar.left", shortcut: model.config.keys[.toggleSidebar]) { model.trigger(.toggleSidebar) }
            Spacer(minLength: 0)
            if !collapsed {
                TitleBarButton(Action.newTab.title, icon: "plus", shortcut: model.config.keys[.newTab]) { model.trigger(.newTab) }
            }
        }
        .padding(.leading, TitleBar.windowControlsWidth)
        .padding(.trailing, 4)
        .frame(width: collapsed ? TitleBar.collapsedInset : sidebarWidth, height: TitleBar.height, alignment: .leading)
        .clipped()
        .dragsWindow()
    }
}

struct TitleBarButton: View {
    let name: String
    let icon: String
    let shortcut: Shortcut?
    let action: () -> Void

    init(_ name: String, icon: String, shortcut: Shortcut? = nil, action: @escaping () -> Void) {
        self.name = name
        self.icon = icon
        self.shortcut = shortcut
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .frame(minWidth: 24, maxWidth: 30)
                .frame(height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .font(.system(size: 13, weight: .medium))
        .accessibilityLabel(name)
        .help(name + (shortcut.map { " (\($0.display))" } ?? ""))
    }
}
