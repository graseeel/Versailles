import Foundation
import VersaillesCore
import VersaillesProviders

/// The turn router (ciclo.md §2 steps 2–3): FastPath → decision batch →
/// planner, with speculation over volatile partials and a 600 ms decision
/// budget. Never executes; returns steps or a streaming plan.
///
/// ## Routing
/// - FastPath `.local` (incl. stop) → steps now.
/// - FastPath `.ignore` → nothing (unless the addressed verdict was uncertain;
///   see "addressed check" below).
/// - FastPath `.decision` → one grouped `DecisionRequest` (state defines all
///   questions, including `target_box` when a `screenImage` is supplied); the
///   answer becomes steps, the planner, or ignore. A `local_command` verdict
///   without a located target goes to the planner instead of returning empty
///   steps.
/// - FastPath `.planner` → streaming plan via `PlannerPromptBuilder` +
///   generator + `StreamingPlanParser`.
///
/// ## Fallback (ciclo §2 step 3, brief item 3)
/// - Decision timeout (> the provider's `answerTimeout`, or `decisionTimeout`) abandons the
///   provider task even if it ignores cancellation, and falls back to the
///   planner when a generator exists (`decisionTimedOut = true`,
///   `usedPlannerFallback = true`).
/// - Decision unavailable/failure falls back to the planner when a generator
///   exists (`usedPlannerFallback = true`, `decisionTimedOut = false`).
/// - No generator → `.unableToDecide` (the coordinator speaks it;
///   `usedPlannerFallback = false`).
/// - No keys at all (no decision provider, no generator) → local-only mode:
///   the FastPath verdict is final; `.decision`/`.planner` return
///   `.unableToDecide` (mapped to `.ignore` in the `TurnRouter` port), never
///   promoting to local execution.
///
/// ## Speculation (step 2)
/// The utterance fraction is NOT measured (ciclo.md §2 step 2, B6 decision,
/// 19/12/2026): during speech there is no way to know how much is left, and
/// the voice pipeline emits no fraction. `utteranceFraction` is therefore
/// optional — kept for tests and bench — and no producer fills it today;
/// the configured `addressedFraction` / `routeSpeculationFraction` bounds
/// only apply when a caller supplies a fraction, so there are no live
/// 50% / 75% gates. With `nil` (production today),
/// `speculate(partial:snapshot:screenImage:context:utteranceFraction:)` runs
/// the same FastPath locally and classifies each partial directly:
/// - Uncertain addressed verdict: addressed gate (`.addressed` / `.ignore`),
///   without pre-building payloads (except stop, which always fires
///   immediately).
/// - Probable route: payload pre-built (`PreparedRoute`: local actions,
///   decision batch, or planner prompt).
/// Speculation never executes; `route` recomputes on the final and reuses a
/// `PreparedRoute` payload only when route, stop flag, screen capture, image
/// and the normalized transcript match exactly (RT3b). A divergent final
/// keeps only text-independent hints (the probable route kind is recomputed
/// from the final anyway) and rebuilds every payload from the final
/// transcript — a payload derived from partial text never executes.
/// A planner answer already streaming for the same words (`speculate(transcript:context:)`)
/// may be used on a later capture of the same window; see `SpeculativePlannerStream`.
public struct TurnRouterEngine: TurnRouting, Sendable {
    public var configuration: TurnRouterConfiguration
    public var fastPath: FastPathEngine
    public var decisionProvider: (any DecisionProvider)?
    public var generator: (any GeneratorProvider)?
    public var plannerPromptBuilder: PlannerPromptBuilder
    public var planParser: StreamingPlanParser
    public var decisionBatchBuilder: DecisionBatchBuilder
    /// How long each planner call may wait for the text model before the turn ends with the reason.
    public var textModelWait: TextModelWaitLimits = .default
    /// Told how each planner call went (ids, times, outcome tag), for the log; never the prompt or the answer.
    public var onPlannerCall: (@Sendable (TextModelCallReport) -> Void)?
    /// Told how each decision call went (ids, ms, image metadata, outcome tag), for the log; never the utterance or screen content.
    public var onDecisionCall: (@Sendable (DecisionCallReport) -> Void)?
    /// The "Jev only" step loop (Jev picks each step). Nil unless the internal switch is on; it only
    /// steps requests when no text model is connected, so a configured generator is never bypassed.
    public var jevOnly: JevOnlyPlanner?
    /// Why there is no decision model, for what the person reads when a request needed one.
    public var missingDecision: SpokenMessages.DecisionProblem = .notConfigured
    /// Presses a menu item by title for a screen command ("tela cheia" → "Entrar em Tela Cheia"). Nil: the
    /// fallback key runs instead of the menu step.
    public var menuCommand: (any MenuCommandPressing)?
    /// How long the menu step may take before the fallback key runs.
    public var menuCommandTimeout: Duration = .milliseconds(150)
    /// The app's own tab search, for a browser whose tab strip cannot be read. Nil: never used.
    public var tabSearch: TabSearch?
    /// Finds the apps of this Mac that a request names, for the planner's prompt. Nil: the prompt says nothing of them.
    public var citedApplications: CitedApplicationFinder?
    /// Told how each screen command closed (`ScreenIntentReport.logLine`): kinds, counts and times, never words.
    public var onScreenIntent: (@Sendable (ScreenIntentReport) -> Void)?
    /// Told why an item asked for by its place was left to the model (`OrdinalGiveUp.logLine`).
    public var onOrdinalGiveUp: (@Sendable (OrdinalGiveUp) -> Void)?
    /// Told the text each stage reads (the grammar, the planner), for the opt-in local transcript log
    /// (`TranscriptDebugLog`). Nil, as by default, nothing is told.
    public var onStageText: (@Sendable (TranscriptDebugLog.Stage, String) -> Void)?
    /// Starts a generic planner draft after a stable partial; the final turn validates it before use.
    public var plannerSpeculationEnabled: Bool
    /// Told when a paid planner draft starts, is reused by the final, or is thrown away, for the log: counts and
    /// reasons only, never the words (`PlannerSpeculationEvent.logLine`).
    public var onSpeculation: (@Sendable (PlannerSpeculationEvent) -> Void)?
    private let plannerSpeculation = SpeculativePlannerCoordinator()
    private let lastList = LastList()
    /// The `round` a speculative planner call reports in the log (`planner call … round=-2`).
    static let speculativeRound = -2
    /// Tells the time and the date; its clock, zone and language are replaced in tests.
    var spokenClock = SpokenClock()
    /// The host's short-time pattern, when it does not come from Foundation's current locale.
    public var shortTimeFormat: @Sendable () -> String? = { nil }
    /// Internal clock seam for deterministic timeout tests (no public API change).
    var decisionClock: RouterClock = .continuous
    /// Internal clock seam for the wait on the text model, like `decisionClock` (no public API change).
    var textModelWaitClock: TextModelWaitClock = .continuous

    public init(
        configuration: TurnRouterConfiguration = .default,
        fastPath: FastPathEngine = FastPathEngine(),
        decisionProvider: (any DecisionProvider)? = nil,
        generator: (any GeneratorProvider)? = nil,
        plannerPromptBuilder: PlannerPromptBuilder = PlannerPromptBuilder(),
        planParser: StreamingPlanParser = StreamingPlanParser(),
        decisionBatchBuilder: DecisionBatchBuilder = DecisionBatchBuilder(),
        jevOnly: JevOnlyPlanner? = nil,
        plannerSpeculationEnabled: Bool = PlannerSpeculationSettings.isEnabled()
    ) {
        self.jevOnly = jevOnly
        self.plannerSpeculationEnabled = plannerSpeculationEnabled
        self.configuration = configuration
        self.fastPath = fastPath
        self.decisionProvider = decisionProvider
        self.generator = generator
        self.plannerPromptBuilder = plannerPromptBuilder
        self.plannerPromptBuilder.fastPath = fastPath
        self.planParser = planParser
        self.decisionBatchBuilder = decisionBatchBuilder
    }

    // MARK: - Final routing

    public func route(
        transcript: Transcript,
        snapshot: AccessibilitySnapshot?,
        screenImage: ImagePayload?,
        context: RouterSessionContext,
        speculated: PreparedRoute?
    ) async throws -> RouteDecision {
        try await route(
            transcript: transcript,
            snapshot: snapshot,
            screenImage: screenImage,
            screenImageFrameInPoints: context.screenImageFrameInPoints,
            context: context,
            speculated: speculated
        )
    }

