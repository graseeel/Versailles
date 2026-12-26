import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesRuntime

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

    /// Said with the shortcut held: the person, for sure.
    static func asked(_ text: String) -> Transcript {
        var transcript = transcript(text)
        transcript.origin = .shortcut
        return transcript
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
        await endHold?.enterAndWait()
        endCount += 1
    }
    private var endHold: LoopLatch?
    /// Letting go of the screen takes until `latch` opens.
    func holdEnd(on latch: LoopLatch) { endHold = latch }

    /// What `readiness` answers, made from the application asked about; nil: this observer cannot tell.
    private var readinessAnswer: (@Sendable (AppRef) -> StepReadiness)?
    private(set) var readinessAsked: [(app: AppRef, forTyping: Bool)] = []
    private var reobserveHold: LoopLatch?
    private var reobserveError: (any Error)?

    func answerReadiness(_ answer: @escaping @Sendable (AppRef) -> StepReadiness) {
        readinessAnswer = answer
    }

    func holdReobserve(on latch: LoopLatch, thenThrow error: (any Error)? = nil) {
        reobserveHold = latch
        reobserveError = error
    }

    /// The sign `firstChange` gives once the latch opens; nil: this observer cannot watch.
    private var changeAnswer: (sign: ScreenChangeSign?, hold: LoopLatch)?
    private(set) var watched: [ElementID?] = []
    func answerChange(_ sign: ScreenChangeSign?, on latch: LoopLatch) { changeAnswer = (sign, latch) }
    func watchBeforeAction(on target: ElementID?) async -> ScreenWatch? {
        guard changeAnswer != nil else { return nil }
        watched.append(target)
        return ScreenWatch(before: ScreenLook(pid: 1), heard: 0, signs: nil)
    }
    func firstChange(since watch: ScreenWatch) async -> ScreenChangeSign? {
        await changeAnswer?.hold.enterAndWait()
        return changeAnswer?.sign
    }

    /// Whether `watchFields` can tell. It then compares what the fields held with the observation of the moment.
    private var watchesFields = false
    private(set) var fieldsWatched: [[ElementID]] = []
    func answerFields() { watchesFields = true }
    func watchFields(_ fields: [ScreenElement], title: Bool) async -> (@Sendable () async -> Bool)? {
        fieldsWatched.append(fields.map(\.id))
        guard watchesFields else { return nil }
        let before = currentUpdate.snapshot
        return { await self.hasChanged(fields, title: title, since: before) }
    }
    private func hasChanged(_ fields: [ScreenElement], title: Bool, since before: AccessibilitySnapshot) -> Bool {
        let now = currentUpdate.snapshot
        func value(_ field: ScreenElement, in screen: AccessibilitySnapshot) -> String? { screen.elements.first { $0.id == field.id }?.value }
        return title && now.windowTitle != before.windowTitle || fields.contains { value($0, in: now) != value($0, in: before) }
    }

    /// What `glance` answers; nil: the screen has to be read in full.
    private var glanceAnswer: ObservationUpdate?
    func answerGlance(_ update: ObservationUpdate) { glanceAnswer = update }
    private var glanceHold: LoopLatch?
    /// The application is busy: `glance` answers when the latch opens.
    func holdGlance(on latch: LoopLatch) { glanceHold = latch }
    private(set) var glancesAsked = 0
    func glance() async -> ObservationUpdate? {
        glancesAsked += 1
        await glanceHold?.enterAndWait()
        return glanceAnswer
    }
    /// Whether a tab is still the selected one; nil: this observer cannot tell.
    private var selectedAnswer: Bool?
    private(set) var tabsAsked: [ElementID] = []
    func answerSelected(_ isSelected: Bool?) { selectedAnswer = isSelected }
    func isStillSelected(_ tab: ScreenElement) async -> Bool? {
        tabsAsked.append(tab.id)
        return selectedAnswer
    }
    /// What the system knows of the front, asked when `glance` does not answer in time.
    private var frontAnswer: ObservationUpdate?
    private(set) var frontsAsked = 0
    func answerFront(_ update: ObservationUpdate) { frontAnswer = update }
    func frontNow() async -> ObservationUpdate? {
        frontsAsked += 1
        return frontAnswer
    }
    /// What `controls` answers; nil: the screen has to be read in full.
    private var controlsAnswer: ObservationUpdate?
    private(set) var controlsAsked = 0
    func answerControls(_ update: ObservationUpdate) { controlsAnswer = update }
    func controls() async -> ObservationUpdate? {
        controlsAsked += 1
        return controlsAnswer
    }
    /// What `controlsNow` answers, after something was brought up.
    private var controlsNowAnswer: ObservationUpdate?
    func answerControlsNow(_ update: ObservationUpdate) { controlsNowAnswer = update }
    func controlsNow() async -> ObservationUpdate? { controlsNowAnswer }
    /// Whether each reading after a step asked for the picture.
    private(set) var pictures: [Bool] = []
    func reobserve(after action: Action, picture: Bool) async throws -> ObservationUpdate {
        pictures.append(picture)
        var update = try await reobserve(after: action)
        if !picture { (update.image, update.imageFrameInPoints) = (nil, nil) }
        return update
    }
    /// What `tree` answers; nil: the screen has to be read with its picture.
    private var treeAnswer: ObservationUpdate?
    private(set) var treesAsked = 0
    func answerTree(_ update: ObservationUpdate) { treeAnswer = update }
    func tree() async -> ObservationUpdate? {
        treesAsked += 1
        return treeAnswer
    }
    private(set) var readsAhead: [Bool] = []
    func beginActiveObservation(readingAhead: Bool) async {
        readsAhead.append(readingAhead)
        beginCount += 1
    }
    private(set) var speechReadings = 0
    private(set) var speechReadingsDone = 0
    private var speechHold: LoopLatch?
    func holdSpeechReading(on latch: LoopLatch) { speechHold = latch }
    func readWhileSpeaking() async -> Bool {
        speechReadings += 1
        await speechHold?.enterAndWait()
        speechReadingsDone += 1
        return true
    }

    func readiness(of app: AppRef, forTyping: Bool) async -> StepReadiness? {
        readinessAsked.append((app, forTyping))
        return readinessAnswer?(app)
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
        if let reobserveHold {
            await reobserveHold.enterAndWait()
            try Task.checkCancellation()
            if let reobserveError { throw reobserveError }
        }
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

actor FakeTurnRouter: TurnRouter, ScreenlessRouting {
    /// What each request needs to see.
    nonisolated let need: @Sendable (Transcript, RoutingContext) -> ScreenNeed
    nonisolated func screenNeed(_ transcript: Transcript, context: RoutingContext) -> ScreenNeed { need(transcript, context) }
    nonisolated let decidesAlone: @Sendable (Transcript, AccessibilitySnapshot, RoutingContext) -> Bool
    nonisolated func needsNoModel(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, context: RoutingContext) -> Bool {
        decidesAlone(transcript, snapshot, context)
    }
    nonisolated let settled: @Sendable (Transcript, AccessibilitySnapshot, RoutingContext) -> Bool
    nonisolated func settles(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, context: RoutingContext) -> Bool {
        settled(transcript, snapshot, context)
    }

    private(set) var warmUpCount = 0
    private(set) var speculatedTexts: [String] = []
    private(set) var speculatedContexts: [RoutingContext] = []
    private(set) var speculatedTranscripts: [Transcript] = []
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
        continueHandler: (@Sendable (Transcript, RoutingContext) async throws -> AsyncThrowingStream<PlannedStep, Error>?)? = nil,
        screenless: Bool = false,
        need: (@Sendable (Transcript, RoutingContext) -> ScreenNeed)? = nil,
        settled: @escaping @Sendable (Transcript, AccessibilitySnapshot, RoutingContext) -> Bool = { _, _, _ in false },
        decidesAlone: @escaping @Sendable (Transcript, AccessibilitySnapshot, RoutingContext) -> Bool = { _, _, _ in false }
    ) {
        self.settled = settled
        self.decidesAlone = decidesAlone
        self.need = need ?? { _, _ in screenless ? .nothing : .wholeScreen }
        self.routeHandler = routeHandler
        self.speculateHandler = speculateHandler
        self.continueHandler = continueHandler
    }

    func warmUp() async {
        warmUpCount += 1
    }

    func speculate(transcript: Transcript, context: RoutingContext) async -> PreparedRoute? {
        speculatedTexts.append(transcript.text)
        speculatedTranscripts.append(transcript)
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

extension FakeStepExecutor: ChangingText {
    nonisolated var isChangingText: Bool { changing.value }
    nonisolated func resultWasRead() {}
}

actor FakeStepExecutor: StepExecutor {
    /// A text being typed over another: a turn that is cancelled then is waited for to its end.
    nonisolated let changing = Box(false)
    private(set) var executedSteps: [ActionStep] = []
    private(set) var maxConcurrentExecutions = 0
    private(set) var currentConcurrentExecutions = 0
    private(set) var resetCount = 0
    private(set) var stopCount = 0

    private var stepDelay: Duration
    private var customHandler: (@Sendable (ActionStep) async -> ActionExecutionResult)?
    /// When set, the step delay passes on this time (which the test moves) and not on the real clock.
    private let time: ManualTimeSource?

    init(
        stepDelay: Duration = .zero,
        time: ManualTimeSource? = nil,
        customHandler: (@Sendable (ActionStep) async -> ActionExecutionResult)? = nil
    ) {
        self.stepDelay = stepDelay
        self.time = time
        self.customHandler = customHandler
    }

    private var pointer: Point?
    func setPointer(_ point: Point?) { pointer = point }
    func pointerSurroundings() async -> PointerSurroundings { PointerSurroundings(pointer: pointer) }

    /// What each step was approved on, and where its wheel went.
    private(set) var approvedTargets: [ScreenElement?] = []
    private(set) var scrollPoints: [Point?] = []

    func executeStep(
        _ step: ActionStep, approvedTarget: ScreenElement?, approvedDropTarget: ScreenElement?, approvedApplication: AppRef?,
        openURLWith: AppRef?, scrollPoint: Point?
    ) async -> ActionExecutionResult {
        approvedTargets.append(approvedTarget)
        scrollPoints.append(scrollPoint)
        return await executeStep(step, approvedTarget: approvedTarget)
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
                if let time {
                    let source = time.source
                    try await source.sleep(source.now().advanced(by: stepDelay))
                } else {
                    try await Task.sleep(for: stepDelay)
                }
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
    nonisolated let isListening: Bool
    /// The clock the reading's delay runs on: a test's own, so a slow machine cannot end the reading early.
    private let waitClock: TextModelWaitClock

    init(speakDelay: Duration = .zero, isListening: Bool = true, waitClock: TextModelWaitClock = .continuous) {
        self.isListening = isListening
        self.waitClock = waitClock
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
            try await waitClock.sleep(waitClock.now().advanced(by: speakDelay))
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
    private(set) var hints: [String] = []
    private(set) var hideCount = 0
    private(set) var answers: [(text: String, isComplete: Bool)] = []

    private var confirmationBehavior: ConfirmationBehavior

    init(confirmationBehavior: ConfirmationBehavior = .hang) {
        self.confirmationBehavior = confirmationBehavior
    }

    func setConfirmationBehavior(_ behavior: ConfirmationBehavior) {
        confirmationBehavior = behavior
    }

    private var whileShowing: (@Sendable (AgentState) async -> Void)?
    /// Runs while a state is being drawn, on the task that draws it.
    func onShow(_ hook: @escaping @Sendable (AgentState) async -> Void) { whileShowing = hook }

    func show(state: AgentState, detail: String?) async {
        states.append((state, detail))
        await whileShowing?(state)
    }

    func showAnswer(_ text: String, isComplete: Bool) async {
        answers.append((text, isComplete))
    }

    func showConfirmationHint(_ text: String) async { hints.append(text) }

    private(set) var invitations: [(text: String?, question: UUID)] = []
    func inviteSpokenAnswer(_ text: String?, to question: UUID) async { invitations.append((text, question)) }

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
    /// Who waits for something to come, told as it comes.
    private var waiting: [UUID: (hasCome: @Sendable ([AgentEvent]) -> Bool, go: CheckedContinuation<Bool, Never>)] = [:]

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
        for (id, waiter) in waiting where waiter.hasCome(events) { tell(id, true) }
    }

    private func tell(_ id: UUID, _ came: Bool) { waiting.removeValue(forKey: id)?.go.resume(returning: came) }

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

    /// Waits for what has to come by its arrival, not by a clock: how long a slow machine takes to bring it changes nothing.
    /// False only when the test is over its limit or, in a suite without one, after `SignalWait.limit`.
    func waitFor(_ hasCome: @escaping @Sendable ([AgentEvent]) -> Bool) async -> Bool {
        let id = UUID()
        let hangs = Task { [weak self] in
            guard (try? await Task.sleep(for: SignalWait.limit)) != nil else { return }
            await self?.tell(id, false)
        }
        defer { hangs.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { go in
                if hasCome(events) { return go.resume(returning: true) }
                if Task.isCancelled { return go.resume(returning: false) }
                waiting[id] = (hasCome, go)
            }
        } onCancel: {
            Task { await self.tell(id, false) }
        }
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
    /// The time every limit of the coordinator runs on: it moves only when the test moves it.
    let time: ManualTimeSource

    init(
        time: ManualTimeSource = ManualTimeSource(),
        observer: FakeObserver = FakeObserver(),
        router: FakeTurnRouter,
        gate: FakeStepGate = FakeStepGate(),
        executor: FakeStepExecutor = FakeStepExecutor(),
        voice: FakeVoiceIO = FakeVoiceIO(),
        overlay: LoopFakeOverlay = LoopFakeOverlay(),
        configuration: SessionCoordinatorConfiguration = SessionCoordinatorConfiguration(
            interruptedDisplayDuration: .milliseconds(120)
        ),
        diagnostics: (@Sendable (String) -> Void)? = nil,
        mediaPlayback: (any MediaPlaybackProbing)? = nil,
        newItemMenuProbe: (any NewItemMenuProbing)? = nil,
        recentRequest: RecentRequest = RecentRequest(),
        gateContextEnrichmentProvider: (any StepGateContextEnrichmentProvider)? = nil,
        clipboardChanges: (@Sendable () -> Int)? = nil,
        system: HostSystem = .mac
    ) {
        let (activityStream, activityContinuation) = AsyncStream.makeStream(
            of: UserInputEvent.self,
            bufferingPolicy: .bufferingNewest(64)
        )
        let journal = ActionJournal()
        let eventBus = EventBus()
        self.time = time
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
                userActivity: activityStream,
                gateContextEnrichmentProvider: gateContextEnrichmentProvider,
                diagnostics: diagnostics,
                newItemMenuProbe: newItemMenuProbe,
                mediaPlayback: mediaPlayback,
                recentRequest: recentRequest,
                clipboardChanges: clipboardChanges
            ),
            configuration: configuration,
            system: system,
            timeSource: time.source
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
    timeout: Duration = SignalWait.limit,
    _ condition: @Sendable () async -> Bool
) async -> Bool {
    let deadline = ContinuousClock().now.advanced(by: timeout)
    while ContinuousClock().now < deadline, !Task.isCancelled {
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
        await waitUntil { await self.hasEntered }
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


// MARK: - Manual time for the coordinator's limits

/// The time the coordinator's limits (turn watchdog, interrupted display, confirmation timeout, cleanup
/// budget) run on in a test. It moves only when the test says so: a limit passes by order of events, never
/// because a loaded machine took too long to reach the next line.
final class ManualTimeSource: @unchecked Sendable {
    private struct Sleeper { let id: Int; let wake: Duration; let continuation: CheckedContinuation<Void, Error> }

    private let lock = NSLock()
    private let origin = ContinuousClock.now
    private var offset = Duration.zero
    private var sleepers: [Sleeper] = []
    private var nextID = 0

    var source: TextModelWaitClock {
        TextModelWaitClock(
            now: { [self] in lock.withLock { origin.advanced(by: offset) } },
            sleep: { [self] deadline in try await sleep(until: origin.duration(to: deadline)) }
        )
    }

    var elapsed: Duration { lock.withLock { offset } }
    var sleeperCount: Int { lock.withLock { sleepers.count } }
    /// When the earliest sleeper wakes, counted as `elapsed`.
    var nextWake: Duration? { lock.withLock { sleepers.map(\.wake).min() } }

    private func sleep(until wake: Duration) async throws {
        let id = lock.withLock { () -> Int in nextID += 1; return nextID }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let answer = lock.withLock { () -> Result<Void, Error>? in
                    // Cancelled before it slept: `onCancel` already ran and found nobody, so it would never wake.
                    // The real clock throws here too.
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if wake <= offset { return .success(()) }
                    sleepers.append(Sleeper(id: id, wake: wake, continuation: continuation))
                    return nil
                }
                if let answer { continuation.resume(with: answer) }
            }
        } onCancel: {
            let cancelled = lock.withLock { () -> Sleeper? in
                guard let index = sleepers.firstIndex(where: { $0.id == id }) else { return nil }
                return sleepers.remove(at: index)
            }
            cancelled?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Moves time forward and wakes nobody: the time has passed and what waits for it has not run yet, as on a busy
    /// computer or one just woken. `advance(by: .zero)` then wakes it.
    func jump(by duration: Duration) { lock.withLock { offset += duration } }

    /// Moves time forward and wakes everything that is due.
    func advance(by duration: Duration) {
        let due = lock.withLock { () -> [Sleeper] in
            offset += duration
            let due = sleepers.filter { $0.wake <= offset }
            sleepers.removeAll { $0.wake <= offset }
            return due
        }
        due.forEach { $0.continuation.resume() }
    }

    /// Moves time to the earliest wake-up. False when nobody is sleeping, or nobody who wakes `within` that long.
    @discardableResult
    func advanceToNextWake(within span: Duration? = nil) -> Bool {
        let next = lock.withLock { sleepers.map(\.wake).min().map { $0 - offset } }
        guard let next, span.map({ next <= $0 }) ?? true else { return false }
        advance(by: max(next, .zero))
        return true
    }

    /// Waits (by yielding, not by the clock) until `count` tasks are asleep on this time.
    func waitForSleepers(_ count: Int = 1) async {
        while sleeperCount < count { await Task.yield() }
    }

    /// Lets the turn watchdog fire: waits until it is asleep, then moves time past its limit.
    func expireWatchdog(limit: Duration = .milliseconds(120)) async {
        await waitForSleepers(1)
        advance(by: limit)
    }

    /// Lets time run, one wake-up at a time, until `condition` holds: the way a test lets a limit pass once
    /// everything that had to happen before it has. False when `timeout` of real time went by first.
    /// `within`: wakes nothing due later than that. For a limit that may not be running yet, so a longer one is not let pass instead.
    func advanceUntil(within span: Duration? = nil, timeout: Duration = SignalWait.limit, _ condition: @Sendable () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline, !Task.isCancelled {
            if await condition() { return true }
            if !advanceToNextWake(within: span) { try? await Task.sleep(for: .milliseconds(1)) }
        }
        return await condition()
    }
}
