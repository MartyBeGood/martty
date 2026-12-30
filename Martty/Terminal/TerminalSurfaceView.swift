// Ported from Ghostty v1.4.0 (macos/Sources/Ghostty/Surface View/SurfaceView_AppKit.swift): keys, IME, mouse, scroll, size and scale handling.
// Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors. MIT License; see THIRD-PARTY-NOTICES.

import AppKit
import GhosttyKit
import os

private let log = Logger(subsystem: "local.martty", category: "surface")

/// An NSView hosting one libghostty surface that runs `command`.
@MainActor
final class TerminalSurfaceView: NSView, @preconcurrency NSTextInputClient {
    var onChildExited: ((_ exitCode: UInt32) -> Void)?
    var onTitleChange: ((String) -> Void)?
    /// The shell reported that a command ended (OSC 133 C, then D).
    var onCommandFinished: (() -> Void)?
    var onFocus: (() -> Void)?
    /// Returns true for keys the app handles; those go to the main menu and never reach Ghostty.
    var isAppShortcut: ((NSEvent) -> Bool)?

    private(set) var surface: ghostty_surface_t?
    /// The registry token of the current surface; 0 while there is none. Ghostty callbacks carrying another token are dropped.
    private(set) var generation: UInt = 0

    private let app: ghostty_app_t
    private let command: String
    private let workingDirectory: String?
    private var isFreed = false

    private var cellSize: NSSize = .zero
    private var cursor: NSCursor = .iBeam
    private var focused = false
    private var screenObserver: NSObjectProtocol?

    // IME state, as in Ghostty: text accumulated by interpretKeyEvents during keyDown, and the preedit.
    private var markedText = NSMutableAttributedString()
    private var keyTextAccumulator: [String]?
    /// The timestamp of a command/control key equivalent that went back through AppKit (see Ghostty's lastPerformKeyEvent).
    private var lastPerformKeyEvent: TimeInterval?