    public func route(
        transcript: Transcript,
        snapshot: AccessibilitySnapshot?,
        screenImage: ImagePayload?,
        screenImageFrameInPoints: Rect?,
        context: RouterSessionContext,
        speculated: PreparedRoute?
    ) async throws -> RouteDecision {
        // Nobody knows whom these words are for: nothing is done, searched for or drafted from them before the model takes them.
        if transcript.goesOn == .perhaps {
            var metrics = RoutingMetrics()
            guard generator != nil, snapshot != nil else { return .ignored(metrics: metrics) }
            metrics.usedPlannerFallback = true
            return try await plannerDecision(
                transcript: transcript, snapshot: snapshot, screenImage: screenImage,
                screenImageFrameInPoints: screenImageFrameInPoints ?? context.screenImageFrameInPoints,
                context: context, prefetched: nil, metrics: &metrics, started: .now, clock: ContinuousClock()
            )
        }
        let draft = plannerSpeculationEnabled && generator != nil
            ? await plannerSpeculation.claim(
                for: transcript, prepared: speculated, snapshot: snapshot,
                needsImage: snapshot.map { plannerScreenImage(screenImage, for: transcript, on: $0) != nil } ?? false,
                generation: context.snapshotGeneration,
                historyCount: context.actionHistory.count,
                report: onSpeculation,
                asksAlike: { [self] in asksAlike($0, final: transcript, on: snapshot) && plannerPromptBuilder.tells(context.earlier, for: transcript, in: $0, on: snapshot) }
            )
            : nil
        // A draft this final has no use for (the grammar, the screen or the decision model closed it) is cancelled
        // here, on every way out: none of its steps ran.
        defer {
            if let draft, draft.cancel() { onSpeculation?(.discarded(.route)) }
        }
        // What was prepared from the partial holds what the screen was then: its element numbers mean nothing on
        // another capture.
        let speculated = speculated.flatMap { $0.screenGeneration == context.snapshotGeneration ? $0 : nil }
        let clock = ContinuousClock()
        var metrics = RoutingMetrics()
        let started = clock.now

        let fastPathStarted = clock.now
        onStageText?(.grammar, transcript.text)
        let fast = await fastPath.evaluateKnowingSites(
            transcript: transcript,
            sessionOpen: context.sessionOpen,
            snapshot: snapshot,
            lastActionLine: context.lastActionLine
        )
        metrics.fastPathDuration = fastPathStarted.duration(to: clock.now)
        // Every request is taken in, whatever answers it: a position said alone points at the one before.
        let listed = lastList.take(for: transcript.text, opened: fast.actions)

        if fast.route != .ignore, !fast.stop,
           let decision = await windowDecision(transcript, on: snapshot, generation: context.snapshotGeneration, metrics: metrics, started: started) {
            return decision
        }

        // A name that sounds like an installed app but is none for sure is answered with a question. It never
        // goes to the screen, where something carrying a similar name (a tab, a contact) could be clicked.
        if let clarification = fast.clarification {
            metrics.totalDuration = started.duration(to: clock.now)
            switch clarification {
            case let .confirmApplication(_, application):
                // The clarification marker makes the safety gate ask "did you mean this app?".
                let action = Action.openApplication(name: application.displayName)
                let step = ActionStep(
                    id: UUID(), action: action, rationale: ApplicationClarification.rationale, origin: .planner,
                    provenance: Self.provenance(for: action, snapshot: snapshot, snapshotGeneration: context.snapshotGeneration)
                )
                return .steps([step], metrics: metrics, route: .local)
            case .chooseApplication, .applicationNotFound, .applicationNotRunning, .unsupportedAddress:
                return .unableToDecide(message: SpokenMessages.clarification(clarification), metrics: metrics)
            }
        }

        // "Apaga essa nota": the item and what deletes it are on the screen (`ItemDeletion`).
        if fast.route != .ignore, !fast.stop, fast.intent == nil, fast.actions.isEmpty,
           let step = itemDeletionStep(transcript, on: snapshot, calling: context.chosenName, knowsItsName: true, generation: context.snapshotGeneration) {
            metrics.totalDuration = started.duration(to: clock.now)
            return .steps([step], metrics: metrics, route: .local)
        }

        // A sum for the calculator asked for by name is typed there.
        if fast.route != .ignore, !fast.stop,
           let request = CalculatorRequest.read(transcript.text, locale: transcript.locale) {
            let steps = request.actions.map { action in
                ActionStep(
                    id: UUID(), action: action, rationale: nil, origin: .fastPath,
                    provenance: Self.provenance(for: action, snapshot: snapshot,
                                                snapshotGeneration: context.snapshotGeneration)
                )
            }
            metrics.totalDuration = started.duration(to: clock.now)
            return .steps(steps, metrics: metrics, route: .local)
        }

        // A search and then an order on its results: the search page opens now and the loop goes on (`SearchThenOrder`).
        if fast.route != .ignore, !fast.stop, fast.intent == nil, fast.clarification == nil,
           let page = searchPage(before: transcript, fast: fast, on: snapshot, opened: Self.lastOpened(context.earlier)),
           SearchThenOrder(page: page, request: transcript.text) != nil {
            let action = Action.openURL(page)
            let step = ActionStep(
                id: UUID(), action: action, rationale: SearchThenOrder.rationale, origin: .fastPath,
                provenance: Self.provenance(for: action, snapshot: snapshot,
                                            snapshotGeneration: context.snapshotGeneration)
            )
            metrics.totalDuration = started.duration(to: clock.now)
            return .steps([step], metrics: metrics, route: .local)
        }

        // "Digita X no campo de busca": the field the words name, when the screen has exactly that one.
        let fieldTyping = fieldTyping(transcript, fast, on: snapshot)
        if let fieldTyping {
            switch snapshot.flatMap({ plan(fieldTyping, on: $0, generation: context.snapshotGeneration) }) {
            case let .steps(steps):
                metrics.totalDuration = started.duration(to: clock.now)
                return .steps(steps, metrics: metrics, route: .local)
            case let .typeThenModel(step, rest):
                metrics.totalDuration = started.duration(to: clock.now)
                // As in a compound request: with no terminal control, the loop observes again and asks the planner.
                var planned: [PlannedStep] = [.action(step)]
                if generator == nil {
                    planned.append(.control(.cannot(SpokenMessages.restNeedsTextModel(firstStep: step.action, remainder: rest,
                                                                                                missingDecision: decisionProvider == nil ? missingDecision : nil))))
                }
                return .planned(Self.stream(of: planned), metrics: metrics)
            case .model where fast.route == .local:
                // The grammar would type the name of the field too.
                metrics.usedPlannerFallback = true
                return try await plannerDecision(
                    transcript: transcript, snapshot: snapshot, screenImage: screenImage,
                    screenImageFrameInPoints: screenImageFrameInPoints ?? context.screenImageFrameInPoints,
                    context: context, prefetched: nil, draft: draft,
                    metrics: &metrics, started: started, clock: clock
                )
            case .model, nil:
                break
            }
        }

        // "Agora procura gatos lá": where, only what was said before tells. Searched here, the word would be part of the query.
        if generator != nil, !context.earlier.isEmpty, fast.route != .ignore, !fast.stop, Self.searchesWhereItWas(fastPath.webSearchQuery(in: transcript)) {
            metrics.usedPlannerFallback = true
            return try await plannerDecision(
                transcript: transcript, snapshot: snapshot, screenImage: screenImage,
                screenImageFrameInPoints: screenImageFrameInPoints ?? context.screenImageFrameInPoints,
                context: context, prefetched: nil, draft: draft,
                metrics: &metrics, started: started, clock: clock
            )
        }

        // "Dá play no vídeo da Ana", "o de baixo em tela cheia": of the posts in sight, the one with it. Before a search by the same words.
        if fast.route != .ignore, !fast.stop, let decision = videoDecision(transcript, snapshot: snapshot, context: context, metrics: metrics, started: started) {
            return decision
        }

        // "Toca a 3", with videos in sight: the third of them. With none, a number is a name as any other.
        if fast.route != .ignore, !fast.stop, fast.intent == nil, fast.actions.isEmpty, fieldTyping?.isCertain != true, let snapshot,
           let step = numberedStep(transcript, on: snapshot, generation: context.snapshotGeneration) {
            metrics.totalDuration = started.duration(to: clock.now)
            return .steps([step], metrics: metrics, route: .local)
        }

        // Something to play, named or pointed at: the one the page in front lists is pressed. With none there, the video search
        // opens now and the loop presses the result (`PlayByName`).
        if fast.route != .ignore, !fast.stop, fast.intent == nil, fieldTyping?.isCertain != true,
           let play = PlayByName.read(transcript, front: snapshot?.app, windowTitle: snapshot?.windowTitle),
           play.covers(fast.actions) {
            if let snapshot, let decision = try await shownDecision(
                play, transcript, on: snapshot, screenImage: screenImage, context: context, metrics: metrics, started: started) {
                return decision
            }
            if play.isPointed, generator != nil {
                // In view, and in no list that can be read: the model looks for it. No search is opened.
                metrics.usedPlannerFallback = true
                return try await plannerDecision(
                    transcript: transcript, snapshot: snapshot, screenImage: screenImage,
                    screenImageFrameInPoints: screenImageFrameInPoints ?? context.screenImageFrameInPoints,
                    context: context, prefetched: nil, draft: draft,
                    metrics: &metrics, started: started, clock: clock
                )
            }
            if let page = play.page, play.namesTheKind || snapshot.map({ !play.isOnScreen($0) }) == true {
                let action = Action.openURL(page)
                let step = ActionStep(
                    id: UUID(), action: action, rationale: PlayByName.rationale, origin: .fastPath,
                    provenance: Self.provenance(for: action, snapshot: snapshot,
                                                snapshotGeneration: context.snapshotGeneration)
                )
                metrics.totalDuration = started.duration(to: clock.now)
                return .steps([step], metrics: metrics, route: .local)
            }
        }

        // "continua rolando pra baixo até eu falar pare": the loop repeats the step; no model is asked.
        if let intent = fast.intent, let request = ContinuousActionRequest(intent: intent) {
            metrics.totalDuration = started.duration(to: clock.now)
            return .continuous(request, metrics: metrics)
        }

        // A sum is worked out here: exact, and before any model could answer. With the calculator in front, one that is
        // only said ("47 vezes 12") is meant for it, as before.
        if fast.route != .ignore, fast.actions.isEmpty, fast.intent == nil, !fast.stop,
           let sum = SpokenArithmetic.answer(transcript.text, locale: transcript.locale),
           sum.isQuestion || !Self.isCalculator(snapshot?.app) {
            metrics.totalDuration = started.duration(to: clock.now)
            return .planned(
                Self.stream(of: [.control(.answer(PlannerAnswer(text: sum.text, readsScreen: false)))]), metrics: metrics)
        }

        // So are the time and the date, here or in a place this Mac knows.
        if fast.route != .ignore, fast.actions.isEmpty, fast.intent == nil, !fast.stop,
           let told = await clockAnswer(to: transcript) {
            metrics.totalDuration = started.duration(to: clock.now)
            return .planned(
                Self.stream(of: [.control(.answer(PlannerAnswer(text: told, readsScreen: false)))]), metrics: metrics)
        }

        // "O segundo", said after a search or a list: the item of the list on screen, or the model's when unsure.
        if let listed, listed.isAlone, context.sessionOpen, !fast.stop, fast.intent == nil, fast.actions.isEmpty {
            if let step = ordinalStep(listed.reference, on: snapshot, generation: context.snapshotGeneration) {
                metrics.totalDuration = started.duration(to: clock.now)
                return .steps([step], metrics: metrics, route: .local)
            }
            metrics.usedPlannerFallback = true
            return try await plannerDecision(
                transcript: transcript, snapshot: snapshot, screenImage: screenImage,
                screenImageFrameInPoints: screenImageFrameInPoints ?? context.screenImageFrameInPoints,
                context: context, prefetched: nil, draft: draft,
                metrics: &metrics, started: started, clock: clock
            )
        }

        let hasScreenImage = screenImage != nil
        switch fast.route {
        case .ignore:
            metrics.totalDuration = started.duration(to: clock.now)
            return .ignored(metrics: metrics)

        case .local where fast.intent != nil && !fast.stop:
            // A screen command ("tela cheia", "pausa o vídeo"): closed on the screen, without a model.
            guard let intent = fast.intent else {
                metrics.totalDuration = started.duration(to: clock.now)
                return .steps([], metrics: metrics, route: .local)
            }
            // With an app to open first, what is left is a system key: the screen in front is not the one it is for.
            if !fast.actions.isEmpty {
                let actions = fast.actions + ScreenIntentResolver.systemKeys(for: intent, audioPlaying: context.audioPlaying)
                let steps = actions.map { action in
                    ActionStep(id: UUID(), action: action, origin: .fastPath,
                               provenance: Self.provenance(for: action, snapshot: snapshot,
                                                           snapshotGeneration: context.snapshotGeneration))
                }
                metrics.totalDuration = started.duration(to: clock.now)
                return .steps(steps, metrics: metrics, route: .local)
            }
            if case let .close(asked) = intent {
                if let decision = try await namedCloseDecision(
                    asked, transcript: transcript, snapshot: snapshot, context: context, metrics: metrics, started: started) {
                    return decision
                }
                return try await decisionDecision(
                    transcript: transcript, snapshot: snapshot, screenImage: screenImage,
                    screenImageFrameInPoints: screenImageFrameInPoints ?? context.screenImageFrameInPoints,
                    fastPathReason: .unresolvedTarget, context: context, prefetched: nil, draft: draft,
                    onlyKnown: plannerSeesPictures, metrics: &metrics, started: started, clock: clock
                )
            }
            if case let .item(request) = intent,
               let decision = itemDecision(request, snapshot: snapshot, context: context, metrics: metrics, started: started) {
                return decision
            }
            if let decision = try await screenIntentDecision(
                intent, transcript: transcript, snapshot: snapshot, screenImage: screenImage,
                screenImageFrameInPoints: screenImageFrameInPoints, context: context,
                metrics: metrics, started: started
            ) {
                return decision
            }
            // The screen does not show enough to close it: the planner reads it.
            metrics.usedPlannerFallback = true
            return try await plannerDecision(
                transcript: transcript, snapshot: snapshot, screenImage: screenImage,
                screenImageFrameInPoints: screenImageFrameInPoints ?? context.screenImageFrameInPoints,
                context: context, prefetched: nil, draft: nil,
                metrics: &metrics, started: started, clock: clock
            )

        case .local where typesIntoNoField(fast, on: snapshot, context: context):
            metrics.usedPlannerFallback = true
            return try await plannerDecision(
                transcript: transcript, snapshot: snapshot, screenImage: screenImage,
                screenImageFrameInPoints: screenImageFrameInPoints ?? context.screenImageFrameInPoints,
                context: context, prefetched: nil, draft: draft,
                metrics: &metrics, started: started, clock: clock
            )

        case .local:
            let actions: [Action]
            if let speculated,
               Self.isCompatible(
                   speculated: speculated,
                   with: transcript,
                   expectedRoute: .local,
                   stop: fast.stop,
                   hasScreenImage: hasScreenImage
               ),
               case let .local(preparedActions) = speculated.payload {
                actions = preparedActions
                metrics.reusedSpeculation = true
            } else {
                actions = fast.actions
            }
            let steps = actions.enumerated().map { index, action in
                let kind = index < fast.actionItemKinds.count ? fast.actionItemKinds[index] : nil
                var step = ActionStep(
                    id: UUID(), action: action,
                    rationale: kind.map { ActionStep.newItemRationale(for: $0) },
                    origin: .fastPath,
                    provenance: Self.provenance(for: action, snapshot: snapshot, snapshotGeneration: context.snapshotGeneration)
                )
                step.textPlacement = fast.textPlacement
                return step
            }
            metrics.totalDuration = started.duration(to: clock.now)
            return .steps(steps, metrics: metrics, route: .local)

        case .planner where !fast.actions.isEmpty:
            // Compound request: the FastPath closed its first step (opening an app). It runs now; the
            // model plans the rest from the screen that step leaves, never from the stale one.
            let steps = fast.actions.enumerated().map { index, action in
                let kind = index < fast.actionItemKinds.count ? fast.actionItemKinds[index] : nil
                return ActionStep(
                    id: UUID(), action: action,
                    rationale: kind.map { ActionStep.newItemRationale(for: $0) },
                    origin: .fastPath,
                    provenance: Self.provenance(for: action, snapshot: snapshot, snapshotGeneration: context.snapshotGeneration)
                )
            }
            metrics.totalDuration = started.duration(to: clock.now)
            var planned: [PlannedStep] = steps.map { .action($0) }
            if generator == nil, jevOnly == nil {
                // Without a text model nobody can plan the rest: do the first step, then say so plainly.
                planned.append(.control(.cannot(SpokenMessages.restNeedsTextModel(
                    firstStep: fast.actions[0], remainder: fast.remainder,
                    missingDecision: decisionProvider == nil ? missingDecision : nil
                ))))
            }
            // No terminal control otherwise: the coordinator observes again and calls the planner.
            return .planned(Self.stream(of: planned), metrics: metrics)

        case .planner:
            // An ordinal the screen settles ("clica no segundo resultado") or a search ("pesquisa X") closes here,
            // without a model. Anything less than clear goes on as before.
            if let local = localScreenSteps(transcript, on: snapshot, generation: context.snapshotGeneration, earlier: context.earlier) {
                metrics.totalDuration = started.duration(to: clock.now)
                return .steps(local, metrics: metrics, route: .local)
            }
            reportOrdinal(transcript, on: snapshot)
            var prefetchedPlanner: GenerationRequest?
            if draft == nil, let speculated,
               Self.isCompatible(
                   speculated: speculated,
                   with: transcript,
                   expectedRoute: .planner,
                   stop: fast.stop,
                   hasScreenImage: hasScreenImage
               ),
               case let .planner(preparedRequest) = speculated.payload,
               Self.images(in: preparedRequest).allSatisfy({ $0 == screenImage }) {
                prefetchedPlanner = preparedRequest
                metrics.reusedSpeculation = true
            }
            return try await plannerDecision(
                transcript: transcript,
                snapshot: snapshot,
                screenImage: screenImage,
                screenImageFrameInPoints: screenImageFrameInPoints ?? context.screenImageFrameInPoints,
                context: context,
                prefetched: prefetchedPlanner,
                draft: draft,
                metrics: &metrics,
                started: started,
                clock: clock
            )

        case .decision:
            // An ordinal the screen settles ("clica no segundo resultado") or a search ("pesquisa X") closes here,
            // without a model. Anything less than clear goes on as before.
            if let local = localScreenSteps(transcript, on: snapshot, generation: context.snapshotGeneration, earlier: context.earlier) {
                metrics.totalDuration = started.duration(to: clock.now)
                return .steps(local, metrics: metrics, route: .local)
            }
            reportOrdinal(transcript, on: snapshot)
            // Nothing known here has the asked name: the target is only in the picture, or not on the screen. The
            // decision model would not be allowed to click, so its answer is not waited for. It is still asked about
            // words from an open microphone with no clear action in them, which may be nobody's request.
            if plannerSeesPictures, transcript.isDeliberate || fast.reason == .unresolvedTarget,
               !TargetClickCheck.mayBeKnown(transcript.text, on: snapshot) {
                metrics.usedPlannerFallback = true
                return try await plannerDecision(
                    transcript: transcript, snapshot: snapshot, screenImage: screenImage,
                    screenImageFrameInPoints: screenImageFrameInPoints ?? context.screenImageFrameInPoints,
                    context: context, prefetched: nil, draft: draft,
                    metrics: &metrics, started: started, clock: clock
                )
            }
            let prefetchedDecision: DecisionRequest?
            if let speculated,
               Self.isCompatible(
                   speculated: speculated,
                   with: transcript,
                   expectedRoute: .decision,
                   stop: fast.stop,
                   hasScreenImage: hasScreenImage
               ),
               case let .decision(preparedRequest) = speculated.payload,
               Self.images(in: preparedRequest).allSatisfy({ $0 == screenImage }) {
                prefetchedDecision = preparedRequest
                metrics.reusedSpeculation = true
            } else {
                prefetchedDecision = nil
            }
            return try await decisionDecision(
                transcript: transcript,
                snapshot: snapshot,
                screenImage: screenImage,
                screenImageFrameInPoints: screenImageFrameInPoints ?? context.screenImageFrameInPoints,
                fastPathReason: fast.reason,
                context: context,
                prefetched: prefetchedDecision,
                draft: draft,
                // Without a text model that sees there is nobody else to find it, so the decision model still may.
                onlyKnown: plannerSeesPictures,
                metrics: &metrics,
                started: started,
                clock: clock
            )
        }
    }

