import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

// Detailed observation lives in the observation layer's `DetailedObserver` protocol
// (Runtime/Observation/ObservationMetadata.swift); the coordinator consumes that
// type-erased surface and never branches on the concrete `ScreenObserver`.

/// The snapshot and optional image returned by an `Observer`.
public struct ObservationUpdate: Sendable {
    public var snapshot: AccessibilitySnapshot
    public var image: ImagePayload?
    public var changeRatio: Double?
    /// Indicates that element references from the previous snapshot should no longer be trusted.
    public var elementsInvalidated: Bool
    /// Observation generation, when the observer provides one. Zero or nil means no reliable generation.
    public var generation: UInt64?
    /// Raw ownership/security/provenance facts collected with the snapshot. Optional so older
    /// observer implementations remain valid; detailed observers fill it without any concrete-type cast.
    public var metadata: ObservationMetadata?
    /// Frame, in global display points, covered by `image` — same convention as Core
    /// `ScreenFrame.frameInPoints`. `nil` when the image geometry is unknown; the coordinator
    /// must never pair an image with another frame's geometry.
    public var imageFrameInPoints: Rect?

    public init(
        snapshot: AccessibilitySnapshot,
        image: ImagePayload? = nil,
        changeRatio: Double? = nil,
        elementsInvalidated: Bool = false,
        generation: UInt64? = nil,
        metadata: ObservationMetadata? = nil,
        imageFrameInPoints: Rect? = nil
    ) {
        self.snapshot = snapshot
        self.image = image
        self.changeRatio = changeRatio
        self.elementsInvalidated = elementsInvalidated
        self.generation = generation
        self.metadata = metadata
        self.imageFrameInPoints = imageFrameInPoints
    }
}

/// Observes the current UI state before and after actions.
///
/// the observation layer's observation layer (`Runtime/Observation/`) conforms to this port.
public protocol Observer: Sendable {
    /// Warms up accessibility reading and active screen capture when listening starts.
    func beginActiveObservation() async
    /// The same, and whether to read the screen ahead: not when the request's own words say a light reading is enough,
    /// which the whole one would only hold up.
    func beginActiveObservation(readingAhead: Bool) async
    /// Relaxes observation back to idle mode when a turn ends.
    func endActiveObservation() async
    /// Captures the current accessibility snapshot and optional screen frame.
    func currentObservation() async throws -> ObservationUpdate
    /// Asked right before an action that stays on its screen, so the next re-observation also counts what changed
    /// while it ran.
    func listenBeforeAction() async
    /// Re-observes the screen after executing an action.
    func reobserve(after action: Action) async throws -> ObservationUpdate
    /// The same; without the picture when nothing says a model will look at this screen.
    func reobserve(after action: Action, picture: Bool) async throws -> ObservationUpdate
    /// The screen as it is this instant, with no wait for it to settle: for watching something arrive.
    func readNow() async throws -> ObservationUpdate
    /// Before a step that needs no element of the screen: a cheap check, repeated, that `app` is in front with a
    /// window and, to type, that a text field that is not a password has the focus. No tree is read. Nil when the
    /// observer cannot tell, and the screen is re-observed as usual.
    func readiness(of app: AppRef, forTyping: Bool) async -> StepReadiness?
    /// How the screen is right before the last action of a request. Nil when the observer cannot tell.
    func watchBeforeAction(on target: ElementID?) async -> ScreenWatch?
    /// Waits for the first sign that something changed since then, at most the usual ceiling. Nil when nothing did.
    func firstChange(since watch: ScreenWatch) async -> ScreenChangeSign?
    /// A way to ask later whether `fields` hold something else than now, and whether the window has another `title` when that matters.
    /// Only they are asked, each in the time one field has, whatever is read meanwhile; what does not answer says nothing. Nil when the
    /// observer cannot tell.
    func watchFields(_ fields: [ScreenElement], title: Bool) async -> (@Sendable () async -> Bool)?
    /// The application in front, its window and the focus, read once and without the tree. Nil for whatever a decision
    /// may hang on (a system dialog, a password field in focus, no window): the screen is then read in full.
    func glance() async -> ObservationUpdate?
    /// Whether `tab`, of the last whole reading, is still the selected one, whatever its title says by now: only it is asked. Nil when
    /// the observer cannot tell.
    func isStillSelected(_ tab: ScreenElement) async -> Bool?
    /// The window in front and only the controls of the page it shows, with no picture (`ScreenNeed.controls`). Nil when
    /// the observer has none, or has the whole screen at hand: that one is then used.
    func controls() async -> ObservationUpdate?
    /// `controls`, read now whatever is at hand: something the screen read before does not show was just brought up.
    func controlsNow() async -> ObservationUpdate?
    /// The application in front and where its window is, as the system knows them, with nothing asked of the application:
    /// for when it does not answer `glance` in time. Nil when the observer cannot tell.
    func frontNow() async -> ObservationUpdate?
    /// The whole screen with no picture (`ScreenNeed.tree`). Nil when the observer has none, or has the screen at hand.
    func tree() async -> ObservationUpdate?
    /// Reads the screen again while the person is still saying a request, so that the request finds it read. False when it
    /// had just been read, or is being read. An observer that keeps no reading does nothing.
    func readWhileSpeaking() async -> Bool
    /// Asked right before the picture of `update` leaves the Mac: false when another application came to the front
    /// or the focus went into a secure field since. The tree is sent either way, only without the picture.
    func mayStillSendPicture(of update: ObservationUpdate) async -> Bool
}

