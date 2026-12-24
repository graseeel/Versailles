import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// The stop-only microphone, scripted: the test says when a stop phrase is heard.
actor FakeStopListener: StopOnlyListening {
    private(set) var openCount = 0
    private(set) var closeCount = 0
    private(set) var isOpen = false
    var isListening: Bool { isOpen }
    private(set) var locales: [String] = []
    private var continuation: AsyncStream<ContinuousVoiceCommand>.Continuation?

    private(set) var activities: [StopListeningActivity] = []
    private(set) var expected: ExpectedAnswer?

    func expectAnswer(_ question: ExpectedAnswer?) async { expected = question }

    func open(locale: String) async -> AsyncStream<ContinuousVoiceCommand> { await open(locale: locale, during: .scroll) }

    func open(locale: String, during activity: StopListeningActivity) async -> AsyncStream<ContinuousVoiceCommand> {
        activities.append(activity)
        openCount += 1
        locales.append(locale)
        isOpen = true
        let (stream, continuation) = AsyncStream.makeStream(
            of: ContinuousVoiceCommand.self, bufferingPolicy: .bufferingNewest(1)
        )
        self.continuation = continuation
        return stream
    }

    private(set) var leftFor: [MicrophoneHandover] = []

    func close(leavingItFor next: MicrophoneHandover) async {
        leftFor.append(next)
        await close()
    }

    func close() async {
        closeCount += 1
        isOpen = false
        continuation?.finish()
        continuation = nil
    }

    /// The person says "pare".
    func hearStop() {
        continuation?.yield(.stop)
    }

    /// The person answers, by name unless told otherwise. `since`: when they began; by default, after any question.
    func hearAnswer(_ words: String, since: ContinuousClock.Instant? = nil, isByName: Bool = true, wordTimes: [UInt64]? = nil) {
        continuation?.yield(.answer(SpokenAnswer(
            words: words, isByName: isByName, began: since ?? .now + .seconds(1_000_000), wordTimes: wordTimes)))
    }

    /// The microphone dies and does not come back: the stream finishes, as `StopOnlyListener`'s does.
    func loseListening() {
        isOpen = false
        continuation?.finish()
        continuation = nil
    }

    /// The person says "agora role para cima" (up) or "desce" (down).
    func hearDirection(up: Bool) {
        continuation?.yield(.direction(up: up))
    }
}

/// `LoopTestHarness` with the stop-only microphone plugged in.
struct ContinuousLoopHarness {
    let time = ManualTimeSource()
    let executor = FakeStepExecutor()
    let voice = FakeVoiceIO()
    let overlay = LoopFakeOverlay()
    let listener = FakeStopListener()
    let coordinator: SessionCoordinator

    init(observer: FakeObserver = ContinuousScrollRequestTests.movingPage()) {
        let (activity, _) = AsyncStream.makeStream(of: UserInputEvent.self)
        coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: ContinuousScrollRequestTests.realRouter(), gate: FakeStepGate(), executor: executor,
                observer: observer, voice: voice, overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                userActivity: activity, stopListener: listener
            ),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(120)),
            timeSource: time.source
        )
    }

    func scrollCount() async -> Int {
        await ContinuousScrollRequestTests.scrolls(executor).count
    }

    /// Starts "continua rolando pra baixo até eu falar pare" and waits for `steps` scrolls.
    func startLoop(steps: Int = 2) async -> Task<Void, Never> {
        let coordinator = coordinator
        let turn = Task {
            await coordinator.runTurn(
                transcript: LoopTestFixtures.transcript("continua rolando pra baixo até eu falar pare")
            )
        }
        // No deadline of its own: the loop runs on the test's time, so how long a slow machine takes to reach its first
        // scrolls says nothing about it. The suite's time limit ends the wait for a loop that never starts.
        let started = await ContinuousTestTime.pump(time, realTimeout: nil) {
            await self.scrollCount() >= steps
        }
        #expect(started)
        return turn
    }

    /// Whether the loop's status is cleared. A cancelled turn answers before its abandoned body has finished
    /// cleaning up (the watchdog race of `SessionCoordinator`), so this waits for it.
    func runCleared() async -> Bool {
        while await coordinator.continuousRun != nil, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(1))
        }
        return await coordinator.continuousRun == nil
    }

    /// Lets the loop run on until the turn ends, however long a slow machine takes to get there.
    func runUntilDone(_ turn: Task<Void, Never>) async -> Bool {
        let finished = Finished()
        Task {
            await turn.value
            finished.set()
        }
        let ended = await ContinuousTestTime.pump(time, realTimeout: nil) { finished.isSet }
        return ended
    }

    /// Lets time run up to `limit` and no further; false if the turn did not end there by itself. Past the loop's
    /// limit the turn's cleanup sleeps on this time too: beside the watchdog, `runUntilDone` would take it for the
    /// loop waiting and move time on.
    func runToTimeLimit(_ turn: Task<Void, Never>, _ limit: Duration, realTimeout: Duration) async -> Bool {
        let finished = Finished()
        Task {
            await turn.value
            finished.set()
        }
        let time = time
        _ = await ContinuousTestTime.pump(time, realTimeout: realTimeout) { finished.isSet || time.elapsed >= limit }
        return await waitUntil(timeout: realTimeout) { finished.isSet }
    }
}

