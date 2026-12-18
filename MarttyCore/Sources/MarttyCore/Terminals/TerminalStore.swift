public enum TerminalChange: Equatable, Sendable {
    case added(String)
    case removed(String)
    case finished(String)
    case statusChanged(String, from: String?, to: String?)
    case updated(String)
    case lost(String)
    case restarted(String)
    case resynced
}

/// The known terminals by address, kept current by the event feed.
public struct TerminalStore: Sendable {
    public private(set) var terminals: [String: TerminalInfo] = [:]

    public init() {}

    /// Applies a feed message and says what changed. Events for addresses the store doesn't know (other than `created`) change nothing.
    public mutating func apply(_ message: FeedMessage) -> [TerminalChange] {
        switch message {
        case .snapshot(let list):
            terminals = Dictionary(list.map { ($0.address, $0) }, uniquingKeysWith: { $1 })
            return [.resynced]
        case .event(.created(let info)):
            terminals[info.address] = info
            return [.added(info.address)]
        case .event(.foreground(let address, let pid, let name, let cwd)):
            return update(address) {
                $0.foregroundPid = pid
                $0.foregroundName = name
                $0.foregroundCwd = cwd
            }
        case .event(.status(let address, let status)):
            let from = terminals[address]?.status?.state
            // hc's `turn` event follows a status event; mirroring its rule keeps `turn` right in between.
            let changes = update(address) {
                if from == "working", let status, status.state != "working" { $0.turn += 1 }
                $0.status = status
            }
            return changes.isEmpty || from == status?.state ? changes : [.statusChanged(address, from: from, to: status?.state)]
        case .event(.turn(let address, let turn)):
            return update(address) { $0.turn = turn }
        case .event(.title(let address, let title)):
            return update(address) { $0.title = title }
        case .event(.labels(let address, let labels)):
            return update(address) { $0.labels = labels }
        case .event(.finished(let address)):
            return update(address) { $0.state = "finished" }.map { _ in .finished(address) }
        case .event(.removed(let address)):
            return terminals.removeValue(forKey: address) == nil ? [] : [.removed(address)]
        case .event(.lost(let address)):
            return terminals[address] == nil ? [] : [.lost(address)]
        case .event(.restarted(let address)):
            // TODO: a restarted Terminal counts as busy until the next resync; upgrade path: re-read it with terminal.get after restarted.
            return update(address) {
                $0.pid = nil
                $0.foregroundPid = nil
                $0.foregroundName = nil
            }.map { _ in .restarted(address) }
        case .event(.other):
            return []
        }
    }

    private mutating func update(_ address: String, _ change: (inout TerminalInfo) -> Void) -> [TerminalChange] {
        guard terminals[address] != nil else { return [] }
        change(&terminals[address]!)
        return [.updated(address)]
    }
}
