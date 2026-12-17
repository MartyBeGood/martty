import HerdingCore
import SwiftUI

/// The focused Space's Tabs.
struct TabBarView: View {
    @Bindable var model: AppModel
    let controller: WorkspaceController
    let space: Space

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(space.tabs.enumerated()), id: \.element.id) { index, tab in
                let selected = tab.id == space.focusedTab
                Group {
                    if model.renaming == .tab(tab.id) {
                        RenameField(initial: tab.name ?? Naming.tabName(tab, position: index + 1, terminals: controller.store.terminals)) { name in
                            Task { await controller.rename(tab: tab.id, to: name) }
                            model.renaming = nil
                        } cancel: {
                            model.renaming = nil
                        }
                        .frame(width: 160)
                    } else {
                        Text(Naming.tabName(tab, position: index + 1, terminals: controller.store.terminals))
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(selected ? AnyShapeStyle(.selection) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                            .onTapGesture { controller.focus(tab: tab.id) }
                    }
                }
            }
            Button {
                Task { await controller.newTab(in: space.id) }
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(.borderless)
            .help("New Tab")
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }
}
