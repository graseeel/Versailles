import Foundation
import VersaillesCore
import VersaillesProviders

/// Maps an `AgentTestOutcome` to the test mode exit status (`0` succeeded, `3` awaiting confirmation, `1` other).
public enum AgentTestExitCode {
    public static func code(for outcome: AgentTestOutcome) -> Int32 {
        switch outcome {
        case .succeeded: return 0
        case .awaitingConfirmation: return 3
        case .blocked, .paidCallLimit, .timedOut, .error, .failed: return 1
        }
    }
}

/// Action returned by `AgentTestDecisionPolicy` for each observed `AgentEvent`.
public enum AgentTestEventAction: Hashable, Sendable {
    case ignore
    case captureAfterAndStop
}

/// Pure event-to-action policy for agent test mode.
/// Confirmation requests are never approved: they capture the prompt and stop the session.
public enum AgentTestDecisionPolicy {
    public static func action(for event: AgentEvent) -> AgentTestEventAction {
        if case .confirmationRequested = event {
            return .captureAfterAndStop
        }
        return .ignore
    }
}

/// Clock abstraction so driver timing can be injected in unit tests.
public protocol AgentTestClock: Sendable {
    var now: Date { get }
    func sleep(for duration: Duration) async throws
}

/// Default wall/task-sleep clock used by the real app.
public struct SystemAgentTestClock: AgentTestClock {
    public init() {}
    public var now: Date { Date() }
    public func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

/// Result of one capture attempt made through `AgentTestHost`.
public enum AgentTestCaptureResult: Hashable, Sendable {
    case captured(String)
    case failed(String)
}

/// Result of one turn executed through `AgentTestHost`.
public struct AgentTestTurnOutcome: Hashable, Sendable {
    public var succeeded: Bool
    public var notice: String?
    /// The answer the pill showed, when the command was a question.
    public var answer: String?

    public init(succeeded: Bool, notice: String? = nil, answer: String? = nil) {
        self.succeeded = succeeded
        self.notice = notice
        self.answer = answer
    }
}

/// Result returned by `AgentTestDriver.run()`.
public struct AgentTestRunResult: Hashable, Sendable {
    public var report: AgentTestReport
    public var exitCode: Int32

    public init(report: AgentTestReport, exitCode: Int32) {
        self.report = report
        self.exitCode = exitCode
    }
}

/// Timing parameters for `AgentTestDriver`.
public struct AgentTestHostConfig: Hashable, Sendable {
    public var confirmationDisplayDelay: Duration
    public var postTimeoutStopGrace: Duration
    public var captureTimeout: Duration
    public var journalTimeout: Duration

    /// Waits for the Dobra confirmation pill opening animation, 850 ms click-protection window,
    /// and 160 ms button fade-in to finish before capturing `after.png`.
    public static let defaultConfirmationDisplayDelay: Duration = .milliseconds(1250)

    public init(confirmationDisplayDelay: Duration = AgentTestHostConfig.defaultConfirmationDisplayDelay,
                postTimeoutStopGrace: Duration = .seconds(10),
                captureTimeout: Duration = .seconds(5),
                journalTimeout: Duration = .seconds(5)) {
        self.confirmationDisplayDelay = confirmationDisplayDelay
        self.postTimeoutStopGrace = postTimeoutStopGrace
        self.captureTimeout = captureTimeout
        self.journalTimeout = journalTimeout
    }
}

/// Platform boundary for `AgentTestDriver`.
/// Deliberately exposes no confirmation approval method: test mode can only interrupt (`stop()`) or say no.
public protocol AgentTestHost: Sendable {
    func log(_ message: String) async
    func loadConfigured() async
    func capture(named name: String) async -> AgentTestCaptureResult
    func runTurn(command: String,
                 registry: ProviderRegistry?,
                 onEvent: @escaping @Sendable (AgentEvent) async -> Void,
                 onTiming: @escaping @Sendable (LoopTimingEvent) async -> Void) async -> AgentTestTurnOutcome
    func stop() async
    /// Says no to the confirmation on the screen, in a run that goes on with the next utterance.
    func declineConfirmation() async
    func journalEntries() async -> [JournalEntry]
    func paidCallUsage() async -> AgentTestPaidCallUsage
    func providerConfigSource() async -> AgentTestProviderConfigSource?
    /// What a recorded-audio run measured; `nil` for a typed command.
    func audioReport() async -> AgentTestAudioReport?
    /// Time the run needs on top of the timeout: the length of the recording.
    func extraTimeout() async -> Duration
    func writeReport(_ report: AgentTestReport) async
    func terminate(exitCode: Int32) async
}

public extension AgentTestHost {
    func declineConfirmation() async {
        await stop()
    }

    func paidCallUsage() async -> AgentTestPaidCallUsage {
        AgentTestPaidCallUsage()
    }

    func providerConfigSource() async -> AgentTestProviderConfigSource? {
        nil
    }

    func audioReport() async -> AgentTestAudioReport? {
        nil
    }

