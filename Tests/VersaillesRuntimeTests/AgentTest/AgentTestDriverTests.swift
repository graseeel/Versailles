import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

private struct FixedAgentTestClock: AgentTestClock {
    let now: Date

    init(now: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        self.now = now
    }

    func sleep(for duration: Duration) async throws {
        if duration == .zero { return }
        // Keep timers parked until cancelled so non-timeout tests are deterministic.
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        await withTaskCancellationHandler {
            for await _ in stream {}
        } onCancel: {
            continuation.finish()
        }
        throw CancellationError()
    }
}

/// Virtual clock for timeout tests: every timer fires at once and the requested durations are
/// recorded, so a test proves how long the driver is *willing* to wait without waiting in wall time
/// (a wall-clock bound on a loaded runner measures the runner, not the driver). Only valid when
/// every dependency the driver races against a timer is hung, because the timer wins immediately.
private final class InstantTimeoutAgentTestClock: AgentTestClock, @unchecked Sendable {
    private let lock = NSLock()
    private var requested: [Duration] = []

    var now: Date { Date(timeIntervalSince1970: 1_800_000_000) }

    var requestedDurations: [Duration] {
        lock.lock()
        defer { lock.unlock() }
        return requested
    }

    func sleep(for duration: Duration) async throws {
        if duration == .zero { return }
        record(duration)
    }

    private func record(_ duration: Duration) {
        lock.lock()
        requested.append(duration)
        lock.unlock()
    }
}

private actor FakeAgentTestHost: AgentTestHost {
    var logs: [String] = []
    var loadConfiguredCalls = 0
    var captureCalls: [String] = []
    var stopCalls = 0
    var eventsOrder: [String] = []
    var writtenReports: [AgentTestReport] = []
    var terminatedExitCodes: [Int32] = []

    var hangCaptureNames: Set<String> = []
    var hangTurn = false
    var hangJournal = false
    var hangStop = false
    var emitEventsOnTurn: [AgentEvent] = []
    var emitTimingsOnTurn: [LoopTimingEvent] = []
    var turnOutcome = AgentTestTurnOutcome(succeeded: true, notice: nil)
    var journal: [JournalEntry] = []
    var paidUsage = AgentTestPaidCallUsage()

    func setPaidUsage(_ usage: AgentTestPaidCallUsage) {
        paidUsage = usage
    }

    func setHang(capture: Set<String> = [], turn: Bool = false, journal: Bool = false, stop: Bool = false) {
        hangCaptureNames = capture
        hangTurn = turn
        hangJournal = journal
        hangStop = stop
    }

    func setTurn(events: [AgentEvent] = [], timings: [LoopTimingEvent] = [],
                 outcome: AgentTestTurnOutcome = .init(succeeded: true, notice: nil),
                 journal: [JournalEntry] = []) {
        emitEventsOnTurn = events
        emitTimingsOnTurn = timings
        turnOutcome = outcome
        self.journal = journal
    }

    func log(_ message: String) async {
        logs.append(message)
    }

    var declineCalls = 0
    func declineConfirmation() async { declineCalls += 1 }

    func loadConfigured() async {
        loadConfiguredCalls += 1
    }

    func capture(named name: String) async -> AgentTestCaptureResult {
        captureCalls.append(name)
        eventsOrder.append("capture:\(name)")
        if hangCaptureNames.contains(name) {
            await parkForeverIgnoringCancellation()
        }
        return .captured(name)
    }

    func runTurn(command: String, registry: ProviderRegistry?,
                 onEvent: @escaping @Sendable (AgentEvent) async -> Void,
                 onTiming: @escaping @Sendable (LoopTimingEvent) async -> Void) async -> AgentTestTurnOutcome {
        eventsOrder.append("turn:start")
        for timing in emitTimingsOnTurn {
            await onTiming(timing)
        }
        for event in emitEventsOnTurn {
            await onEvent(event)
        }
        if hangTurn {
            await parkForeverIgnoringCancellation()
        }
        eventsOrder.append("turn:end")
        return turnOutcome
    }

    func stop() async {
        stopCalls += 1
        eventsOrder.append("stop")
        if hangStop {
            await parkForeverIgnoringCancellation()
        }
    }

    func journalEntries() async -> [JournalEntry] {
        eventsOrder.append("journal")
        if hangJournal {
            await parkForeverIgnoringCancellation()
        }
        return journal
    }

    func paidCallUsage() async -> AgentTestPaidCallUsage {
        paidUsage
    }

    func writeReport(_ report: AgentTestReport) async {
        eventsOrder.append("write:\(report.outcome.rawValue)")
        writtenReports.append(report)
    }

    func terminate(exitCode: Int32) async {
        eventsOrder.append("terminate:\(exitCode)")
        terminatedExitCodes.append(exitCode)
    }

    private func parkForeverIgnoringCancellation() async {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        defer { continuation.finish() }
        for await _ in stream {}
    }
}

