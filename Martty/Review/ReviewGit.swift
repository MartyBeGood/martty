import Foundation
import MarttyCore

struct ReviewFile: Encodable, Sendable, Equatable {
    let path: String
    var oldPath: String?
    var added: Int?
    var deleted: Int?
    var untracked = false
    var patch: String?
    var expanded = false
    var problem: String?
    var fileStamp: String?
    var fingerprint: String {
        if let fileStamp { return digest(fileStamp) }
        let index = patch?.split(separator: "\n").first { $0.hasPrefix("index ") }
        return digest(index.map(String.init) ?? patch ?? "\(added ?? -1):\(deleted ?? -1)")
    }
    var binary: Bool { added == nil }
    var deferred: Bool {
        let name = path.lowercased()
        return (added ?? 0) + (deleted ?? 0) > 1500 ||
            [".lock", "package-lock.json", "pnpm-lock.yaml", ".min.js", ".min.css", ".generated.swift", ".g.dart", ".pb.go", ".map", ".resolved"].contains(where: name.hasSuffix)
    }
}

struct ReviewSnapshot: Sendable {
    let key: ReviewKey
    let defaultBranch: String?
    let base: String
    let files: [ReviewFile]
    let review: Review
}

struct ReviewError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct ReviewGit: Sendable {
    let target: ChangesTarget
    let api: HcAPI

    init(target: ChangesTarget, api: HcAPI) {
        self.target = target
        self.api = api
    }

    private func git(_ dir: String, _ args: [String], allowDifference: Bool = false) async throws -> String {
        try Task.checkCancellation()
        let result = try await api.exec(on: target.machine, argv: ["git", "--no-optional-locks", "--literal-pathspecs", "-C", dir, "-c", "core.quotepath=false"] + args, cwd: nil)
        if result.timedOut { throw ReviewError("Git timed out.") }
        guard result.code == 0 || (allowDifference && result.code == 1) else {
            let message = String(decoding: result.stderr, as: UTF8.self).trimmingCharacters(in: .newlines)
            throw ReviewError(message.isEmpty ? "Git could not read this comparison." : message)
        }
        return String(decoding: result.stdout, as: UTF8.self)
    }

    private func value(_ dir: String, _ args: String...) async throws -> String {
        try await git(dir, args).trimmingCharacters(in: .newlines)
    }

    private func defaultRef(_ root: String) async throws -> (String, String)? {
        let refs = try await value(root, "for-each-ref", "--format=%(refname)", "refs/heads", "refs/remotes/origin")
        let available = Set(refs.split(separator: "\n").map(String.init))
        if available.contains("refs/remotes/origin/HEAD"),
           let ref = try? await value(root, "symbolic-ref", "refs/remotes/origin/HEAD"), available.contains(ref) {
            return (String(ref.dropFirst("refs/remotes/origin/".count)), ref)
        }
        for name in ["main", "master"] {
            for prefix in ["refs/heads/", "refs/remotes/origin/"] where available.contains(prefix + name) {
                return (name, prefix + name)
            }
        }
        return nil
    }

    static func stats(_ text: String) throws -> [ReviewFile] {
        var fields = text.split(separator: "\0").makeIterator()
        var files: [ReviewFile] = []
        while let record = fields.next() {
            let parts = record.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { throw ReviewError("Incomplete Git statistics.") }
            let moved = parts[2].isEmpty
            let old = moved ? fields.next() : nil
            guard let path = moved ? fields.next() : parts[2] else { throw ReviewError("Incomplete rename.") }
            files.append(ReviewFile(path: String(path), oldPath: old.map(String.init), added: Int(parts[0]), deleted: Int(parts[1])))
        }
        return files
    }

    private let diff = ["diff", "--no-ext-diff", "--no-textconv", "--no-color", "--src-prefix=a/", "--dst-prefix=b/", "-M"]

