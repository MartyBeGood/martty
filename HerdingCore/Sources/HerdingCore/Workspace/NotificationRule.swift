/// The macOS notification for a status change, or nil: only when enabled, the app is inactive, and the Terminal just became blocked or done. Title: `place` ("Space / Tab"); body: the status message, else "Blocked" or "Done".
public func notification(for terminal: TerminalInfo, from previous: String?, appActive: Bool, enabled: Bool, place: String) -> (title: String, body: String)? {
    guard enabled, !appActive, let status = terminal.status, status.state != previous else { return nil }
    let fallback: String
    switch status.state {
    case "blocked": fallback = "Blocked"
    case "done": fallback = "Done"
    default: return nil
    }
    let body = status.msg.flatMap { $0.isEmpty ? nil : $0 } ?? fallback
    return (place, body)
}
