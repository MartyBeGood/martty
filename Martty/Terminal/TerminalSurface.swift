import SwiftUI
import WebKit

extension NSWindow {
    var hasTextOrReviewFocus: Bool {
        var responder = firstResponder
        while let current = responder, current !== self {
            if current is NSTextView || current is WKWebView { return true }
            responder = current.nextResponder
        }
        return false
    }
}

/// Shows an existing surface view in SwiftUI; the owner creates, restarts and frees it. With `wantsFocus` it takes keyboard focus, unless a text field is being edited.
struct TerminalSurface: NSViewRepresentable {
    let view: TerminalSurfaceView
    let wantsFocus: Bool

    func makeNSView(context: Context) -> TerminalSurfaceView { view }

    func updateNSView(_ nsView: TerminalSurfaceView, context: Context) {
        guard wantsFocus else { return }
        // After this update the view is in its window.
        DispatchQueue.main.async {
            guard let window = nsView.window, window.firstResponder !== nsView, !window.hasTextOrReviewFocus else { return }
            window.makeFirstResponder(nsView)
        }
    }
}
