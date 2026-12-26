import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

private let dragEscape = try! KeyCombo(key: "escape")

private struct ExecutorHarness {
    let input: FakeInputDriver
    let apps: FakeApplicationController
    let accessibility: FakeAccessibilityReader
    let bus: EventBus
    let executor: ActionExecutor
    let logSink = FakeLogSink()

    init(
        snapshot: AccessibilitySnapshot? = nil,
        runningApps: [AppRef] = [],
        configuration: ActionExecutorConfiguration = ActionExecutorConfiguration(),
        accessibilityOverride: (any AccessibilityReader)? = nil,
        inputOverride: (any InputDriver)? = nil
    ) {
        self.input = FakeInputDriver()
        self.apps = FakeApplicationController(runningApplications: runningApps)
        self.accessibility = FakeAccessibilityReader(
            snapshots: snapshot.map { [$0] } ?? [],
            frontmost: snapshot?.app
        )
        self.bus = EventBus()
        self.executor = ActionExecutor(
            input: inputOverride ?? input,
            applications: apps,
            accessibility: accessibilityOverride ?? accessibility,
            eventBus: bus,
            configuration: configuration,
            clock: RecordingClock(),
            style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) },
            logSink: logSink
        )
        self.snapshot = snapshot
    }

    private let snapshot: AccessibilitySnapshot?

    /// Executes `step` as the coordinator does after approval, handing over the element it refers to.
    func run(_ step: ActionStep) async -> ActionExecutionResult {
        await executor.executeStep(
            step,
            approvedTarget: approvedTarget(for: step.action),
            approvedDropTarget: nil,
            approvedApplication: snapshot?.app
        )
    }

    private func approvedTarget(for action: Action) -> ScreenElement? {
        let id: ElementID?
        switch action {
        case let .click(.element(element), _, _), let .scroll(.element(element), _, _),
             let .typeText(_, .some(.element(element))), let .performElementAction(element, _),
             let .setValue(element, _):
            id = element
        case .click(.focused, _, _), .scroll(.focused, _, _), .typeText, .press:
            id = snapshot?.focusedElement
        default:
            id = nil
        }
        return snapshot?.elements.first { $0.id == id }
    }
}

/// Everything the primitives typed, in order.
private func typedText(_ primitives: [InputPrimitive]) -> String {
    primitives.compactMap { primitive -> String? in
        if case let .typeText(text) = primitive { text } else { nil }
    }.joined()
}

private func waitForInterruptionState(
    _ harness: ExecutorHarness,
    _ condition: @escaping @Sendable (ActionExecutorInterruptionSnapshot) -> Bool
) async -> Bool {
    await waitUntil(timeout: .seconds(60).ceilingOnCI) {
        condition(await harness.executor.interruptionSnapshot())
    }
}

private func waitForEvent(
    _ events: AsyncStream<AgentEvent>,
    matching condition: @escaping @Sendable (AgentEvent) -> Bool
) async -> Bool {
    await withTaskGroup(of: Bool.self) { group in
        group.addTask {
            for await event in events {
                if condition(event) { return true }
            }
            return false
        }
        group.addTask {
            try? await Task.sleep(for: .seconds(60))
            return false
        }
        let result = await group.next() ?? false
        group.cancelAll()
        return result
    }
}

private func collectEvents(
    _ events: AsyncStream<AgentEvent>,
    count: Int
) async -> [AgentEvent] {
    await withTaskGroup(of: [AgentEvent].self) { group in
        group.addTask {
            var received: [AgentEvent] = []
            for await event in events {
                received.append(event)
                if received.count == count { break }
            }
            return received
        }
        group.addTask {
            try? await Task.sleep(for: .seconds(60))
            return []
        }
        let result = await group.next() ?? []
        group.cancelAll()
        return result
    }
}

private final class EscapeInputDriver: InputDriver, @unchecked Sendable {
    let executeLatch = LoopLatch()
    private let lock = NSLock()
    private var subscribed = false
    private var subscriptionWaiter: CheckedContinuation<Void, Never>?
    private let stream: AsyncStream<UserInputEvent>
    private let continuation: AsyncStream<UserInputEvent>.Continuation
    private var executeLatches: [LoopLatch] = []
    private var executeCallCount = 0

    init() {
        (stream, continuation) = AsyncStream.makeStream()
    }

    func setExecuteLatches(_ latches: [LoopLatch]) {
        lock.lock()
        executeLatches = latches
        executeCallCount = 0
        lock.unlock()
    }

    func executeCallLatch(_ index: Int) -> LoopLatch {
        lock.lock()
        defer { lock.unlock() }
        return executeLatches[index]
    }

    var userActivity: AsyncStream<UserInputEvent> {
        let waiter: CheckedContinuation<Void, Never>?
        lock.lock()
        subscribed = true
        waiter = subscriptionWaiter
        subscriptionWaiter = nil
        lock.unlock()
        waiter?.resume()
        return stream
    }

    func waitUntilSubscribed() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if subscribed {
                lock.unlock()
                continuation.resume()
            } else {
                subscriptionWaiter = continuation
                lock.unlock()
            }
        }
    }

    func simulateUserActivity(_ event: UserInputEvent) {
        continuation.yield(event)
    }

    private func nextExecuteLatch() -> LoopLatch {
        lock.lock()
        defer { lock.unlock() }
        let latch = executeCallCount < executeLatches.count
            ? executeLatches[executeCallCount]
            : executeLatch
        executeCallCount += 1
        return latch
    }

    func execute(_ primitive: InputPrimitive) async throws {
        await nextExecuteLatch().enterAndWait()
    }
}

