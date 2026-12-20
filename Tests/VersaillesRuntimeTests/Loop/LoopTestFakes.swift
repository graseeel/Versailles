import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

enum LoopTestFixtures {
    static let sampleApp = AppRef(bundleID: "com.example.mail", name: "Mail", pid: 42)

    static let buttonE1 = ScreenElement(
        id: ElementID(rawValue: "e1"),
        role: .button,
        rawRole: "AXButton",
        title: "Enviar",
        label: "Enviar",
        frame: Rect(origin: Point(x: 100, y: 200), size: Size(width: 80, height: 32)),
        isEnabled: true,
        isFocused: false,
        isSelected: false,
        actions: ["AXPress"],
        depth: 1,
        app: sampleApp
    )

    static let fieldE2 = ScreenElement(
        id: ElementID(rawValue: "e2"),
        role: .textField,
        rawRole: "AXTextField",
        title: "Assunto",
        label: "Assunto",
        frame: Rect(origin: Point(x: 100, y: 120), size: Size(width: 240, height: 28)),
        isEnabled: true,
        isFocused: true,
        isSelected: false,
        actions: ["AXConfirm"],
        depth: 1,
        app: sampleApp
    )

    static let buttonE3 = ScreenElement(
        id: ElementID(rawValue: "e3"),
        role: .button,
        rawRole: "AXButton",
        title: "Apagar",
        label: "Apagar",
        frame: Rect(origin: Point(x: 200, y: 200), size: Size(width: 80, height: 32)),
        isEnabled: true,
        isFocused: false,
        isSelected: false,
        actions: ["AXPress"],
        depth: 1,
        app: sampleApp
    )

    static func snapshot(
        elements: [ScreenElement] = [buttonE1, fieldE2, buttonE3],
        focused: ElementID? = ElementID(rawValue: "e2")
    ) -> AccessibilitySnapshot {
        AccessibilitySnapshot(
            app: sampleApp,
            windowTitle: "Nova Mensagem",
            elements: elements,
            capturedAt: Date(),
            truncated: false,
            focusedElement: focused
        )
    }

    static func transcript(
        _ text: String,
        isFinal: Bool = true,
        locale: String = "pt-BR"
    ) -> Transcript {
        let now = Date()
        return Transcript(
            id: UUID(),
            text: text,
            isFinal: isFinal,
            locale: locale,
            confidence: 0.96,
            startedAt: now,
            updatedAt: now,
            providerID: "fake-stt"
        )
    }

    static func step(
        _ action: Action,
        origin: ActionOrigin = .planner,
        risk: RiskLevel? = nil,
        provenance: StepProvenance? = nil
    ) -> ActionStep {
        ActionStep(
            id: UUID(),
            action: action,
            risk: risk,
            origin: origin,
            // Element-referencing steps carry generation-1 provenance by default (the fake
            // observer's generation); pass `provenance: nil` explicitly to exercise the
            // fail-closed nil-provenance rejection.
            provenance: provenance ?? defaultProvenance(for: action)
        )
    }

    private static func defaultProvenance(for action: Action) -> StepProvenance? {
        guard let id = firstElementReference(in: action) else { return nil }
        return StepProvenance(referencedElementIDs: [id], textFromScreen: false, snapshotGeneration: 1)
    }

    private static func firstElementReference(in action: Action) -> ElementID? {
        switch action {
        case let .click(target, _, _):
            if case let .element(id) = target { return id }
            return nil
        case let .scroll(target, _, _):
            if case let .element(id) = target { return id }
            return nil
        case let .typeText(_, target):
            if case let .some(.element(id)) = target { return id }
            return nil
        case let .performElementAction(id, _):
            return id
        case let .setValue(id, _):
            return id
        case .moveMouse, .drag, .press, .openApplication, .openURL, .activate, .wait:
            return nil
        }
    }
}

// MARK: - Fake Observer

actor FakeObserver: Observer {
    private(set) var beginCount = 0
    private(set) var endCount = 0
    private(set) var currentCount = 0
    private(set) var reobserveActions: [Action] = []

    private var currentUpdate: ObservationUpdate
    private var reobserveHandler: (@Sendable (Action, Int) -> ObservationUpdate)?
    private var currentWaitGate: (@Sendable () async -> Void)?

    init(
        snapshot: AccessibilitySnapshot = LoopTestFixtures.snapshot(),
        reobserveHandler: (@Sendable (Action, Int) -> ObservationUpdate)? = nil,
        currentWaitGate: (@Sendable () async -> Void)? = nil
    ) {
        self.currentUpdate = ObservationUpdate(snapshot: snapshot, generation: 1)
        self.reobserveHandler = reobserveHandler
        self.currentWaitGate = currentWaitGate
    }

    func setSnapshot(_ snapshot: AccessibilitySnapshot, elementsInvalidated: Bool = false) {
        currentUpdate = ObservationUpdate(snapshot: snapshot, elementsInvalidated: elementsInvalidated)
    }

    func setObservation(_ update: ObservationUpdate) {
        currentUpdate = update
    }

    func beginActiveObservation() async {
        beginCount += 1
    }

    func endActiveObservation() async {
        endCount += 1
    }

    func currentObservation() async throws -> ObservationUpdate {
        currentCount += 1
        if let currentWaitGate {
            await currentWaitGate()
        }
        try Task.checkCancellation()
        return currentUpdate
    }

    func reobserve(after action: Action) async throws -> ObservationUpdate {
        reobserveActions.append(action)
        let index = reobserveActions.count - 1
        if let reobserveHandler {
            let next = reobserveHandler(action, index)
            currentUpdate = next
            return next
        }
        return currentUpdate
    }
}