public enum StepReadiness: Sendable {
    /// What the gate judges the next step against: the application, its window and the focused element, no values.
    case ready(ObservationUpdate)
    /// Not by the usual ceiling: the screen is read as it is.
    case notReady
}

public extension Observer {
    func readiness(of app: AppRef, forTyping: Bool) async -> StepReadiness? { nil }
    func watchBeforeAction(on target: ElementID?) async -> ScreenWatch? { nil }
    func firstChange(since watch: ScreenWatch) async -> ScreenChangeSign? { nil }
    func watchFields(_ fields: [ScreenElement], title: Bool) async -> (@Sendable () async -> Bool)? { nil }
    func glance() async -> ObservationUpdate? { nil }
    func isStillSelected(_ tab: ScreenElement) async -> Bool? { nil }
    func controls() async -> ObservationUpdate? { nil }
    func controlsNow() async -> ObservationUpdate? { nil }
    func frontNow() async -> ObservationUpdate? { nil }
    func reobserve(after action: Action, picture: Bool) async throws -> ObservationUpdate { try await reobserve(after: action) }
    func tree() async -> ObservationUpdate? { nil }
    func beginActiveObservation(readingAhead: Bool) async { await beginActiveObservation() }
    func readWhileSpeaking() async -> Bool { false }
    func readNow() async throws -> ObservationUpdate { try await reobserve(after: .wait(milliseconds: 0)) }
    func beginActiveObservation() async {}
    func listenBeforeAction() async {}
    func endActiveObservation() async {}
    /// Default for observers that take no picture of the real screen.
    func mayStillSendPicture(of update: ObservationUpdate) async -> Bool { true }
}

/// The question a picture of the screen carries with it to the point where it is sent (`Observer.mayStillSendPicture`).
/// Two are equal when they are about the same routing of the same reading.
public struct ScreenPictureCheck: Hashable, Sendable {
    private let id = UUID()
    private let ask: @Sendable () async -> Bool

    public init(_ ask: @escaping @Sendable () async -> Bool) { self.ask = ask }

    public func maySend() async -> Bool { await ask() }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Context passed to `TurnRouter` when speculating, routing, or continuing a planner loop.
public struct RoutingContext: Sendable {
    public var snapshot: AccessibilitySnapshot?
    public var screenImage: ImagePayload?
    public var history: [JournalEntry]
    /// Zero-based planner iteration index for this turn.
    public var iteration: Int
    public var remainingSteps: Int
    public var remainingTime: Duration
    public var isConfirmationPending: Bool
    /// Whether the follow-up session is open from the coordinator's point of view.
    public var sessionOpen: Bool
    /// Generation of `snapshot`, when the observer provides generations.
    public var snapshotGeneration: UInt64?
    /// Short description of the validation/execution failure that triggered a replanning iteration.
    public var replanReason: String?
    /// Frame, in global display points, covered by `screenImage` — same convention as Core
    /// `ScreenFrame.frameInPoints` (the coordinator copies it from the observation that
    /// produced `screenImage`). `nil` when unknown.
    public var screenImageFrameInPoints: Rect?
    /// Raw observation metadata of the SAME observation that produced `snapshot`/`screenImage`
    /// (item C, rodada 5, requested by the router): secure/hidden element ids the decision batch
    /// builder uses to omit placeholder/help text. `nil` when unknown -- never borrowed from
    /// another observation.
    public var observationMetadata: ObservationMetadata?
    /// What the loop tells the text model about its previous answer in this round (an unreadable step, and the
    /// steps after it the loop kept). Written by the loop from the parser's own words, never from screen or
    /// request text; nil on every ordinary round.
    public var plannerNote: String? = nil
    /// What the loop knows of this request and the list does not say, told beside `plannerNote`. Nothing went wrong, so it makes
    /// the model neither think nor see the picture.
    public var plannerHint: String? = nil
    /// The line of the last request of an earlier turn, only while `RecentRequest.window` has not passed since it ran:
    /// "mais", "de novo" then do it again. Nil otherwise, and on every round after the first.
    public var recentRequestLine: String? = nil
    /// Where the media is, in seconds, when that is better known than by the bar in `snapshot` (`RecentRequest`).
    public var mediaPosition: Int? = nil
    /// Where the mouse is, in global points, read only for a request about "esse" item of the screen; nil otherwise.
    public var pointer: Point? = nil
    /// Whether another process is sending sound out, read for a play or pause only; nil when not asked or unknown.
    public var audioPlaying: Bool? = nil
    /// The speech a partial belongs to, however many requests are said in it: paid drafts are counted by it. Nil when
    /// nobody says; each final then ends one.
    public var speech: UUID? = nil
    /// What was said and answered right before this request, oldest first (`RecentConversation`): for the text model to know
    /// what "e quantos habitantes tem?" is about. Never read by the grammar, the safety gate or the confirmation rules.
    var earlier: [RecentConversation.Exchange] = []
    /// The item the person chose when asked which (`ItemQuestion`), as it was when it was asked. Nil in every other request.
    var chosenItem: ItemButtonFinder.Item? = nil
    /// This request made an item, and what is dictated goes in it: whether it is there is for the loop to say.
    var writesInAnItem = false
    /// How its list calls the line that "esse arquivo" is about, when `snapshot` hides that. For the grammar alone, never for a model.
    var chosenName: String? = nil
    /// The list was asked for that name already: without one, the request is for the model.
    var isChosenNameAsked = false
    /// Asked before `screenImage` is sent anywhere; nil when there is nothing to ask.
    public var pictureCheck: ScreenPictureCheck? = nil
    /// Nobody knows yet whom the words are for, and the model is asked again: its answer has no longer to come than the first one had.
    var isInDoubt = false
    /// The answer already asked for on the screen right after the last action (`EarlyRoundPlanning`).
    public var earlyRound: EarlyPlannerRound? = nil

