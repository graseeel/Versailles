import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// Records what each scroll is handed: the area and the point chosen for it.
actor ScrollRecordingExecutor: StepExecutor {
    struct Call: Sendable {
        var step: ActionStep
        var area: ElementID?
        var point: Point?
    }

    private(set) var calls: [Call] = []

    func pointerSurroundings() async -> PointerSurroundings {
        PointerSurroundings(screens: [ScrollScreens.screen])
    }

    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        calls.append(Call(step: step, area: approvedTarget?.id))
        return ActionExecutionResult(step: step, outcome: .success, duration: .zero)
    }

    func executeStep(
        _ step: ActionStep, approvedTarget: ScreenElement?, approvedDropTarget: ScreenElement?,
        approvedApplication: AppRef?, openURLWith: AppRef?, scrollPoint: Point?
    ) async -> ActionExecutionResult {
        calls.append(Call(step: step, area: approvedTarget?.id, point: scrollPoint))
        return ActionExecutionResult(step: step, outcome: .success, duration: .zero)
    }

    func resetInterruptState() async {}
    nonisolated func stopMonitoring() {}
}

private struct ScrollHarness {
    let time = ManualTimeSource()
    let executor = ScrollRecordingExecutor()
    let overlay = LoopFakeOverlay()
    let listener = FakeStopListener()
    let coordinator: SessionCoordinator

    init(observer: FakeObserver) {
        let (activity, _) = AsyncStream.makeStream(of: UserInputEvent.self)
        coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: ContinuousScrollRequestTests.realRouter(),
                gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: executor, observer: observer, voice: FakeVoiceIO(), overlay: overlay,
                journal: ActionJournal(), eventBus: EventBus(), userActivity: activity, stopListener: listener
            ),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(120)),
            timeSource: time.source
        )
    }

    func say(_ text: String) async {
        await coordinator.runTurn(transcript: LoopTestFixtures.transcript(text))
    }
}

@Suite("Scroll without a target, through the coordinator")
struct ScrollWithoutTargetTests {
    typealias S = ScrollScreens

    @Test("focus in the address bar: the page is scrolled, and nothing is asked")
    func addressBarFocused() async throws {
        let harness = ScrollHarness(observer: FakeObserver(snapshot: S.snapshot(S.browser(addressFocused: true))))
        await harness.say("rola pra baixo")
        let calls = await harness.executor.calls
        #expect(calls.count == 1)
        #expect(calls.first?.area?.rawValue == "view")
        #expect(calls.first?.point == Point(x: 600, y: 440))
        #expect(await harness.coordinator.state == .idle)
    }

    @Test("an area named like a dangerous control is still scrolled without a question")
    func neverAsks() async throws {
        let area = S.element("a", "AXScrollArea", Rect(x: 0, y: 0, width: 1200, height: 800), in: "w",
                             title: "Apagar tudo, pagar e enviar")
        let harness = ScrollHarness(observer: FakeObserver(snapshot: S.snapshot([S.window, area])))
        await harness.say("rola pra baixo")
        #expect(await harness.executor.calls.first?.area?.rawValue == "a")
    }

    @Test("no window at all: said so, and nothing is sent")
    func noWindow() async throws {
        let harness = ScrollHarness(observer: FakeObserver(snapshot: S.snapshot([])))
        await harness.say("rola pra baixo")
        #expect(await harness.executor.calls.isEmpty)
        #expect(await harness.overlay.states.contains { $0.1 == appText("Não achei o que rolar aqui.", "I couldn't find anything to scroll here.") })
    }

    @Test("continuous: the area of the first step is kept when the focus moves, and replaced when it goes away")
    func continuousKeepsTheArea() async throws {
        let listFocused = S.mail(listFocused: true)
        let gone = S.mail(listFocused: false).filter { !["listScroll", "list"].contains($0.id.rawValue) }
        // Starts with only the list (so it is chosen), then the message shows and takes the focus, then the list
        // goes away. Every reading differs, so the loop never takes it for the end of the page.
        let first = S.snapshot(Array(listFocused.prefix(3)))
        let harness = ScrollHarness(observer: FakeObserver(snapshot: first, reobserveHandler: { _, index in
            let row = ContinuousTestPages.row(at: index)
            let elements = index < 3 ? S.mail(listFocused: false) : gone
            return ObservationUpdate(snapshot: S.snapshot(elements + [row]), generation: UInt64(index + 2))
        }))
        let turn = Task { await harness.say("continua rolando pra baixo até eu falar pare") }
        let started = await ContinuousTestTime.pump(harness.time, realTimeout: .seconds(30).ceilingOnCI) {
            await harness.executor.calls.count >= 6
        }
        #expect(started)
        await harness.listener.hearStop()
        await turn.value
        let areas = await harness.executor.calls.map { $0.area?.rawValue ?? "-" }
        #expect(Array(areas.prefix(3)) == ["listScroll", "listScroll", "listScroll"], "\(areas)")
        #expect(areas.last == "message", "\(areas)")
    }
}

@Suite("ActionExecutor: a scroll at the chosen area")
struct ScrollExecutionTests {
    typealias S = ScrollScreens

    @Test("needs no focus and goes to the point given")
    func scrollsAtThePoint() async throws {
        let area = S.element("a", "AXScrollArea", Rect(x: 0, y: 80, width: 1200, height: 720), in: "w")
        let input = FakeInputDriver()
        let accessibility = FakeAccessibilityReader(snapshots: [S.snapshot([S.window, area])], frontmost: S.app)
        let executor = ActionExecutor(
            input: input, applications: FakeApplicationController(), accessibility: accessibility,
            style: { ActionStyle(typingMode: .fastTyping, visibility: .background) }
        )
        let step = ActionStep(id: UUID(), action: .scroll(target: .focused, dx: 0, dy: -400), origin: .fastPath)
        let point = Point(x: 900, y: 700)
        let result = await executor.executeStep(
            step, approvedTarget: area, approvedDropTarget: nil, approvedApplication: S.app,
            openURLWith: nil, scrollPoint: point
        )
        executor.stopMonitoring()
        #expect(result.outcome == .success, "\(result.outcome)")
        #expect(input.recordedPrimitives() == [.scroll(at: point, dx: 0, dy: -400)])
    }
}