// MARK: - Fake TurnRouter

actor FakeTurnRouter: TurnRouter {
    private(set) var warmUpCount = 0
    private(set) var speculatedTexts: [String] = []
    private(set) var speculatedContexts: [RoutingContext] = []
    private(set) var routedTranscripts: [Transcript] = []
    private(set) var routedContexts: [RoutingContext] = []
    private(set) var continuationContexts: [RoutingContext] = []
    private(set) var preparedRoutesReceived: [PreparedRoute?] = []

    private var routeHandler: @Sendable (Transcript, RoutingContext) async throws -> TurnRoute
    private var speculateHandler: @Sendable (Transcript, RoutingContext) async -> PreparedRoute?
    private var continueHandler: (@Sendable (Transcript, RoutingContext) async throws -> AsyncThrowingStream<PlannedStep, Error>?)?

    init(
        routeHandler: @escaping @Sendable (Transcript, RoutingContext) async throws -> TurnRoute,
        speculateHandler: @escaping @Sendable (Transcript, RoutingContext) async -> PreparedRoute? = { _, _ in nil },
        continueHandler: (@Sendable (Transcript, RoutingContext) async throws -> AsyncThrowingStream<PlannedStep, Error>?)? = nil
    ) {
        self.routeHandler = routeHandler
        self.speculateHandler = speculateHandler
        self.continueHandler = continueHandler
    }

    func warmUp() async {
        warmUpCount += 1
    }

    func speculate(transcript: Transcript, context: RoutingContext) async -> PreparedRoute? {
        speculatedTexts.append(transcript.text)
        speculatedContexts.append(context)
        return await speculateHandler(transcript, context)
    }

    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        routedTranscripts.append(transcript)
        routedContexts.append(context)
        return try await routeHandler(transcript, context)
    }

    func route(
        transcript: Transcript,
        context: RoutingContext,
        preparedRoute: PreparedRoute?
    ) async throws -> TurnRoute {
        preparedRoutesReceived.append(preparedRoute)
        return try await route(transcript: transcript, context: context)
    }

    func continuePlanner(
        transcript: Transcript,
        context: RoutingContext
    ) async throws -> AsyncThrowingStream<PlannedStep, Error>? {
        continuationContexts.append(context)
        return try await continueHandler?(transcript, context)
    }
}

// MARK: - Fake StepGate

actor FakeStepGate: StepGate {
    private(set) var evaluatedSteps: [ActionStep] = []
    private(set) var evaluatedContexts: [StepGateContext] = []
    private var handler: @Sendable (ActionStep, StepGateContext) async -> StepGateDecision

    init(handler: @escaping @Sendable (ActionStep, StepGateContext) async -> StepGateDecision = { _, _ in .allow }) {
        self.handler = handler
    }

    func evaluate(step: ActionStep, context: StepGateContext) async -> StepGateDecision {
        evaluatedSteps.append(step)
        evaluatedContexts.append(context)
        return await handler(step, context)
    }
}

// MARK: - Fake StepExecutor

