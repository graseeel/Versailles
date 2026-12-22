import Foundation
@testable import VersaillesProviders

/// What a fake `claude` process does once it receives its request line.
enum FakeClaudeScript: Sendable {
    /// Prints these lines and keeps running (like the real one, waiting for the next turn).
    case respond([String])
    /// Prints these lines, then closes its output as if it crashed.
    case respondThenDie([String])
    /// Never answers.
    case hang
}

/// A fake `claude` process: records what it was sent and plays a script.
final class FakeClaudeProcess: ClaudeCodeProcessHandle, @unchecked Sendable {
    let lines: AsyncStream<String>
    let processIdentifier: Int32
    let launch: ClaudeCodeLaunch
    private let continuation: AsyncStream<String>.Continuation
    private let lock = NSLock()
    private var script: FakeClaudeScript
    private var running = true
    private var sentLines: [String] = []
    /// When true, the process is already dead when the request is written.
    var refusesInput = false

    init(launch: ClaudeCodeLaunch, pid: Int32, script: FakeClaudeScript) {
        self.launch = launch
        self.processIdentifier = pid
        self.script = script
        (lines, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .unbounded)
    }

    var isRunning: Bool { lock.withLock { running } }
    var sent: [String] { lock.withLock { sentLines } }

    func send(_ line: String) throws {
        let (alive, script, refuses) = lock.withLock { (running, self.script, refusesInput) }
        guard alive, !refuses else { throw ClaudeCodeError.processEnded }
        lock.withLock { sentLines.append(line) }
        switch script {
        case let .respond(lines):
            lines.forEach { continuation.yield($0) }
        case let .respondThenDie(lines):
            lines.forEach { continuation.yield($0) }
            die()
        case .hang:
            break
        }
    }

    func terminate() { die() }

    func die() {
        lock.withLock { running = false }
        continuation.finish()
    }
}

/// Starts fake processes and remembers every launch.
final class FakeClaudeLauncher: ClaudeCodeLauncher, @unchecked Sendable {
    private let lock = NSLock()
    private var scripts: [FakeClaudeScript]
    private var launched: [FakeClaudeProcess] = []
    var failsToLaunch = false

    init(_ scripts: [FakeClaudeScript] = []) {
        self.scripts = scripts
    }

    func launch(_ launch: ClaudeCodeLaunch) throws -> any ClaudeCodeProcessHandle {
        try lock.withLock {
            if failsToLaunch { throw CocoaError(.fileNoSuchFile) }
            let script = scripts.isEmpty ? .hang : scripts.removeFirst()
            let process = FakeClaudeProcess(launch: launch, pid: Int32(1000 + launched.count), script: script)
            launched.append(process)
            return process
        }
    }

    var processes: [FakeClaudeProcess] { lock.withLock { launched } }
    var running: [FakeClaudeProcess] { processes.filter(\.isRunning) }
}

/// Runs commands from a table instead of starting them.
struct FakeCommandRunner: ClaudeCodeCommandRunner {
    var results: [String: (status: Int32, output: String)]
    let calls = CallLog()

    func run(
        executable: URL, arguments: [String], environment: [String: String], timeout: Duration
    ) async -> (status: Int32, output: Data)? {
        calls.append(executable.path, arguments, environment)
        guard let result = results[executable.path] else { return nil }
        return (result.status, Data(result.output.utf8))
    }

    final class CallLog: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [(path: String, arguments: [String], environment: [String: String])] = []
        func append(_ path: String, _ arguments: [String], _ environment: [String: String]) {
            lock.withLock { entries.append((path, arguments, environment)) }
        }
        var all: [(path: String, arguments: [String], environment: [String: String])] { lock.withLock { entries } }
    }
}

/// A sleep that only returns when the test says so: the idle countdown without waiting 60 s.
final class ManualSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Void, Error>] = []
    private(set) var requested: [Duration] = []

    var sleep: @Sendable (Duration) async throws -> Void {
        { [self] duration in
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    lock.withLock {
                        requested.append(duration)
                        waiters.append(continuation)
                    }
                }
            } onCancel: {
                // Cancelled countdowns are abandoned: `elapse` resumes only what is still waiting.
            }
        }
    }

    var pendingCount: Int { lock.withLock { waiters.count } }

    /// Lets every pending sleep end, as if the time had passed.
    func elapse() {
        let pending = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
            defer { waiters.removeAll() }
            return waiters
        }
        pending.forEach { $0.resume() }
    }
}

/// Stream-json output lines like Claude Code 2.1 prints them.
enum ClaudeLines {
    static let initLine = #"{"type":"system","subtype":"init","tools":[],"mcp_servers":[],"model":"claude-haiku-5-5"}"#
    static let start = #"{"type":"stream_event","event":{"type":"message_start","message":{"model":"claude-haiku-5-5","usage":{"input_tokens":2}}}}"#
    static func delta(_ text: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [
            "type": "stream_event",
            "event": ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": text]],
        ])
        return String(decoding: data, as: UTF8.self)
    }
    static let success = #"{"type":"result","subtype":"success","is_error":false,"result":"ok","usage":{"input_tokens":12,"output_tokens":3,"cache_read_input_tokens":5}}"#
    static func assistantError(_ code: String) -> String {
        #"{"type":"assistant","message":{"model":"<synthetic>","content":[{"type":"text","text":"x"}]},"error":"\#(code)"}"#
    }
    static let errorResult = #"{"type":"result","subtype":"success","is_error":true,"result":"x","api_error_status":null}"#
    static let limitRejected = #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"five_hour"}}"#

    static func hello() -> [String] {
        [initLine, start, delta("Olá, "), delta("mundo"), success]
    }
}
