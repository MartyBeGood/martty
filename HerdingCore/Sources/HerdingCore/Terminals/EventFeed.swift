import os

private let log = Logger(subsystem: "local.herding-ghosts", category: "hc")

public enum FeedMessage: Sendable, Equatable {
    case snapshot([TerminalInfo])
    case event(HcEvent)
}

/// The terminal feed of one `events.subscribe` connection.
public enum EventFeed {
    private struct Snapshot: Decodable, Sendable {
        let seq: UInt64
        let terminals: [TerminalInfo]
    }

    private struct EventParams: Decodable {
        let type: String
        let terminal: String?
        let seq: UInt64
        let data: JSONValue?
    }

    /// Subscribes to every terminal and yields the snapshot, then each event above the last snapshot's `seq`. A `missed` notification yields its fresh snapshot and raises that floor. Throws `HcClosed` when the connection ends.
    public static func messages(_ connection: HcConnection) async throws -> AsyncThrowingStream<FeedMessage, Error> {
        let subscribed: Snapshot = try await connection.call("events.subscribe", [String: String]())
        return AsyncThrowingStream { continuation in
            continuation.yield(.snapshot(subscribed.terminals))
            let task = Task {
                var floor = subscribed.seq
                for await notification in connection.notifications {
                    do {
                        switch notification.method {
                        case "event":
                            let params = try notification.params.decode(EventParams.self)
                            guard params.seq > floor else { continue }
                            continuation.yield(.event(try HcEvent.decode(type: params.type, terminal: params.terminal, data: params.data ?? .null)))
                        case "missed":
                            // `missed` carries a fresh snapshot shaped like the `events.subscribe` result; derived from `hc schema` at the time of writing (2026-12-17, hc 0.1.23), never observed.
                            let snapshot = try notification.params.decode(Snapshot.self)
                            floor = snapshot.seq
                            continuation.yield(.snapshot(snapshot.terminals))
                        default:
                            break // heartbeat
                        }
                    } catch {
                        log.error("skipping undecodable hc \(notification.method, privacy: .public) notification: \(String(describing: error), privacy: .public)")
                    }
                }
                continuation.finish(throwing: HcClosed())
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
