import MarttyCore
import SwiftUI

struct SidebarProgramIcon: View {
    let row: SidebarRow

    private static func appIcon(_ id: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    private static let chatGPT = appIcon("com.openai.codex")
    private static let claude = appIcon("com.anthropic.claudefordesktop")

    var body: some View {
        let layers = min(3, row.paneCount)
        ZStack {
            ForEach(0..<layers, id: \.self) { layer in
                tile.offset(y: CGFloat(2 * layer - layers + 1))
            }
        }
        .frame(width: 20, height: 20)
        .overlay(alignment: .topTrailing) {
            if let status = row.status, status != .idle {
                let color: Color = switch status {
                case .working: .blue
                case .done: .green
                case .error: .red
                case .blocked: .orange
                case .idle: .clear
                }
                Circle().fill(color.gradient)
                    .frame(width: 7, height: 7)
                    .overlay(Circle().stroke(.black.opacity(0.35), lineWidth: 0.5))
                    .shadow(radius: 1, y: 1)
                    .accessibilityLabel(String(describing: status))
            }
        }
    }

    @ViewBuilder private var tile: some View {
        let app = row.icon == .openAI ? Self.chatGPT : row.icon == .claude ? Self.claude : nil
        if let app {
            Image(nsImage: app).resizable().frame(width: 24, height: 24).accessibilityHidden(true)
        } else {
            let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
            let terminal = row.icon == .terminal
            let editor = row.icon == .neovim
            shape.fill((terminal ? Color(white: 0.19) : editor ? .cyan : .white).gradient)
                .frame(width: 20, height: 16)
                .overlay(shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.6))
                .overlay {
                    Group {
                        if terminal { Text(">_").monospaced() }
                        else if editor { Text("N") }
                        else { Image(systemName: "sparkles") }
                    }
                        .font(.system(size: 10, weight: editor ? .black : .semibold))
                        .foregroundStyle(terminal ? Color(red: 0.4, green: 1, blue: 0.5) : editor ? .white : .black)
                        .accessibilityHidden(true)
                }
                .shadow(color: .black.opacity(0.55), radius: 0.6, y: 0.5)
        }
    }
}
