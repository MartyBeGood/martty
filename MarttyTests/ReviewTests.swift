import MarttyCore
import Testing
import WebKit
@testable import Martty

struct ReviewTests {
    @Test func relocationAndPrompt() throws {
        var note = ReviewComment(path: "a.swift", text: "Why?", code: "a\nb", start: 1, end: 2, originalStart: 1)
        note.relocate(in: ["x", "a", "b"])
        #expect(note.reference == "@a.swift:2-3")
        note.relocate(in: ["a", "b", "a", "b"])
        #expect(note.reference == "@a.swift:1-2 (outdated)")
        let removed = ReviewComment(path: "old.md", text: "restore", code: "```", start: 4, end: 4, removed: true)
        let review = Review(comments: [note, removed, ReviewComment(path: "image.png", text: "check")])
        #expect(review.prompt.contains("@old.md:4 (removed)"))
        #expect(ReviewGit.containsRemoval(removed, in: "@@ -3,2 +3 @@\n abc\n-```\n"))
        #expect(!ReviewGit.containsRemoval(removed, in: "@@ -3,2 +3 @@\n-```\n abc\n"))
        #expect(review.prompt.contains("````\n```\n````"))
        #expect(review.prompt.contains("@image.png\n\ncheck"))
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try review.save(to: url)
        #expect(try Review.load(from: url) == review)
    }

    @Test func statsAndKeys() throws {
        let files = try ReviewGit.stats("0\t0\t\0old\0new\0-\t-\timage\0" + "5\t0\tpath\tname\0")
        #expect(files.map(\.path) == ["new", "image", "path\tname"])
        #expect(files[0].oldPath == "old")
        #expect(files[1].binary)
        #expect(ReviewFile(path: "a.lock", added: 2).deferred)
        let key = ReviewKey(machine: nil, root: "/repo", branch: "one")
        #expect(key.url != ReviewKey(machine: "remote", root: "/repo", branch: "one").url)
        #expect(key.url != ReviewKey(machine: nil, root: "/repo", branch: "two").url)
    }
}

@MainActor
struct ReviewWorkflowTests {
    nonisolated static let marker = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "build/review-integration")

    @Test(.enabled(if: FileManager.default.fileExists(atPath: marker.path)))
    func workflow() async throws {
        let settings = try String(contentsOf: Self.marker, encoding: .utf8).components(separatedBy: "\n")
        let connection = HcConnection(transport: try ProcessTransport(hcPath: URL(filePath: settings[0])))
        let api = LiveHcAPI(connection: connection)
        var machines: [String?] = [nil]
        if settings.count > 1, !settings[1].isEmpty { machines.append(settings[1]) }
        for machine in machines {
            let path = "/tmp/martty-review-" + UUID().uuidString
            let target = ChangesTarget(machine: machine, directory: path, connected: true)
            let setup = """
            set -eu
            mkdir -m 700 "$1"
            cd "$1"
            git init -q -b main
            echo old > a.swift
            echo changed > b
            git add .
            git -c user.email=test@example.com -c user.name=test commit -qm base
            git checkout -qb topic
            git mv b renamed
            git -c user.email=test@example.com -c user.name=test commit -qm rename
            printf 'let a = 1\\n' > a.swift
            git add a.swift
            printf 'let b = 2\\n' >> a.swift
            printf '\\000abc' > picture.bin
            echo new > 'with space'
            """
            let result = try await api.exec(on: machine, argv: ["sh","-c",setup,"sh",path], cwd: nil)
            try #require(result.code == 0, "\(String(decoding: result.stderr, as: UTF8.self))")
            do {
                try await exercise(target, api)
            } catch {
                try await cleanup(target, api)
                throw error
            }
            try await cleanup(target, api)
        }
        await connection.close()
    }

    private func cleanup(_ target: ChangesTarget, _ api: LiveHcAPI) async throws {
        _ = try await api.exec(on: target.machine, argv: ["rm","-rf","--",target.directory], cwd: nil)
    }

    private func exercise(_ target: ChangesTarget, _ api: LiveHcAPI) async throws {
        let git = ReviewGit(target: target, api: api)
        let result = try await git.snapshot(branch: true, whitespace: false, loaded: [], expanded: [])
        defer { try? FileManager.default.removeItem(at: result.key.url) }
        #expect(result.files.contains { $0.oldPath == "b" && $0.path == "renamed" })
        #expect(result.files.first { $0.path == "picture.bin" }?.binary == true)
        #expect(result.files.first { $0.path == "with space" }?.patch?.contains("+new") == true)
        let model = ReviewPanelModel()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        model.pasteboard = board
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 650, height: 600))
        let window = NSWindow(contentRect: web.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = web
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        model.connect(web)
        model.update(target, api: api)
        for _ in 0..<200 {
            if try await web.evaluateJavaScript("document.querySelectorAll('diffs-container').length") as? Int == 2 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(model.problem == nil)
        #expect(model.snapshot?.files.count == 3)
        let script = """
        const key = (key,metaKey=false)=>document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{key,metaKey,bubbles:true}))
        key('j');key('v');key('j');key('c')
        const input = document.querySelector('textarea')
        if (!input) return document.body.innerText
        input.value='Please rename'
        key('Enter',true)
        return 'saved'
        """
        let outcome = try await web.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        try #require(outcome as? String == "saved", "\(String(describing: outcome))")
        try await Task.sleep(for: .milliseconds(300))
        let note = try #require(model.review.comments.first)
        #expect(note.code == "let a = 1\nlet b = 2")
        #expect(note.reference == "@a.swift:1-2")
        #expect(try Review.load(from: result.key.url) == model.review)
        _ = try await web.evaluateJavaScript("window.dispatchEvent(new KeyboardEvent('keydown',{key:'y'}))")
        try await Task.sleep(for: .milliseconds(150))
        #expect(board.string(forType: .string) == model.review.prompt)
        #expect(model.review.comments.count == 1)
        _ = try await web.evaluateJavaScript("document.querySelector('header input').click()")
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.review.viewed["a.swift"] != nil)
        func change(_ command: String) async throws {
            let output = try await api.exec(on: target.machine, argv: ["sh", "-c", command], cwd: target.directory)
            try #require(output.code == 0)
            model.refresh()
            for _ in 0..<300 where model.loading { try await Task.sleep(for: .milliseconds(50)) }
            try #require(model.problem == nil, "\(model.problem ?? "")")
        }
        try await change("printf '// new\\nlet a = 1\\nlet b = 2\\n' > a.swift")
        #expect(model.review.viewed.isEmpty)
        #expect(model.review.comments.first?.reference == "@a.swift:2-3")
        try await change("git checkout -qb other")
        #expect(model.review.comments.isEmpty)
        try await change("git checkout -q topic")
        #expect(model.review.comments.first?.reference == "@a.swift:2-3")
        model.branch = true
        try await change("echo replaced > a.swift")
        #expect(model.review.comments.first?.outdated == true)
        #expect(model.review.prompt.contains("@a.swift:1-2 (outdated)"))
        model.clear(outdatedOnly: true)
        #expect(try Review.load(from: result.key.url).comments.isEmpty)
        print("Review workflow passed on",target.machine ?? "This Mac")
    }
}