    private static func searchesWhereItWas(_ query: String?) -> Bool {
        guard let words = query.map({ TextNormalizer.words(TextNormalizer.normalize($0)) }), words.count > 1, let last = words.last else { return false }
        return ["la", "ali", "nele", "nela", "there"].contains(last)
    }

    private static func isCalculator(_ app: AppRef?) -> Bool {
        // Where Windows has no Store, the program of its calculator does not spell the word out.
        guard let program = app?.bundleID?.lowercased() else { return false }
        return program.contains("calculator") || program.hasSuffix(#"\win32calc.exe"#)
    }

    /// The steps that place or hide a window (`WindowRequest`).
    func windowSteps(_ transcript: Transcript, on snapshot: AccessibilitySnapshot?, generation: UInt64? = nil) -> [ActionStep]? {
        citedApplications.flatMap {
            WindowRequest.actions(for: transcript.text, front: snapshot?.app, applications: $0, on: plannerPromptBuilder.configuration.isWindows ? .windows : .mac)
        }?.map { action in
            ActionStep(id: UUID(), action: action, origin: .fastPath,
                       provenance: Self.provenance(for: action, snapshot: snapshot, snapshotGeneration: generation))
        }
    }

    /// The item of the menu is pressed here for the window in front, as for full screen: a key would wait for a click whenever
    /// nobody can tell what has the focus, which no window needs. An application that has to come to the front is a step.
    /// On Windows no menu does it: the step is done to the window itself.
    private func windowDecision(_ transcript: Transcript, on snapshot: AccessibilitySnapshot?, generation: UInt64?, metrics: RoutingMetrics,
                                started: ContinuousClock.Instant) async -> RouteDecision? {
        guard var steps = windowSteps(transcript, on: snapshot, generation: generation) else { return nil }
        var metrics = metrics, missing: WindowHalf?
        if let menuCommand, let app = snapshot?.app, case let .press(keys)? = steps.first?.action, keys.windowsCommand == nil, let half = WindowHalf(keys) {
            metrics.pressedMenuItem = await half.place(app, by: menuCommand)
            if metrics.pressedMenuItem { steps.removeFirst() } else { missing = half }
        }
        metrics.totalDuration = started.duration(to: ContinuousClock.now)
        guard let missing else { return .steps(steps, metrics: metrics, route: .local) }
        let told = PlannerAnswer(text: SpokenMessages.windowNotPlaced(missing), readsScreen: false)
        return .planned(Self.stream(of: [.control(.answer(told))]), metrics: metrics)
    }

    /// The steps of a request that needs no model: an ordinal the screen settles, or a search that names no site.
    func localScreenSteps(
        _ transcript: Transcript, on snapshot: AccessibilitySnapshot?, generation: UInt64?,
        earlier: [RecentConversation.Exchange] = []
    ) -> [ActionStep]? {
        let opened = Self.lastOpened(earlier)
        if let query = fastPath.webSearchQuery(in: transcript) ?? siteOnlyQuery(transcript, on: snapshot, opened: opened) {
            switch WebSearchRouting.place(
                for: query, utterance: transcript.text, asksForTheWeb: fastPath.asksForTheWeb(transcript), opened: opened,
                on: snapshot) {
            case let .page(page)?:
                let action = Action.openURL(page)
                return [ActionStep(
                    id: UUID(), action: action, rationale: SearchSites.browserSearchRationale, origin: .fastPath,
                    provenance: Self.provenance(for: action, snapshot: snapshot, snapshotGeneration: generation)
                )]
            case .screenDecides?: return nil
            case .inFront?, nil: break
            }
        }
        return dictationSteps(transcript, on: snapshot, generation: generation)
            ?? decisionBatchBuilder.localSteps(transcript: transcript, snapshot: snapshot, snapshotGeneration: generation)
    }

    /// "Procura um fone", "busca a Marina": a search only where a site in front takes it, or what no site has, and only from who called
    /// for it. "Busca o Pedro na natação" is said to somebody in the room, and an open microphone hears that too.
    private func siteOnlyQuery(_ transcript: Transcript, on snapshot: AccessibilitySnapshot?, opened: URL?) -> String? {
        guard let snapshot, let site = SearchSites.site(inFrontOf: snapshot),
              let query = fastPath.webSearchQuery(in: transcript, onSite: true), isCalled(transcript, for: query),
              SearchSites.takes(site, query: query, utterance: transcript.text, justOpened: opened.map(site.isAt) == true)
                || SearchSites.isOfTheWeb(query) else { return nil }
        return query
    }

    /// Said after the name, the shortcut or in the field, or in a conversation the person opened: there, after its first words, "o Pedro" may
    /// be somebody in the room. That the words sound like a request (`Transcript.isJudgedRequest`) calls nobody.
    private func isCalled(_ transcript: Transcript, for query: String) -> Bool {
        transcript.origin.isDeliberate
            || transcript.conversation == .silence && !(transcript.isJudgedRequest && SearchSites.namesSomebody(query))
            || Addressing.stripWake(
                normalized: TextNormalizer.normalize(transcript.text), original: transcript.text, config: fastPath.config).hasWakeWord
    }

    /// The page the request just before this one opened, by the line of its step.
    private static func lastOpened(_ earlier: [RecentConversation.Exchange]) -> URL? {
        guard case let .did(steps)? = earlier.last?.outcome,
              let line = steps.last(where: { $0.hasPrefix("open-url ") }) else { return nil }
        return line.dropFirst("open-url ".count).split(separator: " ").first.flatMap { URL(string: String($0)) }
    }

    func reportOrdinal(_ transcript: Transcript, on snapshot: AccessibilitySnapshot?) {
        guard let onOrdinalGiveUp, let giveUp = LocalScreenTargets.ordinalGiveUp(for: transcript.text, on: snapshot) else { return }
        onOrdinalGiveUp(giveUp)
    }

    /// The search of a named site that comes before a second order ("pesquisa X no <site> e clica …"); nil for any
    /// other request. The words alone say it, so it needs no screen.
    func siteSearch(before transcript: Transcript) -> URL? {
        guard let split = NextOrder.split(transcript.text) else { return nil }
        var head = transcript
        head.text = split.head
        let decision = fastPath.evaluate(transcript: head, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        guard decision.route == .local, decision.actions.count == 1, case let .openURL(page) = decision.actions[0],
              SearchThenOrder(page: page, request: transcript.text) != nil else { return nil }
        return page
    }

    /// The click of a position the screen settles. The gate judges it like any item picked by its place.
    private func ordinalStep(
        _ reference: OrdinalReference, on snapshot: AccessibilitySnapshot?, generation: UInt64?
    ) -> ActionStep? {
        guard let snapshot, case let .target(id) = OrdinalTargeting().resolve(reference, on: snapshot) else { return nil }
        let action = Action.click(target: .element(id), button: .left, count: 1)
        return ActionStep(id: UUID(), action: action, origin: .planner,
                          provenance: Self.provenance(for: action, snapshot: snapshot, snapshotGeneration: generation))
    }

    /// The one of the videos in sight that "a 3" or "número 2" says, counted as "o terceiro vídeo" is, or else as they are read. Nil with no
    /// list of them, or a shorter one.
    func numberedStep(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, generation: UInt64?) -> ActionStep? {
        guard let number = OrdinalReference.number(alone: transcript.text) else { return nil }
        let shown = ShownByName(snapshot), items = shown.items
        // A card that may be no video is not pressed for one, nor is a video where the page lists something else.
        guard items.count >= max(number, 2), shown.isTheList, items.allSatisfy(\.isSure), !OrdinalTargeting.isInDoubt(number, on: snapshot) else { return nil }
        if let step = ordinalStep(OrdinalReference(position: number, noun: .video), on: snapshot, generation: generation) { return step }
        let action = Action.click(target: .element(items[number - 1].element.id), button: .left, count: 1)
        return ActionStep(id: UUID(), action: action, origin: .planner,
                          provenance: Self.provenance(for: action, snapshot: snapshot, snapshotGeneration: generation))
    }

    /// The one of the videos and songs in view that `play` names, pressed; or the question of which. Nil when the page lists none
    /// that may be it.
    private func shownDecision(
        _ play: PlayByName, _ transcript: Transcript, on snapshot: AccessibilitySnapshot, screenImage: ImagePayload?,
        context: RouterSessionContext, metrics: RoutingMetrics, started: ContinuousClock.Instant
    ) async throws -> RouteDecision? {
        guard play.mayBeListed(on: snapshot) else { return nil }
        let shown = ShownByName(snapshot)
        var metrics = metrics, pressed: (item: ShownByName.Item, route: RouterRouteKind)?
        let found = shown.find(play), offer = shown.offer(for: play, having: found)
        if case let .one(item) = found {
            pressed = (item, .local)
        } else if offer == nil {
            return nil
        } else if found == .none, let item = try await itemPointedAt(shown.items, by: transcript, screenImage: screenImage, context: context, metrics: &metrics) {
            pressed = (item, .decision)
        }
        metrics.totalDuration = started.duration(to: ContinuousClock().now)
        guard let pressed else { return .unableToDecide(message: offer?.question() ?? "", metrics: metrics) }
        let action = Action.click(target: .element(pressed.item.element.id), button: .left, count: 1)
        let step = ActionStep(id: UUID(), action: action, rationale: PlayByName.shownRationale, origin: .planner,
                              provenance: Self.provenance(for: action, snapshot: snapshot, snapshotGeneration: context.snapshotGeneration))
        return .steps([step], metrics: metrics, route: pressed.route)
    }

    /// Asked of the decision model once, with the picture of the screen, only when the person pointed and nothing in view sounds
    /// like what was heard. Nil when it is not sure, does not answer in the time any decision has, or there is none.
    private func itemPointedAt(
        _ items: [ShownByName.Item], by transcript: Transcript, screenImage: ImagePayload?, context: RouterSessionContext,
        metrics: inout RoutingMetrics
    ) async throws -> ShownByName.Item? {
        guard let provider = decisionProvider else { return nil }
        let image = await sendable(decisionScreenImage(screenImage), context.pictureCheck)
        let request = decisionBatchBuilder.makePointedRequest(transcript, among: items, screenImage: image)
        let info = DecisionCallReport.imageSummary(for: request)
        let asked = decisionClock.now()
        var outcome = DecisionCallReport.Outcome.ok, response: DecisionResponse?
        do {
            response = try await withDecisionTimeout(provider: provider, request: request)
        } catch {
            metrics.decisionTimedOut = error is RoutingTimeout
            outcome = Task.isCancelled ? .cancelled : error is RoutingTimeout ? .timedOut : .failed(TextModelCallReport.kind(of: error))
        }
        let elapsed = decisionClock.now() - asked
        metrics.decisionDuration = elapsed
        onDecisionCall?(DecisionCallReport(
            providerID: provider.id.rawValue, model: response?.usage.model, duration: elapsed, hasImage: info.hasImage,
            imageBytes: info.bytes, imageWidth: info.width, imageHeight: info.height, outcome: outcome))
        try Task.checkCancellation()
        return response.flatMap { decisionBatchBuilder.pointedItem(from: $0, among: items) }
    }

    /// The search results a request with a second order asks for first: of a site of the table, or of the web when
    /// no site is named and the screen has no search of its own for it. Nil for any other request.
    private func searchPage(
        before transcript: Transcript, fast: FastPathDecision, on snapshot: AccessibilitySnapshot?, opened: URL?
    ) -> URL? {
        guard let split = NextOrder.split(transcript.text) else { return nil }
        if fast.actions.count == 1, case let .openURL(page) = fast.actions[0] { return page }
        guard fast.actions.isEmpty else { return nil }
        if let page = siteSearch(before: transcript) { return page }
        var head = transcript
        head.text = split.head
        guard let query = fastPath.webSearchQuery(in: head),
              case let .page(page) = WebSearchRouting.place(
                for: query, utterance: head.text, asksForTheWeb: fastPath.asksForTheWeb(head), opened: opened, on: snapshot) else { return nil }
        return page
    }

    // MARK: - Speculation

    public func speculate(
        partial: Transcript,
        snapshot: AccessibilitySnapshot?,
        screenImage: ImagePayload?,
        context: RouterSessionContext,
        utteranceFraction: Double?
    ) -> Speculation {
        let fast = fastPath.evaluate(
            transcript: partial,
            sessionOpen: context.sessionOpen,
            snapshot: snapshot,
            lastActionLine: context.lastActionLine
        )

        // Stop always wins immediately, even before any supplied fraction (RT8).
        if fast.stop {
            return .probableRoute(
                PreparedRoute(
                    route: .local,
                    partialTranscript: partial.text,
                    stop: true,
                    includesScreenImage: false,
                    payload: .local([]),
                    screenGeneration: context.snapshotGeneration
                )
            )
        }

        // Apply the configured fraction bounds only when the caller supplies
        // a fraction (tests/bench today; no producer measures one — ciclo
        // §2 step 2, B6). Production passes nil and skips these gates.
        if let fraction = utteranceFraction {
            if fraction < configuration.addressedFraction {
                return .pending
            }
            if fraction < configuration.routeSpeculationFraction {
                if fast.route == .ignore && !isAddressedUncertain(fast) {
                    return .ignore
                }
                let probability = addressedProbability(partial: partial, fast: fast, context: context)
                return .addressed(
                    probability: probability,
                    isAddressed: probability >= configuration.addressedProbabilityThreshold
                )
            }
        }

        // Addressed-gate fallback when no fraction is supplied: an ignored partial may
        // still be an addressed turn whose completion changes the verdict. A
        // `.decision` verdict is a certain addressed turn with an unresolved
        // target — it pre-builds the batch below, not addressed uncertainty.
        if fast.route == .ignore, isAddressedUncertain(fast) {
            let probability = addressedProbability(partial: partial, fast: fast, context: context)
            return .addressed(
                probability: probability,
                isAddressed: probability >= configuration.addressedProbabilityThreshold
            )
        }

        switch fast.route {
        case .ignore:
            return .ignore
        case .local:
            guard !fast.actions.isEmpty else { return .pending }
            return .probableRoute(
                PreparedRoute(
                    route: .local,
                    partialTranscript: partial.text,
                    stop: false,
                    includesScreenImage: false,
                    payload: .local(fast.actions),
                    screenGeneration: context.snapshotGeneration
                )
            )
        case .decision:
            // image extra (2): the image leaves this module only for a
            // provider that advertises `.imageInput`; the box question only
            // when it also advertises `.decisionBox`. Filtering here (and in
            // `decisionDecision`) never drops the image from the planner
            // fallback: `plannerScreenImage` re-attaches it for an
            // image-capable generator.
            let decisionImage = decisionScreenImage(screenImage)
            let request = decisionBatchBuilder.makeRequest(
                transcript: partial,
                snapshot: snapshot,
                observationMetadata: context.observationMetadata,
                screenImage: decisionImage,
                fastPathReason: fast.reason,
                needsAddressedCheck: true,
                needsTargetBox: decisionImage != nil && decisionProviderSupportsBox
            )
            return .probableRoute(
                PreparedRoute(
                    route: .decision,
                    partialTranscript: partial.text,
                    stop: false,
                    includesScreenImage: decisionImage != nil,
                    payload: .decision(request),
                    screenGeneration: context.snapshotGeneration
                )
            )
        case .planner:
            guard let snapshot else { return .pending }
            let request = plannerPromptBuilder.makeRequest(
                transcript: partial,
                snapshot: snapshot,
                screenImage: plannerScreenImage(screenImage, for: partial, on: snapshot),
                actionHistory: context.actionHistory,
                canTurnThinkingOff: generator?.canTurnThinkingOff ?? false,
                citedApplications: cited(in: partial, on: snapshot),
                earlier: context.earlier
            )
            return .probableRoute(
                PreparedRoute(
                    route: .planner,
                    partialTranscript: partial.text,
                    stop: false,
                    includesScreenImage: requestHasImage(request),
                    payload: .planner(request),
                    screenGeneration: context.snapshotGeneration
                )
            )
        }
    }

    // MARK: - Decision path

    private func decisionDecision(
        transcript: Transcript,
        snapshot: AccessibilitySnapshot?,
        screenImage: ImagePayload?,
        screenImageFrameInPoints: Rect?,
        fastPathReason: FastPathReason?,
        context: RouterSessionContext,
        prefetched: DecisionRequest?,
        draft: SpeculativePlannerStream? = nil,
        onlyKnown: Bool = false,
        metrics: inout RoutingMetrics,
        started: ContinuousClock.Instant,
        clock: ContinuousClock
    ) async throws -> RouteDecision {
        guard let provider = decisionProvider else {
            // No provider configured is absence, not a timeout (RT6).
            metrics.decisionTimedOut = false
            return try await plannerOrUnable(
                transcript: transcript, snapshot: snapshot, screenImage: screenImage,
                screenImageFrameInPoints: screenImageFrameInPoints, context: context,
                draft: draft,
                metrics: &metrics, started: started, clock: clock,
                reason: missingDecision
            )
        }

        // image extra (2): attach the image only when this decision
        // provider advertises `.imageInput` (box question additionally needs
        // `.decisionBox`). The unfiltered `screenImage` still flows to
        // `plannerOrUnable`/planner fallback below, where
        // `plannerScreenImage` re-attaches it for an image-capable generator.
        let decisionImage = await sendable(decisionScreenImage(screenImage), context.pictureCheck)
        let reusable = prefetched.flatMap { DecisionCallReport.imageSummary(for: $0).hasImage && decisionImage == nil ? nil : $0 }
        let request = reusable ?? decisionBatchBuilder.makeRequest(
            transcript: transcript,
            snapshot: snapshot,
            observationMetadata: context.observationMetadata,
            screenImage: decisionImage,
            fastPathReason: fastPathReason,
            needsAddressedCheck: true,
            needsTargetBox: decisionImage != nil && decisionProviderSupportsBox
        )
        let imageInfo = DecisionCallReport.imageSummary(for: request)
        func report(_ outcome: DecisionCallReport.Outcome, model: String? = nil, duration: Duration) {
            onDecisionCall?(DecisionCallReport(
                providerID: provider.id.rawValue,
                model: model,
                duration: duration,
                hasImage: imageInfo.hasImage,
                imageBytes: imageInfo.bytes,
                imageWidth: imageInfo.width,
                imageHeight: imageInfo.height,
                outcome: outcome
            ))
        }
        let decisionStarted = decisionClock.now()
        let response: DecisionResponse
        do {
            response = try await withDecisionTimeout(provider: provider, request: request)
        } catch is CancellationError {
            report(.cancelled, duration: decisionClock.now() - decisionStarted)
            throw CancellationError()
        } catch {
            let elapsed = decisionClock.now() - decisionStarted
            metrics.decisionDuration = elapsed
            // RT2b: only a caller cancellation propagates. A provider that
            // throws `.cancelled` spontaneously while the caller is alive is
            // an ordinary provider failure and falls back like any other.
            if Task.isCancelled {
                report(.cancelled, duration: elapsed)
                throw CancellationError()
            }
            if error is RoutingTimeout {
                metrics.decisionTimedOut = true
                report(.timedOut, duration: elapsed)
                return try await plannerOrUnable(
                    transcript: transcript, snapshot: snapshot, screenImage: screenImage,
                    screenImageFrameInPoints: screenImageFrameInPoints, context: context,
                    draft: draft,
                    metrics: &metrics, started: started, clock: clock,
                    reason: .timedOut
                )
            }
            report(.failed(TextModelCallReport.kind(of: error)), duration: elapsed)
            return try await plannerOrUnable(
                transcript: transcript, snapshot: snapshot, screenImage: screenImage,
                screenImageFrameInPoints: screenImageFrameInPoints, context: context,
                draft: draft,
                metrics: &metrics, started: started, clock: clock,
                reason: SpokenMessages.DecisionProblem(failure: error)
            )
        }
        let elapsed = decisionClock.now() - decisionStarted
        metrics.decisionDuration = elapsed
        report(.ok, model: response.usage.model, duration: elapsed)

        let outcome = decisionBatchBuilder.steps(
            from: response,
            requestText: transcript.text,
            snapshot: snapshot,
            screenImageFrameInPoints: screenImageFrameInPoints,
            snapshotGeneration: context.snapshotGeneration,
            addressedProbabilityThreshold: configuration.addressedProbabilityThreshold,
            onlyKnown: onlyKnown
        )
        switch outcome {
        case let .local(steps):
            metrics.totalDuration = started.duration(to: clock.now)
            return .steps(steps, metrics: metrics, route: .decision)
        case .ignore:
            // The grammar read a clear action verb but could not resolve the target locally ("clica na nota
            // Planilha na lista do Notas"). That is a request whose object lives on the screen, so the
            // planner gets it; the decision model's "not for me" is about conversation, not about targets
            // only the screen can resolve. Without a text model there is nobody to hand it to.
            if fastPathReason == .unresolvedTarget, generator != nil || jevOnly != nil {
                return try await plannerDecision(
                    transcript: transcript, snapshot: snapshot, screenImage: screenImage,
                    screenImageFrameInPoints: screenImageFrameInPoints, context: context,
                    prefetched: nil, draft: draft,
                    metrics: &metrics, started: started, clock: clock
                )
            }
            metrics.totalDuration = started.duration(to: clock.now)
            return .ignored(metrics: metrics)
        case .planner:
            return try await plannerDecision(
                transcript: transcript, snapshot: snapshot, screenImage: screenImage,
                screenImageFrameInPoints: screenImageFrameInPoints, context: context,
                prefetched: nil, draft: draft,
                metrics: &metrics, started: started, clock: clock
            )
        }
    }

    /// Races the provider against the decision budget without waiting for a
    /// stubborn provider task that ignores cancellation (RT2). Caller
    /// cancellation cancels both tasks and wins immediately.
    private func withDecisionTimeout(
        provider: any DecisionProvider,
        request: DecisionRequest
    ) async throws -> DecisionResponse {
        try Task.checkCancellation()
        let budget = provider.answerTimeout ?? configuration.decisionTimeout
        let gate = DecisionRaceGate()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let providerTask = Task {
                    do {
                        let response = try await provider.decide(request)
                        gate.finish(.success(response))
                    } catch {
                        gate.finish(.failure(error))
                    }
                }
                let timerTask = Task {
                    do {
                        try await decisionClock.sleep(budget)
                        gate.finish(.failure(RoutingTimeout()))
                    } catch {
                        // Timer cancelled because provider or caller finished first.
                    }
                }
                gate.start(
                    continuation: continuation,
                    providerTask: providerTask,
                    timerTask: timerTask
                )
            }
        } onCancel: {
            gate.finish(.failure(CancellationError()))
        }
    }

