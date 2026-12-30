import MarttyCore
import SwiftUI

/// Every action, Space, Tab and unsorted Terminal by fuzzy match: arrows move, Return performs, Escape or a click elsewhere closes.
struct CommandPaletteView: View {
    let model: AppModel
    let controller: WorkspaceController
    @State private var query = ""
    @State private var selection = 0
    @FocusState private var focused: Bool

    private var items: [PaletteItem] {
        filter(paletteItems(sections: controller.sidebarSections, keys: model.config.keys), query: query)
    }

    var body: some View {
        let items = items
        VStack(spacing: 0) {
            TextField("Search actions, Spaces and Tabs", text: $query)
                .textFieldStyle(.plain)
                .font(.title3)
                .padding(10)
                .focused($focused)
                .onSubmit { perform(items) }
                .onExitCommand { model.paletteOpen = false }
                .onKeyPress(.downArrow) { move(1, count: items.count) }
                .onKeyPress(.upArrow) { move(-1, count: items.count) }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            HStack {
                                Text(item.title).lineLimit(1).layoutPriority(1)
                                Spacer()
                                if let detail = item.detail {
                                    Text(detail).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(index == selection ? AnyShapeStyle(.selection) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                            .onTapGesture { model.perform(item) }
                        }
                    }
                    .padding(4)
                }
                .onChange(of: selection) { _, index in
                    if items.indices.contains(index) { proxy.scrollTo(items[index].id) }
                }
                .onChange(of: query) {
                    selection = 0
                    if let first = items.first { proxy.scrollTo(first.id, anchor: .top) }
                }
                // Sidebar changes (titles, closed Spaces) can shorten the results without a new query.
                .onChange(of: items.map(\.id)) { _, ids in
                    selection = min(selection, max(ids.count - 1, 0))
                }
            }
            .frame(maxHeight: 320)
        }
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator))
        .shadow(radius: 20)
        .task {
            // A mouse action can finish changing the window's first responder after onAppear.
            await Task.yield()
            if !Task.isCancelled { focused = true }
        }
        .onChange(of: focused) { _, isFocused in
            if !isFocused { model.paletteOpen = false }
        }
    }

    private func move(_ step: Int, count: Int) -> KeyPress.Result {
        guard count > 0 else { return .handled }
        selection = (selection + step + count) % count
        return .handled
    }

    private func perform(_ items: [PaletteItem]) {
        guard items.indices.contains(selection) else { return }
        model.perform(items[selection])
    }
}
