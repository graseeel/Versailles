import AppKit
import Darwin
import VersaillesCore
import VersaillesMac
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// One-shot agent test run (`VERSAILLES_AGENT_TEST=1`): connects `AgentTestDriver` to `AppComposition`.
/// Nothing listens for input from outside the process, and no confirmation is ever approved.
@MainActor
final class AgentTestRunner {
    private static let rawLogName = ".log.raw"
    private let driver: AgentTestDriver

    /// Sends stdout and stderr to the report directory before anything logs.
    /// Returns `false` when the directory is unsafe or cannot be prepared; the app then quits without a report.
    static func prepare(_ options: AgentTestOptions) -> Bool {
        let directory: URL
        do {
            directory = try AgentTestOptions.validateReportDestination(options.reportDirectory.path)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("Versailles agent test: cannot prepare the report folder: \(error)\n".utf8))
            return false
        }
        let raw = directory.appendingPathComponent(rawLogName).path
        let descriptor = open(raw, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return false }
        setvbuf(stdout, nil, _IOLBF, 0)
        dup2(descriptor, STDOUT_FILENO)
        dup2(descriptor, STDERR_FILENO)
        close(descriptor)
        return true
    }

    init(options: AgentTestOptions, app: AppComposition, paidCallTransport: PaidCallLimitedTransport? = nil,
         front: AgentTestFrontApplication? = nil) {
        let host = AppAgentTestHost(options: options, app: app, paidCallTransport: paidCallTransport, front: front)
        driver = AgentTestDriver(options: options, host: host)
    }

    /// Writes an error-only report for a valid test launch that failed before creating the session
    /// (for example, when `--agent-test-keys` rejects `~/.config/versailles/keys.env`).
    static func reportError(_ message: String, options: AgentTestOptions) {
        let recorder = AgentTestRecorder(command: options.command,
                                         provider: options.providerScript == nil ? .configured : .scripted,
                                         startedAt: Date())
        Task {
            await recorder.recordError(message)
            let report = await recorder.finish(succeeded: false, timedOut: false, journal: [], captures: .init(),
                                               finishedAt: Date(), paidCalls: 0, paidCallLimitExceeded: false)
            print("Versailles agent test: \(report.outcome.rawValue)")
            write(report, to: options.reportDirectory)
            NSApp.terminate(nil)
        }
    }

    /// Writes a report that only carries an error, for launches whose options are malformed.
    /// Returns `false` when no safe report can be written; the caller must then quit by itself.
    static func reportInvalid(_ message: String, arguments: [String]) -> Bool {
        guard let index = arguments.firstIndex(of: AgentTestOptions.reportFlag), index + 1 < arguments.count,
              let directory = try? AgentTestOptions.validateReportDestination(arguments[index + 1]) else {
            return false
        }
        let options = AgentTestOptions(command: "", reportDirectory: directory)
        guard prepare(options) else { return false }
        let recorder = AgentTestRecorder(command: "", provider: .configured, startedAt: Date())
        Task {
            await recorder.recordError("invalid agent test options: \(message)")
            let report = await recorder.finish(succeeded: false, timedOut: false, journal: [], captures: .init(),
                                               finishedAt: Date())
            write(report, to: directory)
            NSApp.terminate(nil)
        }
        return true
    }

    @discardableResult
    func run() async -> AgentTestRunResult {
        await driver.run()
    }

    /// `log.txt` first, then `result.json`: the result marks a complete report.
    fileprivate static func write(_ report: AgentTestReport, to directory: URL) {
        fflush(stdout)
        fflush(stderr)
        let raw = directory.appendingPathComponent(rawLogName)
        let log = (try? String(contentsOf: raw, encoding: .utf8)) ?? ""
        try? Data(AgentTestReport.redactLog(log).utf8).write(to: directory.appendingPathComponent("log.txt"),
                                                            options: .atomic)
        try? FileManager.default.removeItem(at: raw)
        // Later output would recreate nothing: the descriptor still points at the unlinked raw file.
        if let data = try? report.encoded() {
            try? data.write(to: directory.appendingPathComponent("result.json"), options: .atomic)
        }
    }
}

@MainActor
private final class AppAgentTestHost: AgentTestHost {
    private let options: AgentTestOptions
    private let app: AppComposition
    private let paidCallTransport: PaidCallLimitedTransport?
    private let front: AgentTestFrontApplication?
    private let screen = ScreenCaptureKitSource()

    init(options: AgentTestOptions, app: AppComposition, paidCallTransport: PaidCallLimitedTransport?,
         front: AgentTestFrontApplication?) {
        self.options = options
        self.app = app
        self.paidCallTransport = paidCallTransport
        self.front = front
    }

    func log(_ message: String) async {
        print(message)
    }

    func loadConfigured() async {
        await app.model.load()
    }

    func capture(named name: String) async -> AgentTestCaptureResult {
        // Preflight only: the test mode must never raise a permission prompt on the bench.
        guard CGPreflightScreenCaptureAccess() else {
            return .failed("screen recording is not granted to this process")
        }
        let config = CaptureConfiguration(maxDimension: 2560, format: .png, idleFPS: 1, activeFPS: 1,
                                          changeThreshold: 0, excludeOwnWindows: false, showsCursor: true)
        do {
            let frame = try await screen.capture(config)
            try frame.image.data.write(to: options.reportDirectory.appendingPathComponent(name), options: .atomic)
            return .captured(name)
        } catch {
            return .failed(String(describing: error))
        }
    }

    func runTurn(command: String,
                 registry: ProviderRegistry?,
                 onEvent: @escaping @Sendable (AgentEvent) async -> Void,
                 onTiming: @escaping @Sendable (LoopTimingEvent) async -> Void) async -> AgentTestTurnOutcome {
        let front = front
        let hooks = AppComposition.AgentTestHooks(
            registry: registry,
            event: { event in await onEvent(event) },
            timing: { timing in await onTiming(timing) },
            restoreFront: {
                guard let front else { return }
                // Kinds only in the log, never which app.
                let outcome = await front.restore()
                print("Versailles agent test: front app \(outcome.rawValue)")
            })
        let succeeded = await app.runInvocationForAgentTest(command, hooks: hooks)
        return AgentTestTurnOutcome(succeeded: succeeded, notice: app.model.notice)
    }

    func stop() async {
        app.stop()
    }

    func journalEntries() async -> [JournalEntry] {
        await app.journalEntries()
    }

    func paidCallUsage() async -> AgentTestPaidCallUsage {
        paidCallTransport?.usage ?? AgentTestPaidCallUsage()
    }

    func providerConfigSource() async -> AgentTestProviderConfigSource? {
        app.lastProviderConfigSource
    }

    func writeReport(_ report: AgentTestReport) async {
        AgentTestRunner.write(report, to: options.reportDirectory)
    }

    func terminate(exitCode: Int32) async {
        NSApp.terminate(nil)
    }
}
