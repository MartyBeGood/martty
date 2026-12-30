import MarttyCore
import SwiftUI

/// One Terminal's surface. When its Tab has several Panes it shows a title strip, which drags the Pane, and a focus border; after repeated attach failures, a Reattach overlay.
struct PaneView: View {
    let address: String
    let isFocused: Bool
    let showsFocus: Bool
    let model: AppModel
    let controller: WorkspaceController
    let cache: SurfaceCache

    var body: some View {
        VStack(spacing: 0) {
            if showsFocus {
                let title = terminalTitle(address, controller: controller)
                // Dragging the strip moves the Pane.
                TitleStrip(title: title)
                    .contentShape(Rectangle())
                    .dragSource(.pane(address), title: title, model: model)
            }
            TerminalSurface(view: cache.surface(for: address), wantsFocus: isFocused && !model.sidebarHasKeys)
        }
        .overlay {
            ConcentricRectangle()
                .stroke(Color.accentColor, lineWidth: 1)
                .padding(0.5)
                .opacity(isFocused && showsFocus ? 1 : 0)
                .allowsHitTesting(false)
        }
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

/// A Child shown in place of its Tab: a strip with the way back to the Tab, the Child's title, Keep as Tab and Close, above its surface.
struct ViewedChildView: View {
    let child: String
    let model: AppModel
    let controller: WorkspaceController
    let cache: SurfaceCache

    var body: some View {
        let parentTab = placedAncestorTab(of: child, layout: controller.layout, store: controller.store)
        let tabTitle = controller.sidebarSections.lazy.flatMap(\.rows).first { $0.kind == parentTab.map { .tab($0) } }?.title ?? ""
        VStack(spacing: 0) {
            TitleStrip(title: terminalTitle(child, controller: controller)) {
                Button("‹ \(tabTitle)") { parentTab.map(controller.focus(tab:)) }
            } trailing: {
                Button { Task { await controller.keepAsTab(child: child) } } label: { Image(systemName: "square.on.square") }
                    .help("Keep as Tab")
                    .accessibilityLabel("Keep as Tab")
                Button { model.requestClose(.terminal(child)) } label: { Image(systemName: "xmark") }
                    .help("Close")
                    .accessibilityLabel("Close")
            }
            PaneView(address: child, isFocused: true, showsFocus: false, model: model, controller: controller, cache: cache)
        }
    }
}

/// The short strip at the top of a Pane: the Terminal's title centred, with optional controls at either end.
struct TitleStrip<Leading: View, Trailing: View>: View {
    let title: String
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        // Equal flexible ends keep the title centred.
        HStack(spacing: 8) {
            HStack(spacing: 8) { leading }
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(title)
                .lineLimit(1)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) { trailing }
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .buttonStyle(.borderless)
        .font(.caption)
        .padding(.horizontal, 6)
        .frame(height: 18)
        .overlay(alignment: .bottom) { Divider() }
    }
}

extension TitleStrip where Leading == EmptyView, Trailing == EmptyView {
    init(title: String) {
        self.init(title: title, leading: { EmptyView() }, trailing: { EmptyView() })
    }
}

/// A Terminal's title as its sidebar row shows it.
@MainActor
private func terminalTitle(_ address: String, controller: WorkspaceController) -> String {
    controller.store.terminals[address].map(Naming.terminalRowTitle) ?? address
}
