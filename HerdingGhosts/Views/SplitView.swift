import HerdingCore
import SwiftUI

/// A Tab's split tree; dragging a divider sets that split's ratio.
struct SplitView: View {
    let node: SplitNode
    let path: [SplitStep]
    let tab: HerdingCore.Tab
    let controller: WorkspaceController
    let cache: SurfaceCache

    var body: some View {
        switch node {
        case .pane(let terminal):
            PaneView(
                address: terminal, isFocused: tab.focusedTerminal == terminal, showsFocus: tab.root.terminals.count > 1,
                controller: controller, cache: cache
            )
            .id(terminal)
        case .split(let axis, let ratio, let first, let second):
            GeometryReader { geometry in
                let total = axis == .horizontal ? geometry.size.width : geometry.size.height
                let firstSize = max(total - 1, 0) * ratio
                let layout = axis == .horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    child(first, .first)
                        .frame(width: axis == .horizontal ? firstSize : nil, height: axis == .vertical ? firstSize : nil)
                    divider(axis, total: total)
                    child(second, .second)
                }
            }
            .coordinateSpace(.named(spaceName))
        }
    }

    private var spaceName: String { "split-" + path.map(\.rawValue).joined(separator: "-") }

    private func child(_ node: SplitNode, _ step: SplitStep) -> AnyView {
        AnyView(SplitView(node: node, path: path + [step], tab: tab, controller: controller, cache: cache))
    }

    private func divider(_ axis: HerdingCore.Axis, total: Double) -> some View {
        Rectangle()
            .fill(.separator)
            .frame(width: axis == .horizontal ? 1 : nil, height: axis == .vertical ? 1 : nil)
            .overlay {
                Color.clear
                    .frame(width: axis == .horizontal ? 6 : nil, height: axis == .vertical ? 6 : nil)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        inside ? (axis == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() : NSCursor.pop()
                    }
                    .gesture(DragGesture(coordinateSpace: .named(spaceName)).onChanged { value in
                        guard total > 0 else { return }
                        let position = axis == .horizontal ? value.location.x : value.location.y
                        controller.setRatio(tab: tab.id, path: path, ratio: position / total)
                    })
            }
    }
}