    public init(
        snapshot: AccessibilitySnapshot? = nil,
        screenImage: ImagePayload? = nil,
        history: [JournalEntry] = [],
        iteration: Int = 0,
        remainingSteps: Int = 12,
        remainingTime: Duration = .seconds(90),
        isConfirmationPending: Bool = false,
        sessionOpen: Bool = false,
        snapshotGeneration: UInt64? = nil,
        replanReason: String? = nil,
        screenImageFrameInPoints: Rect? = nil,
        observationMetadata: ObservationMetadata? = nil
    ) {
        self.snapshot = snapshot
        self.screenImage = screenImage
        self.history = history
        self.iteration = iteration
        self.remainingSteps = remainingSteps
        self.remainingTime = remainingTime
        self.isConfirmationPending = isConfirmationPending
        self.sessionOpen = sessionOpen
        self.snapshotGeneration = snapshotGeneration
        self.replanReason = replanReason
        self.screenImageFrameInPoints = screenImageFrameInPoints
        self.observationMetadata = observationMetadata
    }
}

/// Routing result produced for a finalized user transcript.
public enum TurnRoute: Sendable {
    /// Local FastPath route with deterministic steps and an optional short spoken reply.
    case local(steps: [ActionStep], spokenReply: String? = nil)
    /// Single-batch decision route (e.g., Jev) with resolved steps and an optional spoken reply.
    case decision(steps: [ActionStep], spokenReply: String? = nil)
    /// Streaming planner route emitting validated `PlannedStep` items as lines complete.
    case planner(stream: AsyncThrowingStream<PlannedStep, Error>)
    /// Utterance was not addressed to the agent or requires no action.
    case ignore
    /// One step repeated until the person stops it ("continua rolando pra baixo até eu falar pare"): run by
    /// `ContinuousActionRunner`, each step through the same gate and executor as any other.
    case continuous(ContinuousActionRequest)
}

/// Routes transcripts to local FastPath, decision batch, streaming planner, or ignore.
///
/// The router (`Runtime/Routing/`) conforms to this port.
public protocol TurnRouter: Sendable {
    /// Called when listening begins so decision/generator connections can warm up.
    func warmUp() async
    /// Speculates over a volatile (partial) transcript. Must never execute actions.
    /// Returns the prepared payload to be handed back to `route` for the same final turn.
    func speculate(transcript: Transcript, context: RoutingContext) async -> PreparedRoute?
    /// The person gave up the words being said: ends whatever was started for them, network calls included, now.
    func cancelSpeculation() async
    /// Decides the route for a final transcript and produces steps or a planner stream.
    ///
    /// This legacy overload remains the source-compatible requirement during the RT3/RT4
    /// transition; new implementations should implement the overload carrying `preparedRoute`.
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute
    /// Decides the final route, reusing the speculation payload only when it still applies.
    func route(
        transcript: Transcript,
        context: RoutingContext,
        preparedRoute: PreparedRoute?
    ) async throws -> TurnRoute
    /// Starts a subsequent planner iteration with a refreshed snapshot and journal history.
    ///
    /// Returns `nil` when the router does not support multi-iteration replanning.
    func continuePlanner(
        transcript: Transcript,
        context: RoutingContext
    ) async throws -> AsyncThrowingStream<PlannedStep, Error>?
}

public extension TurnRouter {
    func warmUp() async {}
    func speculate(transcript: Transcript, context: RoutingContext) async -> PreparedRoute? {
        _ = transcript
        _ = context
        return nil
    }
    func cancelSpeculation() async {}
    func route(
        transcript: Transcript,
        context: RoutingContext,
        preparedRoute: PreparedRoute?
    ) async throws -> TurnRoute {
        _ = preparedRoute
        return try await route(transcript: transcript, context: context)
    }
    func continuePlanner(
        transcript: Transcript,
        context: RoutingContext
    ) async throws -> AsyncThrowingStream<PlannedStep, Error>? {
        _ = transcript
        _ = context
        return nil
    }
}

// Step provenance lives in Core as `ActionStep.provenance: StepProvenance?`.
// The loop reads `step.provenance` directly; element-referencing steps with nil provenance
// are rejected fail-closed by the coordinator.

/// Context passed to `StepGate` immediately before evaluating one step.
///
/// The context deliberately carries raw observation facts plus optional hints. Semantic
/// safety classification (own UI, shell surface, secure field, security dialog and similar)
/// is derived inside the safety adapter so upstream wiring cannot silently drop a boolean.
public struct StepGateContext: Sendable {
    public var snapshot: AccessibilitySnapshot?
    public var focusedApp: AppRef?
    public var elementOwner: AppRef?
    public var focusedElement: ObservedFocusedElement?
    public var elementOwners: [ElementID: AppRef]
    public var secureElementIDs: Set<ElementID>
    public var focusedElementIsSecure: Bool
    public var ownVersaillesElementIDs: Set<ElementID>
    public var containsScreenReadText: Bool
    public var screenTextSource: ExternalContentSource?
    /// Whether text/image read from the screen entered the planner prompt for this iteration.
    public var screenTextInPrompt: Bool
    public var now: Date

