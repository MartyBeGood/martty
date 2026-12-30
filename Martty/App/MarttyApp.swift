import AppKit
import MarttyCore
import SwiftUI

@main
struct MarttyApp: App {
    @State private var model = AppModel()

    init() {
        // Window tabs would claim cmd+t and cmd+shift+[ / ].
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    var body: some Scene {
        Window("Martty", id: "main") {
            MainWindow(model: model)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1200, height: 800)
        .commands { AppCommands(model: model) }
    }
}

/// The running app: hc, the libghostty runtime, the workspace controller, and the UI state around them.
@MainActor
@Observable
final class AppModel {
    enum Startup {
        case starting
        case failed(String)
        case running(WorkspaceController, SurfaceCache)
    }

    enum Rename: Hashable {
        case space(SpaceID)
        case tab(TabID)
    }

    struct Problem: Identifiable {
        let id: String
        let message: String
        let dismiss: () -> Void
    }

    private(set) var startup = Startup.starting
    private(set) var config = AppConfig.defaults
    var columnVisibility = NavigationSplitViewVisibility.all
    var changesVisible = false
    /// While the sidebar holds the keys, surfaces leave first responder to it; a key it has no binding for hands them to the visible Pane.
    var sidebarHasKeys = false
    /// The Space or Tab being renamed in the rename panel; app shortcuts are off meanwhile so the text field keeps its keys.
    var renaming: Rename?
    /// While the command palette is open app shortcuts are off, as while renaming.
    var paletteOpen = false
    var closing: CloseScope?
    /// What the drag in progress carries, so drop targets can tell while it hovers.
    var dragging: DragItem?
    @ObservationIgnored private var notifier: Notifier?
    @ObservationIgnored private var watcher: ConfigWatcher?
    @ObservationIgnored private var runtime: GhosttyRuntime?
    @ObservationIgnored private var configDirectory = URL(filePath: "/")
    /// config.toml's last error; the last good config stays in force meanwhile.
    private var configProblem: String?
    /// libghostty's diagnostics for terminal.conf.
    private var terminalProblem: String?
    /// `SessionState.failed`, until the session connects.
    private var sessionProblem: String?

    var problems: [Problem] {
        var problems: [Problem] = []
        if let configProblem {
            problems.append(Problem(id: "config", message: configProblem) { [weak self] in self?.configProblem = nil })
        }
        if let terminalProblem {
            problems.append(Problem(id: "terminal", message: terminalProblem) { [weak self] in self?.terminalProblem = nil })
        }
        if let sessionProblem {
            problems.append(Problem(id: "session", message: sessionProblem) { [weak self] in self?.sessionProblem = nil })
        }
        if let controller, let problem = controller.problem {
            problems.append(Problem(id: "workspace", message: problem) { controller.dismissProblem() })
        }
        return problems
    }

    var controller: WorkspaceController? {
        if case .running(let controller, _) = startup { controller } else { nil }
    }

