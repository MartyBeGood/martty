/// How a file changed.
public enum ChangeKind: Sendable, Equatable {
    case added, modified, deleted, renamed, copied, typeChanged, conflicted
}

public struct FileChange: Sendable, Equatable {
    public let path: String
    /// The path before a rename or copy.
    public let originalPath: String?
    public let kind: ChangeKind
}

/// The changes panel's three lists.
public enum ChangeListKind: Sendable, Equatable, CaseIterable {
    case staged, unstaged, untracked
}

/// A repository's branch and its staged, unstaged and untracked files.
public struct ChangeList: Sendable, Equatable {
    /// nil when HEAD is detached.
    public var branch: String?
    public var staged: [FileChange] = []
    public var unstaged: [FileChange] = []
    public var untracked: [FileChange] = []

    public subscript(list: ChangeListKind) -> [FileChange] {
        switch list {
        case .staged: staged
        case .unstaged: unstaged
        case .untracked: untracked
        }
    }

    public var isEmpty: Bool {
        staged.isEmpty && unstaged.isEmpty && untracked.isEmpty
    }

    /// Reads `git status --porcelain=v2 --branch -z --untracked-files=all`. A file changed in both the index and the worktree is in both lists; an unmerged file is Unstaged, conflicted.
    public static func parse(porcelainV2 output: String) -> ChangeList {
        var list = ChangeList()
        var records = output.split(separator: "\0")[...]
        func add(_ xy: Substring, path: Substring, original: Substring?) {
            func change(_ code: Character?) -> FileChange? {
                let kind: ChangeKind? = switch code {
                case "A": .added
                case "M": .modified
                case "D": .deleted
                case "R": .renamed
                case "C": .copied
                case "T": .typeChanged
                default: nil
                }
                guard let kind else { return nil }
                let moved = kind == .renamed || kind == .copied
                return FileChange(path: String(path), originalPath: moved ? original.map(String.init) : nil, kind: kind)
            }
            if let staged = change(xy.first) { list.staged.append(staged) }
            if let unstaged = change(xy.dropFirst().first) { list.unstaged.append(unstaged) }
        }
        while let record = records.popFirst() {
            switch record.first {
            case "#":
                let prefix = "# branch.head "
                if record.hasPrefix(prefix) {
                    let head = record.dropFirst(prefix.count)
                    list.branch = head == "(detached)" ? nil : String(head)
                }
            case "1":
                let fields = record.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false)
                if fields.count == 9 { add(fields[1], path: fields[8], original: nil) }
            case "2":
                // The original path follows as its own record.
                let fields = record.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: false)
                let original = records.popFirst()
                if fields.count == 10 { add(fields[1], path: fields[9], original: original) }
            case "u":
                let fields = record.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
                if fields.count == 11 { list.unstaged.append(FileChange(path: String(fields[10]), originalPath: nil, kind: .conflicted)) }
            case "?":
                list.untracked.append(FileChange(path: String(record.dropFirst(2)), originalPath: nil, kind: .added))
            default:
                continue
            }
        }
        return list
    }
}