    // MARK: - Planner path

    private func plannerDecision(
        transcript: Transcript,
        snapshot: AccessibilitySnapshot?,
        screenImage: ImagePayload?,
        screenImageFrameInPoints: Rect?,
        context: RouterSessionContext,
        prefetched: GenerationRequest?,
        draft: SpeculativePlannerStream? = nil,
        metrics: inout RoutingMetrics,
        started: ContinuousClock.Instant,
        clock: ContinuousClock
    ) async throws -> RouteDecision {
        // A plain web search ("pesquisa X") needs no screen: with the window in front unreadable, it opens in the
        // browser. Nothing is typed anywhere; the step is the page's address only.
        if snapshot?.elements.isEmpty != false, transcript.goesOn != .perhaps, let page = SearchSites.webSearchPage(forUtterance: transcript.text) {
            let action = Action.openURL(page)
            let step = ActionStep(
                id: UUID(), action: action, rationale: SearchSites.browserSearchRationale, origin: .fastPath,
                provenance: Self.provenance(for: action, snapshot: snapshot, snapshotGeneration: context.snapshotGeneration)
            )
            metrics.usedPlannerFallback = false
            metrics.totalDuration = started.duration(to: clock.now)
            return .steps([step], metrics: metrics, route: .local)
        }
        guard let snapshot else {
            // RT6b: no snapshot means no planner ran — the fallback flag must
            // not claim one did.
            metrics.usedPlannerFallback = false
            metrics.totalDuration = started.duration(to: clock.now)
            return .unableToDecide(
                message: SpokenMessages.noScreenToPlan(),
                metrics: metrics
            )
        }
        if generator == nil, let jevOnly {
            // No text model: the Jev steps the request over options built from this screen.
            let steps = await jevOnly.nextSteps(
                transcript: transcript, snapshot: snapshot, metadata: context.observationMetadata,
                generation: context.snapshotGeneration, replanReason: nil, startsTurn: true,
                done: context.actionHistory.compactMap(\.redactedLine)
            )
            metrics.totalDuration = started.duration(to: clock.now)
            return .planned(Self.stream(of: steps), metrics: metrics)
        }
        // What was asked while the person spoke does not know what the loop has to tell now, and is asked again.
        if context.plannerHint == nil, let draft, let stream = draft.take(for: transcript.text, on: snapshot, onCut: { [onSpeculation] in
            onSpeculation?(.cut($0))
        }) {
            onSpeculation?(.reused(saved: draft.headStart))
            metrics.reusedSpeculation = true
            recordPlannerText(transcript)
            metrics.totalDuration = started.duration(to: clock.now)
            return .planned(UncertainAnswer.searched(stream, for: transcript.text, earlier: context.earlier, generation: context.snapshotGeneration ?? 0), metrics: metrics)
        }
        recordPlannerText(transcript)
        let generationRequest: GenerationRequest
        let image = await sendable(plannerScreenImage(screenImage, for: transcript, on: snapshot), context.pictureCheck)
        // A request prepared while the person spoke may carry an earlier image, or one that may no longer leave the
        // Mac, and the frame here is this one's: an `X,Y` read from one and placed by the other would land elsewhere,
        // so the request is built again.
        if context.plannerHint == nil, let prefetched, PlannerScreenImage.image(in: prefetched) == image, plannerPromptBuilder.tells(context.earlier, for: transcript, in: prefetched, on: snapshot) {
            generationRequest = prefetched
        } else {
            if prefetched != nil { metrics.reusedSpeculation = false }
            let promptStarted = clock.now
            generationRequest = plannerPromptBuilder.makeRequest(
                transcript: transcript,
                snapshot: snapshot,
                screenImage: image,
                actionHistory: context.actionHistory,
                hint: context.plannerHint,
                canTurnThinkingOff: generator?.canTurnThinkingOff ?? false,
                citedApplications: cited(in: transcript, on: snapshot),
                earlier: context.earlier
            )
            metrics.plannerPromptDuration = promptStarted.duration(to: clock.now)
        }
        return makePlanned(
            transcript: transcript,
            generationRequest: generationRequest,
            screenImageFrameInPoints: screenImageFrameInPoints,
            snapshot: snapshot,
            snapshotGeneration: context.snapshotGeneration,
            earlier: context.earlier,
            metrics: &metrics, started: started, clock: clock
        )
    }

