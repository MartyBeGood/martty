import os
import SwiftUI

private let log = Logger(subsystem: "local.herding-ghosts", category: "spike")

// Spike window for Task 1: one surface attached to a fresh `hgtest` terminal. Replaced in Task 8.
@main
struct HerdingGhostsApp: App {
    @State private var spike = Spike()

    var body: some Scene {
        WindowGroup {
            Group {
                if let surface = spike.surface {
                    TerminalSurface(view: surface)
                } else {
                    Text(spike.error ?? "Starting…")
                        .textSelection(.enabled)
                        .padding()
                }
            }
            .frame(minWidth: 400, minHeight: 300)
            .navigationTitle(spike.title)
            .task { await spike.start() }
        }
    }
}

@MainActor
@Observable
final class Spike {
    var title = "Herding Ghosts"
    var error: String?
    var surface: TerminalSurfaceView?
    private var runtime: GhosttyRuntime?

    func start() async {
        // Hosted unit tests launch the app; they must not start terminals.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil, surface == nil else { return }
        do {
            guard let hc = await Self.locateHc() else {
                error = "hc not found: set HC_PATH or put hc on the PATH of your login shell ($SHELL -lc 'command -v hc')."
                return
            }
            let runtime = try GhosttyRuntime(configFiles: try Self.configFiles())
            self.runtime = runtime
            for diagnostic in runtime.diagnostics {
                log.warning("terminal.conf: \(diagnostic, privacy: .public)")
            }

            let address = try await Self.runShell(hc: hc)
            log.info("attaching to \(address, privacy: .public)")
            let surface = runtime.makeSurface(command: try AttachCommand.make(hcPath: hc, address: address), workingDirectory: nil)
            surface.onChildExited = { code in
                log.info("child exited: \(address, privacy: .public) exit code \(code, privacy: .public)")
            }
            surface.onTitleChange = { [weak self] title in self?.title = title }
            self.surface = surface
            DispatchQueue.main.async { surface.window?.makeFirstResponder(surface) }
        } catch {
            self.error = "\(error)"
            log.error("spike failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// `HC_PATH`, else the login shell's `command -v hc`; GUI apps don't get the shell's PATH.
    private static func locateHc() async -> URL? {
        let env = ProcessInfo.processInfo.environment
        if let path = env["HC_PATH"], FileManager.default.isExecutableFile(atPath: path) {
            return URL(filePath: path)
        }
        let shell = env["SHELL"] ?? "/bin/zsh"
        guard let output = try? await run(URL(filePath: shell), ["-lc", "command -v hc"]) else { return nil }
        let path = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return FileManager.default.isExecutableFile(atPath: path) ? URL(filePath: path) : nil
    }

    /// Starts a fresh shell terminal labeled `hgtest=1` and returns its address.
    private static func runShell(hc: URL) async throws -> String {
        struct RunResult: Decodable { let address: String }
        let output = try await run(hc, ["run", "--bg", "--json", "--no-parent", "--cwd", URL.homeDirectory.path, "--label", "hgtest=1"])
        return try JSONDecoder().decode(RunResult.self, from: Data(output.utf8)).address
    }

    /// The base file (`keybind = clear` plus the terminal-level bindings), then the user's terminal.conf when present.
    private static func configFiles() throws -> [URL] {
        let support = URL.applicationSupportDirectory.appending(path: "HerdingGhosts")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let base = support.appending(path: "terminal.base.conf")
        try """
        keybind = clear
        keybind = super+c=copy_to_clipboard
        keybind = super+v=paste_from_clipboard
        keybind = super+a=select_all
        keybind = super+equal=increase_font_size:1
        keybind = super+minus=decrease_font_size:1
        keybind = super+digit_0=reset_font_size
        keybind = super+page_up=scroll_page_up
        keybind = super+page_down=scroll_page_down
        keybind = super+k=clear_screen

        """.write(to: base, atomically: true, encoding: .utf8)

        let env = ProcessInfo.processInfo.environment
        let configHome = env["XDG_CONFIG_HOME"].map { URL(filePath: $0) } ?? URL.homeDirectory.appending(path: ".config")
        let user = configHome.appending(path: "herding-ghosts/terminal.conf")
        return FileManager.default.fileExists(atPath: user.path) ? [base, user] : [base]
    }

    struct CommandFailed: Error, CustomStringConvertible {
        let command: String
        let status: Int32
        let stderr: String
        var description: String { "\(command) exited \(status): \(stderr)" }
    }

    private static func run(_ executable: URL, _ arguments: [String]) async throws -> String {
        try await Task.detached {
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr
            try process.run()
            let output = stdout.fileHandleForReading.readDataToEndOfFile()
            let errors = stderr.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw CommandFailed(command: ([executable.path] + arguments).joined(separator: " "), status: process.terminationStatus, stderr: String(decoding: errors, as: UTF8.self))
            }
            return String(decoding: output, as: UTF8.self)
        }.value
    }
}
