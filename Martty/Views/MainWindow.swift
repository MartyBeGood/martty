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
    private var focusedSpace: Space? {
        controller.layout.spaces.first { $0.id == controller.layout.focusedSpace }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $model.columnVisibility) {
            SidebarView(model: model, controller: controller)
                .navigationSplitViewColumnWidth(min: 160, ideal: model.config.sidebarWidth, max: 480)
                .toolbar {
                    // Hidden with the sidebar, where it would go to the toolbar's overflow on the right; the detail column shows it on the left instead.
                    if model.columnVisibility != .detailOnly {
                        ToolbarItem { newSpaceMenu }
                    }
                }
        } detail: {
            VStack(spacing: 0) {
                if case let problems = model.problems, !problems.isEmpty {
                    ProblemBanner(problems: problems)
                    Divider()
                }
                if let child = controller.viewedChild {
                    ViewedChildView(child: child, model: model, controller: controller, cache: cache)
                        .id(child)
                } else if let tab = controller.layout.focusedTab {
                    SplitView(node: tab.root, path: [], tab: tab, model: model, controller: controller, cache: cache)
                } else {
                    ContentUnavailableView("No Space", systemImage: "rectangle.split.2x1", description: Text("Start one from the sidebar or the Space menu."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .inspector(isPresented: $model.changesVisible) {
                ChangesPanel(controller: controller)
                    .inspectorColumnWidth(min: 200, ideal: 360, max: 700)
            }
            .toolbar {
                if model.columnVisibility == .detailOnly {
                    ToolbarItem(placement: .navigation) { newSpaceMenu }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        model.trigger(.toggleChanges)
                    } label: {
                        Label("Changes", systemImage: "sidebar.right")
                    }
                    .help("Changes")
                }
            }
        }
        .overlay(alignment: .top) {
            if model.paletteOpen {
                CommandPaletteView(model: model, controller: controller)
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

    private var newSpaceMenu: some View {
        Menu {
            Button("This Mac") { Task { await controller.newSpace(on: nil) } }
            ForEach(controller.machines, id: \.name) { machine in
                Button(machine.name) { Task { await controller.newSpace(on: machine.name) } }
                    .disabled(machine.state != "connected")
            }
        } label: {
            Label("New Space", systemImage: "plus")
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

/// An inline name editor: Return or clicking elsewhere saves, Escape cancels.
struct RenameField: View {
    let initial: String
    let commit: (String) -> Void
    let cancel: () -> Void
    @State private var text = ""
    @State private var finished = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $text)
            .textFieldStyle(.roundedBorder)
            .focused($focused)
            .onSubmit { finish { commit(text) } }
            .onExitCommand { finish(cancel) }
            .onChange(of: focused) { wasFocused, isFocused in
                // An unchanged name is left alone, so an unnamed Tab or Space keeps following its Terminal.
                if wasFocused && !isFocused { finish { text == initial ? cancel() : commit(text) } }
            }
            .onAppear {
                text = initial
                // A sidebar List row is not in the window yet when it appears.
                Task { focused = true }
            }
    }

    /// Saves or cancels once: losing focus also follows Return and Escape.
    private func finish(_ action: () -> Void) {
        guard !finished else { return }
        finished = true
        action()
    }
}
