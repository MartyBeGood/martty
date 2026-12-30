import MarttyCore
import SwiftUI

extension View {
    /// Each native column supplies its own top safe area. Replace it with the single row shared across the window.
    func belowWorkspaceTitleBar() -> some View {
        padding(.top, WorkspaceTitleBar.height)
            .ignoresSafeArea(.container, edges: .top)
    }
}

struct WorkspaceTitleBar: View {
    fileprivate static let height: CGFloat = 32
    private let windowControlsWidth: CGFloat = 80
    private let buttonWidth: CGFloat = 30

    let model: AppModel
    let controller: WorkspaceController
    let sidebarWidth: CGFloat
    let paneVisible: Bool

    var body: some View {
        let collapsed = model.columnVisibility == .detailOnly
        let title = controller.visibleTerminal.map { terminalTitle($0, controller: controller) } ?? "Martty"
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                button(.toggleSidebar, "sidebar.left", label: collapsed ? "Show Sidebar" : "Hide Sidebar")
                Spacer(minLength: 0)
                if !collapsed {
                    button(.newTab, "plus")
                }
            }
            .padding(.leading, windowControlsWidth)
            .padding(.trailing, 4)
            .frame(width: collapsed ? windowControlsWidth + buttonWidth + 4 : sidebarWidth, alignment: .leading)
            .clipped()

            // Leave all four actions reachable even with a wide sidebar in a narrow window.
            GeometryReader { space in
                if space.size.width >= 70 {
                    Label(title, systemImage: "terminal")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
            }
            Group {
                button(.splitRight, "rectangle.split.2x1")
                button(.splitDown, "rectangle.split.1x2")
            }
            .disabled(!paneVisible || controller.viewedChild != nil)
            button(.closePane, "xmark")
                .disabled(!paneVisible)
            button(.toggleChanges, "sidebar.right", label: "Changes")
        }
        .padding(.trailing, 6)
        .frame(height: Self.height)
        .font(.system(size: 13, weight: .medium))
        .buttonStyle(.borderless)
        .background(Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()))
    }

    private func button(_ action: Action, _ icon: String, label: String? = nil) -> some View {
        let name = label ?? action.title
        let shortcut = model.config.keys[action].map { " (\($0.display))" } ?? ""
        return Button {
            model.trigger(action)
        } label: {
            Image(systemName: icon)
                .frame(minWidth: 24, maxWidth: buttonWidth)
                .frame(height: 28)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(name)
        .help(name + shortcut)
    }
}
