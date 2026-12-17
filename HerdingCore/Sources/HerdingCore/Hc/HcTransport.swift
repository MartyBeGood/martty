import Foundation
import os

private let log = Logger(subsystem: "local.herding-ghosts", category: "hc")

/// One newline-delimited JSON-RPC byte stream to the core.
public protocol HcTransport: Sendable {
    /// Sends one line; the transport adds the newline.
    func send(_ line: Data) async throws
    /// Every line received, without its newline; finishes when the other end is gone.
    var lines: AsyncThrowingStream<Data, Error> { get }
    func close() async
}

/// `hc connect` as a child process: requests go to its stdin, lines come from its stdout, stderr goes to the unified log.
public final class ProcessTransport: HcTransport, @unchecked Sendable {
    public let lines: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private let process = Process()
    private let stdin = Pipe()
    private let stdout = Pipe()
    private let stderr = Pipe()

    public var processIdentifier: Int32 { process.processIdentifier }

    public init(hcPath: URL) throws {
        (lines, continuation) = AsyncThrowingStream.makeStream()
        process.executableURL = hcPath
        process.arguments = ["connect"]
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        // Writing after the child exited fails with EPIPE instead of killing the app with SIGPIPE.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let continuation = continuation
        let splitter = LineSplitter()
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                continuation.finish()
                return
            }
            for line in splitter.append(chunk) { continuation.yield(line) }
        }
        let errorSplitter = LineSplitter()
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            for line in errorSplitter.append(chunk) {
                log.notice("hc connect: \(String(decoding: line, as: UTF8.self), privacy: .public)")
            }
        }
        // The core started by `hc connect` could inherit stdout and keep it open, so exit also ends the stream.
        process.terminationHandler = { _ in continuation.finish() }
        try process.run()
    }

    public func send(_ line: Data) async throws {
        try stdin.fileHandleForWriting.write(contentsOf: line + [0x0A])
    }

    /// Terminates the child, closes the pipes and returns once the child is reaped.
    public func close() async {
        let process = process
        if process.isRunning { process.terminate() }
        try? stdin.fileHandleForWriting.close()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                process.waitUntilExit()
                done.resume()
            }
        }
        stdout.fileHandleForReading.readabilityHandler = nil
        stderr.fileHandleForReading.readabilityHandler = nil
        try? stdout.fileHandleForReading.close()
        try? stderr.fileHandleForReading.close()
        continuation.finish()
    }
}

/// Splits a byte stream into newline-terminated lines; called from one pipe's handler at a time.
private final class LineSplitter: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()

    func append(_ chunk: Data) -> [Data] {
        lock.withLock {
            buffer.append(chunk)
            var lines: [Data] = []
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                if !line.isEmpty { lines.append(Data(line)) }
                buffer.removeSubrange(buffer.startIndex...newline)
            }
            return lines
        }
    }
}