    public var injectionProbability: Double?
    public var clipboard: ClipboardAssessment?

    public var resolvedElement: ScreenElement?
    /// Raw-tree hit facts for `.point` click/drag endpoints (item A, rodada 5), gathered
    /// before gate evaluation. Default `false` when no hit surface produced a hit; they only
    /// ever add conservative facts (secure / own-UI), never relax the gate.
    public var pointHitIsSecure: Bool
    public var pointHitIsOwnVersaillesUI: Bool
    public var url: URL?
    public var effectiveInput: EffectiveInputState?
    public var sensitiveFlows: Set<SensitiveFlow>
    public var expectedConfirmationTerms: [String]
    public var stepProvenance: StepProvenance?
    public var resolvedApplicationBundleID: String?
    /// Catalog display name of the application `.openApplication` resolves to, or nil.
    public var resolvedApplicationDisplayName: String?
    /// True when the application named by `.openApplication` appears in the person's own request.
    public var applicationNameFromUserRequest: Bool
    /// The person's own words for this turn (never screen text). The safety gate applies the confirmation
    /// preferences of Ajustes to a planner step only when these words ask for that kind of action.
    public var userRequestText: String?
    /// The turn those words belong to: one request releases one action of its kind (`RequestLedger`). Without it
    /// nothing is counted.
    public var turnID: UUID?
    /// Who may have said those words: the person, or possibly a video (`Transcript.speaker(soundPlaying:)`).
    public var speaker: RequestSpeaker
    /// The enrichment's web-page signal (`StepGateContextEnrichment.isWebPage`).
    public var isWebPage: Bool
    /// The application in front is the one this request opened (`SessionCoordinator`, never the model).
    public var frontApplicationWasOpenedByThisRequest = false
    /// The last Cmd+C of this request was there (`SessionCoordinator`, never the model).
    public var frontApplicationWasCopiedFromByThisRequest = false
    /// A password manager or a terminal was in front in the last minute (`TargetContext.followsSensitiveApplication`).
    public var followsSensitiveApplication = false
    /// The address of the link the step presses, read just now (`StepGateContextEnrichment.linkAddress`).
    public var linkAddress: URL?
    /// `StepGateContextEnrichment.again`.
    public var again: StepReread?
    /// Legacy surface hints (default `false`). The coordinator never sets them; the official
    /// `SafetyStepGate` ORs them conservatively with its own raw-fact derivation. Kept so the
    /// official gate compiles against this port until Runtime/Safety drops the legacy path.
    public var isSecureTextField: Bool
    public var isSystemSecurityDialog: Bool
    public var isOwnConfirmationUI: Bool
    public var isShellSurface: Bool
    public var isSystemSettingsSurface: Bool
    public var isPasswordManagerSurface: Bool

