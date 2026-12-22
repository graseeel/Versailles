import Foundation
import VersaillesCore

/// Keeps at most one `claude` process alive, warm, for the next request.
///
/// - `prepare` (called when the shortcut is pressed, like the speech model's warm-up) opens the process ahead of the
///   request, so starting Claude Code is not paid while the person waits for text.
/// - Each process answers **one** request and is then closed: Claude Code keeps the conversation inside the
///   process, and every planner request must start from an empty one. Right after a request ends, a fresh process
///   with the same launch is opened, so the next request is warm too.
/// - After `idleLimit` (60 s) with no request, the spare is closed: at rest there is no process at all.
/// - A spare is only usable for a request with the same launch (program, model and system prompt are arguments of
///   the process); any other launch closes it and starts its own.
///
/// An actor serializes the bookkeeping (https://docs.swift.org/swift-book/documentation/the-swift-programming-language/concurrency/#Actors).
public actor ClaudeCodeProcessPool {
    /// The app's pool: providers are rebuilt when the settings change, the warm process must survive that.
    public static let shared = ClaudeCodeProcessPool()
    /// Time without use after which the warm process is closed.
    public static let defaultIdleLimit: Duration = .seconds(60)

    private let launcher: any ClaudeCodeLauncher
    private let idleLimit: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private let keepsWarm: Bool

    private var spare: (launch: ClaudeCodeLaunch, handle: any ClaudeCodeProcessHandle)?
    private var busy = 0
    private var activity: UInt64 = 0
    private var idleTask: Task<Void, Never>?
    /// The last launch a request used, so the shortcut can warm the same one up.
    private(set) var lastLaunch: ClaudeCodeLaunch?

    public init(
        launcher: any ClaudeCodeLauncher = FoundationClaudeCodeLauncher(),
        idleLimit: Duration = ClaudeCodeProcessPool.defaultIdleLimit,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        keepsWarm: Bool = true
    ) {
        self.keepsWarm = keepsWarm
        self.launcher = launcher
        self.idleLimit = idleLimit
        self.sleep = sleep
    }

    /// Opens a warm process for `launch` unless one is already there, and restarts the idle countdown.
    public func prepare(_ launch: ClaudeCodeLaunch) {
        touch()
        if let spare, spare.launch == launch, spare.handle.isRunning { return }
        closeSpare()
        guard keepsWarm, busy == 0 else { return }
        spare = (try? launcher.launch(launch)).map { (launch, $0) }
        scheduleIdleClose()
    }

    /// Warms up the launch of the last request when `matches` accepts it (same program and model). Returns whether
    /// a process is now waiting. Before the first request nothing is known about the system prompt, so nothing opens.
    @discardableResult
    public func prepareLast(where matches: @Sendable (ClaudeCodeLaunch) -> Bool) -> Bool {
        guard let lastLaunch, matches(lastLaunch) else { return false }
        prepare(lastLaunch)
        return spare != nil
    }

    /// A process for one request: the warm one when it matches and is alive, otherwise a new one.
    public func checkout(_ launch: ClaudeCodeLaunch) throws -> (handle: any ClaudeCodeProcessHandle, warm: Bool) {
        touch()
        lastLaunch = launch
        busy += 1
        if let spare, spare.launch == launch, spare.handle.isRunning {
            self.spare = nil
            return (spare.handle, true)
        }
        closeSpare()
        do {
            return (try launcher.launch(launch), false)
        } catch {
            busy -= 1
            // The program can be there and still not start for a moment: being replaced by its own update, or the
            // system out of processes. Saying "not installed" then would send the person to install it again.
            let present = FileManager.default.isExecutableFile(atPath: launch.executable.path)
            throw present ? ClaudeCodeError.temporarilyUnavailable : ClaudeCodeError.notInstalled
        }
    }

    /// The request that used `handle` is over: its process is closed and, unless `reopen` is false, a fresh one
    /// with the same launch waits for the next request.
    public func finished(_ handle: any ClaudeCodeProcessHandle, launch: ClaudeCodeLaunch, reopen: Bool = true) {
        handle.terminate()
        busy = max(0, busy - 1)
        touch()
        if reopen, keepsWarm, busy == 0, spare == nil {
            spare = (try? launcher.launch(launch)).map { (launch, $0) }
        }
        scheduleIdleClose()
    }

    /// Closes the warm process now (settings changed, provider turned off, app quitting).
    public func closeAll() {
        idleTask?.cancel()
        idleTask = nil
        closeSpare()
    }

    /// Process identifier of the warm process, if any (tests and memory measurement).
    public var spareProcessIdentifier: Int32? {
        guard let spare, spare.handle.isRunning else { return nil }
        return spare.handle.processIdentifier
    }

    // MARK: - Idle countdown

    private func touch() { activity &+= 1 }

    private func scheduleIdleClose() {
        idleTask?.cancel()
        let mark = activity
        let limit = idleLimit
        let sleep = self.sleep
        idleTask = Task { [weak self] in
            do { try await sleep(limit) } catch { return }
            await self?.closeIfIdle(since: mark)
        }
    }

    private func closeIfIdle(since mark: UInt64) {
        guard activity == mark, busy == 0 else { return }
        closeSpare()
    }

    private func closeSpare() {
        spare?.handle.terminate()
        spare = nil
    }
}
