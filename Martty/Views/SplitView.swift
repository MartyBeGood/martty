import MarttyCore
import SwiftUI

/// A Tab's split tree; dragging a divider sets that split's ratio.
struct SplitView: View {
    let node: SplitNode
    let path: [SplitStep]
    let tab: MarttyCore.Tab
    /// Kept free for the window controls in the title bar of the top left Pane.
    let leadingInset: CGFloat
    let model: AppModel
    let controller: WorkspaceController
    let cache: SurfaceCache
    /// The ratio when a divider drag began.
    @State private var dragStartRatio: Double?

    var body: some View {
        switch node {
        case .pane(let terminal):
            PaneView(
                address: terminal, isFocused: tab.focusedTerminal == terminal, hasSiblings: tab.root.terminals.count > 1, leadingInset: leadingInset,
                model: model, controller: controller, cache: cache
            )
            .overlay {
                // Only while a Pane of this Tab is dragged: the surface's NSView would take the drag, and the overlay would take its clicks.
                if case .pane(let dragged) = model.dragging, tab.root.terminals.contains(dragged) {
                    PaneDropOverlay(target: terminal, dragged: dragged, model: model, controller: controller)
                }
            }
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
        AnyView(SplitView(node: node, path: path + [step], tab: tab, leadingInset: step == .first ? leadingInset : 0, model: model, controller: controller, cache: cache))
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

/// Takes a Pane of the same Tab dropped on `target`: an outer quarter splits `target` on that side, the centre swaps the two. Highlights the half the dragged Pane will take, or all of `target` for a swap.
private struct PaneDropOverlay: View {
    let target: String
    let dragged: String
    let model: AppModel
    let controller: WorkspaceController
    @State private var size = CGSize.zero
    @State private var shown: Zone?

    enum Zone: Equatable {
        case edge(DropEdge)
        case centre
    }

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .overlay(alignment: alignment) {
                if let shown {
                    Rectangle()
                        .fill(Color.accentColor.opacity(0.3))
                        .frame(
                            width: shown == .edge(.left) || shown == .edge(.right) ? size.width / 2 : nil,
                            height: shown == .edge(.top) || shown == .edge(.bottom) ? size.height / 2 : nil
                        )
                }
            }
            .onDrop(of: [.json], delegate: DragDropTarget(model: model, shown: $shown, mark: { _, location in
                dragged != target ? zone(location) : nil
            }, perform: { _, zone in
                switch zone {
                case .edge(let edge): Task { await controller.move(pane: dragged, onto: target, edge: edge) }
                case .centre: controller.swap(pane: dragged, with: target)
                }
            }))
    }

    private var alignment: Alignment {
        switch shown {
        case .edge(.left): .leading
        case .edge(.right): .trailing
        case .edge(.top): .top
        case .edge(.bottom): .bottom
        default: .center
        }
    }

    /// The nearest side when `location` lies in its outer quarter, else the centre.
    private func zone(_ location: CGPoint) -> Zone? {
        guard size.width > 0, size.height > 0 else { return nil }
        let x = location.x / size.width
        let y = location.y / size.height
        let (edge, distance) = [(DropEdge.left, x), (.right, 1 - x), (.top, y), (.bottom, 1 - y)].min { $0.1 < $1.1 }!
        return distance < 0.25 ? .edge(edge) : .centre
    }
}
