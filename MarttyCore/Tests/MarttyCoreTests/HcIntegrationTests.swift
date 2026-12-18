import Foundation
import Testing
@testable import MarttyCore

/// Talks to the real core through `hc connect`. Run with `HC_INTEGRATION=1 swift test --filter Integration`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HC_INTEGRATION"] == "1"))
struct HcIntegrationTests {
    struct Hello: Decodable, Sendable { let generation: UInt32 }

    private func hcPath() throws -> URL {
        let env = ProcessInfo.processInfo.environment
        return try #require(HcLocator.resolve(
            env: env,
            loginShellLookup: { loginShellLookup(shell: env["SHELL"] ?? "/bin/zsh") },
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }))
    }

    @Test func helloReturnsGenerationOne() async throws {
        let transport = try ProcessTransport(hcPath: try hcPath())
        let connection = HcConnection(transport: transport)
        let hello: Hello = try await connection.call("hello", [String: String]())
        #expect(hello.generation == 1)
        await connection.close()
    }

    @Test func closeReapsHcConnect() async throws {
        let transport = try ProcessTransport(hcPath: try hcPath())
        let connection = HcConnection(transport: transport)
        let _: Hello = try await connection.call("hello", [String: String]())
        let pid = transport.processIdentifier
        #expect(kill(pid, 0) == 0)

        await connection.close()

        // A reaped child is gone entirely; an unreaped one would still answer signal 0 as a zombie.
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
        await #expect(throws: HcClosed.self) {
            let _: Hello = try await connection.call("hello", [String: String]())
        }
    }

    @Test func sessionFeedAndLiveAPIDriveATestTerminal() async throws {
        let session = HcSession(hcPath: try hcPath())
        let (api, feed) = try await session.next()
        var messages = feed.makeAsyncIterator()
        guard case .snapshot = try await messages.next() else {
            Issue.record("the feed did not start with a snapshot")
            return
        }

        let address = try await api.run(on: nil, argv: ["/bin/sh"], cwd: "/tmp", labels: ["hgtest": "1", "martty.space": "spx"])
        func next(_ matching: (HcEvent) -> Bool) async throws -> HcEvent? {
            while let message = try await messages.next() {
                if case .event(let event) = message, matching(event) { return event }
            }
            return nil
        }
        guard case .created(let created) = try await next({ if case .created(let info) = $0 { info.address == address } else { false } }) else {
            Issue.record("no created event")
            return
        }
        #expect(created.labels == ["hgtest": "1", "martty.space": "spx"])
        let listed = try await api.list()
        #expect(listed.first { $0.address == address }?.state == "live")
        #expect(listed.allSatisfy { $0.state == "live" })

        try await api.label(address, ["martty.space": ""])
        #expect(try await next({ if case .labels(address, _) = $0 { true } else { false } }) == .labels(terminal: address, ["hgtest": "1"]))

        try await api.kill(address)
        #expect(try await next({ $0 == .finished(terminal: address) }) != nil)
        let cleanup = HcConnection(transport: try ProcessTransport(hcPath: try hcPath()))
        let _: JSONValue = try await cleanup.call("terminal.rm", ["terminal": address])
        await cleanup.close()

        _ = try await api.machines()
    }

    @Test func liveAPIDocVersions() async throws {
        let connection = HcConnection(transport: try ProcessTransport(hcPath: try hcPath()))
        let api = LiveHcAPI(connection: connection)
        let name = "hgtest-" + String(UInt32.random(in: 0...UInt32.max), radix: 16)

        let empty = try await api.docGet(name)
        #expect(empty.value == nil)
        #expect(empty.version == 0)
        let value = JSONValue.object(["spaces": .array([])])
        let version = try await api.docSet(name, value, version: 0)
        #expect(version > 0)
        do {
            _ = try await api.docSet(name, value, version: 0)
            Issue.record("a stale version was accepted")
        } catch let error as HcError {
            #expect(error.kind == "conflict")
        }
        let read = try await api.docGet(name)
        #expect(read.value == value)
        #expect(read.version == version)
        _ = try await api.docSet(name, nil, version: version)
        await connection.close()
    }

    @Test @MainActor func execRunsGitAndTheChangesModelLoadsIt() async throws {
        let repo = FileManager.default.temporaryDirectory.appending(path: "hgtest-repo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repo) }
        let connection = HcConnection(transport: try ProcessTransport(hcPath: try hcPath()))
        let api = LiveHcAPI(connection: connection)
        let initialized = try await api.exec(on: nil, argv: ["git", "-C", repo.path, "init", "-q", "-b", "hgtest"], cwd: nil)
        #expect(initialized.code == 0)
        try Data("new\n".utf8).write(to: repo.appending(path: "file one.txt"))

        let status = try await api.exec(on: nil, argv: ["git", "-C", repo.path, "status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"], cwd: nil)
        #expect(status.code == 0)
        #expect(!status.timedOut)
        #expect(String(decoding: status.stdout, as: UTF8.self).contains("? file one.txt\0"))

        let model = ChangesModel()
        await model.refresh(ChangesTarget(machine: nil, directory: repo.path, connected: true), api: api)
        guard case .loaded(_, let list) = model.state else {
            Issue.record("not loaded: \(model.state)")
            return
        }
        #expect(list.branch == "hgtest")
        #expect(list.untracked == [FileChange(path: "file one.txt", originalPath: nil, kind: .added)])
        await model.select(list: .untracked, path: "file one.txt")
        #expect(model.diff?.last == DiffLine(kind: .added, text: "+new"))
        await connection.close()
    }
}

private func loginShellLookup(shell: String) -> String? {
    let process = Process()
    process.executableURL = URL(filePath: shell)
    process.arguments = ["-lc", "command -v hc"]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
}
