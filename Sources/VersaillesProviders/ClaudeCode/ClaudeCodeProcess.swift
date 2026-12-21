import Foundation
import VersaillesCore

/// Everything needed to start one `claude` process. Equal launches can share a warm process.
public struct ClaudeCodeLaunch: Hashable, Sendable {
    public var executable: URL
    public var arguments: [String]
    public var environment: [String: String]
    public var workingDirectory: URL

    public init(executable: URL, arguments: [String], environment: [String: String], workingDirectory: URL) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
    }
}

/// One running `claude` process: its standard output as lines and a way to write lines to its standard input.
///
/// A handle has one reader: `lines` is consumed by the single generation that uses the process.
public protocol ClaudeCodeProcessHandle: AnyObject, Sendable {
    /// Process identifier, for diagnostics and memory measurement.
    var processIdentifier: Int32 { get }
    /// Whether the process has not exited yet.
    var isRunning: Bool { get }
    /// Standard output split into lines (without the newline); finishes when the output closes.
    var lines: AsyncStream<String> { get }
    /// Writes `line` and a newline to standard input. Throws when the process can no longer read it.
    func send(_ line: String) throws
    /// Closes standard input and stops the process. Safe to call more than once.
    func terminate()
}

/// Starts `claude` processes. Tests inject a fake one; the app uses ``FoundationClaudeCodeLauncher``.
public protocol ClaudeCodeLauncher: Sendable {
    func launch(_ launch: ClaudeCodeLaunch) throws -> any ClaudeCodeProcessHandle
}

/// Runs a short command to completion (`claude auth status`, the login shell's `command -v claude`).
public protocol ClaudeCodeCommandRunner: Sendable {
    /// Exit status and standard output, or nil when it could not start or did not finish within `timeout`.
    func run(
        executable: URL, arguments: [String], environment: [String: String], timeout: Duration
    ) async -> (status: Int32, output: Data)?
}

// MARK: - Foundation implementation

/// Starts processes with Foundation's `Process`.
///
/// Writing to a pipe whose reader has exited raises `SIGPIPE`, whose default action ends the whole app (measured:
/// exit 141). The first launch therefore sets `SIGPIPE` to be ignored, so a dead `claude` turns into a thrown write
/// error instead. POSIX symbols come from Foundation on every supported platform.
public struct FoundationClaudeCodeLauncher: ClaudeCodeLauncher, ClaudeCodeCommandRunner {
    public init() {}

    public func launch(_ launch: ClaudeCodeLaunch) throws -> any ClaudeCodeProcessHandle {
        Self.ignoreBrokenPipe()
        return try FoundationClaudeCodeProcess(launch)
    }

    public func run(
        executable: URL, arguments: [String], environment: [String: String], timeout: Duration
    ) async -> (status: Int32, output: Data)? {
        Self.ignoreBrokenPipe()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        let collected = OutputCollector()
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { collected.append(data) }
        }
        let exited = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { finished in
            exited.continuation.yield(finished.terminationStatus)
            exited.continuation.finish()
        }
        do { try process.run() } catch { return nil }
        let status = await withTaskGroup(of: Int32?.self) { group in
            group.addTask { await exited.stream.first { _ in true } }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let status else {
            if process.isRunning { process.terminate() }
            return nil
        }
        // The pipe can still hold the last bytes after exit.
        output.fileHandleForReading.readabilityHandler = nil
        if let rest = try? output.fileHandleForReading.readToEnd() { collected.append(rest) }
        return (status, collected.data)
    }

    private static let brokenPipeIgnored: Bool = {
        signal(SIGPIPE, SIG_IGN)
        return true
    }()

    static func ignoreBrokenPipe() { _ = brokenPipeIgnored }
}

private final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    func append(_ data: Data) { lock.withLock { buffer.append(data) } }
    var data: Data { lock.withLock { buffer } }
}

/// A `claude` process started with Foundation's `Process`, its standard error discarded.
final class FoundationClaudeCodeProcess: ClaudeCodeProcessHandle, @unchecked Sendable {
    let lines: AsyncStream<String>
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let continuation: AsyncStream<String>.Continuation
    private let lock = NSLock()
    private var pending = Data()
    private var terminated = false
    private var finished = false

    init(_ launch: ClaudeCodeLaunch) throws {
        process.executableURL = launch.executable
        process.arguments = launch.arguments
        process.environment = launch.environment
        process.currentDirectoryURL = launch.workingDirectory
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        let (stream, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .unbounded)
        lines = stream
        self.continuation = continuation
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.readAvailable(from: handle)
        }
#if os(Linux)
        // corelibs-foundation does not deliver the final empty read reliably. Drain the pipe at exit so
        // consumers see every remaining line followed by EOF instead of waiting forever.
        process.terminationHandler = { [weak self] _ in self?.readRemainingOutput() }
#endif
        try process.run()
    }

    var processIdentifier: Int32 { process.processIdentifier }
    var isRunning: Bool { process.isRunning }

    func send(_ line: String) throws {
        let closed = lock.withLock { terminated }
        guard !closed, process.isRunning else { throw ClaudeCodeError.processEnded }
        do {
            try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
        } catch {
            throw ClaudeCodeError.processEnded
        }
    }

    func terminate() {
        let first = lock.withLock { () -> Bool in
            defer { terminated = true }
            return !terminated
        }
        guard first else { return }
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }

    deinit { terminate() }

    private func readAvailable(from handle: FileHandle) {
        lock.withLock {
            guard !finished else { return }
            let data = handle.availableData
            if data.isEmpty {
                finishReading(handle)
            } else {
                emitLines(from: data)
            }
        }
    }

    private func readRemainingOutput() {
        lock.withLock {
            guard !finished else { return }
            let handle = output.fileHandleForReading
            handle.readabilityHandler = nil
            emitLines(from: (try? handle.readToEnd()) ?? Data())
            finishReading(handle)
        }
    }

    /// The lock is already held by the caller.
    private func emitLines(from data: Data) {
        pending.append(data)
        while let newline = pending.firstIndex(of: 0x0A) {
            let line = pending[pending.startIndex..<newline]
            continuation.yield(String(decoding: line, as: UTF8.self))
            pending.removeSubrange(pending.startIndex...newline)
        }
    }

    /// The lock is already held by the caller.
    private func finishReading(_ handle: FileHandle) {
        handle.readabilityHandler = nil
        if !pending.isEmpty {
            continuation.yield(String(decoding: pending, as: UTF8.self))
            pending.removeAll()
        }
        finished = true
        continuation.finish()
    }
}
