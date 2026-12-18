import Foundation

/// The `hc` requests the workspace makes.
public protocol HcAPI: Sendable {
    /// Starts `argv` (empty: the Machine's shell) in a new Terminal and returns its address.
    func run(on: String?, argv: [String], cwd: String?, labels: [String: String]) async throws -> String
    func kill(_ address: String) async throws
    /// Sets labels; a value of `""` removes that label.
    func label(_ address: String, _ labels: [String: String]) async throws
    func docGet(_ name: String) async throws -> (value: JSONValue?, version: UInt64)
    /// Writes the doc if `version` is still current and returns the new version; throws `HcError` kind `conflict` otherwise.
    func docSet(_ name: String, _ value: JSONValue?, version: UInt64) async throws -> UInt64
    func machines() async throws -> [Machine]
    /// Live terminals here and on every connected Machine (`terminal.list`).
    func list() async throws -> [TerminalInfo]
    /// Runs `argv` without a Terminal, here or on Machine `on` (`machine.exec`). A nonzero exit is a result; a Machine that can't be reached throws `HcError` kind `unavailable` or `machine_unknown`.
    func exec(on: String?, argv: [String], cwd: String?) async throws -> ExecOutput
}

/// What a `machine.exec` program did.
public struct ExecOutput: Sendable, Equatable {
    /// nil when a signal ended it.
    public var code: Int32?
    public var stdout: Data
    public var stderr: Data
    public var timedOut: Bool

    public init(code: Int32?, stdout: Data = Data(), stderr: Data = Data(), timedOut: Bool = false) {
        self.code = code
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }
}

public struct LiveHcAPI: HcAPI {
    private let connection: HcConnection

    public init(connection: HcConnection) {
        self.connection = connection
    }

    public func run(on: String?, argv: [String], cwd: String?, labels: [String: String]) async throws -> String {
        struct Params: Encodable, Sendable {
            let on: String?
            let argv: [String]
            let cwd: String?
            let labels: [String: String]
            // The app is nobody's child: without this, a launch from inside an hc terminal would make it the parent.
            let no_parent = true
        }
        struct Result: Decodable, Sendable { let address: String }
        let result: Result = try await connection.call("terminal.run", Params(on: on, argv: argv, cwd: cwd, labels: labels))
        return result.address
    }

    public func kill(_ address: String) async throws {
        let _: JSONValue = try await connection.call("terminal.kill", ["terminal": address])
    }

    public func label(_ address: String, _ labels: [String: String]) async throws {
        struct Params: Encodable, Sendable { let terminal: String; let labels: [String: String] }
        let _: JSONValue = try await connection.call("terminal.label", Params(terminal: address, labels: labels))
    }

    public func docGet(_ name: String) async throws -> (value: JSONValue?, version: UInt64) {
        struct Result: Decodable, Sendable { let value: JSONValue; let version: UInt64 }
        let result: Result = try await connection.call("doc.get", ["name": name])
        return (result.value == .null ? nil : result.value, result.version)
    }

    public func docSet(_ name: String, _ value: JSONValue?, version: UInt64) async throws -> UInt64 {
        struct Params: Encodable, Sendable { let name: String; let value: JSONValue; let version: UInt64 }
        struct Result: Decodable, Sendable { let version: UInt64 }
        let result: Result = try await connection.call("doc.set", Params(name: name, value: value ?? .null, version: version))
        return result.version
    }

    public func machines() async throws -> [Machine] {
        struct Result: Decodable, Sendable { let machines: [Machine] }
        let result: Result = try await connection.call("machine.list", [String: String]())
        return result.machines
    }

    public func list() async throws -> [TerminalInfo] {
        struct Result: Decodable, Sendable { let terminals: [TerminalInfo] }
        let result: Result = try await connection.call("terminal.list", ["all": false])
        return result.terminals
    }

    public func exec(on: String?, argv: [String], cwd: String?) async throws -> ExecOutput {
        struct Params: Encodable, Sendable { let on: String?; let argv: [String]; let cwd: String? }
        struct Result: Decodable, Sendable { let code: Int32?; let stdout: String; let stderr: String; let timed_out: Bool }
        let result: Result = try await connection.call("machine.exec", Params(on: on, argv: argv, cwd: cwd))
        return ExecOutput(
            code: result.code, stdout: Data(base64Encoded: result.stdout) ?? Data(),
            stderr: Data(base64Encoded: result.stderr) ?? Data(), timedOut: result.timed_out
        )
    }
}
