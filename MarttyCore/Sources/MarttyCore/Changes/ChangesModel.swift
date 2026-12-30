import Foundation
import Observation

/// Where the changes panel runs git: the focused Pane's directory on its Terminal's Machine (nil: this Mac).
public struct ChangesTarget: Sendable, Equatable {
    public let machine: String?
    public let directory: String
    public let connected: Bool

    public init(machine: String?, directory: String, connected: Bool) {
        self.machine = machine
        self.directory = directory
        self.connected = connected
    }
}

/// What the changes panel watches: it refreshes when this changes.
public struct ChangesTrigger: Sendable, Equatable {
    public let target: ChangesTarget?
    /// The status words of the viewed Child, else of the focused Tab's Terminals in tree order.
    public let statuses: [String?]
    /// How many commands the shells of those same Terminals have finished.
    public let commandsFinished: [Int]
}

public enum ChangesState: Sendable, Equatable {
    case noPane
    /// The Machine's name.
    case disconnected(String)
    case notRepository
    case failed(String)
    case loaded(root: String, ChangeList)
}

public struct ChangeSelection: Sendable, Equatable {
    public let list: ChangeListKind
    public let path: String

    public init(list: ChangeListKind, path: String) {
        self.list = list
        self.path = path
    }
}

/// The git state of the focused Pane's repository and the selected file's diff. One git query runs at a time; while it runs, only the latest request waits, and a result for a target that is no longer the latest is dropped.
@MainActor
@Observable
public final class ChangesModel {
    public private(set) var state = ChangesState.noPane
    public private(set) var selection: ChangeSelection?
    public private(set) var diff: [DiffLine]?

    private struct Job {
        let target: ChangesTarget?
        let api: HcAPI?
        /// false: only the selected file's diff.
        let status: Bool
    }

    @ObservationIgnored private var latest: (target: ChangesTarget?, api: HcAPI?) = (nil, nil)
    @ObservationIgnored private var queued: Job?
    @ObservationIgnored private var worker: Task<Void, Never>?

    public init() {}

    /// Reloads the status for `target`, then the selected file's diff while that file is still in its list. Returns when the queue is empty.
    public func refresh(_ target: ChangesTarget?, api: HcAPI?) async {
        latest = (target, api)
        queued = Job(target: target, api: api, status: true)
        await drain()
    }

    /// Selects a file and loads its diff.
    public func select(list: ChangeListKind, path: String) async {
        selection = ChangeSelection(list: list, path: path)
        diff = nil
        // A queued status reload loads the diff too.
        if queued == nil { queued = Job(target: latest.target, api: latest.api, status: false) }
        await drain()
    }

    private func drain() async {
        if worker == nil {
            worker = Task {
                while let job = queued {
                    queued = nil
                    await run(job)
                }
                worker = nil
            }
        }
        await worker?.value
    }

    private func isLatest(_ target: ChangesTarget) -> Bool {
        latest.target == target
    }

    private func run(_ job: Job) async {
        guard let target = job.target else { return show(.noPane) }
        guard target.connected else { return show(.disconnected(target.machine ?? "This Mac")) }
        guard let api = job.api else { return show(.failed("Not connected to hc.")) }
        do {
            if job.status {
                let top = try await api.exec(on: target.machine, argv: git(target.directory, ["rev-parse", "--show-toplevel"]), cwd: nil)
                guard isLatest(target) else { return }
                if top.timedOut { return show(.failed(Self.timeout)) }
                guard top.code == 0 else { return show(.notRepository) }
                let root = String(decoding: top.stdout, as: UTF8.self).trimmingCharacters(in: .newlines)
                let status = try await api.exec(on: target.machine, argv: git(root, ["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"]), cwd: nil)
                guard isLatest(target) else { return }
                guard let list = output(status) else { return }
                state = .loaded(root: root, list)
                if let selection, !list[selection.list].contains(where: { $0.path == selection.path }) {
                    self.selection = nil
                    diff = nil
                }
            }
            guard case .loaded(let root, let list) = state, let selection,
                  let file = list[selection.list].first(where: { $0.path == selection.path })
            else { return }
            let result = try await api.exec(on: target.machine, argv: git(root, diffArgs(selection.list, file)), cwd: nil)
            guard isLatest(target), self.selection == selection else { return }
            // `diff --no-index` exits 1 when the files differ.
            diff = result.code == 0 || result.code == 1
                ? DiffLine.parse(String(decoding: result.stdout, as: UTF8.self))
                : [DiffLine(kind: .other, text: errorText(result))]
        } catch let error as HcError where error.kind == "unavailable" || error.kind == "machine_unknown" {
            guard isLatest(target) else { return }
            show(.disconnected(target.machine ?? "This Mac"))
        } catch {
            guard isLatest(target) else { return }
            show(.failed(String(describing: error)))
        }
    }

    /// The status's list, or nil after showing why there is none.
    private func output(_ status: ExecOutput) -> ChangeList? {
        if status.timedOut {
            show(.failed(Self.timeout))
            return nil
        }
        guard status.code == 0 else {
            show(.failed(errorText(status)))
            return nil
        }
        return ChangeList.parse(porcelainV2: String(decoding: status.stdout, as: UTF8.self))
    }

    private static let timeout = "git did not finish in time."

    /// Any state but a list drops the selection and diff, so nothing stale stays on screen.
    private func show(_ state: ChangesState) {
        self.state = state
        selection = nil
        diff = nil
    }

    private func errorText(_ output: ExecOutput) -> String {
        let text = String(decoding: output.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "git exited with \(output.code.map(String.init) ?? "a signal")." : text
    }

    private func git(_ directory: String, _ args: [String]) -> [String] {
        ["git", "-C", directory, "-c", "core.quotepath=off"] + args
    }

    private func diffArgs(_ list: ChangeListKind, _ file: FileChange) -> [String] {
        switch list {
        case .staged: ["diff", "--no-color", "--cached", "-M", "--"] + [file.originalPath, file.path].compactMap { $0 }
        case .unstaged: ["diff", "--no-color", "--", file.path]
        case .untracked: ["diff", "--no-color", "--no-index", "--", "/dev/null", file.path]
        }
    }
}
