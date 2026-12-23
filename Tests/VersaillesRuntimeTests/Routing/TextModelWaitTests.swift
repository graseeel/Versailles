import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders

/// A text model scripted step by step, which records when its request is cancelled.
final class ScriptedTextModel: GeneratorProvider, @unchecked Sendable {
    enum Step: Sendable {
        case wait(Duration)
        case text(String)
        case fail(VersaillesError)
        /// Never writes again until cancelled, like a server sending only keep-alive comments.
        case hang
        /// The answer's end (usage) while the connection stays open.
        case end
    }

    let id: ProviderID
    let kind = ProviderKind.generator
    let displayName: String
    let capabilities: Set<Capability> = [.textInput, .textGeneration, .streamingOutput]

    private let lock = NSLock()
    private var rounds: [[Step]]
    private var cancelled = 0
    private var requests = 0
    private var yielded = 0
    private let sleep: @Sendable (Duration) async throws -> Void

    /// One script per call; the last one repeats. `sleep` runs the `.wait` steps: real time unless a test
    /// hands in a clock of its own.
    init(
        id: String = "quebragalho",
        displayName: String = "QuebraGalho",
        rounds: [[Step]],
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.id = ProviderID(rawValue: id)
        self.displayName = displayName
        self.rounds = rounds
        self.sleep = sleep
    }

    var cancelledRequests: Int { lock.withLock { cancelled } }
    var requestCount: Int { lock.withLock { requests } }
    /// How many pieces of text the model has written so far.
    var textsYielded: Int { lock.withLock { yielded } }

    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        let steps: [Step] = lock.withLock {
            requests += 1
            return rounds.count > 1 ? rounds.removeFirst() : (rounds.first ?? [])
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for step in steps {
                        switch step {
                        case let .wait(duration): try await sleep(duration)
                        case let .text(text):
                            lock.withLock { yielded += 1 }
                            continuation.yield(.textDelta(text))
                        case let .fail(error): throw error
                        case .hang: try await sleep(.seconds(3_600))
                        case .end: continuation.yield(.finished(GenerationUsage(model: "muse-ember-1.1", total: .zero)))
                        }
                    }
                    continuation.yield(.finished(GenerationUsage(model: "muse-ember-1.1", total: .zero)))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { [weak self] termination in
                task.cancel()
                if case .cancelled = termination { self?.lock.withLock { self?.cancelled += 1 } }
            }
        }
    }
}

/// A clock that moves only when the test moves it. The watchdog and the scripted model both sleep on it, so
/// a limit passes exactly when the test lets time reach it, whatever the load of the machine.
final class ManualWaitClock: @unchecked Sendable {
    private struct Sleeper { let id: Int; let wake: Duration; let continuation: CheckedContinuation<Void, Error> }

    private let lock = NSLock()
    private let origin = ContinuousClock.now
    private var offset = Duration.zero
    private var sleepers: [Sleeper] = []
    private var nextID = 0

    var waitClock: TextModelWaitClock {
        TextModelWaitClock(
            now: { [self] in lock.withLock { origin.advanced(by: offset) } },
            sleep: { [self] deadline in try await sleep(until: origin.duration(to: deadline)) }
        )
    }

    var elapsed: Duration { lock.withLock { offset } }
    var sleeperCount: Int { lock.withLock { sleepers.count } }

    func sleep(for duration: Duration) async throws {
        try await sleep(until: lock.withLock { offset + duration })
    }

