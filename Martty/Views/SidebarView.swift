import MarttyCore
import SwiftUI

/// What a drag carries: a Space or Tab being reordered in the sidebar, or a Pane (its Terminal's address) being moved.
enum DragItem: Codable, Equatable, Transferable {
    case space(SpaceID)
    case tab(TabID)
    case pane(String)

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}

extension View {
    /// Drags `item` as a move within the app, keeping it in `model.dragging` while the drag lasts.
    func dragSource<Preview: View>(_ item: DragItem, model: AppModel, @ViewBuilder preview: () -> Preview) -> some View {
        draggable(item, preview: preview)
            .dragConfiguration(DragConfiguration(operationsWithinApp: .init(allowMove: true), operationsOutsideApp: .init(allowCopy: false)))
            .onDragSessionUpdated { session in
                switch session.phase {
                case .initial, .active: if model.dragging != item { model.dragging = item }
                default: model.dragging = nil
                }
            }
    }
}

/// Takes the drag in progress (`model.dragging`) as a move: `mark` tells what a drop at a location would do, nil where it is refused, and `shown` holds it while the drag hovers.
struct DragDropTarget<Mark: Equatable>: DropDelegate {
    let model: AppModel
    @Binding var shown: Mark?
    let mark: (DragItem, CGPoint) -> Mark?
    let perform: (DragItem, Mark) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        model.dragging != nil
    }

    func dropEntered(info: DropInfo) {
        shown = model.dragging.flatMap { mark($0, info.location) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        dropEntered(info: info)
        return DropProposal(operation: shown == nil ? .forbidden : .move)
    }

    func dropExited(info: DropInfo) {
        shown = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        shown = nil
        guard let item = model.dragging, let mark = mark(item, info.location) else { return false }
        model.dragging = nil
        perform(item, mark)
        return true
    }
}

/// Where a drop on a sidebar row lands: in the gap before or after it, or onto it.
private enum RowDrop: Equatable {
    case before, after, onto
}

/// The line marking the gap a drop lands in, above (`.before`) or below (`.after`) the view it overlays.
private struct InsertionLine: View {
    let drop: RowDrop

    var body: some View {
        Capsule()
            .fill(Color.accentColor)
            .frame(height: 2)
            .offset(y: drop == .before ? -2 : 2)
    }
}

/// Accepts drags onto a sidebar row; `mark` gets the drag's height on the row (0 top, 1 bottom). Shows a line in the gap or a highlight on the row where it will land; with `drawsAfter` false, the `.after` line is left to the caller.
private struct RowDropTarget: ViewModifier {
    let model: AppModel
    @Binding var shown: RowDrop?
    var drawsAfter = true
    let mark: (DragItem, _ y: Double) -> RowDrop?
    let perform: (DragItem, RowDrop) -> Void
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .overlay(alignment: shown == .after ? .bottom : .top) {
                switch shown {
                case .before:
                    InsertionLine(drop: .before)
                case .after:
                    if drawsAfter { InsertionLine(drop: .after) }
                case .onto:
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.accentColor.opacity(0.3))
                case nil:
                    EmptyView()
                }
            }
            .onDrop(of: [.json], delegate: DragDropTarget(model: model, shown: $shown, mark: { item, location in
                height > 0 ? mark(item, location.y / height) : nil
            }, perform: perform))
    }
}

struct SidebarView: View {
    @Environment(\.colorScheme) private var colorScheme
    private var ink: Color { colorScheme == .dark ? .white : .black }
    @Bindable var model: AppModel
    let controller: WorkspaceController
    /// Folded section ids, separated by spaces.
    @SceneStorage("foldedSections") private var folded = ""
    /// The row a drag hovers (`space:` or `tab:` and its id) and where it would land.
    @State private var hovered: (row: String, drop: RowDrop)?
    /// The row last chosen in the sidebar, which stays selected over the Space section's focused row while it exists; see `sidebarSelection`.
    @State private var chosen: String?
    /// The Terminal choosing `chosen` showed; once another one shows, the focus moved some other way.
    @State private var chosenFocus: String?
    @FocusState private var listFocused: Bool
    /// The Space header under the pointer, which shows its New Tab button.
    @State private var hoveredHeader: String?

