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

    /// The Machine prefix of `address` (`devbox` in `devbox/t1`); nil for the local Mac.
    public var machine: String? {
        address.firstIndex(of: "/").map { String(address[..<$0]) }
    }
}

extension TerminalInfo: Decodable {
    private enum CodingKeys: String, CodingKey {
        case address, argv, cwd, state, status, title, labels, parent, foreground
    }

    private struct Foreground: Decodable { let cwd: String? }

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
        foregroundCwd = try container.decodeIfPresent(Foreground.self, forKey: .foreground)?.cwd
    }
}

/// A Machine from the `machines` array of `terminal.list`.
public struct Machine: Decodable, Sendable, Equatable {
    public let name: String
    /// connecting, connected, needs_login or unreachable.
    public let state: String
}