    private func sleep(until wake: Duration) async throws {
        let id = lock.withLock { () -> Int in nextID += 1; return nextID }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let due = lock.withLock { () -> Bool in
                    if wake <= offset { return true }
                    sleepers.append(Sleeper(id: id, wake: wake, continuation: continuation))
                    return false
                }
                if due { continuation.resume() }
            }
        } onCancel: {
            let cancelled = lock.withLock { () -> Sleeper? in
                guard let index = sleepers.firstIndex(where: { $0.id == id }) else { return nil }
                return sleepers.remove(at: index)
            }
            cancelled?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Moves time to the earliest wake-up and wakes everything due then. False when nobody is sleeping.
    @discardableResult
    func advanceToNextWake() -> Bool {
        let due = lock.withLock { () -> [Sleeper]? in
            guard let next = sleepers.map(\.wake).min() else { return nil }
            offset = max(offset, next)
            let due = sleepers.filter { $0.wake <= offset }
            sleepers.removeAll { $0.wake <= offset }
            return due
        }
        due?.forEach { $0.continuation.resume() }
        return due != nil
    }

    /// Runs `body`, moving time only while `expectedSleepers` tasks (the watchdog and the model) are all
    /// asleep: a step is never taken while one of them is still working out its next sleep, so the order of
    /// events is the same on every run.
    ///
    /// `isQuiet` says that everything the model wrote has also been seen by the consumer, which is after the
    /// watchdog recorded it: time never moves while a piece of text is still on its way.
    func run<T: Sendable>(
        expectedSleepers: Int = 2,
        isQuiet: @escaping @Sendable () -> Bool,
        _ body: @escaping @Sendable () async -> T
    ) async -> T {
        let task = Task { await body() }
        let driver = Task {
            while !Task.isCancelled {
                if sleeperCount >= expectedSleepers, isQuiet() { advanceToNextWake() } else { await Task.yield() }
            }
        }
        let result = await task.value
        driver.cancel()
        return result
    }
}

final class WaitReceivedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

/// Collects the planner-call reports a router sends to the log.
final class PlannerCallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [TextModelCallReport] = []
    var reports: [TextModelCallReport] { lock.withLock { stored } }
    func append(_ report: TextModelCallReport) { lock.withLock { stored.append(report) } }
}

/// Every wait for the text model has a limit, and the limit names the reason.
@Suite("TextModelWait", .timeLimit(.minutes(5)))
struct TextModelWaitTests {
    /// For what runs on the real clock and is not about a limit: the default 15 s ran out on a busy machine.
    private static let patient = TextModelWaitLimits(firstText: .seconds(600), betweenText: .seconds(600),
                                                     firstTextBeforeNewTry: .seconds(600))

    private func drain(
        _ model: ScriptedTextModel,
        limits: TextModelWaitLimits,
        log: PlannerCallLog? = nil
    ) async -> (text: String, error: Error?, elapsed: Duration) {
        var report: (@Sendable (TextModelCallReport) -> Void)?
        if let log { report = { log.append($0) } }
        let started = ContinuousClock.now
        let stream = TextModelWait.guarding(
            model.generate(GenerationRequest(messages: [])),
            limits: limits, providerID: model.id.rawValue, providerName: model.displayName, round: 0,
            report: report
        )
        var text = ""
        do {
            for try await event in stream {
                if case let .textDelta(delta) = event { text += delta }
            }
            return (text, nil, started.duration(to: .now))
        } catch {
            return (text, error, started.duration(to: .now))
        }
    }

    @Test func aSilentModelEndsAtTheFirstTextLimitAndItsRequestIsCancelled() async {
        // What QuebraGalho did with mistral-5-flash: keep-alive only, nothing written for 29 s.
        let log = PlannerCallLog()
        let result = await drain(
            pieces: [.hang], limits: .init(firstText: .milliseconds(200), betweenText: .seconds(5)), log: log
        ) { model in
            #expect(await waitUntil { model.cancelledRequests == 1 })
        }

        let timedOut = result.error as? TextModelTimedOut
        #expect(timedOut?.phase == .firstText)
        #expect(timedOut?.providerName == "QuebraGalho")
        #expect(result.elapsed == .milliseconds(200))
        #expect(await waitUntil { log.reports.count == 1 })
        #expect(log.reports.first?.outcome == .timedOut(.firstText))
        #expect(log.reports.first?.timeToFirstText == nil)
    }

    @Test func anAnswerThatStopsHalfwayEndsAtTheBetweenTextLimit() async {
        let result = await drain(
            pieces: [.text("open-url https://www.youtube.com/"), .hang],
            limits: .init(firstText: .seconds(5), betweenText: .milliseconds(200)), log: PlannerCallLog()
        )

        #expect((result.error as? TextModelTimedOut)?.phase == .stalled)
        #expect(result.text == "open-url https://www.youtube.com/")
        // Seen at the next recheck of the watchdog after the limit, never later than `recheck` past it.
        #expect(result.elapsed >= .milliseconds(200) && result.elapsed <= .milliseconds(200) + TextModelWait.recheck)
    }

