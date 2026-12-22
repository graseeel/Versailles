import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// An executor that glides: what it was handed as whole steps, and each small turn of the wheel with its time.
private actor GlidingExecutor: StepExecutor {
    struct Turn: Sendable {
        var dy: Double
        var at: Duration
    }

    private let time: ManualTimeSource
    private(set) var wholeSteps: [Action] = []
    private(set) var turns: [Turn] = []
    private var refusals = 0
    private var reaches = true

    init(_ time: ManualTimeSource) { self.time = time }

    nonisolated var glidesScrolls: Bool { true }

    /// The next check of the window under the wheel finds another one there.
    func coverOnce() { refusals = 1 }
    func setReaches(_ value: Bool) { reaches = value }

    func glide(dx: Double, dy: Double, at point: Point, in app: AppRef, checksWindow: Bool) async -> Bool {
        if checksWindow, refusals > 0 {
            refusals -= 1
            return false
        }
        turns.append(Turn(dy: dy, at: time.elapsed))
        return true
    }

    func wheelReaches(_ area: ScreenElement, at point: Point) async -> Bool { reaches }

    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        wholeSteps.append(step.action)
        return ActionExecutionResult(step: step, outcome: .success, duration: .zero)
    }

    func executeStep(
        _ step: ActionStep, approvedTarget: ScreenElement?, approvedDropTarget: ScreenElement?,
        approvedApplication: AppRef?, openURLWith: AppRef?, scrollPoint: Point?
    ) async -> ActionExecutionResult {
        var result = await executeStep(step, approvedTarget: approvedTarget)
        result.wheelPoint = scrollPoint
        return result
    }

    func resetInterruptState() async {}
    nonisolated func stopMonitoring() {}
}

/// What each reading shows, by its number, and how many there were.
private actor PageObserver: Observer {
    private let page: @Sendable (Int) async -> AccessibilitySnapshot
    private(set) var count = 0

    init(_ page: @escaping @Sendable (Int) async -> AccessibilitySnapshot) { self.page = page }

    func currentObservation() async throws -> ObservationUpdate {
        ObservationUpdate(snapshot: LoopTestFixtures.snapshot(
            elements: [ContinuousScrollRequestTests.window, LoopTestFixtures.fieldE2]), generation: 1)
    }

    func reobserve(after action: Action) async throws -> ObservationUpdate {
        count += 1
        let number = count
        return ObservationUpdate(snapshot: await page(number), generation: UInt64(number + 1))
    }
}

private struct GlideHarness {
    static let tick = Duration.nanoseconds(33_333_334)

    let time = ManualTimeSource()
    let executor: GlidingExecutor
    let overlay = LoopFakeOverlay()
    let listener = FakeStopListener()
    let observer: PageObserver
    let coordinator: SessionCoordinator

    /// `page`: what each reading shows, by its number; by default a page that keeps moving.
    init(page: @escaping @Sendable (Int) async -> AccessibilitySnapshot = { index in
        LoopTestFixtures.snapshot(elements: [
            ContinuousScrollRequestTests.window, LoopTestFixtures.fieldE2, ContinuousTestPages.row(at: index),
        ])
    }) {
        let (activity, _) = AsyncStream.makeStream(of: UserInputEvent.self)
        executor = GlidingExecutor(time)
        observer = PageObserver(page)
        coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: ContinuousScrollRequestTests.realRouter(), gate: FakeStepGate(), executor: executor,
                observer: observer,
                voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                userActivity: activity, stopListener: listener),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(120)),
            timeSource: time.source)
    }

    func start(_ text: String = "continue rolando a página para baixo até eu falar para") -> Task<Void, Never> {
        let coordinator = coordinator
        return Task { await coordinator.runTurn(transcript: LoopTestFixtures.transcript(text)) }
    }

    /// Lets time run one turn of the wheel at a time.
    func run(until condition: @escaping @Sendable () async -> Bool) async -> Bool {
        await ContinuousTestTime.pump(time, step: Self.tick, realTimeout: .seconds(30).ceilingOnCI, until: condition)
    }

    func run(turns: Int) async -> Bool {
        let executor = executor
        return await run { await executor.turns.count >= turns }
    }

    func stop(_ turn: Task<Void, Never>) async {
        await listener.hearStop()
        await turn.value
    }
}

