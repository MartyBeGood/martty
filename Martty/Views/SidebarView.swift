import MarttyCore
import SwiftUI

/// What a sidebar drag carries: the id of the Space or Tab being reordered.
private enum SidebarDrag: Codable, Transferable {
    case space(SpaceID)
    case tab(TabID)

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}

/// Accepts a `SidebarDrag`, telling whether it landed in the lower half of the view.
private struct ReorderDrop: ViewModifier {
    /// Returns whether it made a move.
    let drop: (SidebarDrag, _ after: Bool) -> Bool
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .dropDestination(for: SidebarDrag.self) { items, location in
                guard let item = items.first else { return false }
                return drop(item, location.y > height / 2)
            }
    }
}

struct SidebarView: View {
    @Bindable var model: AppModel
    let controller: WorkspaceController
    /// Folded section ids, separated by spaces.
    @SceneStorage("foldedSections") private var folded = ""
    /// The Pinned row whose Tab is being renamed; its Space section's row stays plain meanwhile.
    @State private var renamingPinned: TabID?

    var body: some View {
        // A plain scroll view, not a sidebar List: a List draws its own background, and the window's one material must show here and in the titlebar strip alike.
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                // Groups (Pinned, Agents) repeat rows of the sections; a Tab is renamed in its Space's section.
                ForEach(controller.sidebarGroups) { group in
                    sectionView(group)
                }
                ForEach(controller.sidebarSections) { section in
                    sectionView(section)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .padding(.top, titlebarHeight)
        .safeAreaInset(edge: .bottom) {
            Menu {
                Button("This Mac") { Task { await controller.newSpace(on: nil) } }
                ForEach(controller.machines, id: \.name) { machine in
                    Button(machine.name) { Task { await controller.newSpace(on: machine.name) } }
                        .disabled(machine.state != "connected")
                }
            } label: {
                Label("New Space", systemImage: "plus")
            }
            .menuStyle(.borderlessButton)
            .padding(8)
        }
    }

    private func sectionView(_ section: SidebarSection) -> some View {
        DisclosureGroup(isExpanded: expanded(section.id)) {
            ForEach(section.rows) { row in
                rowView(row, in: section)
            }
        } label: {
            if let space = section.space {
                header(section)
                    .contentShape(Rectangle())
                    .contextMenu { spaceMenu(space) }
                    .draggable(SidebarDrag.space(space)) { Text(section.title) }
                    .modifier(ReorderDrop { item, after in
                        guard case .space(let dragged) = item else { return false }
                        return moveSpace(dragged, relativeTo: space, after: after)
                    })
            } else {
                header(section)
            }
        }
    }

    private func spaceMenu(_ space: SpaceID) -> some View {
        let index = controller.layout.spaces.firstIndex { $0.id == space }
        return Group {
            Button("Rename") {
                renamingPinned = nil
                model.renaming = .space(space)
            }
            Button("Move Up") { index.map { controller.move(space: space, to: $0 - 1) } }
                .disabled(index == nil || index == 0)
            Button("Move Down") { index.map { controller.move(space: space, to: $0 + 1) } }
                .disabled(index == nil || index == controller.layout.spaces.count - 1)
            Button("Close") { model.requestClose(.space(space)) }
        }
    }

    private func tabMenu(_ tab: TabID, in space: Space) -> some View {
        let index = space.tabs.firstIndex { $0.id == tab }
        return Group {
            Button("Rename") {
                renamingPinned = nil
                model.renaming = .tab(tab)
            }
            Button("Move Up") { index.map { controller.move(tab: tab, to: $0 - 1) } }
                .disabled(index == nil || index == 0)
            Button("Move Down") { index.map { controller.move(tab: tab, to: $0 + 1) } }
                .disabled(index == nil || index == space.tabs.count - 1)
            Button("Close") { model.requestClose(.tab(tab)) }
        }
    }

    private func pinnedMenu(_ tab: TabID) -> some View {
        Group {
            Button("Rename") {
                renamingPinned = tab
                model.renaming = .tab(tab)
            }
            Button("Unpin") { controller.setPinned(tab: tab, pinned: false) }
            Button("Close") { model.requestClose(.tab(tab)) }
        }
    }

    /// Where a dragged item lands in a list once removed from `from`, when dropped before or after the item at `target`.
    private func destination(from: Int, target: Int, after: Bool) -> Int {
        let slot = after ? target + 1 : target
        return slot > from ? slot - 1 : slot
    }

    private func moveSpace(_ dragged: SpaceID, relativeTo target: SpaceID, after: Bool) -> Bool {
        let spaces = controller.layout.spaces
        guard let from = spaces.firstIndex(where: { $0.id == dragged }), let to = spaces.firstIndex(where: { $0.id == target }) else { return false }
        controller.move(space: dragged, to: destination(from: from, target: to, after: after))
        return true
    }

    /// Tabs reorder within their own Space only; a Tab dropped on another Space's row is ignored.
    private func moveTab(_ dragged: TabID, relativeTo target: TabID, after: Bool) -> Bool {
        guard let space = controller.layout.spaces.first(where: { $0.tabs.contains { $0.id == target } }),
              let from = space.tabs.firstIndex(where: { $0.id == dragged }), let to = space.tabs.firstIndex(where: { $0.id == target })
        else { return false }
        controller.move(tab: dragged, to: destination(from: from, target: to, after: after))
        return true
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

    @ViewBuilder
    private func header(_ section: SidebarSection) -> some View {
        HStack(spacing: 6) {
            if let space = section.space, model.renaming == .space(space) {
                RenameField(initial: controller.layout.spaces.first { $0.id == space }?.name ?? section.title) { name in
                    Task { await controller.rename(space: space, to: name) }
                    model.renaming = nil
                } cancel: {
                    model.renaming = nil
                }
            } else {
                Text(section.title)
                    .fontWeight(.semibold)
                    .lineLimit(1)
            }
            if let machine = section.machine {
                Text(machine)
                    .font(.caption)
                    .padding(.horizontal, 5)
                    .background(.quaternary, in: Capsule())
                    .opacity(section.isDisconnected ? 0.4 : 1)
                    .help(section.isDisconnected ? "disconnected" : machine)
            }
            Spacer()
            if !expanded(section.id).wrappedValue, section.agentCount > 0 {
                Text("\(section.agentCount)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let space = section.space {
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

    private func rowView(_ row: SidebarRow, in section: SidebarSection) -> some View {
        let pinned = section.id == "pinned"
        let renamingHere: TabID? = if case .tab(let tab) = row.kind, model.renaming == .tab(tab), section.space != nil || pinned,
                                      pinned == (renamingPinned == tab) { tab } else { nil }
        return rowContent(row, renamingHere: renamingHere, pinned: pinned)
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
    private func rowContent(_ row: SidebarRow, renamingHere: TabID?, pinned: Bool) -> some View {
        let content = rowBody(row, renamingHere: renamingHere)
        // Only Tab rows in a Space's section reorder; Pinned and Agents rows repeat them.
        if !pinned, case .tab(let tab) = row.kind {
            content
                .draggable(SidebarDrag.tab(tab)) { Text(row.title) }
                .modifier(ReorderDrop { item, after in
                    guard case .tab(let dragged) = item else { return false }
                    return moveTab(dragged, relativeTo: tab, after: after)
                })
        } else {
            content
        }
    }

    private func rowBody(_ row: SidebarRow, renamingHere: TabID?) -> some View {
        HStack(spacing: 6) {
            if let tab = renamingHere {
                RenameField(initial: tabName(tab) ?? tabTitle(tab) ?? row.title) { name in
                    Task { await controller.rename(tab: tab, to: name) }
                    model.renaming = nil
                    renamingPinned = nil
                } cancel: {
                    model.renaming = nil
                    renamingPinned = nil
                }
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title)
                        .lineLimit(1)
                        .foregroundStyle(row.kind.isNested ? .secondary : .primary)
                    if let subtitle = row.subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            StatusGlyph(status: row.status)
                .frame(width: 14)
        }
        .padding(.leading, Double(row.depth) * 12)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(row.isFocused ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onTapGesture {
            switch row.kind {
            case .tab(let tab): controller.focus(tab: tab)
            case .child(let terminal, _): controller.view(child: terminal)
            case .agent(let terminal) where row.childTab != nil: controller.view(child: terminal)
            case .unsorted(let terminal), .agent(let terminal): Task { await controller.open(terminal: terminal) }
            }
        }
    }

    private func tabTitle(_ id: TabID) -> String? {
        controller.sidebarSections.lazy.flatMap(\.rows).first { $0.kind == .tab(id) }?.title
    }

    private func tabName(_ id: TabID) -> String? {
        controller.layout.spaces.lazy.flatMap(\.tabs).first { $0.id == id }?.name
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
