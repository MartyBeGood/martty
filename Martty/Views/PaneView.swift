import MarttyCore
import SwiftUI

/// One Pane of a Tab: its title bar above its Terminal's surface. When the Tab has several Panes, dragging the title moves the Pane and the focused one has a border.
struct PaneView: View {
    let address: String
    let isFocused: Bool
    let hasSiblings: Bool
    let leadingInset: CGFloat
    let model: AppModel
    let controller: WorkspaceController
    let cache: SurfaceCache

    var body: some View {
        VStack(spacing: 0) {
            PaneTitleBar(
                title: terminalTitle(address, controller: controller), isFocused: isFocused,
                draggedPane: hasSiblings ? address : nil, leadingInset: leadingInset, model: model
            ) {
                EmptyView()
            } trailing: {
                splitButton(.splitRight, icon: "rectangle.split.2x1")
                splitButton(.splitDown, icon: "rectangle.split.1x2")
                TitleBarButton(Action.closePane.title, icon: "xmark", shortcut: model.config.keys[.closePane]) { model.requestClose(.terminal(address)) }
            }
            PaneSurface(address: address, isFocused: isFocused, model: model, controller: controller, cache: cache)
        }
        .overlay {
            ConcentricRectangle()
                .stroke(Color.accentColor, lineWidth: 1)
                .padding(0.5)
                .opacity(isFocused && hasSiblings ? 1 : 0)
                .allowsHitTesting(false)
        }
    }

    private func splitButton(_ action: Action, icon: String) -> some View {
        TitleBarButton(action.title, icon: icon, shortcut: model.config.keys[action]) {
            // Splitting acts on the focused Pane.
            controller.focus(terminal: address)
            model.trigger(action)
        }
    }
}

/// A Terminal's surface; after repeated attach failures, a Reattach overlay.
private struct PaneSurface: View {
    let address: String
    let isFocused: Bool
    let model: AppModel
    let controller: WorkspaceController
    let cache: SurfaceCache

    var body: some View {
        TerminalSurface(view: cache.surface(for: address), wantsFocus: isFocused && !model.sidebarHasKeys)
            .overlay {
                if controller.attachFailed.contains(address) {
                    VStack(spacing: 8) {
                        Text("Disconnected").font(.headline)
                        Button("Reattach") { controller.retryAttach(terminal: address) }
                    }
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                }
            }
    }
}

/// A Child shown in place of its Tab: a title bar with the way back to the Tab, the Child's title, Keep as Tab and Close, above its surface.
struct ViewedChildView: View {
    let child: String
    let leadingInset: CGFloat
    let model: AppModel
    let controller: WorkspaceController
    let cache: SurfaceCache

    var body: some View {
        let parentTab = placedAncestorTab(of: child, layout: controller.layout, store: controller.store)
        let tabTitle = controller.sidebarSections.lazy.flatMap(\.rows).first { $0.kind == parentTab.map { .tab($0) } }?.title ?? ""
        VStack(spacing: 0) {
            PaneTitleBar(title: terminalTitle(child, controller: controller), isFocused: true, draggedPane: nil, leadingInset: leadingInset, model: model) {
                Button("‹ \(tabTitle)") { parentTab.map(controller.focus(tab:)) }
                    .buttonStyle(.borderless)
                    .lineLimit(1)
                    .padding(.leading, 10)
            } trailing: {
                TitleBarButton("Keep as Tab", icon: "square.on.square") { Task { await controller.keepAsTab(child: child) } }
                TitleBarButton("Close", icon: "xmark", shortcut: model.config.keys[.closePane]) { model.requestClose(.terminal(child)) }
            }
            PaneSurface(address: child, isFocused: true, model: model, controller: controller, cache: cache)
        }
    }
}

/// The bar at the top of a Pane: the Terminal's title between optional controls. Its empty space drags the window.
private struct PaneTitleBar<Leading: View, Trailing: View>: View {
    let title: String
    let isFocused: Bool
    /// The Pane that dragging the title moves; nil leaves the title to the window drag.
    let draggedPane: String?
    let leadingInset: CGFloat
    let model: AppModel
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing
    @State private var hoveringTitle = false

    var body: some View {
        HStack(spacing: 0) {
            leading
            titleLabel
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .clipped()
            trailing
        }
        .padding(.trailing, 6)
        // In a Pane too narrow for the buttons, the last ones stay and nothing reaches into the next Pane.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
        .clipped()
        .contentShape(Rectangle())
        .padding(.leading, leadingInset)
        .frame(height: TitleBar.height)
        .dragsWindow()
        .overlay(alignment: .bottom) { Divider() }
        .disabled(model.paletteOpen || model.renaming != nil)
    }

    @ViewBuilder
    private var titleLabel: some View {
        if let draggedPane {
            label(showMoveIcon: hoveringTitle)
                .background {
                    if hoveringTitle {
                        Capsule().fill(.primary.opacity(0.09)).padding(.horizontal, 3)
                    }
                }
                .frame(height: TitleBar.height)
                .keepsWindowStill()
                .contentShape(Rectangle())
                .onHover { hoveringTitle = $0 }
                .dragSource(.pane(draggedPane), model: model) {
                    label(showMoveIcon: false)
                        .fixedSize()
                        .background(.regularMaterial, in: Capsule())
                }
        } else {
            label(showMoveIcon: false).allowsHitTesting(false)
        }
    }

    private func label(showMoveIcon: Bool) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: showMoveIcon ? "arrow.up.and.down.and.arrow.left.and.right" : "terminal")
                .frame(width: 16)
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(isFocused ? .primary : .secondary)
        .lineLimit(1)
        .truncationMode(.middle)
        .padding(.horizontal, 10)
        .frame(height: 22)
    }
}

/// A Terminal's title as its sidebar row shows it.
@MainActor
func terminalTitle(_ address: String, controller: WorkspaceController) -> String {
    controller.store.terminals[address].map(Naming.terminalRowTitle) ?? address
}