    var body: some View {
        let sections = controller.sidebarSections
        let selected = selection.wrappedValue
        List(selection: selection) {
            ForEach(controller.sidebarGroups) { sectionView($0, selected: selected) }
            ForEach(SidebarMachine.groups(in: sections)) { machine in
                machineHeader(machine)
                    .selectionDisabled()
                ForEach(machine.sections) { sectionView($0, selected: selected) }
            }
            ForEach(sections.filter(\.isUnsorted)) { sectionView($0, selected: selected) }
        }
        .listStyle(.sidebar)
        .focused($listFocused)
        .onChange(of: listFocused) { _, focused in model.sidebarHasKeys = focused }
        .onChange(of: model.sidebarHasKeys) { _, hasKeys in
            if !hasKeys, let row = chosenRow, !row.showsFocus(visibleTerminal: controller.visibleTerminal) { chosen = nil }
        }
        // A chosen row that goes away (unpinned, an Agent turned idle) is forgotten, so it cannot take the highlight back later.
        .onChange(of: chosenRow == nil) { _, gone in if gone { chosen = nil } }
        .onChange(of: controller.visibleTerminal) { focusChanged() }
        .onChange(of: controller.layout.focusedTab?.id) { focusChanged() }
        .onKeyPress(.return) {
            // The visible Pane's surface takes first responder once the sidebar lets go of the keys, so an opened Terminal's Tab shows first.
            if let row = chosenRow, let terminal = row.unsortedTerminal(in: controller.sidebarSections) {
                Task {
                    await controller.open(terminal: terminal)
                    model.sidebarHasKeys = false
                }
            } else {
                model.sidebarHasKeys = false
            }
            return .handled
        }
        .onExitCommand { model.sidebarHasKeys = false }
    }

    private func row(_ id: String) -> SidebarRow? {
        (controller.sidebarGroups + controller.sidebarSections).lazy.flatMap(\.rows).first { $0.id == id }
    }

    private var chosenRow: SidebarRow? {
        chosen.flatMap(row)
    }

    /// The highlighted row; choosing one shows it, except that an Unsorted Terminal only opens on a click or Return.
    private var selection: Binding<String?> {
        Binding(
            get: { sidebarSelection(chosen: chosen, groups: controller.sidebarGroups, sections: controller.sidebarSections) },
            set: { id in
                chosen = id
                guard let id, let row = row(id) else { return }
                // Choosing happens in the focused List; holding the keys first keeps the newly shown surface from taking them.
                model.sidebarHasKeys = true
                guard row.unsortedTerminal(in: controller.sidebarSections) == nil else {
                    chosenFocus = controller.visibleTerminal
                    return
                }
                switch row.kind {
                case .tab(let tab): controller.focus(tab: tab)
                case .child(let terminal, _): controller.view(child: terminal)
                case .agent(let terminal) where row.childTab != nil: controller.view(child: terminal)
                case .agent(let terminal): Task { await controller.open(terminal: terminal) }
                case .unsorted: break
                }
                // An Agent shows once it opens.
                chosenFocus = if case .agent(let terminal) = row.kind { terminal } else { controller.visibleTerminal }
            }
        )
    }

    /// A focus change other than the one choosing a row made (keys, palette, a Pane click) moves the highlight to the Space section's row.
    private func focusChanged() {
        let visible = controller.visibleTerminal
        if visible != chosenFocus || chosenRow?.showsFocus(visibleTerminal: visible) == false { chosen = nil }
    }

    /// The hover mark of one row, for its drop target.
    private func hover(_ row: String) -> Binding<RowDrop?> {
        Binding(
            get: { hovered?.row == row ? hovered?.drop : nil },
            set: { drop in
                if let drop {
                    hovered = (row, drop)
                } else if hovered?.row == row {
                    hovered = nil
                }
            }
        )
    }

