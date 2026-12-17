import AppKit
import HerdingCore
import os
import UserNotifications

private let log = Logger(subsystem: "local.herding-ghosts", category: "notifier")

/// Posts a macOS notification when an Agent becomes blocked or done while the app is inactive; clicking one focuses its Pane.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private let controller: WorkspaceController
    private let enabled: () -> Bool

    init(controller: WorkspaceController, enabled: @escaping () -> Bool) {
        self.controller = controller
        self.enabled = enabled
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    func statusChanged(_ terminal: TerminalInfo, from previous: String?) {
        guard let (title, body) = notification(for: terminal, from: previous, appActive: NSApp.isActive, enabled: enabled(), place: place(of: terminal.address)) else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["terminal": terminal.address]
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        Task {
            let center = UNUserNotificationCenter.current()
            do {
                // Asked on first use; checked every time so a later change in System Settings applies.
                if await center.notificationSettings().authorizationStatus == .notDetermined {
                    guard try await center.requestAuthorization(options: [.alert, .sound]) else { return }
                }
                try await center.add(request)
            } catch {
                log.error("posting a notification failed: \(error, privacy: .public)")
            }
        }
    }

    /// "Space / Tab" for the sidebar row that shows the Terminal: its Tab, the Tab it is nested under, or Unsorted.
    private func place(of terminal: String) -> String {
        let tab = controller.layout.locate(terminal: terminal)?.1
        for section in controller.sidebarSections {
            for row in section.rows {
                switch row.kind {
                case .tab(let id) where id == tab:
                    return "\(section.title) / \(row.title)"
                case .child(terminal, let parentTab):
                    let parent = section.rows.first { $0.kind == .tab(parentTab) }?.title ?? ""
                    return "\(section.title) / \(parent)"
                case .unsorted(terminal):
                    return "\(section.title) / \(row.title)"
                default:
                    continue
                }
            }
        }
        return terminal
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let terminal = response.notification.request.content.userInfo["terminal"] as? String else { return }
        await MainActor.run {
            NSApp.activate()
            Task { await controller.open(terminal: terminal) }
        }
    }
}