private func makeSampleSnapshot() -> AccessibilitySnapshot {
    let app = AppRef(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 42)
    let pressable = ScreenElement(
        id: ElementID(rawValue: "e1"),
        role: .button,
        rawRole: "AXButton",
        title: "Save",
        frame: Rect(x: 100, y: 200, width: 80, height: 30),
        isEnabled: true,
        actions: ["AXPress"]
    )
    let coordinateOnly = ScreenElement(
        id: ElementID(rawValue: "e2"),
        role: .group,
        rawRole: "AXGroup",
        title: "Canvas",
        frame: Rect(x: 300, y: 400, width: 100, height: 60),
        isEnabled: true,
        actions: []
    )
    let textField = ScreenElement(
        id: ElementID(rawValue: "e3"),
        role: .textField,
        rawRole: "AXTextField",
        value: "previous text",
        frame: Rect(x: 50, y: 60, width: 200, height: 24),
        isEnabled: true,
        isFocused: true,
        actions: ["AXConfirm"]
    )
    let noFrame = ScreenElement(
        id: ElementID(rawValue: "e4"),
        role: .staticText,
        rawRole: "AXStaticText",
        title: "Offscreen",
        frame: nil,
        isEnabled: true,
        actions: []
    )
    return AccessibilitySnapshot(
        app: app,
        windowTitle: "Document",
        // The real reader gives every element its application; keys are refused without one (B).
        elements: [pressable, coordinateOnly, textField, noFrame].map { element in
            var element = element
            element.app = app
            return element
        },
        capturedAt: Date(timeIntervalSince1970: 1_000),
        focusedElement: ElementID(rawValue: "e3")
    )
}

private func makeStep(_ action: Action, origin: ActionOrigin = .planner) -> ActionStep {
    ActionStep(id: UUID(), action: action, origin: origin)
}

/// Input driver that parks, ignoring cancellation, on the drag's move-to call
/// (call index 2, after mouseDown) until the test releases it. The test cancels
/// while the driver is parked, so cancellation lands mid-drag by construction,
/// on any scheduler — no wall-clock sleep decides the interleaving.
private final class MidDragParkingInputDriver: InputDriver, @unchecked Sendable {
    let base = FakeInputDriver()
    /// Signaled when the move-to call is entered; opened by the test after cancelling.
    let midDragLatch = LoopLatch()
    private let lock = NSLock()
    private var callCount = 0

    var userActivity: AsyncStream<UserInputEvent> {
        base.userActivity
    }

    func recordedPrimitives() -> [InputPrimitive] {
        base.recordedPrimitives()
    }

    func execute(_ primitive: InputPrimitive) async throws {
        // Refuse to start a primitive on an already-cancelled task. The executor's
        // cleanup mouseUp runs in a detached task, so it is not cancelled and
        // still goes through.
        try Task.checkCancellation()
        if nextCallIndex() == 2 {
            // Park ignoring cancellation: the test cancels first, then opens the latch.
            await midDragLatch.enterAndWait()
        }
        try await base.execute(primitive)
    }

    private func nextCallIndex() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let index = callCount
        callCount += 1
        return index
    }
}

/// Accessibility reader whose `setValue` parks, ignoring cancellation, until the
/// test releases it — simulating an IPC call already in flight when cancellation
/// arrives. The value is applied after release, as a non-cooperative call would.
private final class ParkingSetValueReader: AccessibilityReader, @unchecked Sendable {
    let base: FakeAccessibilityReader
    /// Signaled when `setValue` is entered; opened by the test after cancelling.
    let setValueLatch = LoopLatch()
    private let lock = NSLock()
    private var applied: [String] = []

    init(base: FakeAccessibilityReader) {
        self.base = base
    }

    func appliedValues() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return applied
    }

    func frontmostApplication() async throws -> AppRef? {
        try await base.frontmostApplication()
    }

    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot {
        try await base.snapshot(query)
    }

    func element(at point: Point) async throws -> ScreenElement? {
        try await base.element(at: point)
    }

    func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        try await base.pin(approved)
    }

    func perform(_ actionName: String, on element: ElementID) async throws {
        try await base.perform(actionName, on: element)
    }

    func setValue(_ value: String, on element: ElementID) async throws {
        await setValueLatch.enterAndWait()
        try await base.setValue(value, on: element)
        recordApplied(value)
    }

    private func recordApplied(_ value: String) {
        lock.lock()
        defer { lock.unlock() }
        applied.append(value)
    }

    func focus(_ element: ElementID) async throws {
        try await base.focus(element)
    }

    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> {
        base.changes(for: app)
    }
}

@Suite("ActionExecutor", .timeLimit(.minutes(5)))
struct ActionExecutorTests {
    @Test func clickElementPrefersAXPressWhenAvailable() async {
        let harness = ExecutorHarness(snapshot: makeSampleSnapshot())
        let step = makeStep(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1))

        let result = await harness.run(step)

