import Foundation

/// Builds the shell text Ghostty runs in a Pane's surface: `hc attach` for one Terminal.
enum AttachCommand {
    struct InvalidPath: Error, Equatable {
        let path: String
    }

    /// Ghostty runs a surface command as shell text, so each argument is single-quoted.
    static func make(hcPath: URL, address: String) throws -> String {
        // relativePath keeps a relative URL relative (path would resolve it against the current directory).
        let path = hcPath.relativePath
        guard hcPath.isFileURL, path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) else {
            throw InvalidPath(path: path)
        }
        return "\(quote(path)) attach --history 2000 \(quote(address))"
    }

    private static func quote(_ argument: String) -> String {
        "'" + argument.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}