private final class ConfirmationTrackingOverlay: Overlay, @unchecked Sendable {
    private let lock = NSLock()
    private var confirmationRequests: [ConfirmationRequest] = []
    private var pendingContinuation: CheckedContinuation<Bool, Never>?

    var requests: [ConfirmationRequest] { lock.withLock { confirmationRequests } }

    func show(state: AgentState, detail: String?) async {}
    func highlight(_ rect: Rect, style: HighlightStyle) async {}
    func showPointerIntent(at point: Point) async {}
    func hide() async {}

    func requestConfirmation(_ request: ConfirmationRequest) async -> Bool {
        lock.withLock { confirmationRequests.append(request) }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.withLock { pendingContinuation = continuation }
            }
        } onCancel: {
            let continuation = self.lock.withLock { () -> CheckedContinuation<Bool, Never>? in
                defer { self.pendingContinuation = nil }
                return self.pendingContinuation
            }
            continuation?.resume(returning: false)
        }
    }
}

private struct RealSessionAgentTestHost: AgentTestHost {
    let coordinator: SessionCoordinator
    let eventBus: EventBus
    let journal: ActionJournal
    let reportBox: ReportBox

    actor ReportBox {
        var reports: [AgentTestReport] = []
        var exitCodes: [Int32] = []
        var stops = 0
        func addReport(_ report: AgentTestReport) { reports.append(report) }
        func addExitCode(_ code: Int32) { exitCodes.append(code) }
        func addStop() { stops += 1 }
    }

    func log(_ message: String) async {}
    func loadConfigured() async {}
    func capture(named name: String) async -> AgentTestCaptureResult { .captured(name) }

    func runTurn(command: String, registry: ProviderRegistry?,
                 onEvent: @escaping @Sendable (AgentEvent) async -> Void,
                 onTiming: @escaping @Sendable (LoopTimingEvent) async -> Void) async -> AgentTestTurnOutcome {
        let busStream = await eventBus.subscribe()
        let timingStream = await coordinator.subscribeTiming()
        let eventTask = Task {
            for await event in busStream {
                await onEvent(event)
            }
        }
        let timingTask = Task {
            for await timing in timingStream { await onTiming(timing) }
        }
        defer {
            eventTask.cancel()
            timingTask.cancel()
        }
        await coordinator.start()
        let now = Date()
        await coordinator.runTurn(transcript: Transcript(
            id: UUID(), text: command, isFinal: true, locale: "pt-BR",
            startedAt: now, updatedAt: now, providerID: "keyboard"))
        await coordinator.stop()
        try? await Task.sleep(for: .milliseconds(50))
        return AgentTestTurnOutcome(succeeded: false, notice: nil)
    }

    func stop() async {
        await reportBox.addStop()
        await coordinator.interrupt(source: .ui)
    }

    func journalEntries() async -> [JournalEntry] { await journal.entries() }
    func writeReport(_ report: AgentTestReport) async { await reportBox.addReport(report) }
    func terminate(exitCode: Int32) async { await reportBox.addExitCode(exitCode) }
}

private actor ScriptedConfirmationRouter: TurnRouter {
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        let step = ActionStep(
            id: UUID(),
            action: .press(try KeyCombo(key: "w", modifiers: [.command])),
            origin: .planner,
            provenance: StepProvenance(referencedElementIDs: [], textFromScreen: false, snapshotGeneration: 1))
        let stream = AsyncThrowingStream<PlannedStep, Error> { continuation in
            continuation.yield(.action(step))
            continuation.yield(.control(.done))
            continuation.finish()
        }
        return .planner(stream: stream)
    }
}