    public init(
        snapshot: AccessibilitySnapshot? = nil,
        focusedApp: AppRef? = nil,
        elementOwner: AppRef? = nil,
        focusedElement: ObservedFocusedElement? = nil,
        elementOwners: [ElementID: AppRef] = [:],
        secureElementIDs: Set<ElementID> = [],
        focusedElementIsSecure: Bool = false,
        ownVersaillesElementIDs: Set<ElementID> = [],
        containsScreenReadText: Bool = false,
        screenTextSource: ExternalContentSource? = nil,
        screenTextInPrompt: Bool = false,
        isSecureTextField: Bool = false,
        isSystemSecurityDialog: Bool = false,
        isOwnConfirmationUI: Bool = false,
        isShellSurface: Bool = false,
        isSystemSettingsSurface: Bool = false,
        isPasswordManagerSurface: Bool = false,
        now: Date = Date(),
        injectionProbability: Double? = nil,
        clipboard: ClipboardAssessment? = nil,
        resolvedElement: ScreenElement? = nil,
        pointHitIsSecure: Bool = false,
        pointHitIsOwnVersaillesUI: Bool = false,
        url: URL? = nil,
        effectiveInput: EffectiveInputState? = nil,
        sensitiveFlows: Set<SensitiveFlow> = [],
        expectedConfirmationTerms: [String] = [],
        stepProvenance: StepProvenance? = nil,
        resolvedApplicationBundleID: String? = nil,
        resolvedApplicationDisplayName: String? = nil,
        applicationNameFromUserRequest: Bool = false,
        userRequestText: String? = nil,
        turnID: UUID? = nil,
        speaker: RequestSpeaker = .person,
        isWebPage: Bool = false
    ) {
        self.speaker = speaker
        self.isWebPage = isWebPage
        self.userRequestText = userRequestText
        self.turnID = turnID
        self.snapshot = snapshot
        self.focusedApp = focusedApp
        self.elementOwner = elementOwner
        self.focusedElement = focusedElement
        self.elementOwners = elementOwners
        self.secureElementIDs = secureElementIDs
        self.focusedElementIsSecure = focusedElementIsSecure
        self.ownVersaillesElementIDs = ownVersaillesElementIDs
        self.containsScreenReadText = containsScreenReadText
        self.screenTextSource = screenTextSource
        self.screenTextInPrompt = screenTextInPrompt
        self.now = now
        self.injectionProbability = injectionProbability
        self.clipboard = clipboard
        self.resolvedElement = resolvedElement
        self.pointHitIsSecure = pointHitIsSecure
        self.pointHitIsOwnVersaillesUI = pointHitIsOwnVersaillesUI
        self.url = url
        self.effectiveInput = effectiveInput
        self.sensitiveFlows = sensitiveFlows
        self.expectedConfirmationTerms = expectedConfirmationTerms
        self.stepProvenance = stepProvenance
        self.resolvedApplicationBundleID = resolvedApplicationBundleID
        self.resolvedApplicationDisplayName = resolvedApplicationDisplayName
        self.applicationNameFromUserRequest = applicationNameFromUserRequest
        self.isSecureTextField = isSecureTextField
        self.isSystemSecurityDialog = isSystemSecurityDialog
        self.isOwnConfirmationUI = isOwnConfirmationUI
        self.isShellSurface = isShellSurface
        self.isSystemSettingsSurface = isSystemSettingsSurface
        self.isPasswordManagerSurface = isPasswordManagerSurface
    }
}

/// Session-safety facts that do not belong to the observer (clipboard, injection score,
/// effective input and sensitive-flow assessment). Composition may provide them here; absent
/// values must remain conservative in the gate, never permissive.
public struct StepGateContextEnrichment: Sendable {
    public var injectionProbability: Double?
    public var clipboard: ClipboardAssessment?
    public var effectiveInput: EffectiveInputState?
    public var sensitiveFlows: Set<SensitiveFlow>
    /// Those of `sensitiveFlows` that only a word in the name of the page suggests: the gate asks for them like for any
    /// other, and nothing said before is forgotten because of them.
    public var hintedFlows: Set<SensitiveFlow> = []
    /// Those of `sensitiveFlows` whose word is surely only of a headline: a post, the news, a product, and nothing on the page that pays.
    /// Words that may be for somebody else go to a model there, and on no other page about money. Whatever is in doubt is not here.
    public var headlineFlows: Set<SensitiveFlow> = []
    /// The window itself, a page or not, has a button that pays, a card, a balance, a bid or a bet (`MoneyOnScreen`), whatever its name. Words
    /// that may be for somebody else stay on this Mac. The gate asks nothing because of it, and nothing is forgotten. Only looked for when
    /// the window alone is asked about, and not under each step.
    public var showsMoney = false
    public var expectedConfirmationTerms: [String]
    public var url: URL?
    /// True when the front app is a web page (a browser, or an app showing an `AXWebArea`), even when its
    /// address could not be read. The gate then treats fields as connected.
    public var isWebPage: Bool
    /// The address of the link the step presses, when its name says that it publishes (`PageLink`). Nil when it has none or
    /// it could not be read: the click is then judged by the name.
    public var linkAddress: URL?
    /// What the reading of the screen does not say of this step, asked of the application.
    public var again: StepReread?

    public init(
        injectionProbability: Double? = nil,
        clipboard: ClipboardAssessment? = nil,
        effectiveInput: EffectiveInputState? = nil,
        sensitiveFlows: Set<SensitiveFlow> = [],
        expectedConfirmationTerms: [String] = [],
        url: URL? = nil,
        isWebPage: Bool = false
    ) {
        self.isWebPage = isWebPage
        self.injectionProbability = injectionProbability
        self.clipboard = clipboard
        self.effectiveInput = effectiveInput
        self.sensitiveFlows = sensitiveFlows
        self.expectedConfirmationTerms = expectedConfirmationTerms
        self.url = url
    }
}

/// Supplies session-scoped safety facts immediately before gate evaluation.
public protocol StepGateContextEnrichmentProvider: Sendable {
    func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment
}

/// Outcome of evaluating a single action step against the safety policy.
public enum StepGateDecision: Hashable, Sendable {
    /// Proceed directly to execution.
    case allow
    /// Pause in `awaitingConfirmation` until the user approves, denies, or the request expires.
    case confirm(
        request: ConfirmationRequest,
        evaluation: SafetyEvaluation? = nil,
        voiceConfirmationAllowed: Bool = true,
        expectedTerms: [String] = []
    )
    /// Refuse execution, speak the short reason, and end the turn.
    case block(reason: String)
}

/// What a line break is in the field a step types into, said before there is a text to judge (`StepGate.lineBreaks`). Each one is
/// typed as the Return key.
public struct LineBreakRule: Hashable, Sendable {
    /// The key only breaks the line there, and nobody is asked about it: one may go before a text, though the gate never saw it.
    public var isPlain: Bool
    /// A text with one is not simply typed there, so it has to be whole when it is asked about.
    public var isAsked: Bool

