import MarttyCore
import SwiftUI

/// Renames a Space or Tab in the command palette's place: Return saves, Escape or a click elsewhere cancels.
struct RenamePanel: View {
    let model: AppModel
    let controller: WorkspaceController
    let target: AppModel.Rename
    @State private var text = ""
    @State private var initial = ""
    @State private var finished = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField(prompt, text: $text)
            .textFieldStyle(.plain)
            .font(.title3)
            .padding(10)
            .focused($focused)
            .onSubmit {
                // An unchanged name is left alone, so an unnamed Tab or Space keeps following its Terminal.
                finish(save: text != initial)
            }
            .onExitCommand { finish(save: false) }
            .frame(width: 520)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator))
            .shadow(radius: 20)
            .onAppear {
                guard let name = currentName else { return finish(save: false) }
                initial = name
                text = name
                focused = true
            }
            .onChange(of: focused) { wasFocused, isFocused in
                if wasFocused && !isFocused { finish(save: false) }
            }
    }

    private var prompt: String {
        switch target {
        case .space: "Space name"
        case .tab: "Tab name"
        }
    }

    /// The name shown in the sidebar, or nil once the Space or Tab is gone.
    private var currentName: String? {
        switch target {
        case .space(let id):
            guard let space = controller.layout.spaces.first(where: { $0.id == id }) else { return nil }
            return space.name ?? controller.sidebarSections.first { $0.space == id }?.title ?? ""
        case .tab(let id):
            guard let tab = controller.layout.spaces.lazy.flatMap(\.tabs).first(where: { $0.id == id }) else { return nil }
            return tab.name ?? controller.sidebarSections.lazy.flatMap(\.rows).first { $0.kind == .tab(id) }?.title ?? ""
        }
    }

    /// Saves or cancels once: losing focus also follows Return and Escape.
    private func finish(save: Bool) {
        guard !finished else { return }
        finished = true
        if save {
            switch target {
            case .space(let space): Task { await controller.rename(space: space, to: text) }
            case .tab(let tab): Task { await controller.rename(tab: tab, to: text) }
            }
        }
        model.renaming = nil
    }
}
