import Foundation

/// Finds the `hc` executable. GUI apps don't get the shell's PATH, so the login shell is asked.
public enum HcLocator {
    /// `HC_PATH` wins, else `loginShellLookup` (`$SHELL -lc 'command -v hc'`); a candidate that isn't an absolute executable path is skipped.
    public static func resolve(env: [String: String], loginShellLookup: () -> String?, isExecutable: (String) -> Bool) -> URL? {
        if let url = usable(env["HC_PATH"], isExecutable) { return url }
        return usable(loginShellLookup(), isExecutable)
    }

    private static func usable(_ candidate: String?, _ isExecutable: (String) -> Bool) -> URL? {
        guard let path = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
              path.hasPrefix("/"), isExecutable(path) else { return nil }
        return URL(filePath: path)
    }
}