    public init(isPlain: Bool = false, isAsked: Bool = false) { (self.isPlain, self.isAsked) = (isPlain, isAsked) }
}

/// Gate port invoked for every action step before execution.
///
/// Plugs the official `SafetyStepGate` into `SafetyGate` directly into the coordinator.
public protocol StepGate: Sendable {
    func evaluate(step: ActionStep, context: StepGateContext) async -> StepGateDecision
    /// What a line break is where `step`, a text with one in it, would be typed. Nothing is allowed or recorded by it. From a gate that
    /// does not tell (the default) no line break is plain, and each text is judged as it comes.
    func lineBreaks(typedBy step: ActionStep, context: StepGateContext) async -> LineBreakRule
    /// Whether `step` may act on a screen the model has not seen (`StepByName`): only what nobody is ever asked about, whatever the person
    /// said and chose in Ajustes. Nothing is allowed or recorded by it. A gate that does not tell (the default) lets none.
    func runsUnseen(_ step: ActionStep, context: StepGateContext) async -> Bool
}

extension StepGate {
    public func lineBreaks(typedBy step: ActionStep, context: StepGateContext) async -> LineBreakRule { LineBreakRule() }
    public func runsUnseen(_ step: ActionStep, context: StepGateContext) async -> Bool { false }
}

/// A text the assistant typed, as the field holds it now.
public struct TextLeft: Hashable, Sendable {
    public var whole: String
    /// Where it begins in the field, in UTF-16 units.
    public var start: Int
    /// It goes on with an earlier one, and both are in `whole`.
    public var isMoreOfAnother = false

    public init(whole: String, start: Int, isMoreOfAnother: Bool = false) {
        (self.whole, self.start, self.isMoreOfAnother) = (whole, start, isMoreOfAnother)
    }
}

/// What the field the person is in holds, for a request about that very text. Only in memory: never in a log, nor in a request about
/// anything else.
public struct FieldText: Hashable, Sendable {
    public var whole: String
    /// In UTF-16 units of `whole`, and empty when it is only the cursor; nil when the application does not say.
    public var selected: Range<Int>?

    public init(whole: String, selected: Range<Int>? = nil) { (self.whole, self.selected) = (whole, selected) }

