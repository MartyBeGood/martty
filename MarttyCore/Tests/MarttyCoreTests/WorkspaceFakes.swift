import Foundation
@testable import MarttyCore

/// An in-memory core: terminals it starts get addresses from `addresses`, the layout doc is versioned, and failures can be injected.
actor FakeHcAPI: HcAPI {
    struct Run: Equatable {
        let on: String?
        let argv: [String]
        let cwd: String?
        let labels: [String: String]
    }

    struct ExecCall: Equatable {
        let on: String?
        let argv: [String]
        let cwd: String?
    }

    var runs: [Run] = []
    var execCalls: [ExecCall] = []
    /// What `exec` returns per argv; anything else exits 1.
    var execOutputs: [[String]: ExecOutput] = [:]
    var execError: (any Error)?
    /// While held, execs wait; `inFlight` counts those started and not yet returned.
    var held = false
    var inFlight = 0
    var maxInFlight = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    var killed: [String] = []
    var labelled: [String: [String: String]] = [:]
    var labelCalls: [(String, [String: String])] = []
    var labelError: (any Error)?
    var docValue: JSONValue?
    var docVersion: UInt64 = 0
    var docSetCalls = 0
    var machineList: [Machine] = []
    /// What `terminal.list` returns: live terminals, connected Machines' included.
    var listed: [TerminalInfo] = []
    var listError: (any Error)?
    var addresses: [String] = ["t10", "t11", "t12", "t13"]
    var runError: (any Error)?
    var docSetError: (any Error)?
    var alwaysConflict = false

    func run(on: String?, argv: [String], cwd: String?, labels: [String: String]) async throws -> String {
        if let runError { throw runError }
        runs.append(Run(on: on, argv: argv, cwd: cwd, labels: labels))
        let address = addresses.removeFirst()
        return on.map { "\($0)/\(address)" } ?? address
    }

    func kill(_ address: String) async throws {
        killed.append(address)
    }

    func label(_ address: String, _ labels: [String: String]) async throws {
        labelCalls.append((address, labels))
        if let labelError { throw labelError }
        labelled[address, default: [:]].merge(labels) { $1 }
    }

    func docGet(_ name: String) async throws -> (value: JSONValue?, version: UInt64) {
        (docValue, docVersion)
    }

    func docSet(_ name: String, _ value: JSONValue?, version: UInt64) async throws -> UInt64 {
        docSetCalls += 1
        if let docSetError { throw docSetError }
        guard !alwaysConflict, version == docVersion else { throw HcError(code: -32000, kind: "conflict", message: "conflict") }
        docValue = value
        docVersion += 1
        return docVersion
    }

    func machines() async throws -> [Machine] {
        machineList
    }

    func list() async throws -> [TerminalInfo] {
        if let listError { throw listError }
        return listed
    }

    func exec(on: String?, argv: [String], cwd: String?) async throws -> ExecOutput {
        execCalls.append(ExecCall(on: on, argv: argv, cwd: cwd))
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        defer { inFlight -= 1 }
        while held { await withCheckedContinuation { waiting.append($0) } }
        if let execError { throw execError }
        return execOutputs[argv] ?? ExecOutput(code: 1, stderr: Data("unscripted: \(argv)".utf8))
    }

    /// Another client writes the doc.
    func writeBehindTheBack(_ layout: Layout) throws {
        docValue = try JSONValue(layout)
        docVersion += 1
    }

    func set(machines: [Machine]) { machineList = machines }
    func set(listed: [TerminalInfo]) { self.listed = listed }
    func set(listError: (any Error)?) { self.listError = listError }
    func set(labelError: (any Error)?) { self.labelError = labelError }
    func set(runError: (any Error)?) { self.runError = runError }
    func set(docSetError: (any Error)?) { self.docSetError = docSetError }
    func set(alwaysConflict: Bool) { self.alwaysConflict = alwaysConflict }
    func set(exec argv: [String], _ output: ExecOutput) { execOutputs[argv] = output }
    func set(execError: (any Error)?) { self.execError = execError }

    func set(held: Bool) {
        self.held = held
        guard !held else { return }
        for continuation in waiting { continuation.resume() }
        waiting = []
    }

    var savedLayout: Layout? {
        get throws { try docValue?.decode(Layout.self) }
    }
}

extension JSONValue {
    init(_ value: some Encodable) throws {
        self = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
    }
}

/// Session pairs handed out in order; `next()` waits until one is pushed.
actor FakeSession: SessionSource {
    private var pairs: [(api: HcAPI, feed: AsyncThrowingStream<FeedMessage, Error>)] = []

    func push(_ api: HcAPI) -> AsyncThrowingStream<FeedMessage, Error>.Continuation {
        let (feed, continuation) = AsyncThrowingStream<FeedMessage, Error>.makeStream()
        pairs.append((api, feed))
        return continuation
    }

    func next() async throws -> (api: HcAPI, feed: AsyncThrowingStream<FeedMessage, Error>) {
        while pairs.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        return pairs.removeFirst()
    }
}

/// Polls `condition` until it holds or two seconds pass.
@MainActor
func eventually(_ condition: () async throws -> Bool) async rethrows -> Bool {
    let deadline = ContinuousClock.now + .seconds(2)
    while ContinuousClock.now < deadline {
        if try await condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return try await condition()
}
