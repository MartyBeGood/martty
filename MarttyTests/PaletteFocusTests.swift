import MarttyCore
import SwiftUI
import Testing
@testable import Martty

@MainActor
struct PaletteFocusTests {
    private static let runtime = Result { try GhosttyRuntime(configFiles: []) }

    private struct Host: View {
        let surface: TerminalSurfaceView
        let model: AppModel
        let controller: WorkspaceController

        var body: some View {
            TerminalSurface(view: surface, wantsFocus: true)
                .overlay(alignment: .topLeading) {
                    Button("Open") { model.paletteOpen = true }
                        .keyboardShortcut("k", modifiers: .command)
                        .disabled(model.paletteOpen)
                        .frame(width: 100, height: 40)
                }
                .overlay {
                    if model.paletteOpen {
                        CommandPaletteView(model: model, controller: controller)
                    }
                }
        }
    }

    @Test func searchAcceptsTypingAfterMouseOpenAndKeyboardReopen() async throws {
        let model = AppModel()
        let controller = WorkspaceController(session: HcSession(hcPath: URL(filePath: "/usr/bin/false")), config: .defaults, home: "/", isRepoRoot: { _ in false })
        let surface = try Self.runtime.get().makeSurface(command: "/bin/sleep 30", workingDirectory: nil)
        let view = Host(surface: surface, model: model, controller: controller)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.setContentSize(NSSize(width: 900, height: 600))
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); surface.free() }
        try await Task.sleep(for: .milliseconds(200))

        func mouse(_ type: NSEvent.EventType, _ location: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        func key(_ character: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code)!
        }
        func checkSearch() async throws {
            try await Task.sleep(for: .milliseconds(150))
            try #require(model.paletteOpen)
            window.sendEvent(key("s", 1))
            try await Task.sleep(for: .milliseconds(50))
            #expect((window.firstResponder as? NSTextView)?.string == "s")
        }

        let button = NSPoint(x: 50, y: 580)
        window.sendEvent(mouse(.leftMouseDown, button))
        window.sendEvent(mouse(.leftMouseUp, button))
        try await checkSearch()
        let terminal = NSPoint(x: 40, y: 40)
        surface.mouseDown(with: mouse(.leftMouseDown, terminal))
        surface.mouseUp(with: mouse(.leftMouseUp, terminal))
        try await Task.sleep(for: .milliseconds(100))
        try #require(!model.paletteOpen)
        #expect(window.firstResponder === surface)
        try #require(window.performKeyEquivalent(with: key("k", 40, .command)))
        try await checkSearch()
    }
}