actor FakeStepExecutor: StepExecutor {
    private(set) var executedSteps: [ActionStep] = []
    private(set) var maxConcurrentExecutions = 0
    private(set) var currentConcurrentExecutions = 0
    private(set) var resetCount = 0
    private(set) var stopCount = 0

    private var stepDelay: Duration
    private var customHandler: (@Sendable (ActionStep) async -> ActionExecutionResult)?

    init(
        stepDelay: Duration = .zero,
        customHandler: (@Sendable (ActionStep) async -> ActionExecutionResult)? = nil
    ) {
        self.stepDelay = stepDelay
        self.customHandler = customHandler
    }

    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        executedSteps.append(step)
        currentConcurrentExecutions += 1
        if currentConcurrentExecutions > maxConcurrentExecutions {
            maxConcurrentExecutions = currentConcurrentExecutions
        }
        defer { currentConcurrentExecutions -= 1 }

        if let customHandler {
            return await customHandler(step)
        }

        let clock = ContinuousClock()
        let start = clock.now
        if stepDelay > .zero {
            do {
                try await Task.sleep(for: stepDelay)
            } catch {
                return ActionExecutionResult(
                    step: step,
                    outcome: .cancelled,
                    duration: start.duration(to: clock.now),
                    effectApplied: false
                )
            }
        }
        if Task.isCancelled {
            return ActionExecutionResult(
                step: step,
                outcome: .cancelled,
                duration: start.duration(to: clock.now),
                effectApplied: false
            )
        }
        return ActionExecutionResult(
            step: step,
            outcome: .success,
            duration: start.duration(to: clock.now),
            effectApplied: true
        )
    }

    func resetInterruptState() async {
        resetCount += 1
    }

    nonisolated func stopMonitoring() {
        Task { await recordStop() }
    }

    private func recordStop() {
        stopCount += 1
    }
}

// MARK: - Fake VoiceIO

actor FakeVoiceIO: VoiceIO {
    nonisolated let events: AsyncStream<VoiceEvent>
    private let eventsContinuation: AsyncStream<VoiceEvent>.Continuation
    nonisolated let errors: AsyncStream<VersaillesError>
    private let errorsContinuation: AsyncStream<VersaillesError>.Continuation

    private(set) var startListeningCount = 0
    private(set) var stopListeningCount = 0
    private(set) var spokenTexts: [String] = []
    private(set) var stopSpeakingCount = 0
    private var speakDelay: Duration

    init(speakDelay: Duration = .zero) {
        let (stream, continuation) = AsyncStream.makeStream(
            of: VoiceEvent.self,
            bufferingPolicy: .bufferingNewest(64)
        )
        self.events = stream
        self.eventsContinuation = continuation
        let (errorStream, errorContinuation) = AsyncStream.makeStream(
            of: VersaillesError.self,
            bufferingPolicy: .bufferingNewest(64)
        )
        self.errors = errorStream
        self.errorsContinuation = errorContinuation
        self.speakDelay = speakDelay
    }

    func emit(_ event: VoiceEvent) {
        eventsContinuation.yield(event)
    }

    /// Simulates a fatal mid-listening voice failure (the `VoiceIO.errors` wire).
    func emitError(_ error: VersaillesError) {
        errorsContinuation.yield(error)
    }

    func startListening(locale: String, format: AudioFormat) async throws {
        _ = locale
        _ = format
        startListeningCount += 1
    }

    func stopListening() async {
        stopListeningCount += 1
    }

    func speak(_ text: String, voice: String?, locale: String) async throws {
        _ = voice
        _ = locale
        spokenTexts.append(text)
        if speakDelay > .zero {
            try await Task.sleep(for: speakDelay)
        }
    }

    func stopSpeaking() async {
        stopSpeakingCount += 1
    }
}

// MARK: - Fake Overlay for Loop

actor LoopFakeOverlay: Overlay {
    enum ConfirmationBehavior: Sendable {
        case approve(delay: Duration = .zero)
        case deny(delay: Duration = .zero)
        case hang
    }

    private(set) var states: [(AgentState, String?)] = []
    private(set) var highlights: [(Rect, HighlightStyle)] = []
    private(set) var pointerIntents: [Point] = []
    private(set) var confirmationRequests: [ConfirmationRequest] = []
    private(set) var hideCount = 0

    private var confirmationBehavior: ConfirmationBehavior

    init(confirmationBehavior: ConfirmationBehavior = .hang) {
        self.confirmationBehavior = confirmationBehavior
    }

    func setConfirmationBehavior(_ behavior: ConfirmationBehavior) {
        confirmationBehavior = behavior
    }

    func show(state: AgentState, detail: String?) async {
        states.append((state, detail))
    }

    func highlight(_ rect: Rect, style: HighlightStyle) async {
        highlights.append((rect, style))
    }

    func showPointerIntent(at point: Point) async {
        pointerIntents.append(point)
    }

    func requestConfirmation(_ request: ConfirmationRequest) async -> Bool {
        confirmationRequests.append(request)
        switch confirmationBehavior {
        case let .approve(delay):
            if delay > .zero { try? await Task.sleep(for: delay) }
            return !Task.isCancelled
        case let .deny(delay):
            if delay > .zero { try? await Task.sleep(for: delay) }
            return false
        case .hang:
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(50))
                } catch {
                    return false
                }
            }
            return false
        }
    }

    func hide() async {
        hideCount += 1
    }
}

// MARK: - Event Collector

