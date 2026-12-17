import HerdingCore
import SwiftUI

/// One Terminal's surface, with a focus border when its Tab has several Panes and a Reattach overlay after repeated attach failures.
struct PaneView: View {
    let address: String
    let isFocused: Bool
    let showsFocus: Bool
    let controller: WorkspaceController
    let cache: SurfaceCache

    var body: some View {
        TerminalSurface(view: cache.surface(for: address), wantsFocus: isFocused)
            .overlay {
                Rectangle()
                    .stroke(Color.accentColor, lineWidth: 1)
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
