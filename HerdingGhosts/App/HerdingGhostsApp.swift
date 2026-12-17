import AppKit
import HerdingCore
import os
import SwiftUI

private let log = Logger(subsystem: "local.herding-ghosts", category: "app")

@main
struct HerdingGhostsApp: App {
    @State private var model = AppModel()

    init() {
        // Window tabs would claim cmd+t and cmd+shift+[ / ].
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    var body: some Scene {
        Window("Herding Ghosts", id: "main") {
            MainWindow(model: model)
        }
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

    enum Rename: Equatable {
        case space(SpaceID)
        case tab(TabID)
    }

    enum Close: Equatable {
        case pane(String)
        case space(SpaceID)
    }

    private(set) var startup = Startup.starting
    private(set) var config = AppConfig.defaults
    var sidebarVisible = true
    /// The Space or Tab being renamed inline; app shortcuts are off meanwhile so the text field keeps its keys.
    var renaming: Rename?
    /// While the command palette is open app shortcuts are off, as while renaming.
    var paletteOpen = false
    var closing: Close?
    @ObservationIgnored private var notifier: Notifier?

    var controller: WorkspaceController? {
        if case .running(let controller, _) = startup { controller } else { nil }
    }

    func start() async {
        // Hosted unit tests launch the app; they must not start hc.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil, case .starting = startup else { return }
        let env = ProcessInfo.processInfo.environment
        let hc = await Task.detached {
            HcLocator.resolve(env: env, loginShellLookup: { loginShellLookup(env: env) }, isExecutable: { FileManager.default.isExecutableFile(atPath: $0) })
        }.value
        guard let hc else {
            startup = .failed("hc was not found. Set HC_PATH to its path, or make it findable by your login shell: $SHELL -lc 'command -v hc'.")
            return
        }
        do {
            _ = try AttachCommand.make(hcPath: hc, address: "t1")
            let home = NSHomeDirectory()
            let terminalConf = ConfigPaths.directory(env: env, home: home).appending(path: "terminal.conf")
            let runtime = try GhosttyRuntime(configFiles: TerminalConfig.files(userConfig: terminalConf, support: ConfigPaths.support()))
            for diagnostic in runtime.diagnostics {
                log.warning("terminal.conf: \(diagnostic, privacy: .public)")
            }
            let controller = WorkspaceController(
                session: HcSession(hcPath: hc), config: config, home: home,
                isRepoRoot: { FileManager.default.fileExists(atPath: $0 + "/.git") }
            )
            let cache = SurfaceCache(runtime: runtime, hcPath: hc, controller: controller) { [weak self] event in
                guard let self else { return false }
                return KeyRouter.match(event, keys: self.config.keys) != nil
            }
            let notifier = Notifier(controller: controller) { [weak self] in self?.config.notifications ?? false }
            controller.onStatusChange = { notifier.statusChanged($0, from: $1) }
            self.notifier = notifier
            startup = .running(controller, cache)
            Task { await controller.run() }
            Task {
                for await address in controller.reattachRequests { cache.restart(address) }
            }
        } catch {
            startup = .failed("Could not start: \(error)")
        }
    }

    /// The single dispatch path for app actions (menus, and surfaces through the menus).
    func trigger(_ action: Action) {
        guard let controller else { return }
        let layout = controller.layout
        switch action {
        case .toggleSidebar:
            sidebarVisible.toggle()
        case .renameTab:
            renaming = layout.focusedTab.map { .tab($0.id) }
        case .renameSpace:
            renaming = layout.focusedSpace.map { .space($0) }
        case .commandPalette:
            paletteOpen.toggle()
        case .closePane:
            guard let terminal = layout.focusedTab?.focusedTerminal else { return }
            if controller.needsCloseConfirmation(terminal: terminal) {
                closing = .pane(terminal)
            } else {
                Task { await controller.perform(.closePane) }
            }
        case .closeSpace:
            closing = layout.focusedSpace.map { .space($0) }
        default:
            Task { await controller.perform(action) }
        }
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

/// `$SHELL -lc 'command -v hc'`: GUI apps don't get the shell's PATH.
private func loginShellLookup(env: [String: String]) -> String? {
    let process = Process()
    process.executableURL = URL(filePath: env["SHELL"] ?? "/bin/zsh")
    process.arguments = ["-lc", "command -v hc"]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
}
