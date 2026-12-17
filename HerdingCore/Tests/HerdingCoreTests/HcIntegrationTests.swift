import Foundation
import Testing
@testable import HerdingCore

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