    func start() async {
        // Hosted unit tests launch the app; they must not start hc.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil, case .starting = startup else { return }
        let env = ProcessInfo.processInfo.environment
        let hc = await Task.detached {
            HcLocator.resolve(env: env, loginShellLookup: { HcLocator.loginShellLookup(shell: env["SHELL"] ?? "/bin/zsh", env: env) }, isExecutable: { FileManager.default.isExecutableFile(atPath: $0) })
        }.value
        guard let hc else {
            startup = .failed("hc was not found. Set HC_PATH to its path, or make it findable by your login shell: $SHELL -ilc '/usr/bin/which hc'.")
            return
        }
        do {
            _ = try AttachCommand.make(hcPath: hc, address: "t1")
            let home = NSHomeDirectory()
            configDirectory = ConfigPaths.directory(env: env, home: home)
            loadAppConfig()
            let runtime = try GhosttyRuntime(configFiles: terminalConfigFiles())
            self.runtime = runtime
            terminalProblem = diagnosticsProblem(runtime.diagnostics)
            let session = HcSession(hcPath: hc)
            let controller = WorkspaceController(
                session: session, config: config, home: home,
                isRepoRoot: { FileManager.default.fileExists(atPath: $0 + "/.git") }
            )
            let cache = SurfaceCache(runtime: runtime, hcPath: hc, controller: controller) { [weak self] event in
                guard let self else { return false }
                return KeyRouter.match(event, keys: self.config.keys) != nil
            }
            let notifier = Notifier(controller: controller) { [weak self] in self?.config.notifications ?? false }
            controller.onStatusChange = { notifier.statusChanged($0, from: $1) }
            controller.appActive = NSApp.isActive
            for (name, active) in [(NSApplication.didBecomeActiveNotification, true), (NSApplication.didResignActiveNotification, false)] {
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { controller.appActive = active }
                }
            }
            // No mouse-down reaches the app during a drag, so `dragging` is stale by then: its source vanished mid-drag and never heard the drag end.
            NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                MainActor.assumeIsolated {
                    if self?.dragging != nil { self?.dragging = nil }
                }
                return event
            }
            // A key the sidebar has no binding for, and that is no app shortcut, goes to the visible Pane, which keeps the keys from then on.
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated {
                    guard self?.releaseSidebarForTyping(event) == true else { return }
                    guard let terminal = controller.visibleTerminal else { return }
                    let surface = cache.surface(for: terminal)
                    surface.window?.makeFirstResponder(surface)
                }
                return event
            }
            self.notifier = notifier
            startup = .running(controller, cache)
            Task { await controller.run() }
            Task {
                for await address in controller.reattachRequests { cache.restart(address) }
            }
            Task {
                for await state in session.states {
                    switch state {
                    case .failed(let message): sessionProblem = message
                    case .connected: sessionProblem = nil
                    case .connecting: break
                    }
                }
            }
            watcher = ConfigWatcher(directory: configDirectory) { [weak self] in self?.reloadConfig() }
        } catch {
            startup = .failed("Could not start: \(error)")
        }
    }

    func releaseSidebarForTyping(_ event: NSEvent) -> Bool {
        guard sidebarHasKeys, let window = event.window, !window.hasTextOrReviewFocus else { return false }
        if let shortcut = KeyRouter.shortcut(for: event), KeyRouter.staysInSidebar(shortcut) || KeyRouter.match(event, keys: config.keys) != nil { return false }
        sidebarHasKeys = false
        return true
    }

    /// The single dispatch path for app actions (menus, and surfaces through the menus).
    func trigger(_ action: Action) {
        guard let controller else { return }
        let layout = controller.layout
        switch action {
        case .toggleSidebar, .toggleChanges:
            withAnimation(.easeInOut(duration: config.sidebarAnimationMilliseconds / 1000)) {
                if action == .toggleSidebar {
                    columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly
                } else {
                    changesVisible.toggle()
                }
            }
        case .renameTab:
            renaming = layout.focusedTab.map { .tab($0.id) }
        case .renameSpace:
            renaming = layout.focusedSpace.map { .space($0) }
        case .commandPalette:
            paletteOpen.toggle()
        case .closePane:
            if let terminal = controller.visibleTerminal { requestClose(.terminal(terminal)) }
        case .closeSpace:
            if let space = layout.focusedSpace { requestClose(.space(space)) }
        default:
            Task { await controller.perform(action) }
        }
    }

    /// Closes `scope` at once, or asks first when a Terminal in it runs something.
    func requestClose(_ scope: CloseScope) {
        guard let controller else { return }
        if controller.busy(scope).isEmpty {
            Task { await controller.close(scope) }
        } else {
            closing = scope
        }
    }

    /// Reads both config files again: config.toml into the app and the controller, terminal.conf into libghostty and every surface.
    private func reloadConfig() {
        loadAppConfig()
        controller?.apply(config: config)
        guard let runtime else { return }
        do {
            runtime.reload(configFiles: try terminalConfigFiles())
            terminalProblem = diagnosticsProblem(runtime.diagnostics)
        } catch {
            terminalProblem = "Could not write the terminal config files: \(error)"
        }
    }

    /// config.toml, or the defaults when it doesn't exist; on an error the previous config stays and `configProblem` names file and line.
    private func loadAppConfig() {
        let file = configDirectory.appending(path: "config.toml")
        let shownPath = (file.path as NSString).abbreviatingWithTildeInPath
        guard FileManager.default.fileExists(atPath: file.path) else {
            config = .defaults
            configProblem = nil
            return
        }
        do {
            config = try AppConfig.parse(String(contentsOf: file, encoding: .utf8), file: shownPath)
            configProblem = nil
        } catch let error as ConfigError {
            configProblem = "\(error.file)\(error.line.map { ":\($0)" } ?? ""): \(error.message)"
        } catch {
            configProblem = "\(shownPath): \(error.localizedDescription)"
        }
    }

    private func terminalConfigFiles() throws -> [URL] {
        try TerminalConfig.files(userConfig: configDirectory.appending(path: "terminal.conf"), support: ConfigPaths.support())
    }

    private func diagnosticsProblem(_ diagnostics: [String]) -> String? {
        diagnostics.isEmpty ? nil : "terminal.conf: " + diagnostics.joined(separator: "\n")
    }

    /// Runs a palette entry after closing the palette.
    func perform(_ item: PaletteItem) {
        paletteOpen = false
        guard let controller else { return }
        switch item.target {
        case .action(let action): trigger(action)
        case .space(let space): controller.focus(space: space)
        case .tab(let tab): controller.focus(tab: tab)
        case .terminal(let terminal): Task { await controller.open(terminal: terminal) }
        }
    }
}