    /// Same script as always, on a clock the test moves: no sleep, no load, no flake.
    private func drain(
        pieces: [ScriptedTextModel.Step],
        limits: TextModelWaitLimits,
        log: PlannerCallLog,
        afterwards: (@Sendable (ScriptedTextModel) async -> Void)? = nil
    ) async -> (text: String, error: Error?, elapsed: Duration) {
        let clock = ManualWaitClock()
        let model = ScriptedTextModel(rounds: [pieces], sleep: { try await clock.sleep(for: $0) })
        let received = WaitReceivedCounter()
        let result: (text: String, error: Error?, elapsed: Duration) = await clock.run(isQuiet: { model.textsYielded == received.value }) {
            let stream = TextModelWait.guarding(
                model.generate(GenerationRequest(messages: [])),
                limits: limits, providerID: model.id.rawValue, providerName: model.displayName, round: 0,
                report: { log.append($0) }, clock: clock.waitClock
            )
            var text = ""
            do {
                for try await event in stream {
                    if case let .textDelta(delta) = event { text += delta; received.increment() }
                }
                return (text, nil, clock.elapsed)
            } catch {
                return (text, error, clock.elapsed)
            }
        }
        await afterwards?(model)
        return result
    }

    @Test func aSlowButSteadyAnswerIsNeverCut() async {
        // Six pieces 120 ms apart: 720 ms in all, past the 300 ms first-text limit only as a whole.
        let pieces = (0..<6).flatMap { index -> [ScriptedTextModel.Step] in [.wait(.milliseconds(120)), .text("\(index)")] }
        let log = PlannerCallLog()
        let result = await drain(pieces: pieces, limits: .init(firstText: .milliseconds(300), betweenText: .milliseconds(300)), log: log)

        #expect(result.error == nil)
        #expect(result.text == "012345")
        let report = log.reports.first
        #expect(report?.outcome == .finished)
        #expect(report?.model == "muse-ember-1.1")
        #expect(report?.timeToFirstText == .milliseconds(120))
        #expect(report?.total == .milliseconds(720))
        #expect(report?.textCharacters == 6)
    }

    /// The limit is exact: a piece that arrives at the limit is too late, one just before it is in time.
    @Test func theBetweenTextLimitIsExactOnTheInjectedClock() async {
        let limits = TextModelWaitLimits(firstText: .seconds(5), betweenText: .milliseconds(300))
        let inTime = await drain(
            pieces: [.text("a"), .wait(.milliseconds(299)), .text("b")], limits: limits, log: PlannerCallLog()
        )
        #expect(inTime.error == nil)
        #expect(inTime.text == "ab")

        let late = await drain(
            pieces: [.text("a"), .wait(.milliseconds(301)), .text("b")], limits: limits, log: PlannerCallLog()
        )
        #expect((late.error as? TextModelTimedOut)?.phase == .stalled)
        #expect(late.text == "a")
    }

    @Test func aFailureKeepsItsErrorAndIsReportedByKind() async {
        let model = ScriptedTextModel(rounds: [[.wait(.milliseconds(30)), .fail(.http(status: 503, bodyPreview: "all combo targets unavailable"))]])
        let log = PlannerCallLog()
        let result = await drain(model, limits: Self.patient, log: log)

        guard case let .http(status, _)? = result.error as? VersaillesError else {
            Issue.record("expected the HTTP error, got \(String(describing: result.error))")
            return
        }
        #expect(status == 503)
        #expect(log.reports.first?.outcome == .failed("http-503"))
        // The log line carries tags and numbers, never what the server said.
        #expect(log.reports.first?.logLine.contains("combo") == false)
        #expect(log.reports.first?.logLine.contains("outcome=failed-http-503") == true)
    }

    @Test func anAnswerClosedRightAfterItsEndIsReportedFinished() async {
        // The plan parser closes the request as soon as the end arrives (seen live on 20/12/2026).
        let model = ScriptedTextModel(rounds: [[.text("click @e1\n"), .end, .hang]])
        let log = PlannerCallLog()
        // Consumed inside a task, as the parser does: leaving it releases the stream, which closes the request.
        let consumer = Task {
            let stream = TextModelWait.guarding(
                model.generate(GenerationRequest(messages: [])),
                limits: Self.patient, providerID: "quebragalho", providerName: "QuebraGalho", round: 1,
                report: { log.append($0) }
            )
            for try await event in stream {
                if case .finished = event { break }
            }
        }
        #expect((try? await consumer.value) != nil)
        #expect(await waitUntil { log.reports.count == 1 })
        #expect(log.reports.first?.outcome == .finished)
        #expect(log.reports.first?.model == "muse-ember-1.1")
    }