@Suite("Continuous scroll: a smooth glide", .timeLimit(.minutes(2)))
struct ContinuousGlideTests {
    @Test("small turns of one size at a steady pace, with one whole step and no reading for each")
    func isSmooth() async throws {
        let harness = GlideHarness()
        let turn = harness.start()
        #expect(await harness.run(turns: 90))
        let turns = Array(await harness.executor.turns.prefix(90))
        #expect(await harness.executor.wholeSteps.count == 1)
        #expect(turns.allSatisfy { $0.dy == -11 }, "\(turns.map(\.dy))")
        let gaps = zip(turns, turns.dropFirst()).map { $1.at - $0.at }
        #expect(gaps.allSatisfy { $0 <= .milliseconds(40) }, "\(gaps)")
        // 90 turns are 3 s: a reading a second, at most.
        #expect(await harness.observer.count <= 3)
        await harness.stop(turn)
        #expect(await harness.coordinator.state == .idle)
    }

    @Test("'para' ends it: nothing turns the wheel afterwards")
    func stopPhrase() async throws {
        let harness = GlideHarness()
        let turn = harness.start()
        #expect(await harness.run(turns: 10))
        // Time stands still from here: stopping waits for no turn, no reading and no pause.
        await harness.stop(turn)
        let count = await harness.executor.turns.count
        harness.time.advance(by: .seconds(5))
        for _ in 0..<50 { await Task.yield() }
        #expect(await harness.executor.turns.count == count)
        #expect(await !harness.listener.isOpen)
    }

    @Test("one Esc, the mouse and the keyboard end it with time standing still",
          arguments: [UserInputEvent.escapePressed(Date(timeIntervalSince1970: 1)), .mouseClicked, .keyPressed])
    func handsStopIt(_ event: UserInputEvent) async throws {
        let harness = GlideHarness()
        let turn = harness.start()
        #expect(await harness.run(turns: 10))
        await harness.coordinator.handleUserInputEvent(event)
        let count = await harness.executor.turns.count
        await turn.value
        harness.time.advance(by: .seconds(5))
        for _ in 0..<50 { await Task.yield() }
        #expect(await harness.executor.turns.count <= count + 1)
    }