    /// The words that are selected; nil when there are none.
    public var selection: String? {
        guard let selected, !selected.isEmpty, selected.upperBound <= whole.utf16.count else { return nil }
        let words = String(decoding: Array(whole.utf16)[selected], as: UTF16.self)
        return words.allSatisfy(\.isWhitespace) ? nil : words
    }
}

/// Execution port fulfilled directly by `ActionExecutor`.
public protocol StepExecutor: Sendable {
    /// Executes one step. `approvedTarget` is the element the gate evaluated for it (the referenced one, or
    /// the focused one for keyboard input); an implementation must act on that element or refuse the step.
    /// For an action at a point it is the element the hit test found there, nil when it found none.
    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult
    /// The same, with what some actions need besides one element. For a drag, `approvedTarget` is under the
    /// origin and `approvedDropTarget` under the destination. `approvedApplication` is the application in
    /// front when the gate evaluated the step; a shortcut such as Cmd+W may only go to it.
    func executeStep(
        _ step: ActionStep,
        approvedTarget: ScreenElement?,
        approvedDropTarget: ScreenElement?,
        approvedApplication: AppRef?
    ) async -> ActionExecutionResult
    /// The same, and for `open-url` the application to open the URL with; nil means its default handler.
    func executeStep(
        _ step: ActionStep,
        approvedTarget: ScreenElement?,
        approvedDropTarget: ScreenElement?,
        approvedApplication: AppRef?,
        openURLWith: AppRef?
    ) async -> ActionExecutionResult
    /// The same, and for a scroll without a target the point the wheel goes to: `approvedTarget` is then the
    /// area chosen for it, which needs no keyboard focus.
    func executeStep(
        _ step: ActionStep,
        approvedTarget: ScreenElement?,
        approvedDropTarget: ScreenElement?,
        approvedApplication: AppRef?,
        openURLWith: AppRef?,
        scrollPoint: Point?
    ) async -> ActionExecutionResult
    /// The same, for a step with none after it: comes back once the action went out, and the drawn cursor ends its trip
    /// behind. `pointerGone` says when it is off the screen.
    func executeLastStep(
        _ step: ActionStep,
        approvedTarget: ScreenElement?,
        approvedDropTarget: ScreenElement?,
        approvedApplication: AppRef?,
        openURLWith: AppRef?,
        scrollPoint: Point?
    ) async -> ActionExecutionResult
    /// Returns once no drawn cursor is left from an earlier step: asked before the safety check of the next one.
    func pointerGone() async
    /// The executor draws the trip itself, so the overlay need not draw another pointer.
    var drawsPointer: Bool { get }
    /// Where the pointer is and what the screens show, to choose where a scroll goes.
    func pointerSurroundings() async -> PointerSurroundings
    /// Whether `element` is selected now or, of a text field, whether some text is selected in it. Nil when the application does not say.
    func isSelected(_ element: ScreenElement) async -> Bool?
    /// What `list` itself says is chosen in it: how many, and what is read first in one of them. Nil when it does not say.
    func selection(in list: ScreenElement) async -> ElementSelection?
    /// Whether the menu of `app` offers to take back something it has just deleted.
    func offersToUndoADeletion(in app: AppRef) async -> Bool
    /// Whether a continuous scroll goes on by `glide` after a first whole step.
    var glidesScrolls: Bool { get }
    /// One more small turn of the wheel where the last whole step turned it. `checksWindow`: only while the window of
    /// `app` is still the one there. False when nothing was sent.
    func glide(dx: Double, dy: Double, at point: Point, in app: AppRef, checksWindow: Bool) async -> Bool
    /// Whether the wheel at `point` still reaches `area`: the check of a whole step, with nothing sent.
    func wheelReaches(_ area: ScreenElement, at point: Point) async -> Bool
    /// `typed`, which the assistant typed in `field`, as it is there now: the system corrects what is typed (`TypedText`). With
    /// `earlier`, a text the assistant typed before, both when nothing of anybody else's is between them. Nil when somebody changed it or
    /// took it out, and when the field cannot be read. Nothing else that the field holds comes back.
    func textLeft(of typed: String, with earlier: String?, in field: ScreenElement, allowing corrections: TypedText.Corrections) async -> TextLeft?
    /// All that `field` holds and what is selected in it, for a request about that very text. Nil for a secret, and when the field
    /// cannot be read.
    func text(in field: ScreenElement) async -> FieldText?
    /// Selects in `field` what was selected when it was read as `before`, and puts the cursor where it was: for what was asked about and not
    /// done. Nothing happens when the field holds anything else by now.
    func selectAgain(_ before: FieldText, in field: ScreenElement) async
    func resetInterruptState() async
    func stopMonitoring()
}

public extension StepExecutor {
    /// Default for executors that ask the application nothing.
    func selection(in list: ScreenElement) async -> ElementSelection? { nil }

    /// Default for executors that check neither where a drag ends nor the application in front.
    func executeStep(
        _ step: ActionStep,
        approvedTarget: ScreenElement?,
        approvedDropTarget: ScreenElement?,
        approvedApplication: AppRef?
    ) async -> ActionExecutionResult {
        await executeStep(step, approvedTarget: approvedTarget)
    }

    /// Default for executors that cannot choose the application of a URL: its default handler.
    func executeStep(
        _ step: ActionStep,
        approvedTarget: ScreenElement?,
        approvedDropTarget: ScreenElement?,
        approvedApplication: AppRef?,
        openURLWith: AppRef?
    ) async -> ActionExecutionResult {
        await executeStep(
            step, approvedTarget: approvedTarget, approvedDropTarget: approvedDropTarget,
            approvedApplication: approvedApplication
        )
    }

    /// Default for executors that choose no point of their own.
    func executeStep(
        _ step: ActionStep,
        approvedTarget: ScreenElement?,
        approvedDropTarget: ScreenElement?,
        approvedApplication: AppRef?,
        openURLWith: AppRef?,
        scrollPoint: Point?
    ) async -> ActionExecutionResult {
        await executeStep(
            step, approvedTarget: approvedTarget, approvedDropTarget: approvedDropTarget,
            approvedApplication: approvedApplication, openURLWith: openURLWith
        )
    }

    /// Default for executors that draw no cursor.
    func executeLastStep(
        _ step: ActionStep,
        approvedTarget: ScreenElement?,
        approvedDropTarget: ScreenElement?,
        approvedApplication: AppRef?,
        openURLWith: AppRef?,
        scrollPoint: Point?
    ) async -> ActionExecutionResult {
        await executeStep(
            step, approvedTarget: approvedTarget, approvedDropTarget: approvedDropTarget,
            approvedApplication: approvedApplication, openURLWith: openURLWith, scrollPoint: scrollPoint
        )
    }

    func pointerGone() async {}
    var drawsPointer: Bool { false }

    func pointerSurroundings() async -> PointerSurroundings { PointerSurroundings() }

    /// Default for executors that read no element.
    func isSelected(_ element: ScreenElement) async -> Bool? { nil }

    /// Default for executors that press no menu.
    func offersToUndoADeletion(in app: AppRef) async -> Bool { false }

    /// Default for executors that only run whole steps.
    var glidesScrolls: Bool { false }
    func glide(dx: Double, dy: Double, at point: Point, in app: AppRef, checksWindow: Bool) async -> Bool { false }
    func wheelReaches(_ area: ScreenElement, at point: Point) async -> Bool { false }