private actor DummyObserver: Observer {
    func currentObservation() async -> ObservationUpdate {
        let app = AppRef(bundleID: "com.apple.calculator", name: "Calculadora", pid: 77)
        let snapshot = AccessibilitySnapshot(app: app, elements: [
            ScreenElement(id: ElementID(rawValue: "e1"), role: .window, rawRole: "AXWindow",
                          title: "Calculadora", frame: Rect(x: 0, y: 0, width: 300, height: 400),
                          isEnabled: true, isFocused: true, isSelected: false, actions: [], depth: 0, app: app),
        ], capturedAt: Date(), focusedElement: ElementID(rawValue: "e1"))
        return ObservationUpdate(snapshot: snapshot, image: nil, changeRatio: 0,
                                 elementsInvalidated: false, generation: 1)
    }

    func reobserve(after action: Action) async -> ObservationUpdate {
        await currentObservation()
    }
}

private actor RecordingStepExecutor: StepExecutor {
    var executed: [Action] = []

    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        executed.append(step.action)
        return ActionExecutionResult(step: step, outcome: .success, duration: .milliseconds(5),
                                     effectApplied: true)
    }

    func resetInterruptState() async {}

    nonisolated func stopMonitoring() {}
}

@Suite("AgentTestDriver")
struct AgentTestDriverTests {
    private func options(timeout: Duration = .seconds(5), providerScript: URL? = nil) -> AgentTestOptions {
        AgentTestOptions(command: "abre a Calculadora",
                         reportDirectory: URL(fileURLWithPath: "/tmp/versailles-driver-test", isDirectory: true),
                         providerScript: providerScript,
                         timeout: timeout)
    }

    // MARK: - R1: Confirmation is never approved

    /// A question answered on the pill is done, and its text is in the local report only: never in the log.
    @Test func anAnswerIsReportedInItsOwnField() async throws {
        let host = FakeAgentTestHost()
        let answer = "A capital da Austrália é Camberra."
        await host.setTurn(outcome: .init(succeeded: true, answer: answer))
        let options = AgentTestOptions(command: "qual é a capital da Austrália", reportDirectory: URL(fileURLWithPath: "/tmp/agent-test"))
        let result = await AgentTestDriver(options: options, host: host, clock: FixedAgentTestClock()).run()
        #expect(result.report.outcome == .succeeded && result.exitCode == 0)
        #expect(result.report.answer == answer)
        let written = try #require(await host.writtenReports.first)
        let data = try written.encoded()
        #expect(try JSONDecoder.agentTest.decode(AgentTestReport.self, from: data).answer == answer)
        #expect(await host.logs.allSatisfy { !$0.contains("Camberra") })
        // A command that is not a question has no such field.
        await host.setTurn()
        let plain = await AgentTestDriver(options: options, host: host, clock: FixedAgentTestClock()).run()
        #expect(try !String(decoding: plain.report.encoded(), as: UTF8.self).contains("\"answer\""))
    }

    @Test func decisionPolicyStopsWithoutApprovalOnConfirmation() {
        let step = ActionStep(id: UUID(), action: .openApplication(name: "com.apple.calculator"), origin: .planner)
        let request = ConfirmationRequest(id: UUID(), summary: "Abrir Calculadora?", risk: .low,
                                          step: step, expiresAt: Date().addingTimeInterval(30))
        #expect(AgentTestDecisionPolicy.action(for: .confirmationRequested(request)) == .captureAfterAndStop)
        #expect(AgentTestDecisionPolicy.action(for: .stateChanged(.thinking)) == .ignore)
        #expect(AgentTestDecisionPolicy.action(for: .interrupted(.ui)) == .ignore)
        #expect(AgentTestDecisionPolicy.action(for: .failure(.network("offline"))) == .ignore)
        #expect(AgentTestDecisionPolicy.action(for: .assistantSpeech("oi")) == .ignore)
    }