    private func cited(in transcript: Transcript, on snapshot: AccessibilitySnapshot) -> [CitedApplication] {
        citedApplications?.cited(in: transcript.text, front: snapshot.app) ?? []
    }

    /// The request text as the planner's prompt carries it (after its privacy redaction), for `onStageText`.
    private func recordPlannerText(_ transcript: Transcript) {
        guard let onStageText else { return }
        onStageText(.planner, plannerPromptBuilder.privacyRedactor.redactTranscript(transcript).transcript.text)
    }

    private func plannerOrUnable(
        transcript: Transcript,
        snapshot: AccessibilitySnapshot?,
        screenImage: ImagePayload?,
        screenImageFrameInPoints: Rect?,
        context: RouterSessionContext,
        draft: SpeculativePlannerStream? = nil,
        metrics: inout RoutingMetrics,
        started: ContinuousClock.Instant,
        clock: ContinuousClock,
        reason: SpokenMessages.DecisionProblem
    ) async throws -> RouteDecision {
        guard generator != nil || jevOnly != nil else {
            // Did not fall back to planner — ended as unableToDecide (RT6).
            metrics.usedPlannerFallback = false
            metrics.totalDuration = started.duration(to: clock.now)
            return .unableToDecide(
                message: SpokenMessages.decisionUnavailable(reason, on: plannerPromptBuilder.configuration.isWindows ? .windows : .mac),
                metrics: metrics
            )
        }
        metrics.usedPlannerFallback = true
        return try await plannerDecision(
            transcript: transcript, snapshot: snapshot, screenImage: screenImage,
            screenImageFrameInPoints: screenImageFrameInPoints, context: context,
            prefetched: nil, draft: draft,
            metrics: &metrics, started: started, clock: clock
        )
    }

    /// The picture, when it may still leave the Mac: the last look before a request that carries it is sent.
    private func sendable(_ image: ImagePayload?, _ check: ScreenPictureCheck?) async -> ImagePayload? {
        guard let image else { return nil }
        guard let check else { return image }
        return await check.maySend() ? image : nil
    }