@MainActor
struct ReviewRendererTests {
    @Test func gutterAndOverview() async throws {
        let model = ReviewPanelModel()
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 590, height: 450))
        let window = NSWindow(contentRect: web.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = web
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let key = ReviewKey(machine: nil, root: UUID().uuidString, branch: "topic")
        defer { try? FileManager.default.removeItem(at: key.url) }
        let patch = """
        diff --git a/Sources/Panel.swift b/Sources/Panel.swift
        --- a/Sources/Panel.swift
        +++ b/Sources/Panel.swift
        @@ -1,3 +1,4 @@
         struct Panel {
        -    let label = "Diff"
        +    let label = "Changes"
        +    let canReview = true
         }

        """
        let file = ReviewFile(path: "Sources/Panel.swift", added: 2, deleted: 1, patch: patch)
        let binary = ReviewFile(path: "Images/Preview.png")
        model.style(dark: false, wrap: true, tree: true, ignoreWhitespace: false)
        model.focusOnOpen = true
        model.connect(web)
        try model.display(ReviewSnapshot(key: key, defaultBranch: "main", base: "HEAD", files: [file, binary], review: Review()))
        for _ in 0..<150 {
            if try await web.evaluateJavaScript("document.querySelector('diffs-container')?.shadowRoot?.querySelectorAll('[data-line]').length") as? Int == 5 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(model.problem == nil)
        #expect(window.firstResponder === web)
        let script = """
        const root = document.querySelector('diffs-container').shadowRoot
        const numbers = root.querySelectorAll('[data-column-number]')
        function pointer(type,index) {
          const node=numbers[index], rect=node.getBoundingClientRect()
          node.dispatchEvent(new PointerEvent(type,{pointerType:'mouse',pointerId:2,buttons:type==='pointerup'?0:1,button:0,
              clientX:rect.right-6,clientY:rect.top+9,bubbles:true,composed:true,cancelable:true}))
        }
        pointer('pointerdown',2)
        pointer('pointermove',3)
        await new Promise(resolve=>requestAnimationFrame(resolve))
        pointer('pointerup',3)
        await new Promise(resolve=>requestAnimationFrame(resolve))
        const input = document.querySelector('textarea')
        if (!input) return document.body.innerText
        input.value='Can we derive this from the review state?'
        input.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',metaKey:true,bubbles:true}))
        return 'saved'
        """
        let outcome = try await web.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        try #require(outcome as? String == "saved", "\(String(describing: outcome))")
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.review.comments.first?.reference == "@Sources/Panel.swift:2-3")
        #expect(try await web.evaluateJavaScript("document.querySelectorAll('article').length") as? Int == 1)
        let image = try await web.takeSnapshot(configuration: nil)
        let data = try #require(image.tiffRepresentation)
        let folder = ReviewWorkflowTests.marker.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: ReviewWorkflowTests.marker.path) {
            try NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "review.png"))
        }
        model.command("overview")
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await web.evaluateJavaScript("document.querySelector('dialog article pre').textContent") as? String == model.review.comments.first?.code)
        #expect(try await web.evaluateJavaScript("document.querySelector('section:last-child').textContent.includes('Load')") as? Bool == false)
        _ = try await web.evaluateJavaScript("document.querySelector('dialog').close()")
        let mixed = script.replacingOccurrences(of: "pointerdown',2", with: "pointerdown',1")
        _ = try await web.callAsyncJavaScript(mixed, arguments: [:], in: nil, contentWorld: .page)
        try await Task.sleep(for: .milliseconds(300))
        let mixedNote = try #require(model.review.comments.last)
        #expect(mixedNote.removedStart == 2)
        #expect(mixedNote.diffExcerpt?.contains("-    let label = \"Diff\"") == true)
        #expect(mixedNote.diffExcerpt?.contains("+    let label = \"Changes\"") == true)
    }
}
