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

private struct WorkspaceView: View {
    @Bindable var model: AppModel
    let controller: WorkspaceController
    let cache: SurfaceCache
    @State private var sidebarWidth: Double
    /// The sidebar's width when a divider drag began.
    @State private var sidebarDragStart: Double?
    @SceneStorage("changesWidth") private var changesWidth = 360.0
    /// The panel's width when a divider drag began.
    @State private var changesDragStart: Double?

    init(model: AppModel, controller: WorkspaceController, cache: SurfaceCache) {
        self.model = model
        self.controller = controller
        self.cache = cache
        _sidebarWidth = State(initialValue: model.config.sidebarWidth)
    }

    private var focusedSpace: Space? {
        controller.layout.spaces.first { $0.id == controller.layout.focusedSpace }
    }

    var body: some View {
        HStack(spacing: 0) {
            if model.sidebarVisible {
                SidebarView(model: model, controller: controller)
                    .frame(width: sidebarWidth)
                Divider()
                    .frame(width: 1)
                    .overlay {
                        ResizeHandle(axis: .horizontal) { moved in
                            let start = sidebarDragStart ?? sidebarWidth
                            sidebarDragStart = start
                            sidebarWidth = min(max(start + moved, 160), 480)
                        } onEnd: {
                            sidebarDragStart = nil
                        }
                        .frame(width: 12)
                    }
                    .zIndex(1)
            }
            VStack(spacing: 0) {
                // The titlebar strip shows the material behind the window.
                Spacer().frame(height: titlebarHeight)
                VStack(spacing: 0) {
                    if case let problems = model.problems, !problems.isEmpty {
                        ProblemBanner(problems: problems)
                        Divider()
                    }
                    HStack(spacing: 0) {
                        if let child = controller.viewedChild {
                            ViewedChildView(child: child, model: model, controller: controller, cache: cache)
                                .id(child)
                        } else if let tab = controller.layout.focusedTab {
                            SplitView(node: tab.root, path: [], tab: tab, model: model, controller: controller, cache: cache)
                        } else {
                            ContentUnavailableView("No Space", systemImage: "rectangle.split.2x1", description: Text("Start one from the sidebar or the Space menu."))
                        }
                        if model.changesVisible {
                            Divider()
                                .frame(width: 1)
                                .overlay {
                                    ResizeHandle(axis: .horizontal) { moved in
                                        let start = changesDragStart ?? changesWidth
                                        changesDragStart = start
                                        changesWidth = min(max(start - moved, 200), 700)
                                    } onEnd: {
                                        changesDragStart = nil
                                    }
                                    .frame(width: 12)
                                }
                                .zIndex(1)
                            ChangesPanel(controller: controller)
                                .frame(width: changesWidth)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Not into the safe area, which the strip lies in.
                .background(Color(nsColor: .windowBackgroundColor), ignoresSafeAreaEdges: [])
            }
        }
        .background {
            SidebarMaterial()
        }
        .overlay(alignment: .top) {
            CentredTitle(title: title)
        }
        .ignoresSafeArea(.container, edges: .top)
        .overlay(alignment: .top) {
            if model.paletteOpen {
                CommandPaletteView(model: model, controller: controller)
                    .padding(.top, 60)
            }
        }
        .navigationTitle(title)
        .onChange(of: model.config.sidebarWidth) { _, width in sidebarWidth = width }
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

/// An inline name editor: Return saves, Escape cancels.
struct RenameField: View {
    let initial: String
    let commit: (String) -> Void
    let cancel: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $text)
            .textFieldStyle(.roundedBorder)
            .focused($focused)
            .onSubmit { commit(text) }
            .onExitCommand(perform: cancel)
            .onAppear {
                text = initial
                focused = true
            }
    }
}