    /// The screen image to attach to a planner prompt: only when the
    /// configured generator advertises `.imageInput`. A
    /// text-only generator never receives an image part.
    private func plannerScreenImage(_ screenImage: ImagePayload?) -> ImagePayload? {
        guard let screenImage, let generator,
              generator.capabilities.contains(.imageInput) else { return nil }
        return screenImage
    }

    /// The same, left out when the model goes without thinking and the list already carries the target
    /// (`PlannerPromptBuilder.needsPicture`).
    private func plannerScreenImage(
        _ screenImage: ImagePayload?, for transcript: Transcript, on snapshot: AccessibilitySnapshot
    ) -> ImagePayload? {
        guard let image = plannerScreenImage(screenImage) else { return nil }
        guard generator?.canTurnThinkingOff == true else { return image }
        return PlannerPromptBuilder.needsPicture(transcript.text, snapshot: snapshot) ? image : nil
    }

    /// Whether a draft asked the model what a call for this final would: thinking or not, and no picture where the
    /// rule now leaves it out.
    private func asksAlike(
        _ draft: GenerationRequest, final: Transcript, on snapshot: AccessibilitySnapshot?
    ) -> Bool {
        let canTurnThinkingOff = generator?.canTurnThinkingOff == true
        let thinkingOff = canTurnThinkingOff && !PlannerPromptBuilder.deservesThinking(final.text)
        guard (draft.thinking == .off) == thinkingOff else { return false }
        guard canTurnThinkingOff, let snapshot, !Self.images(in: draft).isEmpty else { return true }
        return PlannerPromptBuilder.needsPicture(final.text, snapshot: snapshot)
    }

    /// The screen image to attach to a decision batch: only when the
    /// configured decision provider advertises `.imageInput` (image extra
    /// 2). Filtering here never drops the image from the planner fallback.
    private func decisionScreenImage(_ screenImage: ImagePayload?) -> ImagePayload? {
        guard let screenImage, let decisionProvider,
              decisionProvider.capabilities.contains(.imageInput) else { return nil }
        return screenImage
    }

    /// Whether the configured decision provider advertises `.decisionBox`;
    /// the box question is asked only then.
    private var decisionProviderSupportsBox: Bool {
        decisionProvider?.capabilities.contains(.decisionBox) ?? false
    }

    /// Whether the text model can look for a target that is only in the picture.
    private var plannerSeesPictures: Bool { generator?.capabilities.contains(.imageInput) ?? false }

    private func requestHasImage(_ request: GenerationRequest) -> Bool {
        !Self.images(in: request).isEmpty
    }

    static func images(in request: GenerationRequest) -> [ImagePayload] {
        request.messages.flatMap(\.content).compactMap { if case let .image(image) = $0 { image } else { nil } }
    }

    private static func images(in request: DecisionRequest) -> [ImagePayload] {
        request.evidence.compactMap { if case let .image(image) = $0.value { image } else { nil } }
    }

    private func makePlanned(
        transcript: Transcript,
        generationRequest: GenerationRequest,
        screenImageFrameInPoints: Rect?,
        snapshot: AccessibilitySnapshot,
        snapshotGeneration: UInt64?,
        earlier: [RecentConversation.Exchange],
        metrics: inout RoutingMetrics,
        started: ContinuousClock.Instant,
        clock: ContinuousClock
    ) -> RouteDecision {
        guard let generator else {
            metrics.totalDuration = started.duration(to: clock.now)
            return .unableToDecide(
                message: decisionProvider == nil ? SpokenMessages.decisionUnavailable(missingDecision, on: plannerPromptBuilder.configuration.isWindows ? .windows : .mac)
                    : SmallTalk.asksToTalk(transcript.text) ? SpokenMessages.talkNeedsTextModel() : SpokenMessages.needsTextModel(),
                metrics: metrics
            )
        }
        // image extra (1): pass the snapshot generation into every planned
        // step's provenance. Absent generation is NOT silently upgraded to a
        // real one: we pass the explicit generation-unaware marker `0`, and
        // the coordinator's element-reference validation treats
        // generation-0 provenance as cannot-freshness-check (fail-closed in
        // the gate), never as clean evidence.
        let parser = planParser.answering(generationRequest, to: transcript.text, imageFrameInPoints: screenImageFrameInPoints)
        let stream = parser.parse(
            guardedGeneration(generator, generationRequest, round: 0, isInDoubt: transcript.goesOn == .perhaps),
            snapshot: snapshot,
            snapshotGeneration: snapshotGeneration ?? 0
        )
        metrics.totalDuration = started.duration(to: clock.now)
        // A talk of the room is never what is searched for.
        if transcript.goesOn == .perhaps { return .planned(stream, metrics: metrics) }
        return .planned(UncertainAnswer.searched(stream, for: transcript.text, earlier: earlier, generation: snapshotGeneration ?? 0), metrics: metrics)
    }

    /// The text model's answer with `textModelWait` on it: a model that does not write in time ends the
    /// stream with `TextModelTimedOut` instead of keeping the turn on "thinking".
    func guardedGeneration(
        _ generator: any GeneratorProvider,
        _ request: GenerationRequest,
        round: Int,
        isInDoubt: Bool = false
    ) -> AsyncThrowingStream<GenerationEvent, Error> {
        // The new try after a late answer goes to the next text model in the list, or to the same one on a new
        // connection (`TextModelRetry`); the log line names the one that was asked.
        let (stream, called) = TextModelRetry.generate(generator, request)
        return TextModelWait.guarding(
            stream,
            limits: isInDoubt ? textModelWait.inDoubt : textModelWait.forAttempt(newTry: TextModelRetry.isSecondAttempt),
            providerID: called.id.rawValue,
            providerName: called.displayName,
            round: round,
            report: onPlannerCall,
            clock: textModelWaitClock
        )
    }

    // MARK: - Speculation helpers

    /// Whether a prepared route from speculation can safely be reused for the
    /// finalized transcript (RT3b): only on exact normalized-transcript
    /// equality. Every speculative payload embeds the partial text (typed
    /// text, decision `utterance`, planner prompt), so "completing the last
    /// token" would execute text the user never finished saying. On any
    /// divergence the caller discards the payload and rebuilds from the
    /// final transcript; only text-independent facts (route kind, stop flag,
    /// image availability) carry over as hints, and the final FastPath
    /// verdict is recomputed regardless.
    static func isCompatible(
        speculated: PreparedRoute,
        with finalTranscript: Transcript,
        expectedRoute: RouterRouteKind,
        stop: Bool,
        hasScreenImage: Bool
    ) -> Bool {
        guard speculated.route == expectedRoute, speculated.stop == stop else {
            return false
        }
        guard finalTranscript.mentionedApplications.isEmpty else {
            return false
        }
        if expectedRoute == .decision || expectedRoute == .planner, speculated.includesScreenImage != hasScreenImage {
            return false
        }
        let partialNorm = normalizeForCompatibility(speculated.partialTranscript)
        let finalNorm = normalizeForCompatibility(finalTranscript.text)
        guard !partialNorm.isEmpty, !finalNorm.isEmpty else { return false }
        return partialNorm == finalNorm
    }

    /// A finished stream of already-decided planner steps.
    static func stream(of steps: [PlannedStep]) -> AsyncThrowingStream<PlannedStep, Error> {
        AsyncThrowingStream { continuation in
            for step in steps { continuation.yield(step) }
            continuation.finish()
        }
    }

    /// Snapshot evidence for a router-generated local step: every element the
    /// action cites, whether typed text matches screen text, and the
    /// snapshot generation the step was derived against (Core's
    /// `StepProvenance`, filled at this single point for FastPath steps;
    /// decision steps fill it in `DecisionBatchBuilder`).
    static func provenance(
        for action: Action,
        snapshot: AccessibilitySnapshot?,
        snapshotGeneration: UInt64?
    ) -> StepProvenance? {
        guard let snapshot else { return nil }
        let references = elementReferences(in: action)
        let textFromScreen = payloadMatchesScreenText(in: action, snapshot: snapshot)
        return StepProvenance(
            referencedElementIDs: references,
            textFromScreen: textFromScreen,
            snapshotGeneration: snapshotGeneration ?? 0
        )
    }

    private static func elementReferences(in action: Action) -> [ElementID] {
        func element(of target: ActionTarget?) -> ElementID? {
            guard case let .element(id) = target else { return nil }
            return id
        }
        switch action {
        case let .click(target, _, _):
            return element(of: target).map { [$0] } ?? []
        case let .scroll(target, _, _):
            return element(of: target).map { [$0] } ?? []
        case let .typeText(_, target):
            return element(of: target).map { [$0] } ?? []
        case let .performElementAction(id, _):
            return [id]
        case let .setValue(id, _):
            return [id]
        case .moveMouse, .drag, .press, .openApplication, .openURL, .activate, .wait:
            return []
        }
    }

    private static func payloadMatchesScreenText(in action: Action, snapshot: AccessibilitySnapshot) -> Bool {
        let payload: String?
        switch action {
        case let .typeText(text, _):
            payload = text
        case let .setValue(_, value):
            payload = value
        default:
            payload = nil
        }
        guard let payload else { return false }
        let normalized = normalizeForCompatibility(payload)
        guard !normalized.isEmpty else { return false }
        let screenTexts = snapshot.elements.compactMap { element -> String? in
            let candidate = element.label ?? element.title ?? element.placeholder ?? element.value
            guard let candidate else { return nil }
            return normalizeForCompatibility(candidate)
        }
        return screenTexts.contains(normalized)
    }

    private static func normalizeForCompatibility(_ text: String) -> String {
        text.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private func isAddressedUncertain(_ fast: FastPathDecision) -> Bool {
        // An ignored partial in an open session (or flagged addressed) may
        // still complete into an addressed turn; a closed session with a
        // plain ignore is certain.
        fast.route == .ignore && fast.addressed
    }

    private func addressedProbability(
        partial: Transcript,
        fast: FastPathDecision,
        context: RouterSessionContext
    ) -> Double {
        if fast.stop { return 1 }
        if context.sessionOpen, fast.addressed { return 0.9 }
        if fast.addressed { return 0.75 }
        return 0.25
    }
}

/// Minimal portable clock seam for deterministic decision-timeout tests.
struct RouterClock: Sendable {
    var now: @Sendable () -> Duration
    var sleep: @Sendable (Duration) async throws -> Void

    static let continuous: RouterClock = {
        let clock = ContinuousClock()
        let origin = clock.now
        return RouterClock(
            now: { origin.duration(to: clock.now) },
            sleep: { try await clock.sleep(for: $0) }
        )
    }()
}

/// Raised when the decision budget expires before the provider answers.
private struct RoutingTimeout: Error, Sendable {}

/// One-shot lock-guarded continuation gate for abandoning a decision call on
/// timeout or caller cancellation without waiting for the provider task to
/// return. Portable (`Foundation.NSLock` only).
private final class DecisionRaceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<DecisionResponse, Error>?
    private var pendingResult: Result<DecisionResponse, Error>?
    private var providerTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    private var completed = false

    func start(
        continuation: CheckedContinuation<DecisionResponse, Error>,
        providerTask: Task<Void, Never>,
        timerTask: Task<Void, Never>
    ) {
        let immediate: Result<DecisionResponse, Error>?
        lock.lock()
        self.providerTask = providerTask
        self.timerTask = timerTask
        if let pendingResult {
            self.pendingResult = nil
            self.completed = true
            immediate = pendingResult
            providerTask.cancel()
            timerTask.cancel()
        } else {
            self.continuation = continuation
            immediate = nil
        }
        lock.unlock()

        if let immediate {
            continuation.resume(with: immediate)
        }
    }

