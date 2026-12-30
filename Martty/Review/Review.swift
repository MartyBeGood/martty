import CryptoKit
import Foundation
import MarttyCore

func digest(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
}

struct ReviewKey: Codable, Equatable, Sendable {
    let machine: String?
    let root: String
    let branch: String

    var url: URL {
        let name = digest([machine ?? "", root, branch].joined(separator: "\0"))
        return ConfigPaths.support().appending(path: "Reviews/\(name).json")
    }
}

struct ReviewComment: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    let path: String
    var text: String
    var code: String?
    var start: Int?
    var end: Int?
    var removed = false
    var outdated = false
    var base: String?
    var originalStart: Int?
    var diffExcerpt: String?
    var originalPath: String?
    var removedStart: Int?
    var removedEnd: Int?

    var reference: String {
        var result = "@" + path
        if let start, let end {
            result += ":\(start)"
            if end != start { result += "-\(end)" }
        }
        if let removedStart, let removedEnd {
            result += " (also removed @\(originalPath ?? path):\(removedStart)-\(removedEnd))"
        }
        if removed { result += " (removed\(base.map { " from " + $0.prefix(10) } ?? ""))" }
        if outdated { result += " (outdated)" }
        return result
    }

    mutating func relocate(in source: [String]?) {
        guard let code, let start, let end else { return }
        let lines = code.components(separatedBy: "\n")
        guard let source else { outdated = true; return }
        if start > 0, end <= source.count, end >= start,
           source[(start-1)..<end].elementsEqual(lines) {
            outdated = false
            return
        }
        var match: Int?
        for i in source.indices where source[i] == lines.first && i + lines.count <= source.count {
            guard source[i..<(i + lines.count)].elementsEqual(lines) else { continue }
            if match != nil { match = nil; break }
            match = i
        }
        if let match {
            self.start = match + 1
            self.end = match + lines.count
            outdated = false
        } else {
            if let originalStart {
                self.start = originalStart
                self.end = originalStart + lines.count - 1
            }
            outdated = true
        }
    }
}

struct Review: Codable, Equatable, Sendable {
    var comments: [ReviewComment] = []
    var viewed: [String: String] = [:]

    var prompt: String {
        let entries = comments.enumerated().map { index, note in
            var entry = "### \(index + 1). \(note.reference)\n\n"
            if let code = note.diffExcerpt ?? note.code {
                var fence = "```"
                while code.contains(fence) { fence += "`" }
                let language = note.diffExcerpt == nil ? "" : "diff"
                entry += "\(fence)\(language)\n\(code)\n\(fence)\n\n"
            }
            return entry + note.text
        }
        return (["Please address the following review comments. Check outdated references against the current code."] + entries).joined(separator: "\n\n")
    }

    static func load(from url: URL) throws -> Review {
        guard FileManager.default.fileExists(atPath: url.path) else { return Review() }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