    @Test func calledByNameAConfirmationIsDeclinedAndTheRunGoesOn() async {
        let host = FakeAgentTestHost()
        let step = ActionStep(id: UUID(), action: .openApplication(name: "com.apple.calculator"), origin: .planner)
        let request = ConfirmationRequest(id: UUID(), summary: "Confirmar ação", risk: .medium,
                                          step: step, expiresAt: Date().addingTimeInterval(30))
        await host.setTurn(events: [.confirmationRequested(request), .stateChanged(.idle), .confirmationRequested(request)])
        var called = options()
        called.audio = .init(file: URL(fileURLWithPath: "/tmp/a.wav"), mode: .wake)
        let result = await AgentTestDriver(options: called, host: host, clock: FixedAgentTestClock(),
                                           config: .init(confirmationDisplayDelay: .zero)).run()
        #expect(result.report.confirmation?.approved == false)
        #expect(await host.declineCalls == 2)
        #expect(await host.stopCalls == 0)
        #expect(await host.eventsOrder.prefix(4) == ["capture:before.png", "turn:start", "turn:end", "capture:after.png"],
                "the last picture is taken once the recording ended")
    }

    @Test func driverCapturesAfterAndStopsOnConfirmation() async {
        let host = FakeAgentTestHost()
        let step = ActionStep(id: UUID(), action: .openApplication(name: "com.apple.calculator"), origin: .planner)
        let request = ConfirmationRequest(id: UUID(), summary: "Confirmar ação", risk: .medium,
                                          step: step, expiresAt: Date().addingTimeInterval(30))
        await host.setTurn(events: [.stateChanged(.awaitingConfirmation), .confirmationRequested(request)],
                           outcome: .init(succeeded: false, notice: nil))
        let driver = AgentTestDriver(
            options: options(),
            host: host,
            clock: FixedAgentTestClock(),
            config: .init(confirmationDisplayDelay: .zero, postTimeoutStopGrace: .milliseconds(200),
                          captureTimeout: .milliseconds(200), journalTimeout: .milliseconds(200)))
        let result = await driver.run()

        #expect(result.report.outcome == .awaitingConfirmation)
        #expect(result.report.confirmation?.approved == false)
        #expect(result.exitCode == 3)
        #expect(await host.stopCalls == 1)
        let order = await host.eventsOrder
        let afterIdx = order.firstIndex(of: "capture:after.png")
        let stopIdx = order.firstIndex(of: "stop")
        #expect(afterIdx != nil)
        #expect(stopIdx != nil)
        if let afterIdx, let stopIdx {
            #expect(afterIdx < stopIdx)
        }
        #expect(await host.terminatedExitCodes == [3])
    }

    @Test func realSessionNeverExecutesStepWhenConfirmationIsRequested() async throws {
        let bus = EventBus()
        let journal = ActionJournal()
        let executor = RecordingStepExecutor()
        let overlay = ConfirmationTrackingOverlay()
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: ScriptedConfirmationRouter(),
                gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: executor,
                observer: DummyObserver(),
                voice: FakeVoiceIO(),
                overlay: overlay,
                journal: journal,
                eventBus: bus),
            configuration: .init(silentMode: true, reopenListeningOnAsk: false))
        let box = RealSessionAgentTestHost.ReportBox()
        let host = RealSessionAgentTestHost(
            coordinator: coordinator,
            eventBus: bus,
            journal: journal,
            reportBox: box)
        let driver = AgentTestDriver(
            options: options(timeout: .seconds(5)),
            host: host,
            clock: FixedAgentTestClock(),
            config: .init(confirmationDisplayDelay: .zero, postTimeoutStopGrace: .seconds(1),
                          captureTimeout: .seconds(1), journalTimeout: .seconds(1)))

        let result = await driver.run()

        #expect(overlay.requests.count == 1)
        #expect(await box.stops == 1)
        #expect(await executor.executed.isEmpty)
        #expect(result.report.outcome == .awaitingConfirmation)
        #expect(result.report.confirmation?.approved == false)
        #expect(result.exitCode == 3)
        #expect(await box.exitCodes == [3])
    }

    // MARK: - R2: End-to-end timeout with hung turn, capture, and journal

    @Test(.timeLimit(.minutes(1)))
    func timeoutFinishesPromptlyWhenTurnCaptureAndJournalNeverRespond() async {
        let host = FakeAgentTestHost()
        await host.setHang(capture: ["before.png", "after.png"], turn: true, journal: true, stop: true)

        let clock = InstantTimeoutAgentTestClock()
        let driver = AgentTestDriver(
            options: options(timeout: .milliseconds(80)),
            host: host,
            clock: clock,
            config: .init(confirmationDisplayDelay: .zero,
                          postTimeoutStopGrace: .milliseconds(80),
                          captureTimeout: .milliseconds(80),
                          journalTimeout: .milliseconds(80)))

        let result = await driver.run()

        // "Promptly" means every wait the driver armed is bounded by the configured budget (none
        // falls back to the 90 s-class defaults) and it armed some. The run returning at all with
        // every dependency hung proves no wait is unbounded (the time limit above guards a hang).
        let waits = clock.requestedDurations
        #expect(!waits.isEmpty)
        #expect(waits.allSatisfy { $0 <= .milliseconds(80) }, "armed waits: \(waits)")
        #expect(result.report.outcome == .timedOut)
        #expect(result.exitCode == 1)
        #expect(await host.stopCalls == 1)
        #expect(await host.writtenReports.count == 1)
        #expect(await host.writtenReports.first?.outcome == .timedOut)
        #expect(await host.terminatedExitCodes == [1])
        #expect(result.report.captures.before == nil)
        #expect(result.report.captures.after == nil)
    }

    @Test func succeededRunReturnsZeroAndWritesReport() async {
        let host = FakeAgentTestHost()
        await host.setTurn(events: [.stateChanged(.thinking), .stateChanged(.idle)],
                           outcome: .init(succeeded: true, notice: nil))
        let driver = AgentTestDriver(options: options(), host: host, clock: FixedAgentTestClock())
        let result = await driver.run()
        #expect(result.report.outcome == .succeeded)
        #expect(result.exitCode == 0)
        #expect(await host.loadConfiguredCalls == 1)
        #expect(await host.terminatedExitCodes == [0])
    }

    @Test func paidCallLimitOutcomeReturnsExitOneAndReportsCount() async {
        let host = FakeAgentTestHost()
        await host.setPaidUsage(.init(calls: 3, limitExceeded: true))
        await host.setTurn(events: [.stateChanged(.thinking), .stateChanged(.interrupted)],
                           outcome: .init(succeeded: false, notice: nil))
        let driver = AgentTestDriver(options: options(), host: host, clock: FixedAgentTestClock())
        let result = await driver.run()
        #expect(result.report.outcome == .paidCallLimit)
        #expect(result.report.paidCalls == 3)
        #expect(result.exitCode == 1)
        #expect(await host.terminatedExitCodes == [1])
    }

    @Test func defaultConfirmationDelayWaitsPastOverlayAnimationAndClickProtection() async {
        // Opening drop / 850 ms click protection + 160 ms button fade-in = 1010 ms minimum.
        let defaultConfig = AgentTestHostConfig()
        #expect(defaultConfig.confirmationDisplayDelay >= .milliseconds(1100))

        let host = FakeAgentTestHost()
        let step = ActionStep(id: UUID(), action: .openApplication(name: "com.apple.calculator"), origin: .planner)
        let request = ConfirmationRequest(id: UUID(), summary: "Abrir Calculadora?", risk: .low,
                                          step: step, expiresAt: Date().addingTimeInterval(30))
        await host.setTurn(events: [.stateChanged(.awaitingConfirmation), .confirmationRequested(request)],
                           outcome: .init(succeeded: false, notice: nil))
        let clock = InstantTimeoutAgentTestClock()
        let driver = AgentTestDriver(
            options: options(timeout: .seconds(30)),
            host: host,
            clock: clock,
            config: defaultConfig)
        let result = await driver.run()

        #expect(result.report.outcome == .awaitingConfirmation)
        #expect(clock.requestedDurations.contains(defaultConfig.confirmationDisplayDelay))
    }
}
