import Foundation
import Testing
@testable import HerdingGhosts

struct AttachCommandTests {
    /// Creates an executable file at `dir/name` and returns its URL.
    private func makeFile(named name: String, executable: Bool) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: name)
        FileManager.default.createFile(atPath: url.path, contents: Data("#!/bin/sh\n".utf8))
        try FileManager.default.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: url.path)
        return url
    }

    @Test func quotesPathWithSpaceAndAddress() throws {
        let hc = try makeFile(named: "my hc", executable: true)
        let command = try AttachCommand.make(hcPath: hc, address: "devbox/t7")
        #expect(command == "'\(hc.path)' attach --history 2000 'devbox/t7'")
    }

    @Test func escapesSingleQuotes() throws {
        let hc = try makeFile(named: "it's hc", executable: true)
        let command = try AttachCommand.make(hcPath: hc, address: "t'1")
        let quotedPath = hc.path.replacingOccurrences(of: "'", with: #"'\''"#)
        #expect(command == "'\(quotedPath)' attach --history 2000 't'\\''1'")
    }

    @Test func relativePathThrows() {
        #expect(throws: AttachCommand.InvalidPath.self) {
            try AttachCommand.make(hcPath: URL(filePath: "bin/hc", relativeTo: nil), address: "t1")
        }
    }

    @Test func nonExecutablePathThrows() throws {
        let hc = try makeFile(named: "hc", executable: false)
        #expect(throws: AttachCommand.InvalidPath.self) {
            try AttachCommand.make(hcPath: hc, address: "t1")
        }
    }
}
