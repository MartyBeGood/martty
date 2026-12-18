import Foundation
import Testing
@testable import MarttyCore

struct HcLocatorTests {
    @Test func locatorPrefersEnv() {
        let url = HcLocator.resolve(env: ["HC_PATH": "/opt/hc"], loginShellLookup: { "/usr/local/bin/hc" }, isExecutable: { _ in true })
        #expect(url == URL(filePath: "/opt/hc"))
    }

    @Test func locatorFallsBackToLoginShell() {
        let url = HcLocator.resolve(env: [:], loginShellLookup: { "/Users/me/.local/bin/hc\n" }, isExecutable: { _ in true })
        #expect(url == URL(filePath: "/Users/me/.local/bin/hc"))
    }

    @Test func locatorSkipsNonExecutable() {
        let url = HcLocator.resolve(env: ["HC_PATH": "/opt/broken"], loginShellLookup: { "/usr/local/bin/hc" }, isExecutable: { $0 != "/opt/broken" })
        #expect(url == URL(filePath: "/usr/local/bin/hc"))
    }

    @Test func locatorReturnsNilWhenNotFound() {
        #expect(HcLocator.resolve(env: [:], loginShellLookup: { nil }, isExecutable: { _ in true }) == nil)
        #expect(HcLocator.resolve(env: ["HC_PATH": "/opt/hc"], loginShellLookup: { "/x/hc" }, isExecutable: { _ in false }) == nil)
    }

    @Test func locatorIgnoresRelativeOrEmptyCandidates() {
        #expect(HcLocator.resolve(env: ["HC_PATH": ""], loginShellLookup: { "hc" }, isExecutable: { _ in true }) == nil)
    }

    /// A GUI launch gets a bare PATH; zsh adds dirs like ~/.local/bin in .zshrc, which only interactive shells read.
    @Test func loginShellLookupReadsInteractiveConfig() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let bin = dir.appending(path: "bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let hc = bin.appending(path: "hc")
        try "#!/bin/sh\n".write(to: hc, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hc.path)
        try "echo welcome\nalias hc=true\npath=(\"$ZDOTDIR/bin\" $path)\n".write(to: dir.appending(path: ".zshrc"), atomically: true, encoding: .utf8)
        let env = ["HOME": dir.path, "ZDOTDIR": dir.path, "PATH": "/usr/bin:/bin"]

        let url = HcLocator.resolve(env: env, loginShellLookup: { HcLocator.loginShellLookup(shell: "/bin/zsh", env: env) }, isExecutable: { FileManager.default.isExecutableFile(atPath: $0) })

        #expect(url == hc)
    }
}
