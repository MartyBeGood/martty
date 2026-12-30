import MarttyCore
import SwiftUI
import WebKit

@MainActor
@Observable
final class ReviewPanelModel: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    private(set) var snapshot: ReviewSnapshot?
    private(set) var review = Review()
    var branch = false
    var loading = false
    var problem: String?
    var editing = false
    var maximized = false
    var focusOnOpen = false
    var copied = false
    var returnFocus: (() -> Void)?
    private var target: ChangesTarget?
    private var api: HcAPI?
    private var pending = false
    private var job: Task<Void, Never>?
    private var loaded = Set<String>()
    private var expanded = Set<String>()
    private var ready = false
    private var pendingStyle = false
    private var generation = UUID()
    private var mode = "light"
    private var wrap = true
    private var ignoreWhitespace = false
    private var tree = false
    private var font = "monospace"
    private var size = 13.0
    @ObservationIgnored private weak var browser: WKWebView?

    func connect(_ web: WKWebView) {
        browser = web
        ready = false
        web.navigationDelegate = self
        web.configuration.userContentController.add(self, name: "review")
        guard let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Review") else {
            problem = "Missing review renderer."
            return
        }
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === browser else { return }
        ready = true
        render()
        if focusOnOpen {
            webView.window?.makeFirstResponder(webView)
            focusOnOpen = false
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        editing = false
        ready = false
        webView.reload()
    }

    func style(dark: Bool, wrap: Bool, tree: Bool, ignoreWhitespace: Bool) {
        let previous = (mode, self.wrap, self.tree, font, size)
        font = "monospace"
        size = 13
        mode = dark ? "dark" : "light"
        self.wrap = wrap
        self.tree = tree
        let changed = self.ignoreWhitespace != ignoreWhitespace
        self.ignoreWhitespace = ignoreWhitespace
        let directory = ConfigPaths.directory(env: ProcessInfo.processInfo.environment, home: NSHomeDirectory())
        if let text = try? String(contentsOf: directory.appending(path: "terminal.conf"), encoding: .utf8) {
            for line in text.components(separatedBy: .newlines) {
                let pair = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\""))) }
                guard pair.count == 2 else { continue }
                if pair[0] == "font-family", !pair[1].isEmpty { font = pair[1] }
                if pair[0] == "font-size", let points = Double(pair[1]), points > 0, points < 150 { size = points }
            }
        }
        if changed, target != nil { refresh() } else if previous != (mode, wrap, tree, font, size) {
            if editing { pending = true; pendingStyle = true } else { render() }
        }
    }

    func update(_ target: ChangesTarget?, api: HcAPI?) {
        if self.target != target {
            if !editing {
                snapshot = nil
                review = Review()
                generation = UUID()
            }
            loaded.removeAll()
            expanded.removeAll()
        }
        self.target = target
        self.api = api
        refresh()
    }

    func refresh() {
        job?.cancel()
        if editing { pending = true; return }
        pending = false
        problem = nil
        guard let target, let api else {
            snapshot = nil
            review = Review()
            loading = false
            problem = target == nil ? "No focused terminal." : "Not connected to hc."
            return
        }
        loading = true
        job = Task {
            defer { if !Task.isCancelled { loading = false } }
            do {
                let git = ReviewGit(target: target, api: api)
                let result = try await git.snapshot(branch: branch, whitespace: ignoreWhitespace, loaded: loaded, expanded: expanded)
                try Task.checkCancellation()
                guard !editing else { pending = true; return }
                try display(result)
            } catch {
                guard !Task.isCancelled else { return }
                problem = error.localizedDescription
                snapshot = nil
                review = Review()
                generation = UUID()
            }
        }
    }

    func display(_ result: ReviewSnapshot) throws {
        if snapshot?.key != result.key { generation = UUID() }
        let redraw = snapshot?.key != result.key || snapshot?.files != result.files ||
            snapshot?.base != result.base || review != result.review || pendingStyle
        snapshot = result
        review = result.review
        for file in result.files where review.viewed[file.path] != nil {
            if review.viewed[file.path] != file.fingerprint { review.viewed[file.path] = nil }
        }
        if review != (try Review.load(from: result.key.url)) { try review.save(to: result.key.url) }
        if redraw { render() }
    }

    private func render() {
        guard ready, let snapshot else { return }
        pendingStyle = false
        send("display", ["files": snapshot.files, "review": review, "base": snapshot.base,
                         "mode": mode, "wrap": wrap, "tree": tree, "font": font, "size": size,
                         "generation": generation.uuidString])
    }

    private func send(_ action: String, _ values: [String: any Encodable] = [:]) {
        guard ready, let browser else { return }
        do {
            let data = try values.mapValues { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0), options: .fragmentsAllowed) }
            browser.callAsyncJavaScript("window.review(action, data)", arguments: ["action":action,"data":data], in: nil, in: .page) { [weak self] result in
                if case .failure(let error) = result { self?.problem = error.localizedDescription }
            }
        } catch { problem = error.localizedDescription }
    }

    func command(_ action: String) {
        browser?.window?.makeFirstResponder(browser)
        send(action)
    }

    var pasteboard: NSPasteboard = .general

    func copyReview() {
        guard !review.comments.isEmpty else { return }
        pasteboard.clearContents()
        copied = pasteboard.setString(review.prompt, forType: .string)
        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
    }

    func clear(outdatedOnly: Bool) {
        if outdatedOnly { review.comments.removeAll(where: \.outdated) }
        else { review = Review() }
        persist()
    }

    private func persist() {
        guard let snapshot else { return }
        do {
            try review.save(to: snapshot.key.url)
            send("notes", ["review":review])
            if loading || pending { refresh() }
        } catch { problem = error.localizedDescription }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === browser, message.frameInfo.isMainFrame,
              let data = message.body as? [String: Any], let action = data["action"] as? String,
              data["generation"] as? String == generation.uuidString, let snapshot else { return }
        let file = snapshot.files.first { $0.path == data["path"] as? String }
        switch action {
        case "focus": returnFocus?()
        case "copy": copyReview()
        case "edit":
            editing = true
            // A focused HTML textarea also needs the web view to own the window's keyboard.
            if let browser, let window = browser.window, !window.hasTextOrReviewFocus {
                window.makeFirstResponder(browser)
            }
        case "cancel":
            editing = false
            if pending { refresh() }
        case "save":
            editing = false
            guard let text = data["text"] as? String, !text.isEmpty else { return }
            if let index = review.comments.firstIndex(where: { $0.id.uuidString == data["id"] as? String }) {
                review.comments[index].text = text
            } else if let file {
                let removed = data["removed"] as? Bool ?? false
                let start = data["start"] as? Int
                let path = removed ? file.oldPath ?? file.path : file.path
                review.comments.append(ReviewComment(path: path, text: text, code: data["code"] as? String,
                    start: start, end: data["end"] as? Int, removed: removed,
                    base: removed ? snapshot.base : nil, originalStart: start,
                    diffExcerpt: data["diffExcerpt"] as? String, originalPath: file.oldPath,
                    removedStart: data["removedStart"] as? Int, removedEnd: data["removedEnd"] as? Int))
            }
            persist()
        case "delete":
            review.comments.removeAll { $0.id.uuidString == data["id"] as? String }
            persist()
        case "viewed":
            guard let file else { return }
            review.viewed[file.path] = review.viewed[file.path] == nil ? file.fingerprint : nil
            persist()
        case "load", "expand":
            guard let file, !file.binary else { return }
            loaded.insert(file.path)
            if action == "expand" { expanded.insert(file.path) }
            refresh()
        default: break
        }
    }
}

struct ReviewBrowser: NSViewRepresentable {
    let model: ReviewPanelModel

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        model.connect(web)
        return web
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    static func dismantleNSView(_ web: WKWebView, coordinator: ()) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "review")
    }
}