    @Test("the page ends: it stops there and says so")
    func endOfPage() async throws {
        let harness = GlideHarness(page: { index in
            LoopTestFixtures.snapshot(elements: [
                ContinuousScrollRequestTests.window, ContinuousTestPages.row(at: min(index, 2)),
            ])
        })
        let turn = harness.start()
        let overlay = harness.overlay
        #expect(await harness.run {
            await overlay.states.contains { $0.0 == .acting && $0.1 == SpokenMessages.continuousScrollEnded(up: false) }
        })
        await turn.value
        #expect(harness.time.elapsed < .seconds(10))
        #expect(await harness.coordinator.state == .idle)
        #expect(await !harness.listener.isOpen)
    }

    @Test("another window comes under the wheel: a whole step judges again, and the glide goes on")
    func coveredWheelIsJudgedAgain() async throws {
        let harness = GlideHarness()
        let turn = harness.start()
        #expect(await harness.run(turns: 5))
        await harness.executor.coverOnce()
        #expect(await harness.run(turns: 40))
        #expect(await harness.executor.wholeSteps.count == 2)
        await harness.stop(turn)
    }

    @Test("a reading that finds the wheel off its area sends the next turn through a whole step")
    func readingTakesTheApprovalBack() async throws {
        let harness = GlideHarness()
        let turn = harness.start()
        #expect(await harness.run(turns: 5))
        #expect(await harness.executor.wholeSteps.count == 1)
        await harness.executor.setReaches(false)
        let executor = harness.executor
        #expect(await harness.run { await executor.wholeSteps.count >= 2 })
        await harness.stop(turn)
    }

    @Test("a screen that stops answering stops the wheel until it is read")
    func noReadingNoWheel() async throws {
        let gate = LoopLatch()
        let harness = GlideHarness(page: { _ in
            await gate.enterAndWait()
            return LoopTestFixtures.snapshot(elements: [ContinuousScrollRequestTests.window])
        })
        let turn = harness.start()
        let time = harness.time
        #expect(await harness.run { time.elapsed >= .seconds(8) })
        let last = try #require(await harness.executor.turns.last)
        #expect(last.at <= .milliseconds(3_100), "\(last)")
        await gate.open()
        await harness.stop(turn)
    }

    @Test("'role para cima' turns it without a jump")
    func directionTurns() async throws {
        let harness = GlideHarness()
        let turn = harness.start()
        #expect(await harness.run(turns: 10))
        await harness.listener.hearDirection(up: true)
        let executor = harness.executor
        #expect(await harness.run { await executor.turns.last?.dy == 11 })
        #expect(await harness.run(turns: 40))
        #expect(await harness.executor.turns.allSatisfy { abs($0.dy) <= 22 })
        await harness.stop(turn)
    }

    @Test("'mais' after it scrolls by a whole step")
    func moreAfterwards() async throws {
        let harness = GlideHarness()
        let turn = harness.start()
        #expect(await harness.run(turns: 10))
        await harness.stop(turn)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("mais"))
        #expect(await harness.executor.wholeSteps.last == .scroll(target: .focused, dx: 0, dy: -300))
    }

    @Test("the speed is kept whatever the pace, and a stall does not end in a jump")
    func distance() {
        let start = ContinuousClock.now
        var glide = ContinuousGlide(startedAt: start)
        #expect(glide.distance(at: start) == 11)
        var total = 0.0
        for turn in 1...300 { total += glide.distance(at: start + .milliseconds(20 * turn)) }
        #expect(abs(total - 1_980) <= 1)
        #expect(glide.distance(at: start + .seconds(16)) == ContinuousActionRequest.glideStepLimit)
        #expect(glide.distance(at: start + .seconds(16) + .milliseconds(100)) == 33)
    }

    @Test("it says where it ended in both languages")
    func words() {
        #expect(SpokenMessages.continuousScrollEnded(up: false, preferredLanguages: ["pt-BR"]) == "Cheguei ao fim da página")
        #expect(SpokenMessages.continuousScrollEnded(up: true, preferredLanguages: ["en"]) == "Reached the top of the page")
    }
}

@Suite("ActionExecutor: the turns of a glide")
struct GlideExecutionTests {
    typealias S = ScrollScreens

    private static let area = S.element("a", "AXScrollArea", Rect(x: 0, y: 80, width: 1200, height: 720), in: "w")
    private static let point = Point(x: 900, y: 700)

    private static func executor(_ input: FakeInputDriver) -> ActionExecutor {
        ActionExecutor(
            input: input, applications: FakeApplicationController(),
            accessibility: FakeAccessibilityReader(snapshots: [S.snapshot([S.window, area])], frontmost: S.app),
            style: { ActionStyle(typingMode: .fastTyping, visibility: .background) })
    }

    @Test("a whole step says where the wheel turned; a turn sends only the wheel, there")
    func turnsWhereTheStepDid() async throws {
        let input = FakeInputDriver()
        let executor = Self.executor(input)
        let result = await executor.executeStep(
            ActionStep(id: UUID(), action: .scroll(target: .focused, dx: 0, dy: -11), origin: .fastPath),
            approvedTarget: Self.area, approvedDropTarget: nil, approvedApplication: S.app, openURLWith: nil,
            scrollPoint: Self.point)
        executor.stopMonitoring()
        #expect(result.wheelPoint == Self.point)
        #expect(await executor.glide(dx: 0, dy: -11, at: Self.point, in: S.app, checksWindow: false))
        #expect(input.recordedPrimitives() == Array(repeating: .scroll(at: Self.point, dx: 0, dy: -11), count: 2))
    }

    @Test("a window that is not known to be the application's gets nothing")
    func unknownWindowGetsNothing() async throws {
        let input = FakeInputDriver()
        // This reader cannot tell which window is in front: the same answer as another window there.
        #expect(await !Self.executor(input).glide(dx: 0, dy: -11, at: Self.point, in: S.app, checksWindow: true))
        #expect(input.recordedPrimitives().isEmpty)
    }
}
