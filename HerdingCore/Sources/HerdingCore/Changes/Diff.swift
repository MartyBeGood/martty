/// One line of `git diff` output, classified for colouring.
public struct DiffLine: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case fileHeader, hunkHeader, added, removed, context, other
    }

    public let kind: Kind
    public let text: String

    /// Lines before a file's first hunk are its header (except "Binary files … differ"); inside a hunk the first character decides.
    public static func parse(_ text: String) -> [DiffLine] {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        if lines.last?.isEmpty == true { lines.removeLast() }
        var inHunk = false
        return lines.map { line in
            let kind: Kind
            if line.hasPrefix("diff ") {
                inHunk = false
                kind = .fileHeader
            } else if line.hasPrefix("@@") {
                inHunk = true
                kind = .hunkHeader
            } else if !inHunk {
                kind = line.hasPrefix("Binary files ") ? .other : .fileHeader
            } else {
                kind = switch line.first {
                case "+": .added
                case "-": .removed
                case " ": .context
                default: .other
                }
            }
            return DiffLine(kind: kind, text: String(line))
        }
    }
}