    @Test func theLogLineHasIdsTimesAndATagOnly() {
        let report = TextModelCallReport(
            providerID: "quebragalho", model: "muse-ember-1.1", round: 1,
            timeToFirstText: .milliseconds(1_935), total: .milliseconds(1_964), textCharacters: 9, outcome: .finished,
            reasoningEffort: "low"
        )
        #expect(report.logLine == "planner call provider=quebragalho model=muse-ember-1.1 round=1 "
            + "first-text-ms=1935 total-ms=1964 chars=9 outcome=finished effort=low cached=? out=?")
        // No effort sent is "none"; a call that ended before the provider said is "?".
        var sentNone = report
        sentNone.reasoningEffort = nil
        #expect(sentNone.logLine.hasSuffix("outcome=finished effort=none cached=? out=?"))
        var cut = sentNone
        cut.outcome = .timedOut(.firstText)
        #expect(cut.logLine.hasSuffix("outcome=timeout-firstText effort=? cached=? out=?"))
        // The prompt-cache hits the provider reported, and 0 when it said none.
        var hit = report
        hit.cachedInputTokens = 1_065
        #expect(hit.logLine.hasSuffix("effort=low cached=1065 out=?"))
        hit.cachedInputTokens = 0
        #expect(hit.logLine.hasSuffix("effort=low cached=0 out=?"))
        // The tokens the answer cost, thinking included.
        hit.outputTokens = 243
        #expect(hit.logLine.hasSuffix("effort=low cached=0 out=243"))
    }

    @Test func theReportCarriesTheTokenCountsTheAnswerReported() async throws {
        let usage = GenerationUsage(model: "gpt-6-luna", inputTokens: 1_068, outputTokens: 12, total: .milliseconds(40),
                                    reasoningEffort: "none", cachedInputTokens: 1_065)
        let upstream = AsyncThrowingStream<GenerationEvent, Error> { continuation in
            continuation.yield(.textDelta("done\n"))
            continuation.yield(.finished(usage))
            continuation.finish()
        }
        let log = PlannerCallLog()
        let stream = TextModelWait.guarding(upstream, limits: Self.patient,
                                            providerID: "quebragalho", providerName: "QuebraGalho", round: 0,
                                            report: { log.append($0) })
        for try await _ in stream {}
        #expect(await waitUntil { log.reports.count == 1 })
        #expect(log.reports.first?.cachedInputTokens == 1_065)
        #expect(log.reports.first?.outputTokens == 12)
        #expect(log.reports.first?.logLine.hasSuffix("cached=1065 out=12") == true)
    }

    @Test func theRouterPutsTheLimitOnEveryPlannerCall() async throws {
        let model = ScriptedTextModel(rounds: [[.hang]])
        let log = PlannerCallLog()
        var router = TurnRouterEngine(generator: model)
        router.textModelWait = .init(firstText: .milliseconds(150), betweenText: .seconds(5))
        router.onPlannerCall = { log.append($0) }
        let snapshot = AccessibilitySnapshot(
            app: AppRef(bundleID: "dev.test.ardia", name: "Ardia", pid: 42),
            elements: [ScreenElement(id: ElementID(rawValue: "e1"), role: .textField, rawRole: "AXTextField",
                                     label: "Endereço", isEnabled: true, isFocused: true)],
            capturedAt: Date(), focusedElement: ElementID(rawValue: "e1")
        )
        let now = Date()
        let transcript = Transcript(id: UUID(), text: "entra no YouTube e coloca Clair de Lune", isFinal: true,
                                    locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "voice")
        let stream = try #require(try await router.continuePlanner(
            transcript: transcript,
            context: RoutingContext(snapshot: snapshot, iteration: 2, sessionOpen: true)
        ))
        do {
            for try await _ in stream {}
            Issue.record("a silent model must end the plan with a timeout")
        } catch let timedOut as TextModelTimedOut {
            #expect(timedOut.phase == .firstText)
        }
        #expect(await waitUntil { log.reports.count == 1 })
        #expect(log.reports.first?.round == 2)
        #expect(log.reports.first?.providerID == "quebragalho")
    }
}