private final class Finished: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

@Suite("SessionCoordinator: continuous scroll loop", .timeLimit(.minutes(15)))
struct ContinuousLoopCoordinatorTests {
    @Test("'pare' heard by the stop-only microphone ends the loop; the microphone closes; the pill said so")
    func stopPhraseStopsAndClosesTheMicrophone() async throws {
        let harness = ContinuousLoopHarness()
        let turn = await harness.startLoop(steps: 3)

        #expect(await harness.listener.isOpen)
        #expect(await harness.listener.locales == ["pt-BR"])
        let status = await harness.coordinator.continuousRun
        #expect(status?.detail == SpokenMessages.continuousScrolling())
        #expect(status?.listeningForStop == true)
        #expect(await harness.overlay.states.contains { $0.0 == .acting && $0.1 == SpokenMessages.continuousScrolling() })
        // The request microphone is not left open while the stop-only one listens.
        #expect(await harness.voice.stopListeningCount >= 1)

        await harness.listener.hearStop()
        #expect(await harness.runUntilDone(turn))
        let scrollsAtStop = await harness.scrollCount()

        #expect(await !harness.listener.isOpen)
        #expect(await harness.listener.closeCount >= 1)
        #expect(await harness.listener.leftFor.first == .nextRequest, "the next request may come at once")
        #expect(await harness.runCleared())
        #expect(await harness.coordinator.state == .idle)
        // Nothing scrolls after the loop ended.
        harness.time.advance(by: .seconds(5))
        await Task.yield()
        #expect(await harness.scrollCount() == scrollsAtStop)
        // Never two steps at once.
        #expect(await harness.executor.maxConcurrentExecutions == 1)
    }

    @Test("'agora role para cima' heard while scrolling down turns the loop up; 'pare' then ends it (15h27)")
    func directionTurnsTheLoopThenStopEndsIt() async throws {
        let harness = ContinuousLoopHarness()
        let turn = await harness.startLoop(steps: 2)
        let down = Action.scroll(target: .focused, dx: 0, dy: -300)
        let up = Action.scroll(target: .focused, dx: 0, dy: 300)
        #expect(await ContinuousScrollRequestTests.scrolls(harness.executor).allSatisfy { $0 == down })

        let before = await harness.scrollCount()
        await harness.listener.hearDirection(up: true)
        // The loop has the direction before time moves again, or a busy machine lets it scroll down to its 60 s.
        #expect(await waitUntil { await harness.coordinator.continuousRun?.action == up })
        let turned = await ContinuousTestTime.pump(harness.time, realTimeout: nil) {
            let scrolls = await ContinuousScrollRequestTests.scrolls(harness.executor)
            return scrolls.count >= before + 2 && scrolls.last == up
        }
        #expect(turned)
        #expect(await harness.listener.isOpen)

        await harness.listener.hearStop()
        #expect(await harness.runUntilDone(turn))
        #expect(await !harness.listener.isOpen)
        #expect(await harness.coordinator.state == .idle)
        let scrolls = await ContinuousScrollRequestTests.scrolls(harness.executor)
        #expect(scrolls.first == down && scrolls.last == up)
    }

