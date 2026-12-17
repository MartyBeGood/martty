import HerdingCore
import SwiftUI

/// The focused Pane's git changes: root and branch, the Staged, Unstaged and Untracked lists, and the selected file's diff. Read-only; it refreshes while shown, never by polling.
struct ChangesPanel: View {
    let controller: WorkspaceController
    @State private var model = ChangesModel()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: controller.changesTrigger, initial: true) { refresh() }
    }

    private func refresh() {
        Task { await model.refresh(controller.changesTarget, api: controller.api) }
    }

    private var header: some View {
        HStack(spacing: 6) {
            if case .loaded(let root, let list) = model.state {
                VStack(alignment: .leading, spacing: 1) {
                    Text(shownRoot(root))
                        .lineLimit(1)
                        .truncationMode(.head)
                    Text(list.branch ?? "detached HEAD")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .help(root)
            } else {
                Text("Changes")
            }
            Spacer()
            Button(action: refresh) {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Refresh")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    /// `~`-abbreviated on this Mac; another Machine's path as it is.
    private func shownRoot(_ root: String) -> String {
        controller.changesTarget?.machine == nil ? (root as NSString).abbreviatingWithTildeInPath : root
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .noPane:
            message("No Pane")
        case .disconnected(let machine):
            message("\(machine) is not connected")
        case .notRepository:
            message("Not a git repository")
        case .failed(let text):
            message(text)
        case .loaded(_, let list) where list.isEmpty:
            message("No changes")
        case .loaded(_, let list):
            VSplitView {
                lists(list)
                    .frame(minHeight: 80)
                diffView
                    .frame(minHeight: 80)
            }
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .textSelection(.enabled)
            .padding()
    }

    private func lists(_ list: ChangeList) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(ChangeListKind.allCases, id: \.self) { kind in
                    let files = list[kind]
                    if !files.isEmpty {
                        Text("\(kind.title) (\(files.count))")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(.secondary)
                            .padding(.top, 6)
                        ForEach(files, id: \.path) { file in
                            fileRow(file, in: kind)
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func fileRow(_ file: FileChange, in kind: ChangeListKind) -> some View {
        let selected = model.selection == ChangeSelection(list: kind, path: file.path)
        return HStack(spacing: 6) {
            Text(file.kind.letter)
                .font(.system(.caption, design: .monospaced))
                .fontWeight(.bold)
                .foregroundStyle(file.kind.color)
                .frame(width: 14)
                .help(file.kind.name)
            Text(file.originalPath.map { "\($0) → \(file.path)" } ?? file.path)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(selected ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .onTapGesture {
            Task { await model.select(list: kind, path: file.path) }
        }
    }

    @ViewBuilder
    private var diffView: some View {
        if let diff = model.diff {
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(diff.enumerated()), id: \.offset) { _, line in
                        Text(line.text.isEmpty ? " " : line.text)
                            .foregroundStyle(line.kind.color)
                            .fontWeight(line.kind == .fileHeader ? .semibold : .regular)
                    }
                }
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .padding(8)
            }
        } else {
            message(model.selection == nil ? "Select a file to see its diff" : "Loading…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

extension ChangeListKind {
    var title: String {
        switch self {
        case .staged: "Staged"
        case .unstaged: "Unstaged"
        case .untracked: "Untracked"
        }
    }
}

extension ChangeKind {
    var letter: String {
        switch self {
        case .added: "A"
        case .modified: "M"
        case .deleted: "D"
        case .renamed: "R"
        case .copied: "C"
        case .typeChanged: "T"
        case .conflicted: "U"
        }
    }

    var name: String {
        switch self {
        case .added: "added"
        case .modified: "modified"
        case .deleted: "deleted"
        case .renamed: "renamed"
        case .copied: "copied"
        case .typeChanged: "type changed"
        case .conflicted: "conflicted"
        }
    }

    var color: Color {
        switch self {
        case .added: .green
        case .modified: .orange
        case .deleted, .conflicted: .red
        case .renamed, .copied: .blue
        case .typeChanged: .purple
        }
    }
}

extension DiffLine.Kind {
    var color: Color {
        switch self {
        case .added: .green
        case .removed: .red
        case .hunkHeader, .fileHeader, .other: .secondary
        case .context: .primary
        }
    }
}
