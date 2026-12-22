import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// A browser loading a page may answer nothing for a second. What the person can undo goes on with what the system knows.
@Suite("A browser that does not answer the glance", .timeLimit(.minutes(1)))
struct BusyBrowserTests {
    private static let browser = AppRef(bundleID: "com.example.browser", name: "Navegador", pid: 50)
    private static let frame = Rect(x: 0, y: 0, width: 1000, height: 800)

    private static func screen(_ app: AppRef = browser, window: Bool = true, focus: Bool) -> ObservationUpdate {
        var elements = window ? [ScreenElement(id: ElementID(rawValue: "front-window"), role: .window, rawRole: "AXWindow", frame: frame, app: app)] : []
        if focus {
            elements.append(ScreenElement(id: ElementID(rawValue: "focus"), role: .other, rawRole: "AXWebArea", frame: frame, isFocused: true, app: app))
        }
        return ObservationUpdate(snapshot: AccessibilitySnapshot(app: app, elements: elements, capturedAt: Date()),
                                 metadata: ObservationMetadata(focusedApp: app))
    }

    private static func harness(_ observer: FakeObserver) -> LoopTestHarness {
        let engine = TurnRouterEngine()
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        return LoopTestHarness(
            observer: observer,
            router: FakeTurnRouter(routeHandler: { try await engine.route(transcript: $0, context: $1) },
                                   need: { engine.screenNeed($0, context: $1) }),
            gate: FakeStepGate { await gate.evaluate(step: $0, context: $1) }, executor: FakeStepExecutor())
    }

    private static func key(_ key: String, _ modifiers: Set<Modifier>) -> Action { .press(try! KeyCombo(key: key, modifiers: modifiers)) }

    private static let undoable: [(String, Action)] = [
        ("abre uma nova aba", key("t", [.command])), ("próxima aba", key("tab", [.control])),
        ("aba anterior", key("tab", [.control, .shift])), ("terceira aba", key("3", [.command])),
        ("última aba", key("9", [.command])), ("vai pro fim da página", key("down", [.command])),
        ("volta pro topo", key("up", [.command])), ("rola pra baixo", .scroll(target: .focused, dx: 0, dy: -400)),
    ]

    @Test(arguments: undoable)
    func itIsNotWaitedFor(text: String, action: Action) async {
        let observer = FakeObserver(), busy = LoopLatch()
        await observer.holdGlance(on: busy)
        await observer.answerGlance(Self.screen(focus: true))
        await observer.answerFront(Self.screen(focus: false))
        let harness = Self.harness(observer)
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(text)) }
        #expect(await SignalWait.poll {
            if await observer.frontsAsked == 0 { harness.time.advance(by: .milliseconds(20)) }
            return await harness.executor.executedSteps.count == 1
        })
        #expect(await harness.executor.executedSteps.map(\.action) == [action])
        #expect(await observer.currentCount == 0)
        // The window the system named is no element the executor could find again.
        #expect(await harness.executor.approvedTargets.allSatisfy { $0?.id.rawValue != "front-window" || text != "rola pra baixo" })
        await busy.open()
        await turn.value
        await harness.coordinator.stop()
    }

    /// A tab closed is lost; Apple's browser may have a permission sheet; an application that is no browser, or no window
    /// for the wheel to go to: the answer is waited for.
    @Test(arguments: [("fecha essa aba", "com.example.browser", true), ("abre uma nova aba", "com.apple.Safari", true),
                      ("próxima aba", "test.editor", true), ("rola pra baixo", "com.example.browser", false)])
    func theRestWaitsForItsAnswer(text: String, bundle: String, window: Bool) async {
        let app = AppRef(bundleID: bundle, name: "Front", pid: 50)
        let observer = FakeObserver(), busy = LoopLatch()
        await observer.holdGlance(on: busy)
        await observer.answerGlance(Self.screen(app, focus: true))
        await observer.answerFront(Self.screen(app, window: window, focus: false))
        let harness = Self.harness(observer)
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(text)) }
        #expect(await busy.waitUntilEntered())
        for _ in 0 ..< 20 {
            harness.time.advance(by: .milliseconds(50))
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(await harness.executor.executedSteps.isEmpty)
        await busy.open()
        await turn.value
        await harness.coordinator.stop()
    }

    /// An answer in time decides, also when it says no (a password field, a system dialog).
    @Test func anAnswerInTimeIsTheOneUsed() async {
        let observer = FakeObserver()
        await observer.setObservation(Self.screen(focus: true))
        await observer.answerFront(Self.screen(focus: false))
        let harness = Self.harness(observer)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre uma nova aba"))
        #expect(await observer.frontsAsked == 0)
        #expect(await observer.currentCount >= 1)
        await harness.coordinator.stop()
    }

    // MARK: The wheel with nothing asked of the application

    private struct Front: AccessibilityReader {
        let base: FakeAccessibilityReader
        var reached = true
        func windowInFront(of app: AppRef, at point: Point?) async -> Rect? { reached ? BusyBrowserTests.frame : nil }
        func frontmostApplication() async throws -> AppRef? { try await base.frontmostApplication() }
        func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot { try await base.snapshot(query) }
        func element(at point: Point) async throws -> ScreenElement? { try await base.element(at: point) }
        func perform(_ actionName: String, on element: ElementID) async throws { try await base.perform(actionName, on: element) }
        func setValue(_ value: String, on element: ElementID) async throws { try await base.setValue(value, on: element) }
        func focus(_ element: ElementID) async throws { try await base.focus(element) }
        func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { base.changes(for: app) }
    }

    @Test(arguments: [true, false])
    func theWheelGoesOnlyToTheWindowInFront(reached: Bool) async {
        let input = FakeInputDriver()
        let executor = ActionExecutor(
            input: input, applications: FakeApplicationController(runningApplications: [Self.browser]),
            accessibility: Front(base: FakeAccessibilityReader(frontmost: Self.browser), reached: reached),
            eventBus: EventBus(), configuration: ActionExecutorConfiguration(), clock: RecordingClock(),
            style: { ActionStyle(typingMode: .fastTyping, visibility: .background) })
        let step = ActionStep(id: UUID(), action: .scroll(target: .focused, dx: 0, dy: -400), origin: .fastPath)
        let point = Point(x: 500, y: 400)
        let result = await executor.executeStep(step, approvedTarget: nil, approvedDropTarget: nil, approvedApplication: Self.browser,
                                                openURLWith: nil, scrollPoint: point)
        #expect((result.outcome == .success) == reached)
        #expect(input.recordedPrimitives() == (reached ? [.scroll(at: point, dx: 0, dy: -400)] : []))
    }
}
