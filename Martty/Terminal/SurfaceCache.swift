import AppKit
import MarttyCore

/// One surface per shown Terminal, each running `hc attach`. Only the focused Space's Panes and the viewed Child keep theirs.
@MainActor
final class SurfaceCache {
    private let runtime: GhosttyRuntime
    private let hcPath: URL
    private weak var controller: WorkspaceController?
    private let isAppShortcut: (NSEvent) -> Bool
    private var surfaces: [String: TerminalSurfaceView] = [:]

    init(runtime: GhosttyRuntime, hcPath: URL, controller: WorkspaceController, isAppShortcut: @escaping (NSEvent) -> Bool) {
        self.runtime = runtime
        self.hcPath = hcPath
        self.controller = controller
        self.isAppShortcut = isAppShortcut
    }

    func surface(for address: String) -> TerminalSurfaceView {
        if let surface = surfaces[address] { return surface }
        let surface = runtime.makeSurface(command: command(address), workingDirectory: nil)
        surface.onChildExited = { [weak controller] _ in controller?.paneExited(terminal: address) }
        surface.onCommandFinished = { [weak controller] in controller?.commandFinished(terminal: address) }
        surface.onFocus = { [weak controller] in controller?.focus(terminal: address) }
        surface.isAppShortcut = isAppShortcut
        surfaces[address] = surface
        return surface
    }

    /// Frees every surface whose Terminal is not in `addresses`.
    func retain(only addresses: Set<String>) {
        for address in surfaces.keys where !addresses.contains(address) {
            surfaces.removeValue(forKey: address)?.free()
        }
    }

    /// Runs `hc attach` again in the Terminal's surface, if it has one.
    func restart(_ address: String) {
        surfaces[address]?.restart()
    }

    private func command(_ address: String) -> String {
        // The path was checked at launch, so this can't throw.
        try! AttachCommand.make(hcPath: hcPath, address: address)
    }
}