    func extraTimeout() async -> Duration {
        .zero
    }
}

/// Portable coordinator for one agent test run.
/// Drives event recording, never-approve confirmation handling, bounded timeouts and final report output.
public actor AgentTestDriver {
    private let options: AgentTestOptions
    private let host: any AgentTestHost
    private let clock: any AgentTestClock
    private let config: AgentTestHostConfig
    private let recorder: AgentTestRecorder
    private var afterCapture: Task<String?, Never>?

    public init(options: AgentTestOptions,
                host: any AgentTestHost,
                clock: any AgentTestClock = SystemAgentTestClock(),
                config: AgentTestHostConfig = .init()) {
        self.options = options
        self.host = host
        self.clock = clock
        self.config = config
        self.recorder = AgentTestRecorder(command: options.command,
                                          provider: options.providerScript == nil ? .configured : .scripted,
                                          startedAt: clock.now)
    }

    public func run() async -> AgentTestRunResult {
        await host.log("Versailles agent test: start (provider \(options.providerScript == nil ? "configured" : "scripted"))")

        var registry: ProviderRegistry?
        if let path = options.providerScript {
            do {
                let script = try AgentTestScript.decode(try Data(contentsOf: path))
                registry = await AgentTestScript.registry(for: script)
            } catch {
                await recorder.recordError("provider script: \(error)")
                return await finish(succeeded: false, timedOut: false, before: nil)
            }
        } else {
            await host.loadConfigured()
        }

        let before = await captureBounded("before.png")
        let command = options.command
        let host = self.host
        let onEvent: @Sendable (AgentEvent) async -> Void = { [weak self] event in
            await self?.observe(event)
        }
        let onTiming: @Sendable (LoopTimingEvent) async -> Void = { [weak self] timing in
            await self?.recordTiming(timing)
        }
        let turn = Task { () -> AgentTestTurnOutcome in
            await host.runTurn(command: command, registry: registry, onEvent: onEvent, onTiming: onTiming)
        }

        let limit = options.timeout + (await host.extraTimeout())
        guard let outcome = await first(of: turn, within: limit) else {
            await host.log("Versailles agent test: timeout after \(limit), interrupting")
            await captureAfterOnce()
            let stopTask = Task { await host.stop() }
            _ = await first(of: stopTask, within: config.postTimeoutStopGrace)
            _ = await first(of: turn, within: config.postTimeoutStopGrace)
            return await finish(succeeded: false, timedOut: true, before: before)
        }

        if !outcome.succeeded, let notice = outcome.notice {
            await recorder.recordError(notice)
        }
        return await finish(succeeded: outcome.succeeded, timedOut: false, before: before, answer: outcome.answer)
    }

    private func recordTiming(_ timing: LoopTimingEvent) async {
        await recorder.record(timing)
    }

    private func observe(_ event: AgentEvent) async {
        await recorder.record(event, at: clock.now)
        guard AgentTestDecisionPolicy.action(for: event) == .captureAfterAndStop else { return }
        if options.audio?.mode == .wake {
            await host.log("Versailles agent test: confirmation requested, declining it and going on")
            try? await clock.sleep(for: config.confirmationDisplayDelay)
            return await host.declineConfirmation()
        }
        await host.log("Versailles agent test: confirmation requested, stopping without approval")
        try? await clock.sleep(for: config.confirmationDisplayDelay)
        await captureAfterOnce()
        await host.stop()
    }

    /// Concurrent callers (confirmation, timeout, finish) share the first capture.
    private func captureAfterOnce() async {
        if afterCapture == nil {
            afterCapture = Task { await self.captureBounded("after.png") }
        }
        _ = await afterCapture?.value
    }

    private func captureBounded(_ name: String) async -> String? {
        let host = self.host
        let task = Task { await host.capture(named: name) }
        guard let result = await first(of: task, within: config.captureTimeout) else {
            await recorder.recordError("capture \(name): timed out after \(config.captureTimeout)")
            return nil
        }
        switch result {
        case let .captured(fileName):
            return fileName
        case let .failed(reason):
            await recorder.recordError("capture \(name): \(reason)")
            return nil
        }
    }

    private func journalEntriesBounded() async -> [JournalEntry] {
        let host = self.host
        let task = Task { await host.journalEntries() }
        guard let entries = await first(of: task, within: config.journalTimeout) else {
            await recorder.recordError("journal entries: timed out after \(config.journalTimeout)")
            return []
        }
        return entries
    }

    private func finish(succeeded: Bool, timedOut: Bool, before: String?, answer: String? = nil) async -> AgentTestRunResult {
        await captureAfterOnce()
        let after = await afterCapture?.value
        let journal = await journalEntriesBounded()
        let paidUsage = await host.paidCallUsage()
        let configSource = await host.providerConfigSource()
        var report = await recorder.finish(succeeded: succeeded, timedOut: timedOut, journal: journal,
                                           captures: .init(before: before, after: after),
                                           finishedAt: clock.now,
                                           paidCalls: paidUsage.calls,
                                           paidCallLimitExceeded: paidUsage.limitExceeded,
                                           providerConfigSource: configSource)
        report.audio = await host.audioReport()
        report.answer = answer
        await host.log("Versailles agent test: \(report.outcome.rawValue)")
        await host.writeReport(report)
        let exitCode = AgentTestExitCode.code(for: report.outcome)
        await host.terminate(exitCode: exitCode)
        return AgentTestRunResult(report: report, exitCode: exitCode)
    }

    /// The task's result, or `nil` once `limit` passes. Waiting on `Task.value` ignores
    /// cancellation, so the race runs in unstructured tasks and the loser is abandoned, never awaited.
    private func first<T: Sendable>(of task: Task<T, Never>, within limit: Duration) async -> T? {
        let (results, continuation) = AsyncStream.makeStream(of: T?.self)
        let clock = self.clock
        let waiter = Task { continuation.yield(await task.value) }
        let timer = Task {
            try? await clock.sleep(for: limit)
            guard !Task.isCancelled else { return }
            continuation.yield(nil)
        }
        defer {
            waiter.cancel()
            timer.cancel()
            continuation.finish()
        }
        for await result in results { return result }
        return nil
    }
}