    /// Default for executors that read no field.
    func textLeft(of typed: String, with earlier: String?, in field: ScreenElement, allowing corrections: TypedText.Corrections) async -> TextLeft? { nil }
    func text(in field: ScreenElement) async -> FieldText? { nil }
    func selectAgain(_ before: FieldText, in field: ScreenElement) async {}
}

extension ActionExecutor: StepExecutor {}

/// The microphone opened only to hear a stop phrase, or a change of direction, while a continuous action runs.
///
/// Recognition runs on this Mac, with no model and no network; nothing heard is published, journaled or routed,
/// and nothing but a `ContinuousVoiceCommand` (a stop, `StopPhrases`, or a direction) ever comes out.
/// `StopOnlyListener` conforms.
public protocol StopOnlyListening: Sendable {
    /// Opens the microphone for those commands. The stream yields each one heard and finishes when listening
    /// ends: at `close()`, or because it was lost and could not come back. Never throws: when the microphone cannot
    /// open, the stream is already finished.
    func open(locale: String) async -> AsyncStream<ContinuousVoiceCommand>
    /// The same, saying what runs meanwhile. By default nothing changes.
    func open(locale: String, during activity: StopListeningActivity) async -> AsyncStream<ContinuousVoiceCommand>
    /// A question waits on the screen: until this is nil again, an answer counts without the name before it.
    func expectAnswer(_ question: ExpectedAnswer?) async
    /// Whether it really hears now. False when the microphone or the recognizer could not open.
    var isListening: Bool { get async }
    /// Closes the microphone and ends the stream. Idempotent, also while `open` is still under way.
    func close() async
    /// The same, with somebody else about to listen: the microphone may go on for them, for a moment. By default it closes.
    func close(leavingItFor next: MicrophoneHandover) async
}

/// What runs while the stop-only microphone is open.
public enum StopListeningActivity: Hashable, Sendable {
    /// A continuous scroll: a stop or a direction, and in doubt a stop.
    case scroll
    /// A request: only a stop, and only when it is one, because giving up a request in the middle costs more.
    case request
    /// Nothing but a question: the microphone is open for its answer. It hears what `request` does.
    case question
}

/// The question on the screen, for the microphone that hears its answer.
public struct ExpectedAnswer: Hashable, Sendable {
    /// What the assistant reads out while the question waits; nil when it says nothing.
    public var aloud: String?
    /// What it asks to do to an item, which said back answers it.
    var act: ItemAct?

    public init(aloud: String? = nil) { self.aloud = aloud }
}

/// An answer to the question on the screen, as the stop-only microphone heard it.
public struct SpokenAnswer: Hashable, Sendable {
    /// Without the name.
    public var words: String
    /// Said after the assistant's name.
    public var isByName: Bool
    /// The earliest it may have begun, the name included.
    public var began: ContinuousClock.Instant
    /// When each of its words was said, the name included, and when the last one ended (`Transcript.wordTimes`); nil when the recognizer does not say.
    public var wordTimes: [UInt64]?

    public init(words: String, isByName: Bool, began: ContinuousClock.Instant, wordTimes: [UInt64]? = nil) {
        self.words = words
        self.isByName = isByName
        self.began = began
        self.wordTimes = wordTimes
    }
}

extension StopOnlyListening {
    public func expectAnswer(_ question: ExpectedAnswer?) async {}

    public func close(leavingItFor next: MicrophoneHandover) async { await close() }

    public func open(locale: String, during activity: StopListeningActivity) async -> AsyncStream<ContinuousVoiceCommand> {
        await open(locale: locale)
    }
}

/// Voice I/O port consumed by `SessionCoordinator`.
///
/// The `VoicePipeline` conforms directly to this port.
public protocol VoiceIO: Sendable {
    /// Emits partial/final transcripts, endpoint reached, barge-in, and speech lifecycle events.
    var events: AsyncStream<VoiceEvent> { get }
    /// Emits fatal listening failures (microphone/STT stream errors raised while listening).
    /// Separate from `events` so exhaustive `VoiceEvent` switches stay intact. Conformers
    /// without an error source keep the default empty stream from the protocol extension.
    var errors: AsyncStream<VersaillesError> { get }
    /// Starts microphone capture and STT transcription.
    func startListening(locale: String, format: AudioFormat) async throws
    /// Stops microphone capture and tears down the active STT session.
    func stopListening() async
    /// Speaks a short phrase. Must stop cooperatively when cancelled or when `stopSpeaking()` is called.
    func speak(_ text: String, voice: String?, locale: String) async throws
    /// Stops any in-flight speech playback immediately.
    func stopSpeaking() async
}

extension VoiceIO {
    /// Default error source for conformers that never fail while listening: a stream
    /// that simply never yields, so consumers can subscribe unconditionally.
    public var errors: AsyncStream<VersaillesError> {
        AsyncStream { _ in }
    }
}

extension VoicePipeline: VoiceIO {
    public func startListening(locale: String, format: AudioFormat) async throws {
        try await start(locale: locale, format: format)
    }

    public func stopListening() async {
        await stop()
    }
}
