/// A terminal fact change from an `event` notification.
public enum HcEvent: Sendable, Equatable {
    case created(TerminalInfo)
    case foreground(terminal: String, pid: Int32?, name: String?, cwd: String?)
    case status(terminal: String, TerminalInfo.Status?)
    case turn(terminal: String, UInt64)
    case title(terminal: String, String?)
    case labels(terminal: String, [String: String])
    case finished(terminal: String)
    case removed(terminal: String)
    case lost(terminal: String)
    case restarted(terminal: String)
    case other(type: String)

    struct MissingTerminal: Error {
        let type: String
    }

    /// Decodes an event's `data` by its `type`; a type this app doesn't use becomes `.other`.
    public static func decode(type: String, terminal: String?, data: JSONValue) throws -> HcEvent {
        func address() throws -> String {
            guard let terminal else { throw MissingTerminal(type: type) }
            return terminal
        }
        switch type {
        case "created":
            return .created(try data.decode(TerminalInfo.self))
        case "foreground":
            struct Foreground: Decodable { let pid: Int32?; let name: String?; let cwd: String? }
            let foreground = try data.decode(Foreground?.self)
            return .foreground(terminal: try address(), pid: foreground?.pid, name: foreground?.name, cwd: foreground?.cwd)
        case "status":
            struct Data: Decodable { let status: TerminalInfo.Status? }
            return .status(terminal: try address(), try data.decode(Data.self).status)
        case "turn":
            struct Data: Decodable { let turn: UInt64 }
            return .turn(terminal: try address(), try data.decode(Data.self).turn)
        case "title":
            struct Data: Decodable { let title: String? }
            return .title(terminal: try address(), try data.decode(Data.self).title)
        case "labels":
            struct Data: Decodable { let labels: [String: String] }
            return .labels(terminal: try address(), try data.decode(Data.self).labels)
        case "finished":
            return .finished(terminal: try address())
        case "removed":
            return .removed(terminal: try address())
        case "lost":
            return .lost(terminal: try address())
        case "restarted":
            return .restarted(terminal: try address())
        default:
            return .other(type: type)
        }
    }
}
