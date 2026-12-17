import SwiftUI

/// Shows an existing surface view in SwiftUI; the owner creates, restarts and frees it.
struct TerminalSurface: NSViewRepresentable {
    let view: TerminalSurfaceView

    func makeNSView(context: Context) -> TerminalSurfaceView { view }

    func updateNSView(_ nsView: TerminalSurfaceView, context: Context) {}
}