    @Test("the microphone stops hearing for good: the scroll ends and the pill says why")
    func lostListeningEndsTheLoopAndSaysWhy() async throws {
        let harness = ContinuousLoopHarness()
        let turn = await harness.startLoop()
        await harness.listener.loseListening()
        // The loop has ended before time moves again, or a busy machine lets it scroll on while the news is on its way.
        #expect(await waitUntil { await harness.coordinator.continuousRun == nil })
        #expect(await harness.runUntilDone(turn))
        #expect(await harness.overlay.states.contains {
            $0.0 == .error && $0.1 == SpokenMessages.continuousListeningLost()
        })
        #expect(await !harness.listener.isOpen)
        #expect(await harness.runCleared())
        #expect(await harness.coordinator.state == .idle)
        #expect(await harness.scrollCount() < 10)
    }

    @Test("one Esc ends the loop at once and closes the microphone")
    func escapeStops() async throws {
        let harness = ContinuousLoopHarness()
        let turn = await harness.startLoop()
        await harness.coordinator.handleUserInputEvent(.escapePressed(Date()))
        #expect(await harness.runUntilDone(turn))
        #expect(await !harness.listener.isOpen)
        #expect(await harness.runCleared())
    }

    @Test("the person's own mouse ends the loop (the kill switch)")
    func mouseStops() async throws {
        let harness = ContinuousLoopHarness()
        let turn = await harness.startLoop()
        await harness.coordinator.handleUserInputEvent(.mouseClicked)
        #expect(await harness.runUntilDone(turn))
        #expect(await !harness.listener.isOpen)
        #expect(await harness.runCleared())
    }

    @Test("a page that stops moving ends the loop after two steps (end of the page)")
    func endOfPageStops() async throws {
        // Re-observation always shows the same page: nothing moves under the scroll.
        let harness = ContinuousLoopHarness(observer: FakeObserver(reobserveHandler: { _, _ in
            ObservationUpdate(snapshot: LoopTestFixtures.snapshot(elements: [LoopTestFixtures.fieldE2, ContinuousTestPages.row(at: 0)]))
        }))
        let coordinator = harness.coordinator
        let turn = Task {
            await coordinator.runTurn(
                transcript: LoopTestFixtures.transcript("continua rolando pra baixo até eu falar pare")
            )
        }
        #expect(await harness.runUntilDone(turn))
        // The first step moves away from the screen before the loop; the next two do not move anything.
        #expect(await harness.scrollCount() <= 3)
        #expect(await !harness.listener.isOpen)
        #expect(await harness.coordinator.state == .idle)
    }

    @Test("nobody says stop: the loop ends at 60 s and the microphone closes with it")
    func timeLimitStops() async throws {
        let harness = ContinuousLoopHarness()
        let turn = await harness.startLoop()
        #expect(await harness.runToTimeLimit(turn, .seconds(60), realTimeout: .seconds(600)))
        // Time moves only while the loop waits for its next step: it ends exactly at its limit.
        #expect(harness.time.elapsed == .seconds(60))
        #expect(await harness.scrollCount() == 120)
        #expect(await !harness.listener.isOpen)
        #expect(await harness.runCleared())
    }

    @Test("a new request while the loop runs ends it first: never two loops, one microphone")
    func newRequestEndsTheLoop() async throws {
        let harness = ContinuousLoopHarness()
        let first = await harness.startLoop()
        let coordinator = harness.coordinator
        let second = Task {
            await coordinator.runTurn(
                transcript: LoopTestFixtures.transcript("continua rolando pra cima até eu falar pare")
            )
        }
        await first.value
        let upScrolled = await ContinuousTestTime.pump(harness.time, realTimeout: nil) {
            await ContinuousScrollRequestTests.scrolls(harness.executor).contains {
                if case let .scroll(_, _, dy) = $0 { return dy > 0 }
                return false
            }
        }
        #expect(upScrolled)
        #expect(await harness.listener.openCount == 2)
        #expect(await harness.listener.isOpen)
        #expect(await harness.executor.maxConcurrentExecutions == 1)

        await harness.listener.hearStop()
        #expect(await harness.runUntilDone(second))
        #expect(await !harness.listener.isOpen)
        #expect(await harness.runCleared())
    }

    @Test("closing the session closes the stop-only microphone")
    func closingTheSessionClosesTheMicrophone() async throws {
        let harness = ContinuousLoopHarness()
        let turn = await harness.startLoop()
        await harness.coordinator.stop()
        await turn.value
        #expect(await !harness.listener.isOpen)
        #expect(await harness.runCleared())
    }
}
