import AppKit
import Testing
@testable import Martty

@MainActor
struct CommandFinishedTests {
    // Ghostty queues callbacks with an unretained runtime pointer, so keep it alive for the test process.
    private static let runtime = Result { try GhosttyRuntime(configFiles: []) }

    @Test(arguments: [
        // A command that ran, then an empty prompt, which has no command to end.
        ("\\033]133;C\\007out\\033]133;D;1\\007\\033]133;D;0\\007", 1),
        ("\\033]133;C\\007\\033]133;D;0\\007\\033]133;C\\007\\033]133;D;0\\007", 2),
        ("\\033]133;D;0\\007", 0),
    ])
    func shellMarksReportEachFinishedCommand(output: String, expected: Int) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appending(path: "marks.sh")
        try "printf '\(output)'\n".write(to: script, atomically: true, encoding: .utf8)

        let view = try Self.runtime.get().makeSurface(command: "/bin/sh \(script.path)", workingDirectory: nil)
        defer { view.free() }
        var finished = 0
        var exited = false
        view.onCommandFinished = { finished += 1 }
        view.onChildExited = { _ in exited = true }
        let deadline = ContinuousClock.now + .seconds(5)
        while !exited || finished < expected, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(exited)
        #expect(finished == expected)
    }
}
