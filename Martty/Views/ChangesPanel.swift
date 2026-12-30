import MarttyCore
import SwiftUI

struct ChangesPanel: View {
    let controller: WorkspaceController
    @Bindable var model: ReviewPanelModel
    let leadingInset: CGFloat
    @Environment(\.colorScheme) private var scheme
    @AppStorage("review.wrap") private var wrap = true
    @AppStorage("review.tree") private var tree = false
    @AppStorage("review.ignoreWhitespace") private var ignoreWhitespace = false
    @State private var confirmClear = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Picker("Changes", selection: $model.branch) {
                    Text("Uncommitted").tag(false)
                    Text("vs " + (model.snapshot?.defaultBranch ?? "default")).tag(true)
                }
                .labelsHidden().pickerStyle(.menu).fixedSize()
                .disabled(model.editing)
                Spacer(minLength: 0)
                if model.loading { ProgressView().controlSize(.small) }
                Button("Refresh", systemImage: "arrow.clockwise") { model.refresh() }
                Button("File tree", systemImage: "list.bullet.indent") { tree.toggle() }
                    .foregroundStyle(tree ? Color.accentColor : .secondary)
                    .disabled(model.editing)
                Menu {
                    Toggle("Wrap lines", isOn: $wrap)
                    Toggle("Ignore whitespace", isOn: $ignoreWhitespace)
                    Button("Collapse all") { model.command("collapse") }
                    Button("Expand all") { model.command("expandAll") }
                    Button("Keyboard shortcuts") { model.command("help") }
                    Divider()
                    Button("Clear Review…", role: .destructive) { confirmClear = true }
                } label: { Label("Options", systemImage: "ellipsis.circle") }
                .menuIndicator(.hidden).fixedSize().disabled(model.editing)
                Button(model.maximized ? "Restore" : "Maximize", systemImage: model.maximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                    model.focusOnOpen = true
                    model.maximized.toggle()
                }.disabled(model.editing)
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
            .padding(.horizontal, 9)
            .padding(.leading, leadingInset)
            .frame(height: TitleBar.height)
            .dragsWindow()
            if let snapshot = model.snapshot {
                HStack(spacing: 8) {
                    let count = snapshot.files.filter { model.review.viewed[$0.path] != nil }.count
                    Text("\(count)/\(snapshot.files.count) viewed")
                        .foregroundStyle(.secondary).font(.caption)
                        .help(snapshot.key.root + " · " + snapshot.key.branch)
                    Spacer(minLength: 0)
                    if model.review.comments.contains(where: \.outdated) {
                        Button { model.clear(outdatedOnly: true) } label: { Image(systemName: "trash") }
                            .help("Delete all outdated comments").disabled(model.editing)
                    }
                    Button { model.command("overview") } label: {
                        Label("\(model.review.comments.count)", systemImage: "bubble.left")
                    }.help("Review comments").disabled(model.editing)
                    Button(model.copied ? "Copied" : "Copy Review") { model.copyReview() }
                        .disabled(model.review.comments.isEmpty)
                        .help("Copy all comments as a prompt (y)")
                }
                .buttonStyle(.borderless).padding(.horizontal, 10).padding(.bottom, 8)
            }
            Divider()
            if let problem = model.problem {
                Text(problem).foregroundStyle(.secondary).textSelection(.enabled).padding()
            }
            ReviewBrowser(model: model)
                .opacity(model.snapshot == nil ? 0 : 1)
                .allowsHitTesting(model.snapshot != nil)
        }
        .onChange(of: [scheme == .dark, wrap, tree, ignoreWhitespace], initial: true) { style() }
        .onChange(of: controller.changesTrigger, initial: true) {
            model.update(controller.changesTarget, api: controller.api)
        }
        .onChange(of: controller.appActive) { if controller.appActive { style(); model.refresh() } }
        .onChange(of: model.branch) { model.refresh() }
        .confirmationDialog("Clear all comments and viewed marks?", isPresented: $confirmClear) {
            Button("Clear Review", role: .destructive) { model.clear(outdatedOnly: false) }
        }
    }

    private func style() {
        model.style(dark: scheme == .dark, wrap: wrap, tree: tree, ignoreWhitespace: ignoreWhitespace)
    }
}