    private func sectionView(_ section: SidebarSection, selected: String?) -> some View {
        Section(isExpanded: expanded(section.id)) {
            ForEach(section.rows) { row in
                rowView(row, in: section, selected: row.id == selected)
                    .overlay(alignment: .bottom) {
                        // A Space dropped after this one lands past its Tabs, so its last row draws that line.
                        if let space = section.space, row.id == section.rows.last?.id, hovered?.row == "space:\(space.raw)", hovered?.drop == .after {
                            InsertionLine(drop: .after)
                        }
                    }
                    .modifier(SidebarRowHighlight(selected: row.id == selected, ink: ink))
                    .tag(row.id)
            }
        } header: {
            if let space = section.space {
                header(section)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside {
                            hoveredHeader = section.id
                        } else if hoveredHeader == section.id {
                            hoveredHeader = nil
                        }
                    }
                    .contextMenu { spaceMenu(space, machine: section.machine) }
                    .dragSource(.space(space), model: model) { Text(section.title) }
                    // Folded or empty, the header itself draws the line after the Space.
                    .modifier(RowDropTarget(model: model, shown: hover("space:\(space.raw)"), drawsAfter: section.rows.isEmpty || !expanded(section.id).wrappedValue) { item, y in
                        switch item {
                        case .space(let dragged):
                            dragged != space && controller.layout.spaces.contains { $0.id == dragged && $0.machine == section.machine } ? (y < 0.5 ? .before : .after) : nil
                        case .pane(let pane): controller.canMove(pane: pane, to: space) ? .onto : nil
                        case .tab: nil
                        }
                    } perform: { item, drop in
                        switch item {
                        case .space(let dragged): moveSpace(dragged, relativeTo: space, after: drop == .after)
                        case .pane(let pane): Task { await controller.move(pane: pane, toNewTabIn: space, at: .max) }
                        case .tab: break
                        }
                    })
            } else {
                header(section)
            }
        }
    }

    private func spaceMenu(_ space: SpaceID, machine: String?) -> some View {
        let spaces = controller.layout.spaces.filter { $0.machine == machine }
        let index = spaces.firstIndex { $0.id == space } ?? 0
        let previous = spaces.prefix(index).last
        let next = spaces.dropFirst(index + 1).first
        return Group {
            Button("Rename") { model.renaming = .space(space) }
            Button("Move Up") { if let previous { moveSpace(space, relativeTo: previous.id, after: false) } }
                .disabled(previous == nil)
            Button("Move Down") { if let next { moveSpace(space, relativeTo: next.id, after: true) } }
                .disabled(next == nil)
            Button("Close") { model.requestClose(.space(space)) }
        }
    }

    private func tabMenu(_ tab: TabID, in space: Space) -> some View {
        let index = space.tabs.firstIndex { $0.id == tab }
        return Group {
            Button("Rename") { model.renaming = .tab(tab) }
            Button("Move Up") { index.map { controller.move(tab: tab, to: $0 - 1) } }
                .disabled(index == nil || index == 0)
            Button("Move Down") { index.map { controller.move(tab: tab, to: $0 + 1) } }
                .disabled(index == nil || index == space.tabs.count - 1)
            Button("Close") { model.requestClose(.tab(tab)) }
        }
    }

    private func pinnedMenu(_ tab: TabID) -> some View {
        Group {
            Button("Rename") { model.renaming = .tab(tab) }
            Button("Unpin") { controller.setPinned(tab: tab, pinned: false) }
            Button("Close") { model.requestClose(.tab(tab)) }
        }
    }

    /// Where a dragged item lands in a list once removed from `from`, when dropped before or after the item at `target`.
    private func destination(from: Int, target: Int, after: Bool) -> Int {
        let slot = after ? target + 1 : target
        return slot > from ? slot - 1 : slot
    }

    private func moveSpace(_ dragged: SpaceID, relativeTo target: SpaceID, after: Bool) {
        let spaces = controller.layout.spaces
        guard let from = spaces.firstIndex(where: { $0.id == dragged }), let to = spaces.firstIndex(where: { $0.id == target }) else { return }
        controller.move(space: dragged, to: destination(from: from, target: to, after: after))
    }

    /// Tabs reorder within their own Space only.
    private func moveTab(_ dragged: TabID, relativeTo target: TabID, in space: Space, after: Bool) {
        guard let from = space.tabs.firstIndex(where: { $0.id == dragged }), let to = space.tabs.firstIndex(where: { $0.id == target }) else { return }
        controller.move(tab: dragged, to: destination(from: from, target: to, after: after))
    }

    /// What a drag over a Tab row of `space` at height `y` would do: reorder a Tab of the same Space; for a Pane on the same Machine, a new Tab in the gap from an outer quarter, else a split in this Tab.
    private func tabRowDrop(_ item: DragItem, tab: TabID, in space: Space, y: Double) -> RowDrop? {
        switch item {
        case .tab(let dragged):
            return dragged != tab && space.tabs.contains { $0.id == dragged } ? y < 0.5 ? .before : .after : nil
        case .pane(let pane):
            guard controller.canMove(pane: pane, to: space.id) else { return nil }
            if y < 0.25 { return .before }
            if y > 0.75 { return .after }
            // Onto the Tab whose focused Pane it is would split it with itself.
            return space.tabs.first { $0.id == tab }?.focusedTerminal == pane ? nil : .onto
        case .space:
            return nil
        }
    }

    private func dropOnTabRow(_ item: DragItem, _ drop: RowDrop, tab: TabID, in space: Space) {
        switch (item, drop) {
        case (.tab(let dragged), _):
            moveTab(dragged, relativeTo: tab, in: space, after: drop == .after)
        case (.pane(let pane), .onto):
            Task { await controller.move(pane: pane, intoTab: tab) }
        case (.pane(let pane), _):
            guard let index = space.tabs.firstIndex(where: { $0.id == tab }) else { return }
            Task { await controller.move(pane: pane, toNewTabIn: space.id, at: drop == .after ? index + 1 : index) }
        case (.space, _):
            break
        }
    }

    private func expanded(_ id: String) -> Binding<Bool> {
        Binding(
            get: { !folded.split(separator: " ").contains(Substring(id)) },
            set: { isExpanded in
                var ids = Set(folded.split(separator: " ").map(String.init))
                if isExpanded { ids.remove(id) } else { ids.insert(id) }
                folded = ids.sorted().joined(separator: " ")
            }
        )
    }

    private func machineHeader(_ machine: SidebarMachine) -> some View {
        let disconnected = machine.sections.first?.isDisconnected == true
        let title = machine.id ?? "This Mac"
        return HStack(spacing: 10) {
            Image(systemName: machine.id == nil ? "laptopcomputer" : "server.rack")
                .frame(width: 18)
                .padding(.leading, 4)
            Text(title).lineLimit(1)
            if disconnected { Image(systemName: "wifi.slash") }
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(ink.opacity(disconnected ? 0.45 : 0.76))
        .padding(.top, machine.id == nil ? 0 : 14)
        .help(disconnected ? "\(title) disconnected" : title)
        .accessibilityAddTraits(.isHeader)
    }

    private func header(_ section: SidebarSection) -> some View {
        HStack(spacing: 6) {
            Text(section.title)
                .padding(.leading, 6)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ink.opacity(0.55))
                .lineLimit(1)
            Spacer()
            if !expanded(section.id).wrappedValue, section.agentCount > 0 {
                Text("\(section.agentCount)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let space = section.space, hoveredHeader == section.id {
                Button {
                    Task { await controller.newTab(in: space) }
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help("New Tab")
            }
        }
    }

    private func rowView(_ row: SidebarRow, in section: SidebarSection, selected: Bool) -> some View {
        let pinned = section.id == "pinned"
        return rowContent(row, pinned: pinned, selected: selected)
            .contextMenu {
                if case .tab(let tab) = row.kind {
                    if pinned {
                        pinnedMenu(tab)
                    } else if let space = controller.layout.spaces.first(where: { $0.tabs.contains { $0.id == tab } }) {
                        tabMenu(tab, in: space)
                    }
                }
            }
    }

    @ViewBuilder
    private func rowContent(_ row: SidebarRow, pinned: Bool, selected: Bool) -> some View {
        let content = rowBody(row, selected: selected)
        // Only Tab rows in a Space's section reorder; Pinned and Agents rows repeat them.
        if !pinned, case .tab(let tab) = row.kind, let space = controller.layout.spaces.first(where: { $0.tabs.contains { $0.id == tab } }) {
            content
                .dragSource(.tab(tab), model: model) { Text(row.title) }
                .modifier(RowDropTarget(model: model, shown: hover("tab:\(tab.raw)")) { item, y in
                    tabRowDrop(item, tab: tab, in: space, y: y)
                } perform: { item, drop in
                    dropOnTabRow(item, drop, tab: tab, in: space)
                })
        } else {
            content
        }
    }

    private func rowBody(_ row: SidebarRow, selected: Bool) -> some View {
        HStack(spacing: 5) {
            SidebarProgramIcon(row: row)
            VStack(alignment: .leading, spacing: 1) {
                let title = Text(row.title).foregroundStyle(ink.opacity(selected ? 1 : row.kind.isNested ? 0.6 : 0.76))
                let directory = Text(row.directory.map { " " + $0 } ?? "").foregroundStyle(ink.opacity(0.48))
                let label = Text("\(title)\(directory)").font(.system(size: 13, weight: .regular)).lineLimit(1)
                ViewThatFits(in: .horizontal) {
                    label
                    label.hidden()
                        .overlay(alignment: .leading) { label.fixedSize() }
                        .mask {
                            HStack(spacing: 0) {
                                Rectangle()
                                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                    .frame(width: 18)
                            }
                        }
                }
                .help(row.title + (row.directory.map { " " + $0 } ?? ""))
                if let subtitle = row.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, Double(row.depth) * 12)
        .frame(minHeight: 24)
        .padding(.leading, 4)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded {
            // Selecting an Unsorted Terminal only highlights it; a click opens it.
            guard let terminal = row.unsortedTerminal(in: controller.sidebarSections) else { return }
            Task {
                await controller.open(terminal: terminal)
                model.sidebarHasKeys = false
            }
        })
    }
}

extension SidebarRow.Kind {
    /// A Terminal shown under a Tab or in Unsorted, in secondary style; Tabs and Agents are primary.
    var isNested: Bool {
        switch self {
        case .child, .unsorted: true
        case .tab, .agent: false
        }
    }
}

private struct SidebarRowHighlight: ViewModifier {
    let selected: Bool
    let ink: Color
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background {
                SidebarSelectionStyle()
                Group {
                    if selected {
                        Capsule().fill(ink.opacity(0.13))
                            .glassEffect(.regular, in: Capsule())
                            .overlay(Capsule().strokeBorder(ink.opacity(0.18), lineWidth: 0.5))
                            .clipShape(Capsule())
                    } else if hovering {
                        Capsule().fill(ink.opacity(0.04))
                    }
                }
                .padding(.leading, -4)
                .padding(.trailing, -8)
                .padding(.vertical, -3)
                .allowsHitTesting(false)
            }
            .onHover { hovering = $0 }
    }
}

/// Keep the list's native keyboard selection while the row draws its own glass highlight.
private struct SidebarSelectionStyle: NSViewRepresentable {
    final class Marker: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            var ancestor = superview
            while let view = ancestor {
                if let table = view as? NSTableView {
                    table.selectionHighlightStyle = .none
                    return
                }
                ancestor = view.superview
            }
        }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {}
}