    func finish(_ result: Result<DecisionResponse, Error>) {
        let cont: CheckedContinuation<DecisionResponse, Error>?
        let pTask: Task<Void, Never>?
        let tTask: Task<Void, Never>?
        lock.lock()
        if completed {
            lock.unlock()
            return
        }
        completed = true
        pTask = providerTask
        tTask = timerTask
        providerTask = nil
        timerTask = nil
        if let continuation {
            self.continuation = nil
            cont = continuation
        } else {
            pendingResult = result
            cont = nil
        }
        lock.unlock()

        pTask?.cancel()
        tTask?.cancel()
        cont?.resume(with: result)
    }
}

// MARK: - LoopPorts conformance

/// Conformance to the loop's `TurnRouter` port (`Loop/LoopPorts.swift`), so
/// the `SessionCoordinator` can consume this engine directly.
///
/// `RoutingContext.sessionOpen` is forwarded faithfully (RT4b): follow-ups
/// without a wake word route locally only when the coordinator says the
/// session is open. `speculate` returns the prepared route for handoff to
/// `route(preparedRoute:)` (RT3). `unableToDecide` maps to `.ignore` — the
/// coordinator has no spoken-failure case for routing yet.
///
/// `RoutingContext.observationMetadata` is forwarded
/// faithfully (L-R5-2): the metadata of the same observation that produced
/// the snapshot/image classifies secure/hidden fields for decision-evidence
/// redaction. `nil` stays `nil` — never borrowed from another observation.
///
/// `RoutingContext.screenImageFrameInPoints` is forwarded
/// faithfully; when it is `nil` the single conversion point in
/// `DecisionBatchBuilder` refuses to click, falling back to the planner
/// (never a blind normalized click). The planner's `X,Y`, pixels of the same
/// image, are converted once, by `StreamingPlanParser` (`PlannerScreenImage`).
extension TurnRouterEngine: TurnRouter, EarlyRoundPlanning {
    /// Plans the next round of a multi-step request from the screen as it is now.
    ///
    /// The same request and the steps already done (in `context.history`) go to the planner with the new
    /// snapshot, so a compound request keeps going after each step that changes the screen. Without a text
    /// model, the rest of a compound request that had a local first step is answered with a plain reason
    /// instead of silence; after a failed step it is nil, and the coordinator says what failed.
    public func continuePlanner(
        transcript: Transcript,
        context: RoutingContext
    ) async throws -> AsyncThrowingStream<PlannedStep, Error>? {
        if generator == nil, let jevOnly {
            guard let snapshot = context.snapshot else { return nil }
            let steps = await jevOnly.nextSteps(
                transcript: transcript, snapshot: snapshot, metadata: context.observationMetadata,
                generation: context.snapshotGeneration, replanReason: context.replanReason, startsTurn: false,
                done: context.history.compactMap(\.redactedLine)
            )
            return Self.stream(of: steps)
        }
        guard let generator else {
            guard context.replanReason == nil else { return nil }
            let fast = fastPath.evaluate(
                transcript: transcript, sessionOpen: true, snapshot: context.snapshot,
                lastActionLine: nil
            )
            // Iteration 0 is the loop handing over what it could not finish without a model: say what is
            // missing, never that "the text model" answered nothing.
            if context.iteration == 0, fast.route != .planner || fast.actions.isEmpty {
                let searched = context.plannerNote?.contains(PlayByName.resultsNote) == true
                return Self.stream(of: [.control(.cannot(
                    searched ? SpokenMessages.openedButNeedsTextModel()
                        : SmallTalk.asksToTalk(transcript.text) ? SpokenMessages.talkNeedsTextModel() : SpokenMessages.needsTextModel()
                ))])
            }
            guard fast.route == .planner, let first = fast.actions.first else { return nil }
            return Self.stream(of: [.control(.cannot(
                SpokenMessages.restNeedsTextModel(firstStep: first, remainder: fast.remainder,
                                                  missingDecision: decisionProvider == nil ? missingDecision : nil)
            ))])
        }
        guard let snapshot = context.snapshot else { return nil }
        recordPlannerText(transcript)
        let request = await roundRequest(transcript: transcript, snapshot: snapshot, context: context, for: generator)
        let parser = planParser.answering(request, to: transcript.text, imageFrameInPoints: context.screenImageFrameInPoints)
        let ask = { @Sendable in guardedGeneration(generator, request, round: context.iteration, isInDoubt: context.isInDoubt) }
        return parser.parse(
            context.earlyRound?.take(for: request, on: snapshot, orElse: ask) ?? ask(),
            snapshot: snapshot, snapshotGeneration: context.snapshotGeneration ?? 0
        )
    }

    public func earlyRound(transcript: Transcript, context: RoutingContext) async -> EarlyPlannerRound? {
        guard let generator, let snapshot = context.snapshot else { return nil }
        let request = await roundRequest(transcript: transcript, snapshot: snapshot, context: context, for: generator)
        guard !Task.isCancelled else { return nil }
        return EarlyPlannerRound(
            request: request, snapshot: snapshot, answer: guardedGeneration(generator, request, round: context.iteration)
        )
    }

    private func roundRequest(
        transcript: Transcript, snapshot: AccessibilitySnapshot, context: RoutingContext, for generator: any GeneratorProvider
    ) async -> GenerationRequest {
        // A round with a note is one that went wrong: it always sees the picture.
        let picture = context.plannerNote == nil
            ? plannerScreenImage(context.screenImage, for: transcript, on: snapshot) : plannerScreenImage(context.screenImage)
        let image = await sendable(picture, context.pictureCheck)
        return plannerPromptBuilder.makeRequest(
            transcript: transcript, snapshot: snapshot, screenImage: image, actionHistory: context.history,
            note: context.plannerNote, hint: context.plannerHint, canTurnThinkingOff: generator.canTurnThinkingOff,
            citedApplications: cited(in: transcript, on: snapshot), earlier: context.earlier
        )
    }

    /// Speculates over a partial transcript; never executes anything.
    /// Returns the prepared payload for `route(preparedRoute:)`.
    ///
    /// Where the recognizer says the person paused (`Transcript.endsSegment`), a request the planner may answer whole
    /// from this screen is also drafted: the planner's own, and one the decision model gets first. The two then run
    /// side by side, and the draft is cancelled when the decision model closes the request. Without the mark nothing
    /// is paid for.
    public func speculate(transcript partial: Transcript, context: RoutingContext) async -> PreparedRoute? {
        // What may be for somebody else reaches the model once, whole.
        guard partial.goesOn != .perhaps else { return nil }
        // With the shortcut the person is asking the assistant: read as the final will be, so that a request the
        // grammar does not know is drafted instead of taken for someone else's conversation. "hum" and "ok" are still
        // nothing. Only the reading: nothing runs before the real final.
        let transcript = partial.isDeliberate ? Self.asFinal(partial) : partial
        let speculation = speculate(
            partial: transcript,
            snapshot: context.snapshot,
            screenImage: context.screenImage,
            context: RouterSessionContext(context),
            utteranceFraction: nil
        )
        let prepared: PreparedRoute? = if case let .probableRoute(route) = speculation { route } else { nil }
        guard plannerSpeculationEnabled, let generator else { return prepared }
        guard transcript.endsSegment else {
            await plannerSpeculation.hear(transcript.text, report: onSpeculation)
            return prepared
        }
        var obstacle = draftObstacle(speculation, transcript: transcript, context: context)
        // What this Mac tells by itself needs no paid draft either.
        if obstacle == nil, await clockAnswer(to: transcript) != nil { obstacle = .localRoute }
        if let obstacle {
            await plannerSpeculation.hold(for: obstacle, report: onSpeculation)
            return prepared
        }
        let check = plannerScreenImage(context.screenImage) != nil ? context.pictureCheck : nil
        await plannerSpeculation.update(
            text: transcript.text, speech: context.speech, report: onSpeculation,
            maySend: { await check?.maySend() ?? true }
        ) { [self] text in
            guard let snapshot = context.snapshot else { return nil }
            let request: GenerationRequest
            if case let .planner(ready)? = prepared?.payload {
                request = ready
            } else {
                // The decision model's words are drafted as the planner's own would be asked.
                request = plannerPromptBuilder.makeRequest(
                    transcript: transcript, snapshot: snapshot,
                    screenImage: plannerScreenImage(context.screenImage, for: transcript, on: snapshot),
                    actionHistory: context.history, canTurnThinkingOff: generator.canTurnThinkingOff,
                    citedApplications: cited(in: transcript, on: snapshot), earlier: context.earlier
                )
            }
            // A draft adopted by the turn is its first try: late, it earns the turn's one new try.
            let events = TextModelWait.guarding(
                generator.generate(request),
                limits: textModelWait.forAttempt(newTry: false),
                providerID: generator.id.rawValue,
                providerName: generator.displayName,
                round: Self.speculativeRound,
                report: onPlannerCall,
                clock: textModelWaitClock
            )
            return SpeculativePlannerStream(
                request: request,
                partialText: text,
                historyCount: context.history.count,
                events: events,
                parser: planParser.answering(request, to: text, imageFrameInPoints: context.screenImageFrameInPoints),
                snapshot: snapshot,
                snapshotGeneration: context.snapshotGeneration
            )
        }
        return prepared
    }

    private func clockAnswer(to transcript: Transcript) async -> String? {
        var clock = spokenClock
        if let format = shortTimeFormat() { clock.uses24Hour = { is24Hour(shortTimeFormat: format) } }
        return await clock.answer(transcript.text, locale: transcript.locale, wakeWords: Set(fastPath.config.wakeWordVariants))
    }

    private static func asFinal(_ partial: Transcript) -> Transcript {
        var transcript = partial
        transcript.isFinal = true
        return transcript
    }

    /// Ends the draft of the words being said, and its call, now: the person gave them up.
    public func cancelSpeculation() async {
        await plannerSpeculation.abandon(report: onSpeculation)
    }

    /// Why this partial is not worth a paid draft; nil when it is.
    private func draftObstacle(
        _ speculation: Speculation, transcript: Transcript, context: RoutingContext
    ) -> PlannerSpeculationEvent.Obstacle? {
        if Self.showsSecrets(context) { return .secureField }
        switch speculation {
        case .ignore, .addressed:
            return .noise
        case .pending:
            // A planner request waiting for the screen, or a screen command, which the grammar closes.
            let fast = evaluate(partial: transcript, context: context)
            return fast.route == .planner ? .noScreen : .localRoute
        case let .probableRoute(prepared):
            guard prepared.route == .planner || prepared.route == .decision else { return .localRoute }
            // A named thing to play needs no model, so no call is started while the name is still being said. One that is only
            // looked for in view may still need it.
            if let play = PlayByName.read(transcript, front: context.snapshot?.app, windowTitle: context.snapshot?.windowTitle),
               play.page != nil || play.isPointed { return .localRoute }
            guard let snapshot = context.snapshot else { return .noScreen }
            // A compound request ("abre o Notas e …") first runs its local step and plans the rest from the screen
            // it leaves; an ordinal or a page's own search closes on the screen; a plain web search with nothing
            // readable in front opens in the browser. A draft of any of them would be paid for and thrown away.
            guard transcript.mentionedApplications.isEmpty,
                  evaluate(partial: transcript, context: context).actions.isEmpty,
                  localScreenSteps(transcript, on: snapshot, generation: context.snapshotGeneration, earlier: context.earlier) == nil,
                  windowSteps(transcript, on: snapshot) == nil, itemDeletionStep(transcript, on: snapshot, generation: nil) == nil,
                  !typesIntoAField(transcript, evaluate(partial: transcript, context: context), on: snapshot),
                  !snapshot.elements.isEmpty || SearchSites.webSearchPage(forUtterance: transcript.text) == nil else {
                return .localRoute
            }
            return nil
        }
    }