        #expect(result.outcome == .success)
        #expect(result.usedAccessibilityAction == "AXPress")
        #expect(harness.accessibility.recordedActions() == [
            RecordedAccessibilityAction(kind: .perform, element: ElementID(rawValue: "e1"), value: "AXPress"),
        ])
        #expect(harness.input.recordedPrimitives().isEmpty)
    }

    @Test func clickElementFallsBackToCoordinateWhenAXPressMissing() async {
        let harness = ExecutorHarness(snapshot: makeSampleSnapshot())
        let step = makeStep(.click(target: .element(ElementID(rawValue: "e2")), button: .left, count: 1))

        let result = await harness.run(step)

        #expect(result.outcome == .success)
        #expect(result.usedAccessibilityAction == nil)
        #expect(harness.accessibility.recordedActions().isEmpty)
        #expect(harness.input.recordedPrimitives() == [
            .click(button: .left, at: Point(x: 350, y: 430), count: 1),
        ])
    }

    @Test func clickElementFallsBackToCoordinateWhenAXPerformUnsupported() async {
        let snapshot = makeSampleSnapshot()
        let baseReader = FakeAccessibilityReader(snapshots: [snapshot], frontmost: snapshot.app)
        let failing = ScriptedAccessibilityReader(
            base: baseReader,
            performError: .unsupported("AXPress disabled")
        )
        let harness = ExecutorHarness(snapshot: snapshot, accessibilityOverride: failing)
        let step = makeStep(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1))

        let result = await harness.run(step)

        #expect(result.outcome == .success)
        #expect(harness.input.recordedPrimitives() == [
            .click(button: .left, at: Point(x: 140, y: 215), count: 1),
        ])
    }

    /// A browser that just woke shows its buttons with no press, and the local commands ask for the press by name.
    @Test func aPressThatIsNotOfferedBecomesAClickOnTheApprovedElement() async {
        let snapshot = makeSampleSnapshot()
        let reader = ScriptedAccessibilityReader(
            base: FakeAccessibilityReader(snapshots: [snapshot], frontmost: snapshot.app), performError: .unsupported("no AXPress"))
        let harness = ExecutorHarness(snapshot: snapshot, accessibilityOverride: reader)
        let result = await harness.run(makeStep(.performElementAction(ElementID(rawValue: "e2"), name: "AXPress")))
        #expect(result.outcome == .success)
        #expect(result.usedAccessibilityAction == nil)
        #expect(harness.input.recordedPrimitives() == [.click(button: .left, at: Point(x: 350, y: 430), count: 1)])
    }

    @Test func onlyThePressBecomesAClickAndOnlyWhenNothingWasSent() async {
        let snapshot = makeSampleSnapshot()
        for (name, error) in [("AXShowMenu", VersaillesError.unsupported("not offered")), ("AXPress", .timeout)] {
            let reader = ScriptedAccessibilityReader(
                base: FakeAccessibilityReader(snapshots: [snapshot], frontmost: snapshot.app), performError: error)
            let harness = ExecutorHarness(snapshot: snapshot, accessibilityOverride: reader)
            let result = await harness.run(makeStep(.performElementAction(ElementID(rawValue: "e1"), name: name)))
            #expect(result.outcome != .success)
            #expect(harness.input.recordedPrimitives().isEmpty)
        }
    }

    @Test func aGreyedButtonWithNoPressIsNotClicked() async {
        var snapshot = makeSampleSnapshot()
        snapshot.elements[0].isEnabled = false
        snapshot.elements[0].actions = []
        let reader = ScriptedAccessibilityReader(
            base: FakeAccessibilityReader(snapshots: [snapshot], frontmost: snapshot.app), performError: .unsupported("no AXPress"))
        let harness = ExecutorHarness(snapshot: snapshot, accessibilityOverride: reader)
        let result = await harness.run(makeStep(.performElementAction(ElementID(rawValue: "e1"), name: "AXPress")))
        #expect(result.outcome != .success)
        #expect(harness.input.recordedPrimitives().isEmpty)
    }

    @Test func rightOrDoubleClickSkipsAXPressAndUsesCoordinates() async {
        let harness = ExecutorHarness(snapshot: makeSampleSnapshot())
        let rightStep = makeStep(.click(target: .element(ElementID(rawValue: "e1")), button: .right, count: 1))
        let doubleStep = makeStep(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 2))

        #expect(await harness.run(rightStep).outcome == .success)
        #expect(await harness.run(doubleStep).outcome == .success)
        #expect(harness.accessibility.recordedActions().isEmpty)
        #expect(harness.input.recordedPrimitives() == [
            .click(button: .right, at: Point(x: 140, y: 215), count: 1),
            .click(button: .left, at: Point(x: 140, y: 215), count: 2),
        ])
    }

    @Test func clickFocusedUsesFocusedElementFrame() async {
        let harness = ExecutorHarness(snapshot: makeSampleSnapshot())
        let step = makeStep(.click(target: .focused, button: .left, count: 1))

        let result = await harness.run(step)

        #expect(result.outcome == .success)
        #expect(harness.input.recordedPrimitives() == [
            .click(button: .left, at: Point(x: 150, y: 72), count: 1),
        ])
    }

    @Test func clickElementWithoutFrameAndWithoutAXPressFailsCleanly() async {
        let harness = ExecutorHarness(snapshot: makeSampleSnapshot())
        let step = makeStep(.click(target: .element(ElementID(rawValue: "e4")), button: .left, count: 1))

        let outcome = await harness.run(step).outcome

        if case let .failed(reason) = outcome {
            #expect(reason.contains("e4"))
        } else {
            Issue.record("Expected failure for element without frame, got \(outcome)")
        }
    }

    @Test func setValueCapturesPreviousValueAndIntegratesWithActionJournal() async {
        let harness = ExecutorHarness(snapshot: makeSampleSnapshot())
        let journal = ActionJournal()
        let element = ElementID(rawValue: "e3")
        let step = makeStep(.setValue(element, value: "updated"))

        let result = await harness.run(step)
        let entry = await journal.record(result)

        #expect(result.outcome == .success)
        #expect(result.effectApplied)
        #expect(result.previousValue == "previous text")
        #expect(entry.isUndoable)
        #expect(entry.undoStrategy == .restoreValue(element))
        #expect(await journal.undoAction(for: entry.id) == .setValue(element, value: "previous text"))
        #expect(!entry.redactedSummary.contains("updated"))
        #expect(!entry.redactedSummary.contains("previous text"))
        #expect(harness.accessibility.recordedActions() == [
            RecordedAccessibilityAction(kind: .setValue, element: element, value: "updated"),
        ])
    }

    @Test func typeTextIntoElementFocusesThenTypes() async {
        let harness = ExecutorHarness(snapshot: makeSampleSnapshot())
        let step = makeStep(.typeText(text: "Olá, Versailles", into: .element(ElementID(rawValue: "e3"))))

        let result = await harness.run(step)

        #expect(result.outcome == .success)
        #expect(harness.accessibility.recordedActions() == [
            RecordedAccessibilityAction(kind: .focus, element: ElementID(rawValue: "e3")),
        ])
        // Typed for real, a few characters at a time; what matters is what the field ends up with.
        #expect(typedText(harness.input.recordedPrimitives()) == "Olá, Versailles")
        #expect(harness.input.recordedPrimitives().allSatisfy { if case .typeText = $0 { true } else { false } })
    }

    @Test func typeTextFallsBackToClickWhenFocusFails() async {
        let snapshot = makeSampleSnapshot()
        let baseReader = FakeAccessibilityReader(snapshots: [snapshot], frontmost: snapshot.app)
        let failing = ScriptedAccessibilityReader(
            base: baseReader,
            focusError: .unsupported("focus unsupported")
        )
        let harness = ExecutorHarness(snapshot: snapshot, accessibilityOverride: failing)
        let step = makeStep(.typeText(text: "abc", into: .element(ElementID(rawValue: "e3"))))

        #expect(await harness.run(step).outcome == .success)
        let primitives = harness.input.recordedPrimitives()
        #expect(primitives.first == .click(button: .left, at: Point(x: 150, y: 72), count: 1))
        #expect(typedText(primitives) == "abc")
    }

    @Test func scrollResolvesElementCenter() async {
        let harness = ExecutorHarness(snapshot: makeSampleSnapshot())
        let step = makeStep(.scroll(target: .element(ElementID(rawValue: "e2")), dx: 10, dy: -240))

        #expect(await harness.run(step).outcome == .success)
        #expect(harness.input.recordedPrimitives() == [
            .scroll(at: Point(x: 350, y: 430), dx: 10, dy: -240),
        ])
    }

    @Test func dragReleasesMouseButtonOnMidDragFailure() async {
        let baseInput = FakeInputDriver()
        let scripted = ScriptedInputDriver(
            base: baseInput,
            failAtCallIndex: 2 // fail during moveMouse(to:) after mouseDown
        )
        let harness = ExecutorHarness(inputOverride: scripted)
        let step = makeStep(.drag(from: Point(x: 10, y: 20), to: Point(x: 200, y: 300)))

        let outcome = await harness.run(step).outcome
        guard case .failed = outcome else {
            Issue.record("Expected failure during drag, got \(outcome)")
            return
        }

        // An interrupted drag is never dropped at the destination: Esc, back to the origin, then release.
        let primitives = scripted.recordedPrimitives()
        #expect(primitives.first == .moveMouse(to: Point(x: 10, y: 20)))
        #expect(primitives.contains(.mouseDown(button: .left, at: Point(x: 10, y: 20))))
        #expect(primitives.suffix(3) == [
            .press(dragEscape),
            .moveMouse(to: Point(x: 10, y: 20)),
            .mouseUp(button: .left, at: Point(x: 10, y: 20)),
        ])
        #expect(!primitives.contains(.mouseUp(button: .left, at: Point(x: 200, y: 300))))
    }

    @Test func openApplicationOpenURLActivateAndPressDelegateCorrectly() async throws {
        let existing = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 77)
        // A shortcut needs the approved application in front.
        let harness = ExecutorHarness(snapshot: makeSampleSnapshot(), runningApps: [existing])
        let url = try #require(URL(string: "https://example.com"))
        let combo = try KeyCombo(key: "t", modifiers: [.command])

        let openResult = await harness.run(makeStep(.openApplication(name: "Safari")))
        #expect(openResult.outcome == .success)
        #expect(openResult.openedApplication == existing)
        #expect(await harness.run(makeStep(.openURL(url))).outcome == .success)
        #expect(await harness.run(makeStep(.activate(existing))).outcome == .success)
        #expect(await harness.run(makeStep(.press(combo))).outcome == .success)

        #expect(harness.apps.recordedOpenedApplications() == ["Safari"])
        #expect(harness.apps.recordedOpenedURLs() == [url])
        #expect(harness.apps.recordedActivatedApplications() == [existing])
        #expect(harness.input.recordedPrimitives() == [.press(combo)])
    }

    @Test func publishesProposedAndFinishedEvents() async {
        let harness = ExecutorHarness()
        let events = await harness.bus.subscribe()
        let step = makeStep(.wait(milliseconds: 5))

        let result = await harness.run(step)
        #expect(result.outcome == .success)

        var received: [AgentEvent] = []
        for await event in events {
            received.append(event)
            if received.count == 2 { break }
        }
        #expect(received == [.stepProposed(step), .stepFinished(step, .success)])
    }

    @Test(.timeLimit(.minutes(5)))
    func taskCancellationInterruptsWaitImmediately() async {
        let harness = ExecutorHarness()
        // An hour: the step can only end by the cancellation (the test's time limit catches a regression), so no
        // wall-clock bound is needed, and a loaded machine cannot make a slow-but-correct run fail.
        let step = makeStep(.wait(milliseconds: 3_600_000))

        let task = Task {
            await harness.run(step)
        }
        #expect(await waitForInterruptionState(harness) { $0.activeStepCount == 1 })
        task.cancel()

        let result = await task.value
        #expect(result.outcome == .cancelled)
    }

    @Test(.timeLimit(.minutes(5)))
    func userMouseActivityInterruptsWaitAndPublishesEvent() async {
        let harness = ExecutorHarness()
        let events = await harness.bus.subscribe()
        // An hour, as above: only the interruption can end it.
        let step = makeStep(.wait(milliseconds: 3_600_000))

        let task = Task {
            await harness.run(step)
        }
        #expect(await waitForInterruptionState(harness) { $0.activeStepCount == 1 })
        harness.input.simulateUserActivity(.mouseMoved)

        let result = await task.value
        #expect(result.outcome == .cancelled)
        #expect(result.interruptSource == .userMouse)

        let received = await collectEvents(events, count: 3)
        #expect(received == [
            .stepProposed(step),
            .interrupted(.userMouse),
            .stepFinished(step, .cancelled),
        ])
    }

    @Test(.timeLimit(.minutes(5)))
    func singleEscapeDoesNotInterruptButDoubleEscapeWithinOneSecondDoes() async throws {
        let input = EscapeInputDriver()
        defer { Task { await input.executeLatch.open() } }
        let base = Date(timeIntervalSince1970: 10_000)
        var detector = DoubleEscapeTracker(window: .seconds(1))
        let singleEscapeInterrupts = detector.recordEscape(at: base)
        let doubleEscapeInterrupts = detector.recordEscape(at: base.addingTimeInterval(0.4))
        #expect(!singleEscapeInterrupts)
        #expect(doubleEscapeInterrupts)

        let harness = ExecutorHarness(snapshot: makeSampleSnapshot(), inputOverride: input)
        let events = await harness.bus.subscribe()
        let step = makeStep(.press(try KeyCombo(key: "space")))

        let task = Task {
            await harness.run(step)
        }
        #expect(await input.executeLatch.waitUntilEntered())
        await input.waitUntilSubscribed()
        #expect(await waitForInterruptionState(harness) { $0.activeStepCount == 1 })
        input.simulateUserActivity(.escapePressed(base))
        input.simulateUserActivity(.escapePressed(base.addingTimeInterval(0.4)))

        #expect(await waitForEvent(events) { $0 == .interrupted(.escapeKey) })
        await input.executeLatch.open()
        let result = await task.value
        #expect(result.outcome == .cancelled)
        #expect(result.interruptSource == .escapeKey)
    }

    @Test func slowDoubleEscapeBeyondWindowDoesNotInterrupt() async throws {
        let input = EscapeInputDriver()
        let harness = ExecutorHarness(snapshot: makeSampleSnapshot(), inputOverride: input)
        let step = makeStep(.press(try KeyCombo(key: "space")))

        let task = Task { await harness.run(step) }
        #expect(await input.executeLatch.waitUntilEntered())
        #expect(await waitForInterruptionState(harness) { $0.activeStepCount == 1 })
        let base = Date(timeIntervalSince1970: 20_000)
        input.simulateUserActivity(.escapePressed(base))
        input.simulateUserActivity(.escapePressed(base.addingTimeInterval(1.2)))
        #expect(await waitForInterruptionState(harness) { $0.handledInputEventCount == 2 })
        await input.executeLatch.open()

        let result = await task.value
        #expect(result.outcome == .success)
        #expect(result.interruptSource == nil)
    }

    @Test func invalidActionFailsWithoutThrowingOrCrashing() async {
        let harness = ExecutorHarness()
        let step = makeStep(.wait(milliseconds: -10))

        let outcome = await harness.run(step).outcome
        guard case .failed = outcome else {
            Issue.record("Expected failure for invalid wait, got \(outcome)")
            return
        }
    }

    @Test func dragReleasesMouseButtonOnMidDragCancellationWithCancellationAwareDriver() async {
        let driver = MidDragParkingInputDriver()
        let harness = ExecutorHarness(inputOverride: driver)
        let step = makeStep(.drag(from: Point(x: 10, y: 20), to: Point(x: 200, y: 300)))

        let task = Task {
            await harness.run(step)
        }
        // Deterministic interleaving: the driver parks on the move-to call after
        // mouseDown; cancel only while parked, then release it. (A fixed sleep
        // raced the scheduler: on Linux the cancel could land before the drag
        // even started, so no mouseDown/mouseUp ever happened.)
        #expect(await driver.midDragLatch.waitUntilEntered())
        task.cancel()
        await driver.midDragLatch.open()

        let result = await task.value
        #expect(result.outcome == .cancelled)
        let primitives = driver.recordedPrimitives()
        // Interrupted in the middle: Esc, the pointer back to the origin, and only then the release there.
        #expect(primitives == [
            .moveMouse(to: Point(x: 10, y: 20)),
            .mouseDown(button: .left, at: Point(x: 10, y: 20)),
            // Parked on the first small step of the drag, never at the destination.
            .moveMouse(to: DragPath.points(from: Point(x: 10, y: 20), to: Point(x: 200, y: 300))[0]),
            .press(dragEscape),
            .moveMouse(to: Point(x: 10, y: 20)),
            .mouseUp(button: .left, at: Point(x: 10, y: 20)),
        ])
    }

    @Test func anInterruptedDragIsLoggedAndTheUserIsTold() async {
        let driver = MidDragParkingInputDriver()
        let harness = ExecutorHarness(inputOverride: driver)
        let events = await harness.bus.subscribe()
        let step = makeStep(.drag(from: Point(x: 10, y: 20), to: Point(x: 200, y: 300)))

        let task = Task { await harness.run(step) }
        #expect(await driver.midDragLatch.waitUntilEntered())
        task.cancel()
        await driver.midDragLatch.open()
        _ = await task.value

        #expect(harness.logSink.records().contains { $0.message.contains("drag cancelled") })
        // The executor speaks in the system's language (English on the Linux runner), so the test expects the same.
        #expect(await waitForEvent(events) { $0 == .assistantSpeech(SpokenMessages.dragStopped()) })
        #expect(SpokenMessages.dragStopped(preferredLanguages: ["pt-BR"]) == "Parei o arraste no meio.")
        #expect(SpokenMessages.dragStopped(preferredLanguages: ["en-US"]) == "I stopped the drag halfway.")
    }

    @Test func aDragThatFinishesIsStillDroppedAtTheDestinationAndSaysNothing() async {
        let harness = ExecutorHarness()
        let step = makeStep(.drag(from: Point(x: 10, y: 20), to: Point(x: 200, y: 300)))

        #expect(await harness.run(step).outcome == .success)
        #expect(harness.input.recordedPrimitives().last == .mouseUp(button: .left, at: Point(x: 200, y: 300)))
        #expect(!harness.input.recordedPrimitives().contains(.press(dragEscape)))
        #expect(harness.logSink.records().allSatisfy { !$0.message.contains("drag cancelled") })
    }

    @Test(.timeLimit(.minutes(5)))
    func doubleEscapeAcrossConsecutiveStepsInterruptsSecondStep() async throws {
        let input = EscapeInputDriver()
        let firstLatch = LoopLatch()
        let secondLatch = LoopLatch()
        input.setExecuteLatches([firstLatch, secondLatch])
        defer {
            Task {
                await firstLatch.open()
                await secondLatch.open()
            }
        }
        let harness = ExecutorHarness(snapshot: makeSampleSnapshot(), inputOverride: input)
        let events = await harness.bus.subscribe()
        let base = Date(timeIntervalSince1970: 30_000)
        let combo = try KeyCombo(key: "space")

        let step1Task = Task {
            await harness.run(makeStep(.press(combo)))
        }
        #expect(await firstLatch.waitUntilEntered())
        #expect(await waitForInterruptionState(harness) { $0.activeStepCount == 1 })
        input.simulateUserActivity(.escapePressed(base))
        #expect(await waitForInterruptionState(harness) { $0.handledInputEventCount == 1 })
        await firstLatch.open()
        let result1 = await step1Task.value
        #expect(result1.outcome == .success)
        #expect(result1.interruptSource == nil)

        let step2Task = Task {
            await harness.run(makeStep(.press(combo)))
        }
        #expect(await secondLatch.waitUntilEntered())
        #expect(await waitForInterruptionState(harness) { $0.activeStepCount == 1 })
        input.simulateUserActivity(.escapePressed(base.addingTimeInterval(0.4)))
        #expect(await waitForEvent(events) { $0 == .interrupted(.escapeKey) })
        await secondLatch.open()
        let result2 = await step2Task.value
        #expect(result2.outcome == .cancelled)
        #expect(result2.interruptSource == .escapeKey)
    }

    @Test(.timeLimit(.minutes(5)))
    func doubleEscapeBetweenStepsInterruptsNextStep() async throws {
        let input = EscapeInputDriver()
        let firstLatch = LoopLatch()
        let secondLatch = LoopLatch()
        input.setExecuteLatches([firstLatch, secondLatch])
        defer {
            Task {
                await firstLatch.open()
                await secondLatch.open()
            }
        }
        let harness = ExecutorHarness(snapshot: makeSampleSnapshot(), inputOverride: input)
        let events = await harness.bus.subscribe()
        let base = Date(timeIntervalSince1970: 40_000)
        let combo = try KeyCombo(key: "space")

        // Start monitoring with a quick step.
        let firstTask = Task {
            await harness.run(makeStep(.press(combo)))
        }
        #expect(await firstLatch.waitUntilEntered())
        #expect(await waitForInterruptionState(harness) { $0.activeStepCount == 1 })
        await firstLatch.open()
        #expect((await firstTask.value).outcome == .success)
        #expect(await waitForInterruptionState(harness) { $0.activeStepCount == 0 })

        // First Escape happens and is consumed in the gap between steps.
        input.simulateUserActivity(.escapePressed(base))
        #expect(await waitForInterruptionState(harness) { $0.handledInputEventCount == 1 })

        // Second Escape arrives inside the next step within the 1 s window.
        let step2Task = Task {
            await harness.run(makeStep(.press(combo)))
        }
        #expect(await secondLatch.waitUntilEntered())
        #expect(await waitForInterruptionState(harness) { $0.activeStepCount == 1 })
        input.simulateUserActivity(.escapePressed(base.addingTimeInterval(0.5)))
        #expect(await waitForEvent(events) { $0 == .interrupted(.escapeKey) })
        await secondLatch.open()
        let result2 = await step2Task.value
        #expect(result2.outcome == .cancelled)
        #expect(result2.interruptSource == .escapeKey)
    }

    @Test func setValueCancelledAfterApplyingPreservesUndoAndMarksInterruptedAfterApply() async {
        let snapshot = makeSampleSnapshot()
        let baseReader = FakeAccessibilityReader(snapshots: [snapshot], frontmost: snapshot.app)
        let parkingReader = ParkingSetValueReader(base: baseReader)
        let harness = ExecutorHarness(snapshot: snapshot, accessibilityOverride: parkingReader)
        let journal = ActionJournal()
        let element = ElementID(rawValue: "e3")
        let step = makeStep(.setValue(element, value: "new"))

        let task = Task {
            await harness.run(step)
        }
        // Deterministic interleaving: setValue is in flight (parked) when the
        // cancel lands; releasing the latch lets the non-cooperative call apply
        // the value anyway. (A fixed sleep raced the scheduler: on Linux the
        // cancel could land before setValue was even called, so nothing was
        // applied and there was no undo to preserve.)
        #expect(await parkingReader.setValueLatch.waitUntilEntered())
        task.cancel()
        await parkingReader.setValueLatch.open()

        let result = await task.value
        #expect(parkingReader.appliedValues() == ["new"])
        #expect(result.outcome == .cancelled)
        #expect(result.effectApplied)
        #expect(result.interruptedAfterApply)
        #expect(result.previousValue == "previous text")

        let entry = await journal.record(result)
        #expect(entry.isUndoable)
        #expect(entry.interruptedAfterApply)
        #expect(entry.redactedSummary.contains("interrupted after apply"))
        #expect(await journal.undoAction(for: entry.id) == .setValue(element, value: "previous text"))
    }

    /// The rows of a sidebar and of a playlist often say they are disabled and still take the click.
    @Test func aDisabledListItemIsClicked() async {
        for role in [ElementRole.row, .cell, .staticText, .image, .group] {
            let id = ElementID(rawValue: "e9")
            let app = AppRef(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 42)
            let item = ScreenElement(id: id, role: role, rawRole: "AXItem", title: "Receitas",
                                     frame: Rect(x: 100, y: 100, width: 80, height: 30), isEnabled: false, app: app)
            let harness = ExecutorHarness(snapshot: AccessibilitySnapshot(
                app: app, windowTitle: "Doc", elements: [item], capturedAt: Date(timeIntervalSince1970: 1_000), focusedElement: nil))
            let outcome = await harness.run(makeStep(.click(target: .element(id), button: .left, count: 1))).outcome
            #expect(outcome == .success, "\(role): \(outcome)")
            #expect(!harness.accessibility.recordedActions().isEmpty || !harness.input.recordedPrimitives().isEmpty)
            #expect(StepRefusal.check(.click(target: .element(id), button: .left, count: 1), target: item, application: app) == nil)
        }
        let button = ScreenElement(id: ElementID(rawValue: "e1"), role: .button, rawRole: "AXButton", title: "Receitas", isEnabled: false)
        #expect(StepRefusal.check(.click(target: .element(button.id), button: .left, count: 1), target: button, application: nil) != nil)
    }

    @Test func disabledElementFailsCleanlyWithoutCoordinateClick() async {
        let app = AppRef(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 42)
        let disabledButton = ScreenElement(
            id: ElementID(rawValue: "e9"),
            role: .button,
            rawRole: "AXButton",
            title: "Disabled",
            frame: Rect(x: 100, y: 100, width: 80, height: 30),
            isEnabled: false,
            actions: ["AXPress"]
        )
        let snapshot = AccessibilitySnapshot(
            app: app,
            windowTitle: "Doc",
            elements: [disabledButton],
            capturedAt: Date(timeIntervalSince1970: 1_000),
            focusedElement: nil
        )
        let harness = ExecutorHarness(snapshot: snapshot)
        let outcome = await harness.run(
            makeStep(.click(target: .element(ElementID(rawValue: "e9")), button: .left, count: 1))
        ).outcome

        guard case let .failed(reason) = outcome else {
            Issue.record("Expected failure for disabled element, got \(outcome)")
            return
        }
        #expect(reason.localizedCaseInsensitiveContains("disabled"))
        #expect(harness.accessibility.recordedActions().isEmpty)
        #expect(harness.input.recordedPrimitives().isEmpty)
    }
}

