import AppKit
import SwiftUI

/// The sidebar material behind the sidebar and the titlebar strip, so both read as one colour.
struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// A standard titlebar's height. The window hides its titlebar (its toolbar would left-align the title and paint over the material), so content starts at the top and leaves this much room for the traffic lights and the title.
@MainActor let titlebarHeight = NSWindow.frameRect(forContentRect: .zero, styleMask: .titled).height

/// The window title, centred over the whole width in the titlebar strip.
struct CentredTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(Font(NSFont.titleBarFont(ofSize: 0)))
            .lineLimit(1)
            .padding(.horizontal, 80)
            .frame(maxWidth: .infinity)
            .frame(height: titlebarHeight)
            .allowsHitTesting(false)
    }
}