actor EventCollector {
    private(set) var events: [AgentEvent] = []
    private var task: Task<Void, Never>?

    init(bus: EventBus) async {
        let stream = await bus.subscribe()
        task = Task { [weak self] in
            for await event in stream {
                if Task.isCancelled { break }
                await self?.append(event)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func append(_ event: AgentEvent) {
        events.append(event)
    }

    func stateChanges() -> [AgentState] {
        events.compactMap { event in
            if case let .stateChanged(state) = event { return state }
            return nil
        }
    }

    func interrupts() -> [InterruptSource] {
        events.compactMap { event in
            if case let .interrupted(source) = event { return source }
            return nil
        }
    }

    func waitFor(
        timeout: Duration = .seconds(3),
        predicate: @Sendable ([AgentEvent]) -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock().now.advanced(by: timeout)
        while ContinuousClock().now < deadline {
            if predicate(events) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return predicate(events)
    }
}

actor TimingCollector {
    private(set) var events: [LoopTimingEvent] = []
    private var task: Task<Void, Never>?

    init(coordinator: SessionCoordinator) async {
        let stream = await coordinator.subscribeTiming()
        task = Task { [weak self] in
            for await event in stream {
                if Task.isCancelled { break }
                await self?.append(event)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func append(_ event: LoopTimingEvent) {
        events.append(event)
    }

    func stages() -> [LoopTimingStage] {
        events.map(\.stage)
    }
}

actor GeneratorEmissionCounter {
    private(set) var emittedCount = 0
    private(set) var wasTerminated = false

    func recordEmission() {
        emittedCount += 1
    }

    func markTerminated() {
        wasTerminated = true
    }
}

struct LoopTestHarness {
    let observer: FakeObserver
    let router: FakeTurnRouter
    let gate: FakeStepGate
    let executor: FakeStepExecutor
    let voice: FakeVoiceIO
    let overlay: LoopFakeOverlay
    let journal: ActionJournal
    let eventBus: EventBus
    let activityContinuation: AsyncStream<UserInputEvent>.Continuation
    let coordinator: SessionCoordinator

    init(
        observer: FakeObserver = FakeObserver(),
        router: FakeTurnRouter,
        gate: FakeStepGate = FakeStepGate(),
        executor: FakeStepExecutor = FakeStepExecutor(),
        voice: FakeVoiceIO = FakeVoiceIO(),
        overlay: LoopFakeOverlay = LoopFakeOverlay(),
        configuration: SessionCoordinatorConfiguration = SessionCoordinatorConfiguration(
            interruptedDisplayDuration: .milliseconds(120)
        )
    ) {
        let (activityStream, activityContinuation) = AsyncStream.makeStream(
            of: UserInputEvent.self,
            bufferingPolicy: .bufferingNewest(64)
        )
        let journal = ActionJournal()
        let eventBus = EventBus()
        self.observer = observer
        self.router = router
        self.gate = gate
        self.executor = executor
        self.voice = voice
        self.overlay = overlay
        self.journal = journal
        self.eventBus = eventBus
        self.activityContinuation = activityContinuation
        self.coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: router,
                gate: gate,
                executor: executor,
                observer: observer,
                voice: voice,
                overlay: overlay,
                journal: journal,
                eventBus: eventBus,
                userActivity: activityStream
            ),
            configuration: configuration
        )
    }
}

func makePlannedStream(_ steps: [PlannedStep]) -> AsyncThrowingStream<PlannedStep, Error> {
    AsyncThrowingStream { continuation in
        for step in steps {
            continuation.yield(step)
        }
        continuation.finish()
    }
}

func waitUntil(
    timeout: Duration = .seconds(3),
    _ condition: @Sendable () async -> Bool
) async -> Bool {
    let deadline = ContinuousClock().now.advanced(by: timeout)
    while ContinuousClock().now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

// MARK: - Deterministic latches (R7/L-R6-2)

/// A one-way deterministic latch for CI-stable interleavings: the blocked party
/// signals entry (`waitUntilEntered`), parks until released (`release`/`open`),
/// and cancellation is ignored while parked. Tests coordinate by event ORDER
/// through these latches instead of absolute wall-clock deadlines, which flake
/// on shared CI runners. A generous `waitUntil` timeout (5 s default in the
/// tests) is only a safety net against a real regression hanging CI forever.
actor LoopLatch {
    private var isEntered = false
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Records entry and parks until `open()` is called, ignoring cancellation.
    func enterAndWait() async {
        isEntered = true
        if isOpen { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if isOpen {
                continuation.resume()
            } else {
                waiters.append(continuation)
            }
        }
    }

    func waitUntilEntered() async -> Bool {
        await waitUntil(timeout: .seconds(5)) { await self.hasEntered }
    }

    var hasEntered: Bool { isEntered }

    /// Releases every parked waiter and lets later entrants pass immediately.
    func open() {
        isOpen = true
        let parked = waiters
        waiters.removeAll()
        for waiter in parked { waiter.resume() }
    }
}
