import MarttyCore
import SwiftUI

struct MainWindow: View {
    let model: AppModel

    var body: some View {
        Group {
            switch model.startup {
            case .starting:
                ProgressView()
            case .failed(let message):
                Text(message)
                    .textSelection(.enabled)
                    .padding()
            case .running(let controller, let cache):
                WorkspaceView(model: model, controller: controller, cache: cache)
            }
        }
        .frame(minWidth: 600, minHeight: 400)
        .task { await model.start() }
    }
}

struct WorkspaceView: View {
    @Bindable var model: AppModel
    @State private var review = ReviewPanelModel()
    @AppStorage("review.width") private var reviewWidth = 0.0
    @State private var sidebarWidth: CGFloat?
    @State private var detailWidth = 900.0
    @State private var windowCorners = RectangleCornerRadii()
    let controller: WorkspaceController
    let cache: SurfaceCache
    private var focusedSpace: Space? {
        controller.layout.spaces.first { $0.id == controller.layout.focusedSpace }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $model.columnVisibility) {
            SidebarView(model: model, controller: controller)
                .safeAreaInset(edge: .bottom, spacing: 0) { newSpaceMenu }
                // The column's own safe area is taller than the title bar.
                .padding(.top, TitleBar.height)
                .ignoresSafeArea(.container, edges: .top)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    if width > 0, model.columnVisibility != .detailOnly { sidebarWidth = width }
                }
                .toolbar(removing: .sidebarToggle)
                // Keep the width modifier outermost: SwiftUI ignores it inside toolbar(removing:).
                .navigationSplitViewColumnWidth(min: 160, ideal: model.config.sidebarWidth, max: 480)
        } detail: {
            VStack(spacing: 0) {
                let problems = model.problems
                // The first row meets the window controls once the sidebar is collapsed.
                let paneInset = problems.isEmpty ? leadingInset : 0
                if !problems.isEmpty {
                    ProblemBanner(problems: problems)
                        .padding(.leading, leadingInset)
                        .frame(minHeight: TitleBar.height)
                        .dragsWindow()
                    Divider()
                }
                if let child = controller.viewedChild {
                    ViewedChildView(child: child, leadingInset: paneInset, model: model, controller: controller, cache: cache)
                        .id(child)
                } else if let tab = controller.layout.focusedTab {
                    SplitView(node: tab.root, path: [], tab: tab, leadingInset: paneInset, model: model, controller: controller, cache: cache)
                } else {
                    Color.clear
                        .frame(height: TitleBar.height)
                        .dragsWindow()
                    ContentUnavailableView("No Space", systemImage: "rectangle.split.2x1", description: Text("Start one from the sidebar or the Space menu."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .containerShape(detailShape)
            .background(SidebarAnimations(milliseconds: model.config.sidebarAnimationMilliseconds))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                if !model.changesVisible { detailWidth = width }
            }
            .overlay {
                if model.changesVisible && review.maximized {
                    ChangesPanel(controller: controller, model: review, leadingInset: leadingInset).background(.background)
                }
            }
            .ignoresSafeArea(.container, edges: .top)
            .inspector(isPresented: Binding(get: { model.changesVisible && !review.maximized }, set: {
                if !review.maximized { model.changesVisible = $0 }
            })) {
                ChangesPanel(controller: controller, model: review, leadingInset: 0)
                    .ignoresSafeArea(.container, edges: .top)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                        if model.changesVisible, !review.maximized, width >= 290 { reviewWidth = width }
                    }
                    // Keep the width modifier outermost so SwiftUI installs a resizable inspector.
                    .inspectorColumnWidth(min: 290, ideal: max(290, reviewWidth > 0 ? reviewWidth : detailWidth / 2), max: 4000)
            }
            .onChange(of: model.changesVisible) { _, visible in
                if visible {
                    review.focusOnOpen = NSApp.currentEvent?.type != .leftMouseUp && NSApp.currentEvent?.type != .leftMouseDown
                    review.returnFocus = { [weak panel = review, controller, cache] in
                        panel?.maximized = false
                        guard let terminal = controller.visibleTerminal else { return }
                        let surface = cache.surface(for: terminal)
                        surface.window?.makeFirstResponder(surface)
                    }
                } else {
                    review.editing = false
                    review.returnFocus?()
                    review.returnFocus = nil
                }
            }
        }
        .overlay(alignment: .topLeading) {
            SidebarTitleBar(model: model, sidebarWidth: sidebarWidth ?? model.config.sidebarWidth)
                .disabled(model.paletteOpen || model.renaming != nil)
        }
        // The detail column can report square corners until the window first loses focus. Measured inside ignoresSafeArea, which reaches the top corners.
        .onGeometryChange(for: RectangleCornerRadii.self) { $0.concentricCornerRadii ?? .init() } action: {
            windowCorners = $0
        }
        .ignoresSafeArea(.container, edges: .top)
        .overlay(alignment: .top) {
            if model.paletteOpen {
                CommandPaletteView(model: model, controller: controller)
                    .padding(.top, 60)
            } else if let target = model.renaming {
                RenamePanel(model: model, controller: controller, target: target)
                    // Renaming another Space or Tab while open starts over with its name.
                    .id(target)
                    .padding(.top, 60)
            }
        }
        .navigationTitle(title)
        .onChange(of: model.paletteOpen || model.renaming != nil) { _, editing in
            // A closed text field leaves the window without a first responder; give keys back to the focused Pane.
            guard !editing, let terminal = controller.visibleTerminal else { return }
            let surface = cache.surface(for: terminal)
            surface.window?.makeFirstResponder(surface)
        }
        .onChange(of: shownTerminals, initial: true) { _, shown in
            cache.retain(only: shown)
        }
        .confirmationDialog(closeTitle, isPresented: Binding(get: { model.closing != nil }, set: { if !$0 { model.closing = nil } }), titleVisibility: .visible) {
            Button(closeButton, role: .destructive) {
                if let scope = model.closing { Task { await controller.close(scope) } }
                model.closing = nil
            }
        } message: {
            Text(closeMessage)
        }
    }

    private var leadingInset: CGFloat {
        model.columnVisibility == .detailOnly ? TitleBar.collapsedInset : 0
    }

    private var detailShape: UnevenRoundedRectangle {
        let collapsed = model.columnVisibility == .detailOnly
        return UnevenRoundedRectangle(
            topLeadingRadius: collapsed ? windowCorners.topLeading : 0,
            bottomLeadingRadius: collapsed ? windowCorners.bottomLeading : 0,
            bottomTrailingRadius: model.changesVisible ? 0 : windowCorners.bottomTrailing,
            topTrailingRadius: model.changesVisible ? 0 : windowCorners.topTrailing
        )
    }

    private var newSpaceMenu: some View {
        Menu {
            Button("This Mac") { Task { await controller.newSpace(on: nil) } }
            ForEach(controller.machines, id: \.name) { machine in
                Button(machine.name) { Task { await controller.newSpace(on: machine.name) } }
                    .disabled(machine.state != "connected")
            }
        } label: {
            Label("New Space", systemImage: "plus.rectangle.on.folder")
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .fixedSize()
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(10)
    }

    /// The Terminals whose surfaces stay: the focused Space's Panes and the viewed Child.
    private var shownTerminals: Set<String> {
        var shown = Set(focusedSpace?.tabs.flatMap(\.root.terminals) ?? [])
        if let child = controller.viewedChild { shown.insert(child) }
        return shown
    }

    private var title: String {
        guard let space = focusedSpace, let section = controller.sidebarSections.first(where: { $0.space == space.id }) else { return "Martty" }
        guard let row = section.rows.first(where: \.isFocused) else { return section.title }
        return "\(section.title) / \(row.title)"
    }

    private var closeTitle: String {
        switch model.closing {
        case .terminal(let terminal):
            let title = controller.store.terminals[terminal]?.title ?? ""
            return "Close \(title.isEmpty ? terminal : title)?"
        case .tab(let id):
            let name = controller.sidebarSections.flatMap(\.rows).first { $0.kind == .tab(id) }?.title ?? ""
            return "Close Tab \(name)?"
        case .space(let id):
            let name = controller.sidebarSections.first { $0.space == id }?.title ?? ""
            return "Close Space \(name)?"
        case nil:
            return ""
        }
    }

    /// Names what runs: "<foreground name or argv[0]> in <address>" per busy Terminal.
    private var closeMessage: String {
        guard let scope = model.closing else { return "" }
        let running = controller.busy(scope).map { info in
            "\(info.foregroundName ?? info.argv.first ?? "a program") in \(info.address)"
        }
        return running.isEmpty ? "Everything in it will end." : "\(running.joined(separator: ", ")) will end."
    }

    private var closeButton: String {
        switch model.closing {
        case .space: "Close Space"
        case .tab: "Close Tab"
        case .terminal(let terminal): controller.layout.locate(terminal: terminal) == nil ? "Close" : "Close Pane"
        case nil: ""
        }
    }
}

/// SwiftUI requests the slide, but AppKit takes its duration from each split item's collapse animation.
struct SidebarAnimations: NSViewRepresentable {
    let milliseconds: Double

    func makeNSView(context: Context) -> AnimationView { AnimationView() }

    func updateNSView(_ view: AnimationView, context: Context) {
        view.duration = milliseconds / 1000
    }

    final class AnimationView: NSView {
        var duration: TimeInterval = 0 {
            didSet {
                if duration != oldValue { apply() }
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { apply() }
        }

        private func apply() {
            let animation = CABasicAnimation()
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            // At the time of writing (2026-12-30), SwiftUI on macOS 27.2.1 nests the detail inside two split views and uses their controllers as delegates.
            var ancestor = superview
            while let view = ancestor {
                if let controller = (view as? NSSplitView)?.delegate as? NSSplitViewController {
                    for item in controller.splitViewItems where item.behavior == .sidebar || item.behavior == .inspector {
                        item.animations["collapsed"] = animation
                    }
                }
                ancestor = view.superview
            }
        }
    }
}

/// The sidebar's status glyph for an Agent.
struct StatusGlyph: View {
    let status: AgentStatus?

    var body: some View {
        switch status {
        case .working:
            ProgressView().controlSize(.mini)
        case .blocked:
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
        case .done:
            Image(systemName: "checkmark.circle").foregroundStyle(.green)
        case .error:
            Image(systemName: "xmark.octagon").foregroundStyle(.red)
        case .idle, nil:
            EmptyView()
        }
    }
}
