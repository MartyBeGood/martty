import Foundation

/// Finds the `hc` executable. GUI apps don't get the shell's PATH, so the login shell is asked.
public enum HcLocator {
    /// `HC_PATH` wins, else `loginShellLookup` (`$SHELL -ilc '/usr/bin/which hc'`); a candidate that isn't an absolute executable path is skipped.
    public static func resolve(env: [String: String], loginShellLookup: () -> String?, isExecutable: (String) -> Bool) -> URL? {
        if let url = usable(env["HC_PATH"], isExecutable) { return url }
        return usable(loginShellLookup(), isExecutable)
    }

    /// Asks `shell`, run interactive as well as login (zsh users often extend PATH in .zshrc, which a login shell alone skips), where `hc` is on its PATH. `/usr/bin/which` ignores aliases, and its answer goes to a file because startup files may print or leave background jobs holding stdout.
    public static func loginShellLookup(shell: String, env: [String: String]) -> String? {
        let result = FileManager.default.temporaryDirectory.appending(path: "martty-hc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: result) }
        let process = Process()
        process.executableURL = URL(filePath: shell)
        process.arguments = ["-ilc", "/usr/bin/which hc > '\(result.path)'"]
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return try? String(contentsOf: result, encoding: .utf8)
    }

    private static func usable(_ candidate: String?, _ isExecutable: (String) -> Bool) -> URL? {
        guard let path = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
              path.hasPrefix("/"), isExecutable(path) else { return nil }
        return URL(filePath: path)
    }
}