    func snapshot(branch: Bool, whitespace: Bool, loaded: Set<String>, expanded: Set<String>) async throws -> ReviewSnapshot {
        guard target.connected else { throw ReviewError("\(target.machine ?? "This Mac") is disconnected.") }
        let root = try await value(target.directory, "rev-parse", "--show-toplevel")
        let head = try? await value(root, "rev-parse", "--verify", "HEAD")
        let name = try? await value(root, "symbolic-ref", "--short", "HEAD")
        let key = ReviewKey(machine: target.machine, root: root, branch: name ?? head ?? "HEAD")
        let ref = try await defaultRef(root)
        let base: String
        if branch {
            guard let ref, let head else { throw ReviewError("No default branch available for comparison.") }
            base = try await value(root, "merge-base", head, ref.1)
        } else if let head {
            base = head
        } else {
            base = try await value(root, "hash-object", "-t", "tree", "/dev/null")
        }
        var review = try Review.load(from: key.url)
        let flags = diff + (whitespace ? ["-w"] : [])
        var files = try Self.stats(await git(root, flags + ["--numstat", "-z", base, "--"]))
        let others = try await git(root, ["ls-files", "-z", "--others", "--exclude-standard"])
        for entry in others.split(separator: "\0") {
            let path = String(entry)
            guard !path.hasSuffix("/") else { continue }
            let output = try await git(root, flags + ["--numstat", "-z", "--no-index", "--", "/dev/null", path], allowDifference: true)
            if let stat = try Self.stats(output).first {
                files.append(ReviewFile(path: path, added: stat.added, deleted: stat.deleted, untracked: true))
            }
        }
        files.sort { $0.path < $1.path }
        // Keep round trips bounded on remote Machines. Read paths from the same Git output as the patches.
        let small = files.indices.filter { !files[$0].untracked && !files[$0].binary && !files[$0].deferred && !expanded.contains(files[$0].path) }
        for offset in stride(from: 0, to: small.count, by: 24) {
            let group = small.dropFirst(offset).prefix(24)
            let paths = group.flatMap { [files[$0].oldPath, files[$0].path].compactMap { $0 } }
            let args = flags + ["--full-index", "--numstat", "-z", "-p", "-U3", base, "--"] + paths
            if let output = try? await git(root, args), let split = output.range(of: "\0\0"),
               let stats = try? Self.stats(String(output[..<split.lowerBound])) {
                let patches = output[split.upperBound...].components(separatedBy: "\ndiff --git ")
                if patches.count == stats.count {
                    for (n, stat) in stats.enumerated() {
                        guard let i = group.first(where: { files[$0].path == stat.path && files[$0].oldPath == stat.oldPath }) else { continue }
                        files[i].patch = (n == 0 ? "" : "diff --git ") + patches[n] + (n == patches.count - 1 ? "" : "\n")
                    }
                }
            }
        }
        for i in files.indices where files[i].patch == nil {
            let file = files[i]
            if file.binary || file.deferred {
                // Invalidate Viewed even if a large or binary file changes without changing line counts.
                let path = root + "/" + file.path
                let stamp = try await api.exec(on: target.machine, argv: ["sh", "-c",
                    "stat -c '%s %y %z' \"$1\" 2>/dev/null || stat -f '%z %Fm %Fc' \"$1\"", "sh", path], cwd: nil)
                files[i].fileStamp = String(decoding: stamp.stdout, as: UTF8.self)
                if file.binary || !loaded.contains(file.path) { continue }
            }
            files[i].expanded = expanded.contains(file.path)
            let context = files[i].expanded ? "-U999999" : "-U3"
            let paths = [file.oldPath, file.path].compactMap { $0 }
            let args = file.untracked ? ["--no-index", "--", "/dev/null", file.path] : [base, "--"] + paths
            do {
                files[i].patch = try await git(root, flags + [context, "--full-index"] + args, allowDifference: file.untracked)
            } catch is CancellationError { throw CancellationError() }
            catch { files[i].problem = error.localizedDescription }
        }
        try await reconcile(&review, root: root, base: base, files: files)
        try Task.checkCancellation()
        let current = try? await value(root, "symbolic-ref", "--short", "HEAD")
        guard name == current else { throw ReviewError("Branch changed during refresh. Refresh again.") }
        return ReviewSnapshot(key: key, defaultBranch: ref?.0, base: base, files: files, review: review)
    }

    static func containsRemoval(_ note: ReviewComment, in patch: String) -> Bool {
        guard let start = note.start, let end = note.end else { return false }
        var oldLine = 0
        var removed: [String] = []
        for line in patch.components(separatedBy: "\n") {
            if line.hasPrefix("@@ -") {
                oldLine = Int(line.dropFirst(4).prefix(while: { $0.isNumber })) ?? 0
            } else if oldLine > 0 && (line.hasPrefix("-") || line.hasPrefix(" ")) {
                if line.hasPrefix("-"), oldLine >= start, oldLine <= end { removed.append(String(line.dropFirst())) }
                oldLine += 1
            }
        }
        return !removed.isEmpty && removed.joined(separator: "\n") == note.code
    }

    private func reconcile(_ review: inout Review, root: String, base: String, files: [ReviewFile]) async throws {
        var sources: [String: [String]] = [:]
        for i in review.comments.indices {
            let note = review.comments[i]
            guard note.code != nil else { continue }
            if note.removed {
                guard note.base == base else { continue }
                let file = files.first { ($0.oldPath ?? $0.path) == note.path }
                if let patch = file?.patch {
                    review.comments[i].outdated = !Self.containsRemoval(note, in: patch)
                } else if file == nil {
                    let patch = try await git(root, diff + [base, "--", note.path])
                    review.comments[i].outdated = !Self.containsRemoval(note, in: patch)
                }
                continue
            }
            if sources[note.path] == nil {
                let output: String?
                do {
                    output = try await git(root, diff + ["--no-index", "--", "/dev/null", note.path], allowDifference: true)
                } catch is ReviewError {
                    output = nil
                }
                sources[note.path] = output?.components(separatedBy: "\n").drop(while: { !$0.hasPrefix("@@ ") }).dropFirst().filter { $0.hasPrefix("+") }.map { String($0.dropFirst()) } ?? []
            }
            review.comments[i].relocate(in: sources[note.path])
        }
    }
}
