/// One `hc` terminal as `terminal.list`, `events.subscribe` and `created` events describe it.
public struct TerminalInfo: Sendable, Equatable {
    /// One OSC 7501 record: the program's own word for what it's doing.
    public struct Status: Decodable, Sendable, Equatable {
        public var app: String?
        /// idle, working, done, blocked or error.
        public var state: String
        public var msg: String?
        public var title: String?
        /// permission, question or auth (blocked only).
        public var kind: String?
    }

    public var address: String
    public var argv: [String]
    public var cwd: String?
    /// "live" or "finished".
    public var state: String
    public var status: Status?
    public var title: String?
    public var labels: [String: String]
    public var parent: String?
    /// The foreground process's directory (`foreground.cwd`).
    public var foregroundCwd: String?
    /// Goes up each time the status leaves `working`; absent = 0.
    public var turn: UInt64 = 0
    /// The terminal's own process; nil until it has one (and after a restart, until a `foreground` event).
    public var pid: Int32?
    /// The foreground process group's leader and name.
    public var foregroundPid: Int32?
    public var foregroundName: String?
    /// hc ends this terminal when its parent ends; absent = false.
    public var dieWithParent = false

    /// Whether the terminal sits at an idle shell prompt: its shell is the foreground process and no status says it is busy.
    public var isQuiet: Bool {
        guard let pid, let foregroundPid, pid == foregroundPid else { return false }
        let name = foregroundName ?? argv.first.map { String($0.split(separator: "/").last ?? "") }
        return name.map(Self.shells.contains) == true && !["working", "blocked"].contains(status?.state)
    }

    private static let shells: Set<String> = ["sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "nu"]

    /// Whether this is a done whose turn the user has already seen (`martty.seen` names that turn).
    public var isSeen: Bool {
        status?.state == "done" && labels["martty.seen"] == String(turn)
    }

    /// The Machine prefix of `address` (`devbox` in `devbox/t1`); nil for the local Mac.
    public var machine: String? {
        address.firstIndex(of: "/").map { String(address[..<$0]) }
    }
}

extension TerminalInfo: Decodable {
    private enum CodingKeys: String, CodingKey {
        case address, argv, cwd, state, status, title, labels, parent, foreground, turn, pid
        case dieWithParent = "die_with_parent"
    }

    private struct Foreground: Decodable { let pid: Int32?; let name: String?; let cwd: String? }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        address = try container.decode(String.self, forKey: .address)
        argv = try container.decode([String].self, forKey: .argv)
        cwd = try container.decodeIfPresent(String.self, forKey: .cwd)
        state = try container.decode(String.self, forKey: .state)
        status = try container.decodeIfPresent(Status.self, forKey: .status)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        labels = try container.decodeIfPresent([String: String].self, forKey: .labels) ?? [:]
        parent = try container.decodeIfPresent(String.self, forKey: .parent)
        let foreground = try container.decodeIfPresent(Foreground.self, forKey: .foreground)
        foregroundCwd = foreground?.cwd
        foregroundPid = foreground?.pid
        foregroundName = foreground?.name
        turn = try container.decodeIfPresent(UInt64.self, forKey: .turn) ?? 0
        pid = try container.decodeIfPresent(Int32.self, forKey: .pid)
        dieWithParent = try container.decodeIfPresent(Bool.self, forKey: .dieWithParent) ?? false
    }
}

/// A Machine from the `machines` array of `terminal.list`.
public struct Machine: Decodable, Sendable, Equatable {
    public let name: String
    /// connecting, connected, needs_login or unreachable.
    public let state: String
}
