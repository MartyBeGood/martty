import MarttyCore
import SwiftUI

/// A Tab's split tree; dragging a divider sets that split's ratio.
struct SplitView: View {
    let node: SplitNode
    let path: [SplitStep]
    let tab: MarttyCore.Tab
    let controller: WorkspaceController
    let cache: SurfaceCache
    /// The ratio when a divider drag began.
    @State private var dragStartRatio: Double?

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
                    divider(axis, ratio: ratio, total: total)
                    child(second, .second)
                }
            }
        }
    }

    private func child(_ node: SplitNode, _ step: SplitStep) -> AnyView {
        AnyView(SplitView(node: node, path: path + [step], tab: tab, controller: controller, cache: cache))
    }

    private func divider(_ axis: MarttyCore.Axis, ratio: Double, total: Double) -> some View {
        Rectangle()
            .fill(.separator)
            .frame(width: axis == .horizontal ? 1 : nil, height: axis == .vertical ? 1 : nil)
            .overlay {
                ResizeHandle(axis: axis) { moved in
                    guard total > 1 else { return }
                    let start = dragStartRatio ?? ratio
                    dragStartRatio = start
                    controller.setRatio(tab: tab.id, path: path, ratio: start + moved / (total - 1))
                } onEnd: {
                    dragStartRatio = nil
                }
                .frame(width: axis == .horizontal ? 12 : nil, height: axis == .vertical ? 12 : nil)
            }
            // Drawn above both sides, so the whole grab area takes the drag.
            .zIndex(1)
    }
}