/// `open-url` with an application uses the port that chooses the app; without one, the default handler.
@Suite("open-url with a chosen application", .timeLimit(.minutes(5)))
struct OpenURLWithApplicationTests {
    private let ardia = AppRef(bundleID: "dev.test.ardia", name: "Ardia", pid: 612)
    private let url = URL(string: "https://www.youtube.com/results?search_query=jazz")!

    private func executor(_ apps: FakeApplicationController) -> ActionExecutor {
        ActionExecutor(
            input: FakeInputDriver(), applications: apps, accessibility: FakeAccessibilityReader(),
            eventBus: EventBus(), configuration: ActionExecutorConfiguration(), clock: RecordingClock(),
            style: { ActionStyle(typingMode: .fastTyping, visibility: .background) }
        )
    }

    @Test func theChosenApplicationOpensTheURL() async {
        let apps = FakeApplicationController(runningApplications: [ardia])
        let result = await executor(apps).executeStep(
            ActionStep(id: UUID(), action: .openURL(url), origin: .fastPath),
            approvedTarget: nil, approvedDropTarget: nil, approvedApplication: nil, openURLWith: ardia
        )
        #expect(result.outcome == .success)
        let opened = apps.recordedOpenedURLsWithApplication()
        #expect(opened.map(\.url) == [url] && opened.map(\.application) == [ardia])
        #expect(apps.recordedOpenedURLs().isEmpty)
    }

