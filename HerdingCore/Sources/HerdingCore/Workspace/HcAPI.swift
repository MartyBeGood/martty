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
}
