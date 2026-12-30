// Runtime callbacks ported from Ghostty v1.4.0 (macos/Sources/Ghostty/Ghostty.App.swift, Ghostty.Config.swift).
// Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors. MIT License; see THIRD-PARTY-NOTICES.

import AppKit
import GhosttyKit
import os

private let log = Logger(subsystem: "local.martty", category: "ghostty")

/// The one libghostty app: its config, its runtime callbacks and the surfaces it makes.
@MainActor
final class GhosttyRuntime {
    struct InitFailed: Error {
        let step: String
    }

    private(set) var diagnostics: [String] = []
    private var app: ghostty_app_t?
    private var config: ghostty_config_t?
    private var currentScheme: ghostty_color_scheme_e?
    private var appearanceObservation: NSKeyValueObservation?

    private static var didInitGhostty = false

    init(configFiles: [URL]) throws {
        if !Self.didInitGhostty {
            guard ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS else {
                throw InitFailed(step: "ghostty_init")
            }
            Self.didInitGhostty = true
        }

        let (config, diagnostics) = try Self.loadConfig(configFiles)
        self.config = config
        self.diagnostics = diagnostics

        var runtime = Self.runtimeConfig(userdata: Unmanaged.passUnretained(self).toOpaque())
        guard let app = ghostty_app_new(&runtime, config) else {
            ghostty_config_free(config)
            throw InitFailed(step: "ghostty_app_new")
        }
        self.app = app
        ghostty_app_set_focus(app, NSApp.isActive)

        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.app.map { ghostty_app_set_focus($0, true) } }
        }
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.app.map { ghostty_app_set_focus($0, false) } }
        }
        center.addObserver(forName: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.app.map { ghostty_app_keyboard_changed($0) } }
        }
        // Initially too, before any surface exists: new surfaces take the app's scheme.
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] application, _ in
            MainActor.assumeIsolated { self?.setColorScheme(Self.colorScheme(for: application.effectiveAppearance)) }
        }
    }

    /// Light or dark, for `theme = light:X,dark:Y` and programs' color-scheme reports (mode 2031).
    static func colorScheme(for appearance: NSAppearance) -> ghostty_color_scheme_e {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT
    }

    /// hc answers programs' color queries from the display information it samples on attach.
    /// Reattach the viewers (including cached Tabs) so hc also notifies running programs that requested mode 2031.
    func setColorScheme(_ scheme: ghostty_color_scheme_e) {
        guard let app, scheme != currentScheme else { return }
        currentScheme = scheme
        ghostty_app_set_color_scheme(app, scheme)
        for view in SurfaceRegistry.liveViews {
            // Leave disconnected Panes to the controller's retry policy.
            guard let surface = view.surface, !ghostty_surface_process_exited(surface) else { continue }
            view.restart()
        }
    }

    /// libghostty asks for a soft reload when a scheme changes: the current config again, which it resolves for the new scheme. A nil token means the app (and with it every surface).
    private func softReload(surfaceToken: UInt?) {
        guard let app, let config else { return }
        guard let surfaceToken else {
            ghostty_app_update_config(app, config)
            return
        }
        guard let surface = SurfaceRegistry.liveView(for: surfaceToken)?.surface else { return }
        ghostty_surface_update_config(surface, config)
    }

    isolated deinit {
        if let app { ghostty_app_free(app) }
        if let config { ghostty_config_free(config) }
    }

    func makeSurface(command: String, workingDirectory: String?) -> TerminalSurfaceView {
        TerminalSurfaceView(app: app!, command: command, workingDirectory: workingDirectory)
    }

    /// Loads the files again and applies them to the app and every surface; diagnostics are replaced.
    func reload(configFiles: [URL]) {
        guard let app else { return }
        do {
            let (newConfig, diagnostics) = try Self.loadConfig(configFiles)
            ghostty_app_update_config(app, newConfig)
            if let config { ghostty_config_free(config) }
            config = newConfig
            self.diagnostics = diagnostics
        } catch {
            diagnostics = ["could not create a Ghostty config"]
        }
    }

    /// Only the given files, in order: never Ghostty's default files or CLI arguments.
    private static func loadConfig(_ files: [URL]) throws -> (ghostty_config_t, [String]) {
        guard let config = ghostty_config_new() else { throw InitFailed(step: "ghostty_config_new") }
        for file in files {
            ghostty_config_load_file(config, file.path)
        }
        ghostty_config_finalize(config)
        let diagnostics = (0..<ghostty_config_diagnostics_count(config)).map { index in
            String(cString: ghostty_config_get_diagnostic(config, index).message)
        }
        return (config, diagnostics)
    }

    private func tick() {
        if let app { ghostty_app_tick(app) }
    }

    /// Built outside the main actor: closures written in a main-actor context would be inferred main-actor isolated, and Swift would trap when Ghostty calls them from its renderer or IO threads.
    nonisolated private static func runtimeConfig(userdata: UnsafeMutableRawPointer) -> ghostty_runtime_config_s {
        ghostty_runtime_config_s(
            userdata: userdata,
            supports_selection_clipboard: false,
            wakeup_cb: { userdata in GhosttyRuntime.wakeup(userdata) },
            action_cb: { app, target, action in GhosttyRuntime.action(app: app, target: target, action: action) },
            read_clipboard_cb: { userdata, location, state, mimes, mimesLen, list in
                GhosttyRuntime.readClipboard(userdata, location: location, state: state, mimes: mimes, mimesLen: mimesLen, list: list)
            },
            confirm_read_clipboard_cb: { userdata, confirm, state, request in
                GhosttyRuntime.confirmReadClipboard(userdata, confirm: confirm, state: state, request: request)
            },
            write_clipboard_cb: { userdata, location, content, len, confirm in
                GhosttyRuntime.writeClipboard(userdata, location: location, content: content, len: len, confirm: confirm)
            },
            close_surface_cb: { userdata, processAlive in
                log.info("surface asked to close (process alive: \(processAlive)) token=\(UInt(bitPattern: userdata))")
            }
        )
    }

    // MARK: Callbacks
    //
    // libghostty may call these from any thread. They copy what they need and hop to the main queue; surfaces are found by token in SurfaceRegistry, so a callback for a freed or restarted surface is dropped.

    nonisolated private static func wakeup(_ userdata: UnsafeMutableRawPointer?) {
        let bits = UInt(bitPattern: userdata)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let pointer = UnsafeMutableRawPointer(bitPattern: bits) else { return }
                Unmanaged<GhosttyRuntime>.fromOpaque(pointer).takeUnretainedValue().tick()
            }
        }
    }

    nonisolated private static func action(app: ghostty_app_t?, target: ghostty_target_s, action: ghostty_action_s) -> Bool {
        if action.tag == GHOSTTY_ACTION_RELOAD_CONFIG {
            // TODO: a hard reload (the reload_config binding) is dropped; upgrade path: reload terminal.conf as the file watcher does.
            guard action.action.reload_config.soft, let app, let userdata = ghostty_app_userdata(app) else { return false }
            let runtimeBits = UInt(bitPattern: userdata)
            let surfaceToken: UInt?
            if target.tag == GHOSTTY_TARGET_SURFACE {
                guard let surface = target.target.surface else { return false }
                surfaceToken = UInt(bitPattern: ghostty_surface_userdata(surface))
            } else {
                surfaceToken = nil
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let pointer = UnsafeMutableRawPointer(bitPattern: runtimeBits) else { return }
                    Unmanaged<GhosttyRuntime>.fromOpaque(pointer).takeUnretainedValue().softReload(surfaceToken: surfaceToken)
                }
            }
            return true
        }
        guard target.tag == GHOSTTY_TARGET_SURFACE, let surface = target.target.surface else { return false }
        let token = UInt(bitPattern: ghostty_surface_userdata(surface))

        switch action.tag {
        case GHOSTTY_ACTION_SET_TITLE:
            guard let cTitle = action.action.set_title.title else { return true }
            let title = String(cString: cTitle)
            onSurface(token) { $0.titleDidChange(title) }
            return true

        case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
            // Returning true suppresses Ghostty's "Process exited" text; the owner decides what happens to the Pane.
            let exitCode = action.action.child_exited.exit_code
            onSurface(token) { $0.childDidExit(exitCode) }
            return true

        case GHOSTTY_ACTION_COMMAND_FINISHED:
            onSurface(token) { $0.commandDidFinish() }
            return true

        case GHOSTTY_ACTION_MOUSE_SHAPE:
            let shape = action.action.mouse_shape
            onSurface(token) { $0.setMouseShape(shape) }
            return true

        case GHOSTTY_ACTION_MOUSE_VISIBILITY:
            let hidden = action.action.mouse_visibility == GHOSTTY_MOUSE_HIDDEN
            DispatchQueue.main.async { NSCursor.setHiddenUntilMouseMoves(hidden) }
            return true

        case GHOSTTY_ACTION_CELL_SIZE:
            let size = NSSize(width: Double(action.action.cell_size.width), height: Double(action.action.cell_size.height))
            onSurface(token) { $0.setCellSize(backing: size) }
            return true

        case GHOSTTY_ACTION_OPEN_URL:
            let value = action.action.open_url
            guard let cURL = value.url else { return true }
            let string = String(decoding: UnsafeRawBufferPointer(start: cURL, count: Int(value.len)), as: UTF8.self)
            // Terminal output controls these URLs, so only web links are opened.
            if let url = URL(string: string), ["http", "https"].contains(url.scheme?.lowercased()) {
                DispatchQueue.main.async { NSWorkspace.shared.open(url) }
            } else {
                log.info("not opening non-web URL from terminal output")
            }
            return true

        case GHOSTTY_ACTION_RING_BELL:
            DispatchQueue.main.async { NSSound.beep() }
            return true

        default:
            return false
        }
    }

    /// Runs `body` on the main queue with the live view for `token`, or not at all.
    nonisolated private static func onSurface(_ token: UInt, _ body: @escaping @MainActor @Sendable (TerminalSurfaceView) -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let view = SurfaceRegistry.liveView(for: token) else { return }
                body(view)
            }
        }
    }

    nonisolated private static func readClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        location: ghostty_clipboard_e,
        state: UnsafeMutableRawPointer?,
        mimes: UnsafePointer<UnsafePointer<CChar>?>?,
        mimesLen: Int,
        list: Bool
    ) -> ghostty_clipboard_read_result_e {
        guard location == GHOSTTY_CLIPBOARD_STANDARD else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
        // TODO: only text/plain is served; upgrade path: port Ghostty's NSPasteboard MIME mapping (images, HTML) when a program needs it.
        var wantsText = false
        for index in 0..<mimesLen where mimes?[index].map({ String(cString: $0) }) == "text/plain" {
            wantsText = true
        }
        guard wantsText || list else { return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE }

        let token = UInt(bitPattern: userdata)
        let stateBits = UInt(bitPattern: state)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let surface = SurfaceRegistry.liveView(for: token)?.surface else { return }
                let state = UnsafeMutableRawPointer(bitPattern: stateBits)
                let text = wantsText ? NSPasteboard.general.string(forType: .string) : nil
                if text == nil && !list {
                    ghostty_surface_deny_clipboard_request(surface, state)
                    return
                }
                completeClipboardRequest(surface, text: text, available: list ? ["text/plain"] : [], state: state)
            }
        }
        return GHOSTTY_CLIPBOARD_READ_STARTED
    }

    nonisolated private static func confirmReadClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        confirm: UnsafePointer<ghostty_clipboard_confirm_s>?,
        state: UnsafeMutableRawPointer?,
        request: ghostty_clipboard_request_e
    ) {
        let token = UInt(bitPattern: userdata)
        let stateBits = UInt(bitPattern: state)
        // Only a paste the user started is confirmed (after asking); programs reading the clipboard (OSC 52, Kitty) are denied.
        var text: String?
        if request == GHOSTTY_CLIPBOARD_REQUEST_PASTE, let confirm, let contents = confirm.pointee.contents {
            for index in 0..<confirm.pointee.contents_len where String(cString: contents[index].mime) == "text/plain" {
                let content = contents[index]
                text = String(decoding: UnsafeRawBufferPointer(start: content.data, count: content.len), as: UTF8.self)
            }
        }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let view = SurfaceRegistry.liveView(for: token), let surface = view.surface else { return }
                let state = UnsafeMutableRawPointer(bitPattern: stateBits)
                guard let text, let window = view.window else {
                    ghostty_surface_deny_clipboard_request(surface, state)
                    return
                }
                let alert = NSAlert()
                alert.messageText = "Paste text that may run commands?"
                alert.informativeText = String(text.prefix(500))
                alert.addButton(withTitle: "Paste")
                alert.addButton(withTitle: "Cancel")
                alert.beginSheetModal(for: window) { response in
                    MainActor.assumeIsolated {
                        // The surface may have been freed while the sheet was open.
                        guard let surface = SurfaceRegistry.liveView(for: token)?.surface else { return }
                        if response == .alertFirstButtonReturn {
                            completeClipboardRequest(surface, text: text, available: [], state: state, confirmed: true)
                        } else {
                            ghostty_surface_deny_clipboard_request(surface, state)
                        }
                    }
                }
            }
        }
    }

    @MainActor
    private static func completeClipboardRequest(
        _ surface: ghostty_surface_t,
        text: String?,
        available: [String],
        state: UnsafeMutableRawPointer?,
        confirmed: Bool = false
    ) {
        let mime = strdup("text/plain")!
        let availableC = available.map { UnsafePointer(strdup($0)!) as UnsafePointer<CChar>? }
        defer {
            free(mime)
            availableC.forEach { free(UnsafeMutableRawPointer(mutating: $0)) }
        }
        let bytes = Array((text ?? "").utf8)
        bytes.withUnsafeBufferPointer { buffer in
            buffer.withMemoryRebound(to: CChar.self) { chars in
                var contents = text == nil ? [] : [ghostty_clipboard_content_s(mime: mime, data: chars.baseAddress, len: chars.count)]
                contents.withUnsafeMutableBufferPointer { contentsBuffer in
                    availableC.withUnsafeBufferPointer { availableBuffer in
                        var complete = ghostty_clipboard_complete_s(
                            contents: contentsBuffer.baseAddress,
                            contents_len: contentsBuffer.count,
                            available: availableBuffer.baseAddress,
                            available_len: availableBuffer.count,
                            confirmed: confirmed,
                            remember: false)
                        ghostty_surface_complete_clipboard_request(surface, &complete, state)
                    }
                }
            }
        }
    }

    nonisolated private static func writeClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        location: ghostty_clipboard_e,
        content: UnsafePointer<ghostty_clipboard_content_s>?,
        len: Int,
        confirm: Bool
    ) {
        guard location == GHOSTTY_CLIPBOARD_STANDARD, let content else { return }
        // TODO: writes that need confirmation (OSC 52 under the default policy "ask") are dropped; upgrade path: confirm with an alert like a paste.
        guard !confirm else {
            log.info("dropped a clipboard write that needs confirmation")
            return
        }
        var text: String?
        for index in 0..<len where String(cString: content[index].mime) == "text/plain" {
            text = String(decoding: UnsafeRawBufferPointer(start: content[index].data, count: content[index].len), as: UTF8.self)
        }
        guard let text else { return }
        DispatchQueue.main.async {
            NSPasteboard.general.declareTypes([.string], owner: nil)
            NSPasteboard.general.setString(text, forType: .string)
        }
    }
}

/// Maps the token each surface carries as Ghostty userdata to its view. Tokens count up and are never reused, and a token is also its surface's generation, so a callback for a freed or restarted surface finds nothing.
@MainActor
enum SurfaceRegistry {
    private final class Entry {
        weak var view: TerminalSurfaceView?
        init(_ view: TerminalSurfaceView) { self.view = view }
    }

    private static var nextToken: UInt = 1
    private static var entries: [UInt: Entry] = [:]

    static func register(_ view: TerminalSurfaceView) -> UInt {
        let token = nextToken
        nextToken += 1
        entries[token] = Entry(view)
        return token
    }

    static func unregister(_ token: UInt) {
        entries[token] = nil
    }

    /// Snapshot before restarting views, which unregisters their old tokens.
    static var liveViews: [TerminalSurfaceView] {
        entries.keys.compactMap { liveView(for: $0) }
    }

    /// The view for `token` while that token's surface is still the view's current one.
    static func liveView(for token: UInt) -> TerminalSurfaceView? {
        guard let view = entries[token]?.view, view.generation == token else { return nil }
        return view
    }
}
