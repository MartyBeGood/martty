import HerdingCore
import SwiftUI

struct SidebarView: View {
    @Bindable var model: AppModel
    let controller: WorkspaceController
    /// Folded section ids, separated by spaces.
    @SceneStorage("foldedSections") private var folded = ""

    var body: some View {
        // A plain scroll view, not a sidebar List: a List draws its own background, and the window's one material must show here and in the titlebar strip alike.
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                // Groups (Pinned, Agents) repeat rows of the sections; a Tab is renamed in its Space's section.
                ForEach(controller.sidebarGroups) { group in
                    sectionView(group, renamable: false)
                }
                ForEach(controller.sidebarSections) { section in
                    sectionView(section, renamable: true)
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

    private func sectionView(_ section: SidebarSection, renamable: Bool) -> some View {
        DisclosureGroup(isExpanded: expanded(section.id)) {
            ForEach(section.rows) { row in
                rowView(row, renamable: renamable)
            }
        } label: {
            header(section)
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

    @ViewBuilder
    private func rowView(_ row: SidebarRow, renamable: Bool) -> some View {
        HStack(spacing: 6) {
            if renamable, case .tab(let tab) = row.kind, model.renaming == .tab(tab) {
                RenameField(initial: tabName(tab) ?? row.title) { name in
                    Task { await controller.rename(tab: tab, to: name) }
                    model.renaming = nil
                } cancel: {
                    model.renaming = nil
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
            case .child(let terminal, _), .unsorted(let terminal), .agent(let terminal): Task { await controller.open(terminal: terminal) }
            }
        }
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
