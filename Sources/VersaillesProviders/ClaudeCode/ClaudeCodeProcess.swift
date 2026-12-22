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
#if os(Linux)
        let outputEnded = AsyncStream<Void>.makeStream()
        let reader = PipeReader(output) { data in
            if data.isEmpty { outputEnded.continuation.finish() } else { collected.append(data) }
        }
#else
        output.fileHandleForReading.readabilityHandler = { handle in
            if !collected.appendAvailable(from: handle) { handle.readabilityHandler = nil }
        }
#endif
        // Ends the watch at once instead of when the child does: a child may ignore the request to stop.
        func stopReading() {
#if os(Linux)
            reader.abandon()
#else
            output.fileHandleForReading.readabilityHandler = nil
#endif
        }
        let exited = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { finished in
            exited.continuation.yield(finished.terminationStatus)
            exited.continuation.finish()
        }
        do { try start(process) } catch {
            stopReading()
            return nil
        }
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
            stopReading()
            stop(process)
            return nil
        }
        // The pipe can still hold the last bytes after exit.
#if os(Linux)
        reader.drain()
        for await _ in outputEnded.stream {}
#else
        output.fileHandleForReading.readabilityHandler = nil
        collected.appendRest(of: output.fileHandleForReading)
#endif
        return (status, collected.data)
    }

    private static let brokenPipeIgnored: Bool = {
#if !os(Windows)
        // Windows has no SIGPIPE: the write itself fails.
        signal(SIGPIPE, SIG_IGN)
#endif
        return true
    }()

    static func ignoreBrokenPipe() { _ = brokenPipeIgnored }
}

#if os(Linux)
private let startLock = NSLock()
#endif

/// Starts `process` so that it can be stopped later.
private func start(_ process: Process) throws {
#if os(Linux)
    // Swift tasks run on libdispatch threads, which block nearly every signal, and a child inherits the mask of the
    // thread that starts it: SIGTERM would stay pending forever, and `claude` would not hear of its own children
    // ending (SIGCHLD). macOS starts children with a clean mask.
    //
    // One at a time: corelibs-foundation lists the descriptors a child must close before starting it, so a child
    // started meanwhile could keep the socket that tells the end of the other one, and hide it.
    startLock.lock()
    defer { startLock.unlock() }
    var none = sigset_t()
    var previous = sigset_t()
    sigemptyset(&none)
    pthread_sigmask(SIG_SETMASK, &none, &previous)
    defer { pthread_sigmask(SIG_SETMASK, &previous, nil) }
#endif
    try process.run()
}

/// Asks `process` to stop and, if it is still there a second later, ends it without asking.
private func stop(_ process: Process) {
    guard process.isRunning else { return }
    process.terminate()
#if !os(Windows)
    // On Windows `terminate` is TerminateProcess, which already does not ask.
    Task.detached {
        try? await Task.sleep(for: .seconds(1))
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
#endif
}

private final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
#if os(Linux)
    func append(_ data: Data) { lock.withLock { buffer.append(data) } }
#else
    private var complete = false

    // Turning a handler off does not wait for one already running. Reading and storing under the same lock keeps the
    // bytes that one took from going missing, or landing after the rest.

    /// Stores what the pipe has now; false when there is nothing more to come.
    func appendAvailable(from handle: FileHandle) -> Bool {
        lock.withLock {
            guard !complete else { return false }
            let data = handle.availableData
            buffer.append(data)
            return !data.isEmpty
        }
    }

    func appendRest(of handle: FileHandle) {
        lock.withLock {
            complete = true
            if let rest = try? handle.readToEnd() { buffer.append(rest) }
        }
    }
#endif
    var data: Data { lock.withLock { buffer } }
}

#if os(Linux)
/// Reads a pipe on a thread of its own, in place of `FileHandle.readabilityHandler`.
///
/// Linux only. There the handler is a libdispatch source over epoll, and the end of a pipe (`EPOLLHUP`, which every
/// child exit causes) can crash the whole process: `_dispatch_event_merge_fd` hands the source to its queue and keeps
/// using its `dispatch_muxnote_s`, while the queue's thread unregisters the source and frees that same muxnote
/// (`event_epoll.c`, still so in Swift 6.4.4). Without a source on the pipe there is nothing to race with.
private final class PipeReader: @unchecked Sendable {
    private enum Phase { case following, draining, abandoned }
    private static let pollMilliseconds: Int32 = 100

    private let lock = NSLock()
    private var phase = Phase.following

    /// `receive` gets each chunk and, once, an empty `Data` at the end; always on the reading thread.
    init(_ pipe: Pipe, receive: @escaping @Sendable (Data) -> Void) {
        Thread.detachNewThread { [self] in
            follow(pipe.fileHandleForReading.fileDescriptor, receive)
            // Closed here, and not when the last owner of the pipe goes: this thread is the only one that reads it.
            try? pipe.fileHandleForReading.close()
            receive(Data())
        }
    }

    /// The child exited: take what the pipe still holds and end, even if another process has the writing end.
    func drain() { lock.withLock { if phase == .following { phase = .draining } } }

    /// Nobody wants the output any more: end without reading the rest.
    func abandon() { lock.withLock { phase = .abandoned } }

    private func follow(_ descriptor: Int32, _ receive: (Data) -> Void) {
        let size = 65_536
        var buffer = [UInt8](repeating: 0, count: size)
        while true {
            // Read before polling: bytes written before the child exited are then always seen.
            let phase = lock.withLock { self.phase }
            if phase == .abandoned { return }
            var entry = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&entry, 1, phase == .draining ? 0 : Self.pollMilliseconds)
            if ready == 0 {
                if phase == .draining { return }
                continue
            }
            let count = ready < 0 ? -1 : read(descriptor, &buffer, size)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return }
            receive(Data(buffer[..<count]))
        }
    }
}
#endif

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
#if os(Linux)
    private var reader: PipeReader?
#endif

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
#if os(Linux)
        let reader = PipeReader(output) { [weak self] data in self?.receive(data) }
        self.reader = reader
        // Another child can inherit the writing end, so the end of the output may never come: exit is enough.
        process.terminationHandler = { _ in reader.drain() }
#else
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.readAvailable(from: handle)
        }
#endif
        try start(process)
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
        stop(process)
    }

    deinit {
        terminate()
#if os(Linux)
        reader?.abandon()
#endif
    }

#if os(Linux)
    private func receive(_ data: Data) {
        lock.withLock {
            guard !finished else { return }
            if data.isEmpty {
                finishReading(output.fileHandleForReading)
            } else {
                emitLines(from: data)
            }
        }
    }
#else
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
#endif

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
