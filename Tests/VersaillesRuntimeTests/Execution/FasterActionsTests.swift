import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

// Actions that do not wait for the drawn cursor, a click route that never switches to the
// mouse in silence, and drags made of small steps.

private let notes = AppRef(bundleID: "com.apple.Notes", name: "Notes", pid: 51)
private let button = ElementID(rawValue: "b1")
private let canvas = ElementID(rawValue: "c1")

private func makeSnapshot() -> AccessibilitySnapshot {
    AccessibilitySnapshot(
        app: notes,
        windowTitle: "Notes",
        elements: [
            ScreenElement(
                id: button, role: .button, rawRole: "AXButton", title: "Nova nota",
                frame: Rect(x: 100, y: 200, width: 80, height: 30), isEnabled: true,
                actions: ["AXPress"], app: notes
            ),
            ScreenElement(
                id: canvas, role: .group, rawRole: "AXGroup", title: "Canvas",
                frame: Rect(x: 600, y: 700, width: 100, height: 60), isEnabled: true,
                actions: [], app: notes
            ),
        ],
        capturedAt: Date(timeIntervalSince1970: 1_000)
    )
}

/// Forwards to a fake reader and notes when each action was performed, on the system clock.
private final class TimingReader: AccessibilityReader, @unchecked Sendable {
    let base: FakeAccessibilityReader
    let clock = ContinuousClock()
    let start: ContinuousClock.Instant
    private let performedAt = LockedValue<[Duration]>([])
    /// Called at each press, before it is answered: lets a test see what had happened by then.
    var onPerform: (@Sendable () -> Void)?
    private let performError: VersaillesError?

    init(base: FakeAccessibilityReader, performError: VersaillesError? = nil) {
        self.base = base
        self.start = clock.now
        self.performError = performError
    }

    var performs: [Duration] { performedAt.value }

    func frontmostApplication() async throws -> AppRef? { try await base.frontmostApplication() }
    func frontmostResolution() async throws -> FrontmostResolution { try await base.frontmostResolution() }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot { try await base.snapshot(query) }
    func element(at point: Point) async throws -> ScreenElement? { try await base.element(at: point) }
    func element(at point: Point, in app: AppRef) async throws -> ScreenElement? {
        try await base.element(at: point, in: app)
    }
    func pin(_ approved: ScreenElement) async throws -> ScreenElement { try await base.pin(approved) }
    func pin(_ approved: ScreenElement, at point: Point) async throws -> ScreenElement {
        try await base.pin(approved, at: point)
    }
    func perform(_ actionName: String, on element: ElementID) async throws {
        let elapsed = start.duration(to: clock.now)
        performedAt.mutate { $0.append(elapsed) }
        onPerform?()
        if let performError { throw performError }
        try await base.perform(actionName, on: element)
    }
    func setValue(_ value: String, on element: ElementID) async throws { try await base.setValue(value, on: element) }
    func focus(_ element: ElementID) async throws { try await base.focus(element) }
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { base.changes(for: app) }
}

private final class LockedValue<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func mutate(_ body: (inout Value) -> Void) { lock.withLock { body(&stored) } }
}

/// A drawn cursor that takes the time `AzougueCursorGuide` takes: the travel plus one frame (or `fixed`).
private final class TimedGuide: PointerGuide, @unchecked Sendable {
    let trip: Duration
    let arrivals = LockedValue<Int>(0)
    init(distance: Double) { trip = PointerTravel.duration(distance: distance) + .milliseconds(16) }
    init(fixed: Duration) { trip = fixed }
    func travel(to point: Point) async {
        try? await Task.sleep(for: trip)
        arrivals.mutate { $0 += 1 }
    }
    func click() async {}
    func beginTyping(near point: Point?) async {}
    func finish() async {}
}

private func step(_ action: Action) -> ActionStep { ActionStep(id: UUID(), action: action, origin: .planner) }