    @Test func withoutOneTheDefaultHandlerOpensIt() async {
        let apps = FakeApplicationController(runningApplications: [ardia])
        let result = await executor(apps).executeStep(
            ActionStep(id: UUID(), action: .openURL(url), origin: .planner),
            approvedTarget: nil, approvedDropTarget: nil, approvedApplication: nil
        )
        #expect(result.outcome == .success)
        #expect(apps.recordedOpenedURLs() == [url])
        #expect(apps.recordedOpenedURLsWithApplication().isEmpty)
    }
}

/// A system application may be missing from the catalog while it is running: its identifier still names it.
@Suite("Executor: identity of a running application the catalog does not list")
struct RunningApplicationIdentityTests {
    private struct EmptyCatalog: FastPathApplicationResolving {
        func resolveApplication(named name: String) -> FastPathApplication? { nil }
        func resolveExactApplication(named name: String) -> FastPathApplication? { nil }
    }

    private let system = AppRef(bundleID: "com.example.system.files", name: "Arquivos", pid: 90)

    private func open(_ name: String, running: [AppRef], on host: HostSystem = .current) async -> (ActionExecutionResult, [String]) {
        let apps = FakeApplicationController(runningApplications: running)
        let executor = ActionExecutor(
            input: FakeInputDriver(), applications: apps, accessibility: FakeAccessibilityReader(),
            eventBus: EventBus(), configuration: ActionExecutorConfiguration(), applicationResolver: EmptyCatalog(),
            clock: RecordingClock(), style: { ActionStyle(typingMode: .fastTyping, visibility: .background) }, system: host
        )
        let result = await executor.executeStep(
            ActionStep(id: UUID(), action: .openApplication(name: name), origin: .fastPath),
            approvedTarget: nil, approvedDropTarget: nil, approvedApplication: nil
        )
        return (result, apps.recordedOpenedApplications())
    }

