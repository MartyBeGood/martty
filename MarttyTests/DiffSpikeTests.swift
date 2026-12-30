import Testing
import WebKit
@testable import Martty

@MainActor
private final class FocusBridge: NSObject, WKScriptMessageHandler {
    weak var terminal: TerminalSurfaceView?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if let terminal { terminal.window?.makeFirstResponder(terminal) }
    }
}

@MainActor
struct DiffSpikeTests {
    private static let runtime = Result { try GhosttyRuntime(configFiles: []) }
    nonisolated private static let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "build/diff-spike")

    @Test(.enabled(if: FileManager.default.fileExists(atPath: folder.appending(path: "enabled").path)))
    func review() async throws {
        let root = Self.folder
        let patch = try String(contentsOf: root.appending(path: "sample.patch"), encoding: .utf8)
        let terminal = try Self.runtime.get().makeSurface(command: "/bin/sleep 60", workingDirectory: nil)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 660), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Martty renderer spike"
        window.contentView?.addSubview(terminal)
        terminal.frame = NSRect(x: 0, y: 0, width: 200, height: 660)
        window.orderFrontRegardless()
        defer { window.orderOut(nil); terminal.free() }
        for mode in ["wrapper", "light", "dark"] {
            let config = WKWebViewConfiguration()
            let bridge = FocusBridge()
            bridge.terminal = terminal
            config.userContentController.add(bridge, name: "terminal")
            let web = WKWebView(frame: NSRect(x: 200, y: 0, width: 700, height: 660), configuration: config)
            window.contentView?.addSubview(web)
            defer { web.removeFromSuperview() }
            let wrapper = mode == "wrapper"
            web.loadFileURL(root.appending(path: wrapper ? "wrapper.html" : "index.html"), allowingReadAccessTo: root)
            let ready = wrapper ? "typeof window.pierreBridge?.renderDiff" : "typeof showPatch"
            for _ in 0..<150 {
                if try await web.evaluateJavaScript(ready) as? String == "function" { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            if wrapper {
                for file in ["GhosttyRuntime", "SurfaceCache"] {
                    let old = try String(contentsOf: root.appending(path: file + ".old"), encoding: .utf8)
                    let new = try String(contentsOf: root.appending(path: file + ".new"), encoding: .utf8)
                    let script = """
                        pierreBridge.renderDiff({oldFile:{name, contents:oldText}, newFile:{name, contents:newText},
                            options:{diffStyle:'unified',overflow:'wrap',themeType:'light'}})
                        await new Promise(resolve=>setTimeout(resolve,500))
                        const hosts = document.querySelectorAll('diffs-container')
                        return hosts.length===1 && hosts[0].shadowRoot.querySelectorAll('[data-line]').length>0
                            && hosts[0].shadowRoot.textContent.includes(name)
                        """
                    let rendered = try await web.callAsyncJavaScript(script, arguments: ["name": file + ".swift", "oldText": old, "newText": new], in: nil, contentWorld: .page)
                    #expect(rendered as? Bool == true)
                }
                continue
            }
            window.makeFirstResponder(web)
            _ = try await web.callAsyncJavaScript("showPatch(patch,mode)", arguments: ["patch": patch, "mode": mode], in: nil, contentWorld: .page)
            try await Task.sleep(for: .seconds(1))
            func capture(_ name: String) async throws {
                let image = try await web.takeSnapshot(configuration: nil)
                let data = try #require(image.tiffRepresentation)
                try NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])?.write(to: root.appending(path: "\(mode)-\(name).png"))
            }
            try await capture("start")
            let result = try await web.callAsyncJavaScript("try { return await probe() } catch(e) { return String(e) + e.stack }", arguments: [:], in: nil, contentWorld: .page)
            print("SPIKE", mode, result ?? "nil")
            #expect((result as? String)?.hasPrefix("{") == true)
            try await capture("end")
            #expect(window.firstResponder === terminal)
        }
    }
}