    private func evaluate(partial: Transcript, context: RoutingContext) -> FastPathDecision {
        fastPath.evaluate(
            transcript: partial, sessionOpen: context.sessionOpen,
            snapshot: context.snapshot, lastActionLine: context.history.last?.redactedLine
        )
    }

    /// A password manager in front or the focus in a secure field: nothing of that screen is sent before the person
    /// finished asking.
    static func showsSecrets(_ context: RoutingContext) -> Bool {
        if SurfaceClassifier.isPasswordManagerSurface(app: context.observationMetadata?.focusedApp)
            || SurfaceClassifier.isPasswordManagerSurface(app: context.snapshot?.app) {
            return true
        }
        if context.observationMetadata?.focusedElementIsSecure == true { return true }
        guard let snapshot = context.snapshot, let focus = snapshot.focusedElement else { return false }
        return ObservationValuePolicy.classify(snapshot).secureElementIDs.contains(focus)
            || SurfaceClassifier.isSecureTextField(snapshot.elements.first { $0.id == focus })
    }

    /// Routes a final transcript through the full local → decision → planner
    /// pipeline and maps the result onto the loop's `TurnRoute`.
    public func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        try await route(transcript: transcript, context: context, preparedRoute: nil)
    }

    /// Same pipeline, reusing the speculation payload only on exact
    /// normalized-transcript equality (RT3b).
    public func route(
        transcript: Transcript,
        context: RoutingContext,
        preparedRoute: PreparedRoute?
    ) async throws -> TurnRoute {
        let decision = try await route(
            transcript: transcript,
            snapshot: context.snapshot,
            screenImage: context.screenImage,
            screenImageFrameInPoints: context.screenImageFrameInPoints,
            context: RouterSessionContext(context),
            speculated: preparedRoute
        )
        switch decision {
        case let .steps(steps, _, .local):
            return .local(steps: steps)
        case let .steps(steps, _, .decision):
            return .decision(steps: steps)
        case let .steps(steps, _, .planner), let .steps(steps, _, .ignore):
            // A planner/ignore verdict never yields finished steps; keep the
            // steps executable rather than dropping them.
            return steps.isEmpty ? .ignore : .local(steps: steps)
        case let .planned(stream, _):
            return .planner(stream: stream)
        case .ignored, .unableToDecide:
            return .ignore
        case let .continuous(request, _):
            return .continuous(request)
        }
    }
}

// MARK: - Screen commands

/// How one screen command closed, for the log: the intent's kind, the way it closed, counts and time. Never the
/// utterance or a screen text.
public struct ScreenIntentReport: Hashable, Sendable {
    public enum Outcome: String, Sendable {
        /// The player's own button, pressed through the executor.
        case button
        /// A menu item pressed by title.
        case menu
        /// The menu step pressed something whose answer was unclear: no fallback key after it.
        case menuUnconfirmed
        /// The fallback key (Control-Command-F, Escape, the media key).
        case key
        /// A seek click on the progress slider.
        case slider
        /// The screen already showed the asked state.
        case alreadyDone
        /// The only button for it charges, so it was not pressed.
        case charges
        /// Asked the person which one, among this many that fit as well.
        case which
        /// Handed to the decision model, with this many candidate controls.
        case decision
        /// Handed to the planner: nothing on the screen settles it (no tab, or two tabs, answer to the name).
        case planner
        /// Settled with the app's own tab search, with this many rows answering to the name.
        case tabSearch
        /// None of these is what was meant, or it has no such control: left to the ways that come after.
        case left
    }

    public var kind: String
    public var outcome: Outcome
    public var candidates: Int
    public var duration: Duration
    /// Which of them and by what, or why none: numbers and fixed words, never the screen's.
    public var detail: String? = nil

    public var logLine: String {
        let ms = Int((Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15).rounded())
        return "screen intent kind=\(kind) outcome=\(outcome.rawValue) candidates=\(candidates) ms=\(ms)" + (detail.map { " \($0)" } ?? "")
    }

    static func kind(of intent: ScreenIntent) -> String {
        switch intent {
        case let .fullScreen(enter): enter ? "fullScreen" : "exitFullScreen"
        case let .captions(on): on ? "captionsOn" : "captionsOff"
        case let .media(command): "media.\(command.rawValue)"
        case .seek, .seekTo: "seek"
        case .volume: "volume"
        case .mute: "mute"
        case .skip: "skip"
        case .scrollContinuously: "scrollContinuously"
        case .leaveMedia: "leaveMedia"
        case .tab: "tab"
        case .closeTab: "closeTab"
        case .close: "close"
        case .item: "item"
        }
    }
}

extension TurnRouterEngine {
    /// Closes a screen command on the screen in front (`ScreenIntentResolver`): the player's button or the seek
    /// click as ordinary steps behind the safety gate, the menu item through `menuCommand`, the fallback key, or the
    /// decision model when two controls fit alike. Nil when the intent is not a one-shot screen command
    /// (continuous scrolling has its own runner).
    func screenIntentDecision(
        _ said: ScreenIntent,
        transcript: Transcript,
        snapshot: AccessibilitySnapshot?,
        screenImage: ImagePayload?,
        screenImageFrameInPoints: Rect?,
        context: RouterSessionContext,
        metrics initial: RoutingMetrics = RoutingMetrics(),
        started: ContinuousClock.Instant = ContinuousClock.now
    ) async throws -> RouteDecision? {
        let clock = ContinuousClock()
        var metrics = initial
        let intent = ScreenIntentResolver.asked(said, by: transcript, on: snapshot, audioPlaying: context.audioPlaying)
        let kind = ScreenIntentReport.kind(of: intent)
        func report(_ outcome: ScreenIntentReport.Outcome, candidates: Int = 0) {
            onScreenIntent?(ScreenIntentReport(kind: kind, outcome: outcome, candidates: candidates,
                                               duration: started.duration(to: clock.now)))
        }
        func steps(_ actions: [Action]) -> RouteDecision {
            let steps = actions.map { action in
                var step = ActionStep(
                    id: UUID(), action: action,
                    rationale: Self.tabRationale(of: action, for: intent)
                        ?? (actions.count == 1
                            ? ScreenIntentResolver.seekRationale(for: intent, on: snapshot, from: context.mediaPosition) : nil),
                    origin: .fastPath,
                    provenance: Self.provenance(for: action, snapshot: snapshot, snapshotGeneration: context.snapshotGeneration))
                step.movesThePlayer = ScreenIntentResolver.movesThePlayer(action, for: intent, on: snapshot)
                return step
            }
            metrics.totalDuration = started.duration(to: clock.now)
            return .steps(steps, metrics: metrics, route: .local)
        }

        if let searched = try await tabSearchDecision(intent, transcript: transcript, snapshot: snapshot,
                                                      context: context, metrics: initial, started: started) {
            return searched
        }

        let system: HostSystem = plannerPromptBuilder.configuration.isWindows ? .windows : .mac
        switch ScreenIntentResolver(on: system).resolve(intent, on: snapshot, audioPlaying: context.audioPlaying,
                                              namesWhatIsHeard: FastPathEngine().namesWhatIsHeard(transcript),
                                              namesWhatIsSeen: FastPathEngine().namesWhatIsSeen(transcript),
                                              namesTheMedia: FastPathEngine().namesTheMedia(transcript),
                                              mediaPosition: context.mediaPosition) {
        case .notScreenResolvable:
            return nil
        case let .actions(actions):
            let pressesAButton = actions.contains { if case .performElementAction = $0 { true } else { false } }
            let clicks = actions.contains { if case .click = $0 { true } else { false } }
            report(clicks ? .slider : pressesAButton ? .button : .key)
            return steps(actions)
        case .alreadyDone:
            report(.alreadyDone)
            // Answered, not left to look like a failure or like a request nobody understood.
            metrics.totalDuration = started.duration(to: clock.now)
            let said = PlannerAnswer(
                text: intent == .media(.play) ? SpokenMessages.alreadyPlaying() : SpokenMessages.alreadySo(), readsScreen: false)
            return .planned(Self.stream(of: [.control(.answer(said))]), metrics: metrics)
        case .noCaptions:
            report(.alreadyDone)
            metrics.totalDuration = started.duration(to: clock.now)
            let said = PlannerAnswer(text: SpokenMessages.noCaptions(), readsScreen: false)
            return .planned(Self.stream(of: [.control(.answer(said))]), metrics: metrics)
        case let .menu(titles, fallback):
            if let menuCommand, let app = snapshot?.app {
                switch await menuCommand.pressMenuItem(titledAnyOf: titles, in: app, timeout: menuCommandTimeout) {
                case .pressed:
                    report(.menu)
                    return steps([])
                case .unconfirmed:
                    // It may have happened: a fallback key could undo it (Control-Command-F toggles).
                    report(.menuUnconfirmed)
                    return steps([])
                case .notPressed:
                    break
                }
            }
            report(.key)
            return steps(fallback)
        case .needsPlanner:
            report(.planner)
            return try await plannerDecision(
                transcript: transcript, snapshot: snapshot, screenImage: screenImage,
                screenImageFrameInPoints: screenImageFrameInPoints ?? context.screenImageFrameInPoints,
                context: context, prefetched: nil, draft: nil,
                metrics: &metrics, started: started, clock: clock
            )
        case let .needsDecision(candidates):
            report(.decision, candidates: candidates.count)
            let decided = try await decisionDecision(
                transcript: transcript, snapshot: snapshot, screenImage: screenImage,
                screenImageFrameInPoints: screenImageFrameInPoints ?? context.screenImageFrameInPoints,
                fastPathReason: .multipleMatches, context: context, prefetched: nil,
                metrics: &metrics, started: started, clock: clock
            )
            guard case let .seek(fraction) = intent, case let .steps(chosen, decidedMetrics, route) = decided else {
                return decided
            }
            return .steps(Self.seekSteps(chosen, fraction: fraction, snapshot: snapshot),
                          metrics: decidedMetrics, route: route)
        }
    }

    /// Marks the steps that change tab, and the close that waits for the tab asked for to be in front.
    static func tabRationale(of action: Action, for intent: ScreenIntent) -> String? {
        switch intent {
        case .tab:
            if case .openURL = action { return nil }
            return TabCommands.switchRationale
        case .closeTab:
            if case .press = action { return TabCommands.closeRationale }
            return TabCommands.switchRationale
        default:
            return nil
        }
    }

    /// The decision model points at the control; the fraction stays the person's. A single click the model put on
    /// a horizontal slider becomes the click at the asked fraction of that slider. Anything else is left as the
    /// model chose it.
    static func seekSteps(_ steps: [ActionStep], fraction: Double, snapshot: AccessibilitySnapshot?) -> [ActionStep] {
        guard steps.count == 1, case let .click(target, .left, 1) = steps[0].action,
              let snapshot else { return steps }
        let sliders = snapshot.elements.filter { $0.role == .slider && $0.frame != nil }
        let slider: ScreenElement?
        switch target {
        case let .element(id):
            slider = sliders.first { $0.id == id }
        case let .point(point):
            let containing = sliders.filter { element in
                guard let frame = element.frame else { return false }
                return point.x >= frame.minX && point.x <= frame.maxX && point.y >= frame.minY && point.y <= frame.maxY
            }
            slider = containing.count == 1 ? containing[0] : nil
        case .focused:
            slider = nil
        }
        guard let slider, let click = ScreenIntentResolver.seekClick(on: slider, fraction: fraction) else { return steps }
        var step = steps[0]
        step.action = click
        return [step]
    }
}