    init(app: ghostty_app_t, command: String, workingDirectory: String?) {
        self.app = app
        self.command = command
        self.workingDirectory = workingDirectory
        // A non-zero frame so the renderer's layer has non-zero bounds from the start.
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        createSurface()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        free()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    // MARK: Lifecycle

    /// Starts `command` in a fresh surface. The old surface is freed on the next main-queue turn, never inside a Ghostty callback.
    func restart() {
        guard !isFreed else { return }
        let old = surface
        surface = nil
        SurfaceRegistry.unregister(generation)
        generation = 0
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                if let old { ghostty_surface_free(old) }
                guard let self, self.surface == nil, !self.isFreed else { return }
                self.createSurface()
            }
        }
    }

    /// Frees the surface for good (its program gets a hangup).
    func free() {
        isFreed = true
        guard let surface else { return }
        SurfaceRegistry.unregister(generation)
        generation = 0
        self.surface = nil
        ghostty_surface_free(surface)
    }

    private func createSurface() {
        let token = SurfaceRegistry.register(self)
        var config = ghostty_surface_config_new()
        config.userdata = UnsafeMutableRawPointer(bitPattern: token)
        config.platform_tag = GHOSTTY_PLATFORM_MACOS
        config.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(nsview: Unmanaged.passUnretained(self).toOpaque()))
        config.scale_factor = Double(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        // Zero inherits the configured font size.
        config.font_size = 0
        config.context = GHOSTTY_SURFACE_CONTEXT_WINDOW

        let created = command.withCString { cCommand in
            config.command = cCommand
            guard let workingDirectory else { return ghostty_surface_new(app, &config) }
            return workingDirectory.withCString { cDirectory in
                config.working_directory = cDirectory
                return ghostty_surface_new(app, &config)
            }
        }
        guard let created else {
            log.error("ghostty_surface_new failed")
            SurfaceRegistry.unregister(token)
            return
        }
        surface = created
        generation = token
        updateDisplayID()
        updateScaleAndSize()
        // libghostty surfaces start focused; `focused` is whether this view is first responder.
        ghostty_surface_set_focus(created, focused)
    }

    // MARK: Called by GhosttyRuntime on the main actor

    func titleDidChange(_ title: String) { onTitleChange?(title) }

    func commandDidFinish() { onCommandFinished?() }

    func childDidExit(_ exitCode: UInt32) { onChildExited?(exitCode) }

    func setCellSize(backing: NSSize) { cellSize = convertFromBacking(backing) }

    func setMouseShape(_ shape: ghostty_action_mouse_shape_e) {
        cursor = switch shape {
        case GHOSTTY_MOUSE_SHAPE_TEXT, GHOSTTY_MOUSE_SHAPE_VERTICAL_TEXT: .iBeam
        case GHOSTTY_MOUSE_SHAPE_POINTER: .pointingHand
        case GHOSTTY_MOUSE_SHAPE_CROSSHAIR, GHOSTTY_MOUSE_SHAPE_CELL: .crosshair
        case GHOSTTY_MOUSE_SHAPE_GRAB: .openHand
        case GHOSTTY_MOUSE_SHAPE_GRABBING: .closedHand
        case GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED, GHOSTTY_MOUSE_SHAPE_NO_DROP: .operationNotAllowed
        case GHOSTTY_MOUSE_SHAPE_COL_RESIZE, GHOSTTY_MOUSE_SHAPE_EW_RESIZE, GHOSTTY_MOUSE_SHAPE_E_RESIZE, GHOSTTY_MOUSE_SHAPE_W_RESIZE: .resizeLeftRight
        case GHOSTTY_MOUSE_SHAPE_ROW_RESIZE, GHOSTTY_MOUSE_SHAPE_NS_RESIZE, GHOSTTY_MOUSE_SHAPE_N_RESIZE, GHOSTTY_MOUSE_SHAPE_S_RESIZE: .resizeUpDown
        case GHOSTTY_MOUSE_SHAPE_CONTEXT_MENU: .contextualMenu
        case GHOSTTY_MOUSE_SHAPE_COPY: .dragCopy
        case GHOSTTY_MOUSE_SHAPE_ALIAS: .dragLink
        default: .arrow
        }
        window?.invalidateCursorRects(for: self)
    }

    // MARK: Size, scale and screen

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateScaleAndSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let window {
            // Ghostty scales itself; stop Core Animation from scaling the layer again.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.contentsScale = window.backingScaleFactor
            CATransaction.commit()
        }
        updateScaleAndSize()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        guard let window else { return }
        screenObserver = NotificationCenter.default.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateDisplayID()
                self?.viewDidChangeBackingProperties()
            }
        }
        updateDisplayID()
        viewDidChangeBackingProperties()
    }

    private func updateScaleAndSize() {
        guard let surface, bounds.width > 0, bounds.height > 0 else { return }
        let backing = convertToBacking(bounds)
        ghostty_surface_set_content_scale(surface, backing.width / bounds.width, backing.height / bounds.height)
        ghostty_surface_set_size(surface, UInt32(backing.width), UInt32(backing.height))
    }

    /// The display drives Ghostty's vsync.
    private func updateDisplayID() {
        guard let surface, let screen = window?.screen,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return }
        ghostty_surface_set_display_id(surface, id.uint32Value)
    }

    // MARK: Focus

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result {
            focusDidChange(true)
            onFocus?()
        }
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result { focusDidChange(false) }
        return result
    }

    private func focusDidChange(_ focused: Bool) {
        guard self.focused != focused else { return }
        self.focused = focused
        if let surface { ghostty_surface_set_focus(surface, focused) }
    }

    // MARK: Mouse

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeAlways],
            owner: self,
            userInfo: nil))
        super.updateTrackingAreas()
    }

    override func mouseDown(with event: NSEvent) {
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        mouseButton(GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, event)
    }

    override func mouseUp(with event: NSEvent) {
        mouseButton(GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, event)
        if let surface { ghostty_surface_mouse_pressure(surface, 0, 0) }
    }

    override func rightMouseDown(with event: NSEvent) {
        if !mouseButton(GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, event) { super.rightMouseDown(with: event) }
    }

    override func rightMouseUp(with event: NSEvent) {
        if !mouseButton(GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, event) { super.rightMouseUp(with: event) }
    }

    override func otherMouseDown(with event: NSEvent) {
        mouseButton(GHOSTTY_MOUSE_PRESS, GhosttyInput.mouseButton(event.buttonNumber), event)
    }

    override func otherMouseUp(with event: NSEvent) {
        mouseButton(GHOSTTY_MOUSE_RELEASE, GhosttyInput.mouseButton(event.buttonNumber), event)
    }

    @discardableResult
    private func mouseButton(_ state: ghostty_input_mouse_state_e, _ button: ghostty_input_mouse_button_e, _ event: NSEvent) -> Bool {
        guard let surface else { return false }
        return ghostty_surface_mouse_button(surface, state, button, GhosttyInput.mods(event.modifierFlags))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        // While dragging, mouseDragged keeps reporting positions outside the view.
        guard let surface, NSEvent.pressedMouseButtons == 0 else { return }
        // Negative coordinates tell Ghostty the cursor left the viewport.
        ghostty_surface_mouse_pos(surface, -1, -1, GhosttyInput.mods(event.modifierFlags))
    }

    override func mouseMoved(with event: NSEvent) {
        guard let surface else { return }
        let point = convert(event.locationInWindow, from: nil)
        // Ghostty's origin is top-left.
        ghostty_surface_mouse_pos(surface, point.x, frame.height - point.y, GhosttyInput.mods(event.modifierFlags))
    }

    override func mouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func rightMouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func otherMouseDragged(with event: NSEvent) { mouseMoved(with: event) }

    override func scrollWheel(with event: NSEvent) {
        guard let surface else { return }
        var x = event.scrollingDeltaX
        var y = event.scrollingDeltaY
        let precise = event.hasPreciseScrollingDeltas
        if precise {
            // Ghostty's macOS app doubles trackpad deltas; it feels closer to native scrolling.
            x *= 2
            y *= 2
        }
        ghostty_surface_mouse_scroll(surface, x, y, GhosttyInput.scrollMods(precision: precise, phase: event.momentumPhase))
    }

    override func pressureChange(with event: NSEvent) {
        guard let surface else { return }
        ghostty_surface_mouse_pressure(surface, UInt32(event.stage), Double(event.pressure))
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        if isAppShortcut?(event) == true {
            _ = NSApp.mainMenu?.performKeyEquivalent(with: event)
            return
        }
        guard let surface else {
            interpretKeyEvents([event])
            return
        }

        // Ghostty decides which modifiers translate to text (e.g. option-as-alt); the event is rebuilt only when they differ, because reusing the original event keeps input methods such as Korean working.
        let translationFlags = GhosttyInput.modifierFlags(ghostty_surface_key_translation_mods(surface, GhosttyInput.mods(event.modifierFlags)))
        var translationMods = event.modifierFlags
        for flag in [NSEvent.ModifierFlags.shift, .control, .option, .command] {
            if translationFlags.contains(flag) { translationMods.insert(flag) } else { translationMods.remove(flag) }
        }
        let translationEvent: NSEvent = if translationMods == event.modifierFlags {
            event
        } else {
            NSEvent.keyEvent(
                with: event.type,
                location: event.locationInWindow,
                modifierFlags: translationMods,
                timestamp: event.timestamp,
                windowNumber: event.windowNumber,
                context: nil,
                characters: event.characters(byApplyingModifiers: translationMods) ?? "",
                charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
                isARepeat: event.isARepeat,
                keyCode: event.keyCode
            ) ?? event
        }

        let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS

        // Non-nil while in keyDown: insertText accumulates instead of sending.
        keyTextAccumulator = []
        defer { keyTextAccumulator = nil }

        let markedTextBefore = markedText.length > 0
        let layoutBefore = markedTextBefore ? nil : GhosttyInput.keyboardLayoutID
        lastPerformKeyEvent = nil

        interpretKeyEvents([translationEvent])

        // A key that switched the keyboard layout belonged to an input method.
        if !markedTextBefore && layoutBefore != GhosttyInput.keyboardLayoutID { return }

        syncPreedit(clearIfNeeded: markedTextBefore)
        let composing = markedText.length > 0 || markedTextBefore

        // The input method committed (part of) its preedit while handling this key: send that text, then replay only keys that should still move the cursor.
        if markedTextBefore, let list = keyTextAccumulator, !list.isEmpty {
            for text in list where !Self.isComposingControlInput(text, composing: composing) {
                committedText(action, text)
            }
            if shouldReplayCommittedPreeditKey(translationEvent) {
                keyAction(action, event: event, translationEvent: translationEvent, composing: false)
            }
            return
        }

        if let list = keyTextAccumulator, !list.isEmpty {
            for text in list where !Self.isComposingControlInput(text, composing: composing) {
                keyAction(action, event: event, translationEvent: translationEvent, text: text)
            }
        } else {
            if Self.isComposingControlInput(event.characters, composing: composing) { return }
            keyAction(action, event: event, translationEvent: translationEvent, text: translationEvent.ghosttyCharacters, composing: composing)
        }
    }

    override func keyUp(with event: NSEvent) {
        keyAction(GHOSTTY_ACTION_RELEASE, event: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, focused else { return false }

        if isAppShortcut?(event) == true {
            _ = NSApp.mainMenu?.performKeyEquivalent(with: event)
            return true
        }

        // A Ghostty binding (copy, paste, font size, ...) is handled by Ghostty through keyDown.
        if let surface {
            var keyEvent = event.ghosttyKeyEvent(GHOSTTY_ACTION_PRESS)
            var flags = ghostty_binding_flags_e(0)
            let isBinding = (event.characters ?? "").withCString { pointer in
                keyEvent.text = pointer
                return ghostty_surface_key_is_binding(surface, keyEvent, &flags)
            }
            if isBinding {
                keyDown(with: event)
                return true
            }
        }

        let equivalent: String
        switch event.charactersIgnoringModifiers {
        case "\r":
            // Pass ctrl+return through instead of AppKit's default handling.
            guard event.modifierFlags.contains(.control) else { return false }
            equivalent = "\r"

        case "/":
            // ctrl+/ beeps in AppKit; send it as ctrl+_ like Ghostty.
            guard event.modifierFlags.contains(.control),
                  event.modifierFlags.isDisjoint(with: [.shift, .command, .option]) else { return false }
            equivalent = "_"

        default:
            // AppKit sometimes synthesizes events with a zero timestamp (e.g. cmd+. as escape); ignore them.
            if event.timestamp == 0 { return false }
            guard event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) else {
                lastPerformKeyEvent = nil
                return false
            }
            // The second time AppKit offers the same command/control event (see doCommand), encode it.
            if let last = lastPerformKeyEvent, last == event.timestamp {
                lastPerformKeyEvent = nil
                equivalent = event.characters ?? ""
                break
            }
            lastPerformKeyEvent = event.timestamp
            return false
        }

        guard let finalEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: event.locationInWindow,
            modifierFlags: event.modifierFlags,
            timestamp: event.timestamp,
            windowNumber: event.windowNumber,
            context: nil,
            characters: equivalent,
            charactersIgnoringModifiers: equivalent,
            isARepeat: event.isARepeat,
            keyCode: event.keyCode
        ) else { return false }
        keyDown(with: finalEvent)
        return true
    }

    override func flagsChanged(with event: NSEvent) {
        let mod: UInt32
        switch event.keyCode {
        case 0x39: mod = GHOSTTY_MODS_CAPS.rawValue
        case 0x38, 0x3C: mod = GHOSTTY_MODS_SHIFT.rawValue
        case 0x3B, 0x3E: mod = GHOSTTY_MODS_CTRL.rawValue
        case 0x3A, 0x3D: mod = GHOSTTY_MODS_ALT.rawValue
        case 0x37, 0x36: mod = GHOSTTY_MODS_SUPER.rawValue
        default: return
        }
        if hasMarkedText() { return }

        // A press only when the modifier on this key's side is down; otherwise a release with the other side still held.
        var action = GHOSTTY_ACTION_RELEASE
        if GhosttyInput.mods(event.modifierFlags).rawValue & mod != 0 {
            let raw = event.modifierFlags.rawValue
            let sidePressed = switch event.keyCode {
            case 0x3C: raw & UInt(NX_DEVICERSHIFTKEYMASK) != 0
            case 0x3E: raw & UInt(NX_DEVICERCTLKEYMASK) != 0
            case 0x3D: raw & UInt(NX_DEVICERALTKEYMASK) != 0
            case 0x36: raw & UInt(NX_DEVICERCMDKEYMASK) != 0
            default: true
            }
            if sidePressed { action = GHOSTTY_ACTION_PRESS }
        }
        keyAction(action, event: event)
    }

    @discardableResult
    private func keyAction(
        _ action: ghostty_input_action_e,
        event: NSEvent,
        translationEvent: NSEvent? = nil,
        text: String? = nil,
        composing: Bool = false
    ) -> Bool {
        guard let surface else { return false }
        var keyEvent = event.ghosttyKeyEvent(action, translationMods: translationEvent?.modifierFlags)
        keyEvent.composing = composing
        guard let text = text?.keyEventText else { return ghostty_surface_key(surface, keyEvent) }
        return text.withCString { pointer in
            keyEvent.text = pointer
            return ghostty_surface_key(surface, keyEvent)
        }
    }

    /// Text committed by an input method, sent as typed input (never as a paste).
    private func committedText(_ action: ghostty_input_action_e, _ text: String) {
        guard let surface else { return }
        var keyEvent = ghostty_input_key_s()
        keyEvent.action = action
        keyEvent.mods = GHOSTTY_MODS_NONE
        keyEvent.consumed_mods = GHOSTTY_MODS_NONE
        text.withCString { pointer in
            keyEvent.text = pointer
            _ = ghostty_surface_key(surface, keyEvent)
        }
    }

    /// Arrow keys that commit a preedit still move the cursor; plain left arrow doesn't (AppKit already placed the caret).
    private func shouldReplayCommittedPreeditKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 0x7D, 0x7C, 0x7E: true
        case 0x7B: !event.modifierFlags.isDisjoint(with: [.shift, .control, .option, .command])
        default: false
        }
    }

    /// A single C0 control character while composing belongs to the input method.
    private static func isComposingControlInput(_ text: String?, composing: Bool) -> Bool {
        guard composing, let scalars = text?.unicodeScalars, scalars.count == 1, let scalar = scalars.first else { return false }
        return scalar.value < 0x20
    }

    private func syncPreedit(clearIfNeeded: Bool = true) {
        guard let surface else { return }
        if markedText.length > 0 {
            let string = markedText.string
            string.withCString { pointer in
                ghostty_surface_preedit(surface, pointer, UInt(string.utf8.count))
            }
        } else if clearIfNeeded {
            ghostty_surface_preedit(surface, nil, 0)
        }
    }

    // MARK: NSTextInputClient

    func hasMarkedText() -> Bool {
        markedText.length > 0
    }

    func markedRange() -> NSRange {
        markedText.length > 0 ? NSRange(location: 0, length: markedText.length) : NSRange()
    }

    func selectedRange() -> NSRange {
        guard let surface else { return NSRange() }
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) else { return NSRange() }
        defer { ghostty_surface_free_text(surface, &text) }
        return NSRange(location: Int(text.offset_start), length: Int(text.offset_len))
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        switch string {
        case let value as NSAttributedString: markedText = NSMutableAttributedString(attributedString: value)
        case let value as String: markedText = NSMutableAttributedString(string: value)
        default: return
        }
        // Outside keyDown (e.g. a layout switch while composing) the preedit updates at once.
        if keyTextAccumulator == nil { syncPreedit() }
    }

    func unmarkText() {
        guard markedText.length > 0 else { return }
        markedText.mutableString.setString("")
        syncPreedit()
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        []
    }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard let surface, range.length > 0 else { return nil }
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        return NSAttributedString(string: String(cString: text.text))
    }

    func characterIndex(for point: NSPoint) -> Int {
        0
    }

    /// Where the input method draws its candidate window: Ghostty's cursor position, in screen coordinates.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface else { return NSRect(origin: frame.origin, size: .zero) }
        var x: Double = 0
        var y: Double = 0
        var width = Double(cellSize.width)
        var height = Double(cellSize.height)
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        if range.length == 0, width > 0 {
            // Dictation's indicator expects a zero-width rect at the insertion point.
            width = 0
            x += Double(cellSize.width) * Double(range.location + range.length)
        }
        let viewRect = NSRect(x: x, y: frame.size.height - y, width: width, height: max(height, Double(cellSize.height)))
        let windowRect = convert(viewRect, to: nil)
        return window?.convertToScreen(windowRect) ?? windowRect
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard NSApp.currentEvent != nil else { return }
        let chars: String
        switch string {
        case let value as NSAttributedString: chars = value.string
        case let value as String: chars = value
        default: return
        }
        unmarkText()
        if keyTextAccumulator != nil {
            keyTextAccumulator?.append(chars)
            return
        }
        if !chars.isEmpty { committedText(GHOSTTY_ACTION_PRESS, chars) }
    }

    /// Swallows unhandled commands (no beep) and sends a command/control equivalent back through AppKit so keyDown encodes it.
    override func doCommand(by selector: Selector) {
        if let lastPerformKeyEvent, let current = NSApp.currentEvent, lastPerformKeyEvent == current.timestamp {
            NSApp.sendEvent(current)
        }
    }
}