    @Test func itsIdentifierOpensIt() async {
        let (result, opened) = await open("com.example.system.files", running: [system])
        #expect(result.outcome == .success)
        #expect(opened == ["com.example.system.files"])
    }

    /// "Abre a pasta downloads" was refused before Windows was asked: a folder is no application of the catalog. Only the ones of the table are opened.
    @Test func aFolderThatWindowsKnowsByNameIsOpened() async {
        for place in Set(FastPathConfig.windowsSystemFolders.values) {
            let (result, opened) = await open(place, running: [], on: .windows)
            #expect(result.outcome == .success && opened == [place], "\(place)")
            #expect(await open(place, running: [], on: .mac).1.isEmpty, "\(place)")
        }
        for other in ["shell:Startup", "shell:downloads\\conta.exe", #"C:\Windows\System32\cmd.exe"#] {
            #expect(await open(other, running: [], on: .windows).1.isEmpty, "\(other)")
        }
    }

    /// The address comes from the table, by the name of the page; one written by the model, or anywhere else, opens nothing.
    @Test func aPageOfTheSettingsOpensByItsNameAndNeverByAnAddress() async {
        for (name, address) in [("configurações do wi-fi", "ms-settings:network-wifi"), ("display settings", "ms-settings:display")] {
            let (result, opened) = await open(name, running: [], on: .windows)
            #expect(result.outcome == .success && opened == [address], "\(name): \(opened)")
            #expect(await open(name, running: [], on: .mac).1.isEmpty, "\(name)")
        }
        for other in ["ms-settings:network-wifi", "ms-settings:", "configurações do Chrome", "configurações do ms-settings:display"] {
            #expect(await open(other, running: [], on: .windows).1.isEmpty, "\(other)")
        }
    }

    @Test func anIdentifierOrNameOfNothingRunningIsStillRefused() async {
        for (name, running) in [("com.example.system.files", []), ("Arquivos", [system]), ("com.example.other", [system])] {
            let (result, opened) = await open(name, running: running)
            #expect(result.outcome != .success, "\(name)")
            #expect(opened.isEmpty, "\(name)")
        }
    }
}