@Suite("Faster actions")
struct FasterActionsTests {
    private func executor(
        reader: any AccessibilityReader,
        input: any InputDriver = FakeInputDriver(),
        guide: (any PointerGuide)?,
        trail: PointerTrail = PointerTrail(),
        clock: any Clock<Duration> = RecordingClock(),
        pointerClock: any Clock<Duration> = RecordingClock(),
        log: FakeLogSink = FakeLogSink()
    ) -> ActionExecutor {
        ActionExecutor(
            input: input,
            applications: FakeApplicationController(runningApplications: [notes]),
            accessibility: reader,
            pointerGuide: guide,
            pointerTrail: trail,
            clock: clock,
            pointerClock: pointerClock,
            style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) },
            logSink: log
        )
    }

    private func target(_ id: ElementID) -> ScreenElement? { makeSnapshot().elements.first { $0.id == id } }

    // MARK: 1. The accessibility press does not wait for the cursor

    /// The measurement: time from the start of the step to the
    /// press, with a cursor that takes as long as the real one, for a short and a long trip. It was the whole
    /// trip (106 to 216 ms); now the press goes out at once and only the end of the step waits for the cursor.
    ///
    /// Wall-clock, so it runs only when asked: `VERSAILLES_MEASURE=1 swift test --filter FasterActionsTests`. The
    /// deterministic proof is `thePressDoesNotWaitForTheDrawnCursor` (round 3), with a cursor held mid-way.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_MEASURE"] == "1"), arguments: [0.0, 1_000.0])
    func thePressGoesOutWithoutWaitingForTheCursor(distance: Double) async throws {
        let snapshot = makeSnapshot()
        let reader = TimingReader(base: FakeAccessibilityReader(snapshots: [snapshot], frontmost: notes))
        let guide = TimedGuide(distance: distance)
        let arrivedAtPress = LockedValue<Int>(-1)
        reader.onPerform = { arrivedAtPress.mutate { $0 = guide.arrivals.value } }
        let executor = executor(reader: reader, guide: guide)

        let result = await executor.executeStep(
            step(.click(target: .element(button), button: .left, count: 1)), approvedTarget: target(button)
        )

        let press = try #require(reader.performs.first)
        let trip = PointerTravel.duration(distance: distance) + .milliseconds(16)
        print("versailles-measure ax-press distance=\(Int(distance)) press=\(press) step=\(result.duration) trip=\(trip)")
        #expect(result.outcome == .success)
        #expect(arrivedAtPress.value == 0, "pressed before the cursor arrived")
        #expect(press < .milliseconds(40), "the press waited \(press)")
        // The cursor still arrives before it is removed: the step lasts about the trip, not trip + press.
        #expect(guide.arrivals.value == 1)
        #expect(result.duration >= trip)
    }

    @Test func theNextCheckCancelsTheLastPulseBeforeRemovingTheGuide() async {
        final class Guide: PointerGuide {
            let events = LockedValue<[String]>([])
            func travel(to point: Point) async {}
            func click() async { events.mutate { $0.append("click") } }
            func beginTyping(near point: Point?) async {}
            func waitForClickPulse() async {
                events.mutate { $0.append("pulse") }
                do { try await Task.sleep(for: .seconds(2)) }
                catch { events.mutate { $0.append("cancelled") } }
            }
            func finish() async { events.mutate { $0.append("hidden") } }
        }
        let guide = Guide()
        let trail = PointerTrail()
        let reader = FakeAccessibilityReader(snapshots: [makeSnapshot()], frontmost: notes)
        let first = executor(reader: reader, guide: guide, trail: trail)
        let next = executor(reader: reader, guide: nil, trail: trail)
        let result = await first.executeLastStep(
            step(.click(target: .element(button), button: .left, count: 1)), approvedTarget: target(button),
            approvedDropTarget: nil, approvedApplication: nil, openURLWith: nil, scrollPoint: nil
        )
        #expect(result.outcome == .success)
        #expect(await waitUntil { guide.events.value.count >= 2 })
        #expect(guide.events.value == ["click", "pulse"])
        await next.pointerGone()
        #expect(guide.events.value == ["click", "pulse", "cancelled", "hidden"])
    }

    /// Even a guide that ignores cancellation must be gone before the next check.
    @Test(.timeLimit(.minutes(5))) func theLastClickReturnsBeforeTheTripAndANewCheckCutsItShort() async {
        let snapshot = makeSnapshot()
        let guide = FakePointerGuide(holdTravel: true)
        let executor = executor(reader: FakeAccessibilityReader(snapshots: [snapshot], frontmost: notes), guide: guide)
        // Held mid-way: only not waiting for it lets this come back.
        let back = LockedValue<ActionOutcome?>(nil)
        let clicking = Task {
            let result = await executor.executeLastStep(
                step(.click(target: .element(button), button: .left, count: 1)), approvedTarget: target(button),
                approvedDropTarget: nil, approvedApplication: nil, openURLWith: nil, scrollPoint: nil)
            back.mutate { $0 = result.outcome }
        }
        guard await waitUntil({ back.value != nil }) else {
            Issue.record("the step waited for the cursor")
            guide.releaseTravel()
            return await clicking.value
        }
        #expect(back.value == .success)
        #expect(!guide.recordedCalls().contains(.finish))
        let gone = LockedValue(false)
        let checking = Task {
            await executor.pointerGone()
            gone.mutate { $0 = true }
        }
        #expect(await SignalWait.poll(every: .milliseconds(1)) { guide.recordedCalls().count == 1 })
        #expect(!gone.value)
        guide.releaseTravel()
        await checking.value
        #expect(guide.recordedCalls().last == .finish)
        await executor.pointerGone()
    }

    @Test func aRealClickWaitsForTheCursorAtMost40Milliseconds() async {
        let snapshot = makeSnapshot()
        let reader = FakeAccessibilityReader(snapshots: [snapshot], frontmost: notes)
        let guide = FakePointerGuide(holdTravel: true)
        let input = FakeInputDriver()
        let pointerClock = RecordingClock()
        let executor = executor(reader: reader, input: input, guide: guide, pointerClock: pointerClock)

        let running = Task {
            await executor.executeStep(
                step(.click(target: .element(canvas), button: .left, count: 1)), approvedTarget: target(canvas)
            )
        }
        let clicked = await SignalWait.poll(every: .milliseconds(1)) { !input.recordedPrimitives().isEmpty }
        // The cursor is still held mid-way, yet the click went out after the 40 ms cap.
        #expect(clicked)
        #expect(pointerClock.sleeps == [.milliseconds(40)])
        guide.releaseTravel()
        let result = await running.value

        #expect(result.outcome == .success)
        #expect(input.recordedPrimitives() == [.click(button: .left, at: Point(x: 650, y: 730), count: 1)])
        #expect(guide.recordedCalls() == [.travel(Point(x: 650, y: 730)), .click, .finish])
    }

    @Test(arguments: [true, false])
    func onlyOneCursorShowsTheDestination(guided: Bool) async {
        let point = Point(x: 200, y: 100)
        let move = LoopTestFixtures.step(.moveMouse(to: point))
        let overlay = LoopFakeOverlay()
        let guide = FakePointerGuide()
        let input = FakeInputDriver()
        let reader = FakeAccessibilityReader(snapshots: [makeSnapshot()], frontmost: notes)
        let coordinator = SessionCoordinator(dependencies: .init(
            router: FakeTurnRouter { _, _ in .local(steps: [move]) },
            gate: FakeStepGate(),
            executor: executor(reader: reader, input: input, guide: guided ? guide : nil),
            observer: FakeObserver(snapshot: makeSnapshot()),
            voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus()
        ))
        await coordinator.runTurn(transcript: LoopTestFixtures.transcript("mova"))
        await coordinator.stop()
        #expect(input.recordedPrimitives() == [.moveMouse(to: point)])
        #expect(guide.recordedCalls() == (guided ? [.travel(point), .finish] : []))
        #expect(await overlay.pointerIntents == (guided ? [] : [point]))
    }

    @Test func aReplacedTripCannotPulseAtTheNewDestination() async {
        let guide = FakePointerGuide(holdTravel: true)
        let pointer = StepPointer()
        pointer.start(guide: guide, point: Point(x: 10, y: 20), pulse: true)
        pointer.start(guide: guide, point: Point(x: 40, y: 50), pulse: true)
        guide.releaseTravel()
        await pointer.settle()
        #expect(guide.recordedCalls().filter { $0 == .click }.count == 1)
    }

    @Test func aCursorThatHasArrivedCostsNoCapWait() async {
        let trip = PointerTrip(guide: FakePointerGuide(), point: Point(x: 1, y: 2), pulse: true)
        await trip.settle()
        let clock = RecordingClock()
        await trip.arrival(within: .milliseconds(40), clock: clock)
        #expect(trip.hasArrived)
        #expect(clock.sleeps.isEmpty)
    }

    @Test func aCursorStillOnItsWayCostsExactlyTheCap() async {
        let guide = FakePointerGuide(holdTravel: true)
        let trip = PointerTrip(guide: guide, point: Point(x: 1, y: 2), pulse: false)
        let clock = RecordingClock()
        await trip.arrival(within: .milliseconds(40), clock: clock)
        #expect(!trip.hasArrived)
        #expect(clock.sleeps == [.milliseconds(40)])
        guide.releaseTravel()
        await trip.settle()
        #expect(trip.hasArrived)
    }

    /// A step that fails does not wait for the cursor: its trip is cut short (here one that would take an hour,
    /// so only the cut can end it; the time limit catches a regression, and no wall-clock bound is measured).
    @Test(.timeLimit(.minutes(5))) func aFailedStepCutsTheCursorShort() async {
        let snapshot = makeSnapshot()
        let reader = TimingReader(
            base: FakeAccessibilityReader(snapshots: [snapshot], frontmost: notes),
            performError: .providerUnavailable("boom")
        )
        let guide = TimedGuide(fixed: .seconds(3_600))
        let executor = executor(reader: reader, guide: guide)

        let result = await executor.executeStep(
            step(.click(target: .element(button), button: .left, count: 1)), approvedTarget: target(button)
        )
        #expect(result.outcome != .success)
    }

    // MARK: 2. Which way the click went, and the rule for the mouse

    private func clickLog(_ log: FakeLogSink) -> [String] {
        log.records().map(\.message).filter { $0.hasPrefix("click ") }
    }

    @Test func theLogSaysThePressWentByAccessibility() async {
        let snapshot = makeSnapshot()
        let log = FakeLogSink()
        let executor = executor(reader: FakeAccessibilityReader(snapshots: [snapshot], frontmost: notes),
                                guide: nil, log: log)

        _ = await executor.executeStep(
            step(.click(target: .element(button), button: .left, count: 1)), approvedTarget: target(button)
        )
        #expect(clickLog(log) == ["click path=ax reason=ax-press element=b1"])
    }

    @Test func theLogSaysWhyTheMouseWasUsed() async {
        let snapshot = makeSnapshot()
        let log = FakeLogSink()
        let base = FakeAccessibilityReader(snapshots: [snapshot], frontmost: notes)
        let refusing = ScriptedAccessibilityReader(base: base, performError: .unsupported("refused"))
        let plain = executor(reader: base, guide: nil, log: log)
        let refused = executor(reader: refusing, guide: nil, log: log)

        _ = await plain.executeStep(step(.click(target: .element(canvas), button: .left, count: 1)), approvedTarget: target(canvas))
        _ = await plain.executeStep(step(.click(target: .element(button), button: .right, count: 1)), approvedTarget: target(button))
        _ = await refused.executeStep(step(.click(target: .element(button), button: .left, count: 1)), approvedTarget: target(button))

        #expect(clickLog(log) == [
            "click path=mouse reason=no-ax-action element=c1",
            "click path=mouse reason=button-or-count element=b1",
            "click path=mouse reason=ax-refused element=b1",
        ])
    }

    @Test func aFailureThatIsNotARefusalIsLoggedAndNothingIsClicked() async {
        let snapshot = makeSnapshot()
        let log = FakeLogSink()
        let input = FakeInputDriver()
        let failing = ScriptedAccessibilityReader(
            base: FakeAccessibilityReader(snapshots: [snapshot], frontmost: notes),
            performError: .invalidInput("AX perform action failed with error -25200")
        )
        let executor = executor(reader: failing, input: input, guide: nil, log: log)

        let result = await executor.executeStep(
            step(.click(target: .element(button), button: .left, count: 1)), approvedTarget: target(button)
        )
        #expect(input.recordedPrimitives().isEmpty)
        #expect(result.outcome != .success)
        #expect(clickLog(log) == ["click path=none reason=ax-failed element=b1"])
    }

    @Test func theMouseStandsInOnlyForTheApprovedElementAtAPointInsideIt() throws {
        let element = try #require(target(button))
        #expect(try ClickRoute.mousePoint(for: element, approvedID: button, approvedTarget: element) == Point(x: 140, y: 215))
        #expect(throws: (any Error).self) {
            try ClickRoute.mousePoint(for: element, approvedID: button, approvedTarget: nil)
        }
        #expect(throws: (any Error).self) {
            try ClickRoute.mousePoint(for: element, approvedID: button, approvedTarget: target(canvas))
        }
        var flat = element
        flat.frame = Rect(x: 100, y: 200, width: 0, height: 30)
        #expect(throws: (any Error).self) {
            try ClickRoute.mousePoint(for: flat, approvedID: button, approvedTarget: element)
        }
    }

    // MARK: 5. Drag in small steps

    @Test func aDragPathIsEvenlySpacedAndEndsAtTheDrop() {
        let start = Point(x: 10, y: 20), end = Point(x: 200, y: 300)
        let points = DragPath.points(from: start, to: end)
        #expect(points.last == end)
        #expect(points.count == 22) // 338 points apart, one move every ~16 points
        let first = points[0]
        #expect(abs(first.x - (10 + 190.0 / 22)) < 0.0001)
        #expect(DragPath.points(from: start, to: start).count == 6)
        #expect(DragPath.points(from: Point(x: 0, y: 0), to: Point(x: 5_000, y: 0)).count == 24)
    }

    @Test func aDragMovesInStepsWithTheButtonHeldAndPausesOnTheClock() async {
        let input = FakeInputDriver()
        let clock = RecordingClock()
        let reader = FakeAccessibilityReader(snapshots: [], frontmost: nil)
        let executor = executor(reader: reader, input: input, guide: nil, clock: clock)
        let start = Point(x: 10, y: 20), end = Point(x: 200, y: 300)

        let result = await executor.executeStep(step(.drag(from: start, to: end)), approvedTarget: nil)

        let path = DragPath.points(from: start, to: end)
        #expect(result.outcome == .success)
        #expect(input.recordedPrimitives() == [.moveMouse(to: start), .mouseDown(button: .left, at: start)]
            + path.map { .moveMouse(to: $0) } + [.mouseUp(button: .left, at: end)])
        #expect(clock.sleeps == [DragPath.pauseAfterPress] + Array(repeating: DragPath.stepInterval, count: path.count))
        // 30 ms + 22 × 8 ms: the whole drag stays near a fifth of a second.
        #expect(clock.totalSlept < .milliseconds(250))
    }
}
