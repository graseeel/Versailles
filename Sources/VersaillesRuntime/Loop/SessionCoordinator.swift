import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

/// Configuration knobs for `SessionCoordinator`.
public struct SessionCoordinatorConfiguration: Hashable, Sendable {
    /// Maximum executed action steps per turn (`ciclo.md` §2.5).
    public var maxStepsPerTurn: Int
    /// Maximum wall/monotonic duration per turn (`ciclo.md` §2.5).
    public var turnTimeLimit: Duration
    /// Duration spent in `.interrupted` before returning to `.idle` (`ciclo.md` §3).
    public var interruptedDisplayDuration: Duration
    /// Fallback timeout for pending confirmations when `request.expiresAt` is later.
    public var confirmationTimeout: Duration
    /// Window for detecting Esc×2 presses.
    public var doubleEscapeWindow: Duration
    /// How long after its last step a "pare" still means the assistant.
    public var stopAfterStepWindow: TimeInterval = 2
    /// Whether real user mouse moves interrupt active turns.
    public var interruptOnMouseMove: Bool
    /// Whether real user mouse clicks interrupt active turns.
    public var interruptOnMouseClick: Bool
    /// Whether real user key presses interrupt active turns.
    public var interruptOnKeyPress: Bool
    /// Default locale used when reopening voice listening.
    public var defaultLocale: String
    /// Default audio format used when starting voice listening.
    public var defaultAudioFormat: AudioFormat
    /// Suppresses all spoken output when enabled.
    public var silentMode: Bool
    /// Whether short assistant replies and questions are spoken via `VoiceIO`.
    public var speakReplies: Bool
    /// Whether planner `ask` controls automatically reopen listening.
    public var reopenListeningOnAsk: Bool
    /// Highlight style sent to the overlay before executing element actions.
    public var highlightStyle: HighlightStyle
    /// Upper bound for terminal cleanup (observer teardown / spoken notice) once the turn
    /// watchdog has already published the final state. Cleanup that ignores cancellation is
    /// abandoned after this budget instead of delaying the next utterance (L-R4-2).
    public var terminalCleanupTimeout: Duration
    /// Longest wait, by event, for an application the turn just opened to come to the front before one of
    /// the turn's own shortcuts (Cmd+N) is sent to it. Past it, the shortcut is not sent.
    public var openedApplicationFrontTimeout: Duration
    /// The same for one that was closed: it takes seconds to open, and more on a busy Mac.
    public var launchedApplicationFrontTimeout: Duration
    /// How long a sentence that explains a stop (a safety refusal) stays on the pill in `.interrupted` before
    /// the session goes back to `.idle`: as long as the pill keeps an error readable. A plain interruption
    /// still uses `interruptedDisplayDuration`.
    public var explanationDisplayDuration: Duration
    /// The shortcut held to answer a question, as a person reads it ("Fn+Control"). Nil: only the button answers.
    public var answerShortcut: String?

    public init(
        maxStepsPerTurn: Int = 12,
        turnTimeLimit: Duration = .seconds(90),
        interruptedDisplayDuration: Duration = .milliseconds(1_500),
        confirmationTimeout: Duration = .seconds(15),
        doubleEscapeWindow: Duration = .seconds(1),
        interruptOnMouseMove: Bool = true,
        interruptOnMouseClick: Bool = true,
        interruptOnKeyPress: Bool = true,
        defaultLocale: String = SpeechLanguage.currentLocale(),
        defaultAudioFormat: AudioFormat = AudioFormat(
            sampleRate: 16_000,
            channelCount: 1,
            encoding: .pcmInt16
        ),
        silentMode: Bool = false,
        speakReplies: Bool = true,
        reopenListeningOnAsk: Bool = true,
        highlightStyle: HighlightStyle = .outline,
        terminalCleanupTimeout: Duration = .milliseconds(100),
        openedApplicationFrontTimeout: Duration = .seconds(3),
        launchedApplicationFrontTimeout: Duration = .seconds(8),
        explanationDisplayDuration: Duration = .seconds(3),
        answerShortcut: String? = nil
    ) {
        self.answerShortcut = answerShortcut
        self.maxStepsPerTurn = max(1, maxStepsPerTurn)
        self.turnTimeLimit = turnTimeLimit
        self.interruptedDisplayDuration = interruptedDisplayDuration
        self.confirmationTimeout = confirmationTimeout
        self.doubleEscapeWindow = doubleEscapeWindow
        self.interruptOnMouseMove = interruptOnMouseMove
        self.interruptOnMouseClick = interruptOnMouseClick
        self.interruptOnKeyPress = interruptOnKeyPress
        self.defaultLocale = defaultLocale
        self.defaultAudioFormat = defaultAudioFormat
        self.silentMode = silentMode
        self.speakReplies = speakReplies
        self.reopenListeningOnAsk = reopenListeningOnAsk
        self.highlightStyle = highlightStyle
        self.terminalCleanupTimeout = min(max(terminalCleanupTimeout, .zero), .milliseconds(100))
        self.openedApplicationFrontTimeout = max(openedApplicationFrontTimeout, .zero)
        self.launchedApplicationFrontTimeout = max(launchedApplicationFrontTimeout, .zero)
        self.explanationDisplayDuration = max(explanationDisplayDuration, .zero)
    }
}

/// Typed refusal recorded when `start()` is called on a coordinator that was
/// already stopped (L-R7-3). `SessionCoordinator` is single-use: the app builds a
/// fresh coordinator (and voice pipeline) per session via
/// `SessionAssembly.makeSession`, so after `stop()` the single-consumer `VoiceIO`
/// streams cannot be re-subscribed. Instead of trapping or silently going deaf to
/// voice failures, `start()` records this error in `startError` and refuses to
/// restart; create a new instance for a new session.
public enum SessionCoordinatorStartError: Error, Hashable, Sendable {
    case alreadyStopped
}

/// Coordinates the real-time agent cycle: state machine, structured turn task tree,
/// interruption, barge-in, validation, safety gate, serial execution, journaling,
/// re-observation, and planner observe → act iterations.
///
/// Lifecycle (single-use, L-R7-3): construct → `start()` → turns → `stop()`
/// (terminal). After `stop()`, `start()` refuses and records
/// `SessionCoordinatorStartError.alreadyStopped` in `startError` — it never traps
/// and never silently drops the voice streams.
public actor SessionCoordinator {
    /// All injected ports required by the coordinator.
    public struct Dependencies: Sendable {
        public var router: any TurnRouter
        public var gate: any StepGate
        public var executor: any StepExecutor
        public var observer: any Observer
        public var voice: any VoiceIO
        public var overlay: any Overlay
        public var journal: ActionJournal
        public var eventBus: EventBus
        /// Real (non-synthetic) user input stream used for Esc×2, mouse, and keyboard interrupts.
        public var userActivity: AsyncStream<UserInputEvent>?
        /// Optional source of session-scoped safety facts (clipboard, injection score and related hints).
        public var gateContextEnrichmentProvider: (any StepGateContextEnrichmentProvider)?
        /// One log line per diagnostic (`planner reply …`, `step blocked …`, `interrupted …`, timings):
        /// verbs, codes and numbers only, never the person's words nor the screen.
        public var diagnostics: (@Sendable (String) -> Void)?
        /// Event-driven wait for an application the turn opened to be in front (no fixed sleep).
        public var frontWaiter: (any FrontApplicationWaiting)?
        /// Optional probe reading the title of the Command-N menu item before pressing Command-N.
        public var newItemMenuProbe: (any NewItemMenuProbing)?
        /// The microphone that hears only stop phrases while a continuous action runs. Nil: such a loop still
        /// stops on Esc, the person's mouse or keyboard, the end of the page and its time limit.
        public var stopListener: (any StopOnlyListening)?
        /// Whether something is playing, for the system's play/pause key. Nil: that is never known.
        public var mediaPlayback: (any MediaPlaybackProbing)?
        /// What the request before left to go on with. The app gives every session the same one.
        public var recentRequest: RecentRequest
        /// What the microphone says of words heard while this Mac had an output open, by when each one was said
        /// (`Transcript.wordTimes`). Only asked of words nobody measured yet. Nil: nobody can tell.
        public var measureVoice: (@Sendable (_ words: String, _ times: [UInt64]) async -> MeasuredVoice?)?
        /// Asked once, when the model says that words in doubt (`Transcript.goesOn`) are for the assistant, before anything of
        /// them shows or runs. False: somebody called meanwhile, and goes first. Nil: nobody can.
        public var mayTakeWordsInDoubt: (@Sendable () async -> Bool)?
        /// The applications that are open, for a new item that the one in front does not make. Nil: only those installed are known.
        public var openApplications: (any OpenApplicationsListing)?
        /// How many times something was put in the clipboard, never what is in it. Nil: nobody can tell whether a copy worked.
        public var clipboardChanges: (@Sendable () -> Int)?
        /// Optional platform-specific plain-language failure description for microphone/voice errors. Nil keeps the default detail.
        public var voiceFailureMessage: (@Sendable (any Error) -> String?)?
        /// Optional live check that the person is present at an unlocked session before listening or executing screen actions.
        public var confirmPresent: (@Sendable () async -> Bool)?
        /// Optional check for whether a voice stop keeps the request microphone open (an open conversation whose own microphone stays live).
        public var keepsMicrophoneOnVoiceStop: (@Sendable () -> Bool)?

        public init(
            router: any TurnRouter,
            gate: any StepGate,
            executor: any StepExecutor,
            observer: any Observer,
            voice: any VoiceIO,
            overlay: any Overlay,
            journal: ActionJournal,
            eventBus: EventBus,
            userActivity: AsyncStream<UserInputEvent>? = nil,
            gateContextEnrichmentProvider: (any StepGateContextEnrichmentProvider)? = nil,
            diagnostics: (@Sendable (String) -> Void)? = nil,
            frontWaiter: (any FrontApplicationWaiting)? = nil,
            newItemMenuProbe: (any NewItemMenuProbing)? = nil,
            stopListener: (any StopOnlyListening)? = nil,
            mediaPlayback: (any MediaPlaybackProbing)? = nil,
            recentRequest: RecentRequest = RecentRequest(),
            measureVoice: (@Sendable (_ words: String, _ times: [UInt64]) async -> MeasuredVoice?)? = nil,
            mayTakeWordsInDoubt: (@Sendable () async -> Bool)? = nil,
            openApplications: (any OpenApplicationsListing)? = nil,
            clipboardChanges: (@Sendable () -> Int)? = nil,
            voiceFailureMessage: (@Sendable (any Error) -> String?)? = nil,
            confirmPresent: (@Sendable () async -> Bool)? = nil,
            keepsMicrophoneOnVoiceStop: (@Sendable () -> Bool)? = nil
        ) {
            self.router = router
            self.openApplications = openApplications
            self.recentRequest = recentRequest
            self.measureVoice = measureVoice
            self.mayTakeWordsInDoubt = mayTakeWordsInDoubt
            self.clipboardChanges = clipboardChanges
            self.voiceFailureMessage = voiceFailureMessage
            self.confirmPresent = confirmPresent
            self.keepsMicrophoneOnVoiceStop = keepsMicrophoneOnVoiceStop
            self.mediaPlayback = mediaPlayback
            self.gate = gate
            self.executor = executor
            self.observer = observer
            self.voice = voice
            self.overlay = overlay
            self.journal = journal
            self.eventBus = eventBus
            self.userActivity = userActivity
            self.gateContextEnrichmentProvider = gateContextEnrichmentProvider
            self.diagnostics = diagnostics
            self.frontWaiter = frontWaiter
            self.newItemMenuProbe = newItemMenuProbe
            self.stopListener = stopListener
        }
    }

    private enum ConfirmationOutcome: Sendable {
        case approved
        case declined
        case expired
        case cancelled
    }

    private struct PendingConfirmation {
        var id: UUID
        var request: ConfirmationRequest
        var evaluation: SafetyEvaluation?
        var voiceAllowed: Bool
        var expectedTerms: [String]
        var continuation: AsyncStream<ConfirmationOutcome>.Continuation?
        /// Nil when nobody can tell whether this Mac plays sound.
        var quiet: QuietWatch?
        /// When it was asked.
        var since: ContinuousClock.Instant
        /// The pill already said how to answer.
        var gaveHint = false
        /// The question, when the assistant reads it out, and when it was over: the microphone hears it back.
        var aloud: String?
        var aloudUntil: ContinuousClock.Instant?
        /// What it asks to do to an item, which said back answers it.
        var act: ItemAct?
    }

    /// The person talking to a panel that has its own microphone (`beginPanelSpeech`).
    private struct PanelSpeech {
        let id = UUID()
        /// The panel hands its partials over itself (`speculate(partial:)`); those arriving as voice events are
        /// only published.
        let handsOverPartials: Bool
        /// Newest partial said before the screen was read, to be taken up when it is.
        var waiting: Transcript?
        /// `waiting` being taken up: partials after it wait their turn, so an older one never lands last.
        var resuming: Task<Void, Never>?
        var preparation: Task<Void, Never>?
        /// The screen of this opening is the current one. Until then the one kept is of an earlier opening, and
        /// nothing is planned on it. Opened over a running turn, that turn keeps the screen up to date.
        var hasScreen: Bool
        /// A stop said in this speech stopped something of the assistant: the final, the same word, is not then
        /// for a player.
        var stoppedWork = false
        /// Readings made during this phrase, the words of the last one, and the pause being waited for.
        var readings = 0
        var readText: String?
        var pause: Task<Void, Never>?
        var cpuAtStart = ProcessCPU.milliseconds()
    }
    /// The words stay the same for this long: the phrase may be over, and the screen is read for it.
    private static let speechPause = Duration.milliseconds(150)
    private static let readingsPerPhrase = 2

    private struct PendingPreparedRoute {
        var partialText: String
        var route: PreparedRoute
    }

    private enum StepFlowResult: Sendable {
        case continueTurn
        case stopTurnCleanly
        case stopTurnInterrupted
        case stopTurnLimitReached
        /// `targetChanged`: nothing was done because the approved element is no longer there, so the
        /// request can be decided again from the new observation.
        /// `refused`: the step was turned down before anyone was asked, and the person must hear why.
        case failure(reason: String, userMessage: String, targetChanged: Bool = false, refused: Bool = false)

        var isStopTurnLimitReached: Bool {
            if case .stopTurnLimitReached = self { return true }
            return false
        }
    }

    private struct TurnClock {
        let clock = ContinuousClock()
        let turnID: UUID
        let startedAt: ContinuousClock.Instant
        var speechEndedAt: ContinuousClock.Instant?
        var sawFirstPartial = false
        var sawSpeculation = false
        var sawFirstPlannerLine = false
        var sawSpeechEnded = false

        init(turnID: UUID, startedAt: ContinuousClock.Instant) {
            self.turnID = turnID
            self.startedAt = startedAt
        }

        func makeEvent(stage: LoopTimingStage, detail: String? = nil) -> LoopTimingEvent {
            let now = clock.now
            return LoopTimingEvent(
                turnID: turnID,
                stage: stage,
                timestamp: now,
                elapsedSinceTurnStart: startedAt.duration(to: now),
                elapsedSinceSpeechEnded: speechEndedAt.map { $0.duration(to: now) },
                detail: detail
            )
        }
    }

    private let dependencies: Dependencies
    private var configuration: SessionCoordinatorConfiguration
    /// The system the notes told to the model after a step are written for: its keys and apps.
    private let system: HostSystem
    private let timingBus = LoopTimingBus()
    private var interruptDetector: ExecutionInterruptDetector
    private let applicationResolver: (any FastPathApplicationResolving)?

    /// Current user-visible state mirrored on `EventBus` and `Overlay`.
    public private(set) var state: AgentState = .idle
    /// The continuous loop running now ("Rolando… diga pare"), for the pill and the app shell; nil otherwise.
    public private(set) var continuousRun: ContinuousRunStatus?
    /// The turn generation whose loop owns `continuousRun` and the stop-only microphone.
    private var continuousRunGeneration: UInt64?
    /// The area the running loop scrolls, chosen at its first step and kept while it exists.
    private var continuousScrollAnchor: ScrollAnchor?
    /// The glide of the loop running now (`ContinuousGlide`).
    private var continuousGlide: ContinuousGlide?
    /// Where the last click of a request landed: a narrow list it was in is the one to scroll.
    private var lastClickPoint: Point?
    /// What this turn's request is, when the grammar closes it on the screen, and the line it leaves (`FollowUpRequest`).
    private var turnIntent: ScreenIntent?
    /// The request is about the media, for `RecentRequest.wasMedia`.
    private var turnIsMedia = false
    private var turnFollowUpLine: String?
    /// What was said and answered before this turn, as it was when it began: every round of it is told the same.
    private var turnEarlier: [RecentConversation.Exchange] = []
    /// `RecentConversation.timesForgotten` when this turn began.
    private var turnTimesForgotten = 0
    /// The answer or the question back this turn showed, for `RecentConversation`.
    private var turnReply: RecentConversation.Exchange.Outcome?
    /// What that answer leaves to go on from, when the turn already knows.
    private var turnThread: RecentConversation.Thread?
    /// The text this turn typed, or the whole of what it answered, for the next request to put elsewhere, change or go on with.
    private var turnText: RecentConversation.Text?
    /// What the model has typed in this turn, for the words said for a new item (`DictatedItem.whole`).
    private var turnTypedByTheModel = ""
    /// The field that text was just typed in, while nothing else was done since: what is typed next goes on with it.
    private var turnTextField: ElementID?
    /// The field that text was typed in, whatever was done since, and where in it the text begins, when that is known: what stayed
    /// there is what the next request is about.
    private var turnTextPlace: (field: ScreenElement, start: Int?)?
    /// The assistant's own text this turn goes on with, as the field holds it: what is typed after it is more of it, and what is typed
    /// after the person's is not.
    private var turnOwnText: RecentConversation.Text?
    /// The texts there were when the request began, by which it is told whose words a step takes out of a field: the model may be told of none
    /// of them (`write`), and they are still whose they were.
    private var turnTexts: [RecentConversation.Text] = []
    /// The ones that the words may change with nobody asked (`RecentConversation.mayChange`).
    private var turnTextsInReach: Set<RecentConversation.Text> = []
    /// Whether the field was seen to hold it, as it was typed: one that they changed, or that nobody can read, may be the person's by now.
    private var turnOwnTextIsThere = false
    /// What was selected in a field before the model selected some of it, to be selected again when what that was for gets no yes.
    private var turnSelectionBefore: (field: ScreenElement, text: FieldText)?
    /// The field this turn changed a text in: all of it before the first step there, and after the last one (`ChangedText`).
    private var turnChange: (field: ScreenElement, place: ChangedText.Place, before: String, after: String?)?
    /// The changes there are left to go back from, when this turn went back.
    private var turnChangesLeft: [ChangedText]?
    /// The person asked for text where they are, and the planner is the one to write it (`WritingPlan.hint`).
    private var turnWritesWhereTheyAre = false
    /// Where the steps of this turn left the cursor.
    private var turnCursor = ExistingTextProtection.Cursor.asTheyLeftIt
    /// The field of one line this turn has just filled, which the Return after it is for.
    private var turnFilledField: ScreenElement?
    /// Whether the text the last typing was to go by was in the field as it was typed (`TextPlacement`).
    private var turnFoundItsText = false
    /// The step that a stop cancelled had typed over a text and could not end the new one, for the stop to say so.
    private var turnStoppedHalfway = false
    /// The request that a stop cancelled, until it is over: a text it was typing over another goes to its end first.
    private var stoppedTurnTask: Task<Void, Never>?
    /// Whether the gate saw a bank's page or a checkout under a step of this turn, and the last reading it looked at.
    private var turnWasOnMoney = false
    private var turnPageLookedAt: UInt64?
    /// The page of the item came cut and was read once more. It is not read over and over.
    private var turnReadItsPageAgain = false
    /// A dialog changed under a question of this turn, which was asked once more. It is not asked over and over.
    private var turnDialogChanged = false
    /// The request, when it is for one thing on the screen it was said on (`AskedHere`), and whether that screen has it. Read once, before anything is pressed.
    private var turnAskedHere: (request: AskedHere, isOn: Bool)?
    private var turnAskedHereIsRead = false
    /// The screen the request was said on, as it was before this application moved the pointer over it.
    private var turnScreenAsked: AccessibilitySnapshot?
    /// What was found by its name was pressed, and opened, before the model was asked.
    private var turnPressOpened = false
    /// The last screen looked at while waiting for something to play.
    private var lastLook: AccessibilitySnapshot?
    /// What was asked is done, and the model is only asked whether it worked: nothing it wants now is worth a question to the person.
    private var turnOnlyChecks = false
    /// The look at the page of a request that came to nothing, which the end of its turn does not wait for.
    private(set) var lateLook: Task<Void, Never>?
    /// This turn only answered a "thank you" or the like, and is no exchange to go on from.
    private var turnIsSmallTalk = false
    /// Where the media was when this turn was routed, if better known than by the bar.
    private var turnMediaPosition: Int?
    private var stateSequence: UInt64 = 0

    private var activeTurnID: UUID?
    private var activeTurnGeneration: UInt64 = 0
    private var activeTurnTask: Task<Void, Never>?
    /// Finals received so far. A held partial still being speculated when one arrives is dropped.
    private var finalTranscriptsReceived = 0
    private var activeTurnClock: TurnClock?
    /// When a password manager or a terminal was last read in front.
    private var sensitiveApplicationSeenAt: ContinuousClock.Instant?
    private var currentObservation: ObservationUpdate? {
        didSet {
            observationIsPartial = false
            noteSensitiveApplication(currentObservation)
            observationIsGlance = false
            observationIsUnanswered = false
            observationIsControls = false
            observationIsAfterTyping = nil
            observationLacksPicture = false
            observationIsOutdated = false
            rememberPlannedScreen(currentObservation)
            readForSuspiciousPage(currentObservation)
        }
    }
    /// `currentObservation` is the short check between two local steps: window and focus, not the screen.
    private var observationIsPartial = false
    /// `currentObservation` is the glance a request that needs no screen started from (`glanceForNewRequest`): a step
    /// the gate does not allow on it is judged again on the whole screen.
    private var observationIsGlance = false
    /// `currentObservation` is the controls alone (`screenWithoutPicture`): a step the gate does not allow on it is
    /// decided again on the whole screen.
    private var observationIsControls = false
    /// `currentObservation` is the one the text was typed on, with the field as it was read back (`goOnInField`), after
    /// this action: a step the gate does not allow on it is judged again on the whole screen.
    private var observationIsAfterTyping: Action?
    /// `currentObservation` was read after a step of a request no model takes part in: whoever asks one of it takes the
    /// picture first (`takePictureIfMissing`).
    private var observationLacksPicture = false
    /// Something came over what a step was about to click: whatever was read before it is not used again.
    private var observationIsOutdated = false
    /// `currentObservation` is what the system knows of a browser that did not answer the glance: no element of it can be
    /// found again.
    private var observationIsUnanswered = false
    /// What the person would be told of the step that failed and had the request decided again, until something says it.
    private var turnUntoldFailure: String?
    /// The request is about the player's bar or button: what is read after a refusal is decided there, not by the step.
    private var turnIsAboutPlayer = false
    /// The request is for a place of the media: a model that took it over does not click on the picture for it, but once, when the
    /// media may not have been started.
    private var turnSeeksAPlace = false
    /// The media was seen or heard to play on some screen of this request, or nobody can say that it does not: a click on the picture would
    /// only pause it.
    private var turnSawItStarted = false
    /// A model took the request over because the bar was not on screen: once it comes up, no model is needed. So much forward or back waits
    /// for it only until a step that may have moved the media.
    private var turnAwaitsItsBar = false
    /// A time forward or back that a model took over: the request ends when the bar has gone that far.
    private var turnSkip: MediaSkip?
    /// The page in front found carrying instructions aimed at the agent (`SuspiciousPagePolicy`): read from
    /// every observation, kept while that document is in front, across turns.
    private var suspiciousPage = SuspiciousPageGuard()
    /// The longest the first step on a document waits for the reading of its whole tree.
    private static let fullPageReadingWait: Duration = .milliseconds(1_500)
    /// The last screens by generation: a planner step names elements of the screen it was planned on, and
    /// after a change the loop checks them against that screen (`PlannerRoundPolicy.carriedOver`). One answer
    /// can hold a whole turn of steps, each leaving a new screen, so the screen it was planned on is kept for a
    /// turn's worth of steps and a few more (the observation before the turn, a settle re-read).
    private var recentScreens: [(generation: UInt64, snapshot: AccessibilitySnapshot)] = []
    private var recentScreensKept: Int { configuration.maxStepsPerTurn + 4 }
    private var pendingConfirmation: PendingConfirmation?
    /// The last question that ended, and how: an answer that comes late is told from one that was already given.
    private var endedQuestion: (id: UUID, outcome: ConfirmationOutcome, act: ItemAct?)?
    /// The listening for "pare" that an answer with the shortcut held closed, to open again after it.
    private var stopListeningPaused: (transcript: Transcript, generation: UInt64)?
    /// The shortcut is held over a question: its microphone is the only one.
    private var isAnsweringHeld = false
    /// The words the running turn began with.
    private var turnRequest: (transcript: Transcript, generation: UInt64)?
    /// A panel's own microphone is open for what the person is saying.
    private var isPanelListening = false
    /// The microphone of an answer that already came, on its way to being closed. The step does not wait for it.
    private var answerMicrophoneClosing: Task<Void, Never>?
    private var isExecutingStep = false
    /// The last of what is drawn for a step while it already runs (`drawBehind`).
    private var drawing: Task<Void, Never>?
    private var finishedTurnIDs: Set<UUID> = []
    private var expiredTurnGenerations: Set<UInt64> = []
    /// Generation already interrupted by `interrupt(source:)`. Set synchronously in the same
    /// segment that bumps the generation, so a concurrent duplicate interrupt observes the
    /// marker before the first interrupt reaches any `await` and publishes exactly once.
    private var lastInterruptedGeneration: UInt64?
    /// Monotonic token stamped on every detached terminal cleanup (L-R4-2). A delayed cleanup
    /// from an expired turn carries an old token and can never touch coordinator state owned by
    /// a newer turn; its only effects are on the injected observer/voice. Bumped whenever a
    /// new turn opens (`beginListening`/`processIncomingTranscript`) and on `interrupt`
    /// (L-R5-3), so a late cleanup from the previous turn drops its remaining steps instead of
    /// reaching the shared observer/voice ports.
    private var terminalCleanupToken: UInt64 = 0
    /// What every limit of the loop (turn time limit, interrupted display, confirmation timeout, cleanup
    /// budget) reads and sleeps on. Internal: tests move it by hand, so a limit passes when the test says
    /// so and not when a loaded machine happens to get there. Continuous by default.
    var timeSource: TextModelWaitClock = .continuous
    /// Detached terminal-cleanup tasks currently in flight. Kept so a new turn / interrupt can
    /// cancel them: abandoning the race only fires after their budget expires, so without this
    /// handle the delayed `voice.speak` would still run ~600 ms later (L-R5-3).
    private var pendingTerminalCleanups: [Task<Void, Never>] = []
    /// The closing notice being said, to be cut by whatever cuts the turn. Apart from the cleanups: stopping quietly
    /// waits for those, and never for words.
    private var noticeSpeech: Task<Void, Never>?
    /// How long a closing notice may take to be said. It only ends a voice that never answers: letting go of the screen
    /// has its own, far shorter budget (`terminalCleanupTimeout`).
    static let noticeLimit: Duration = .seconds(15)
    /// The turn whose work has returned: its alarm, already on its way, finds nothing left to cut.
    private var returnedTurnGeneration: UInt64?
    /// The turn that had already told how it ended when its time ran out: nothing of the limit is told to anybody.
    private var overAtTheLimitGeneration: UInt64?

    private var interruptedResetTask: Task<Void, Never>?
    /// The words the pill shows now, so the first-Esc hint can put them back when its window closes.
    private var lastOverlayDetail: String?
    private var escapeHintTask: Task<Void, Never>?
    private var voiceMonitorTask: Task<Void, Never>?
    private var voiceErrorMonitorTask: Task<Void, Never>?
    private var activityMonitorTask: Task<Void, Never>?
    private var warmUpTask: Task<Void, Never>?
    /// The read behind a request that already ended (`verifyBehind`).
    private var verification: Task<ObservationUpdate?, Never>?
    /// The turn whose observer teardown was already launched.
    private var tornDownGeneration: UInt64?
    /// Set while a panel listens for this session; nil with the panel closed, and then nothing below runs.
    private var panelSpeech: PanelSpeech?
    /// The speech on the session's own microphone: each final ends one (`RoutingContext.speech`).
    private var ownSpeech = UUID()
    /// The panel gave the speech up: partials still on their way start nothing.
    private var panelSpeechWasCancelled = false
    private var isStarted = false
    private var hasStopped = false
    /// ``stop(quietly:)`` is over, and the screen is observed for somebody else: the panel's own goodbye must not end that.
    private var hasLeftQuietly = false
    /// Typed refusal from a `start()` call after `stop()` (L-R7-3); `nil` while unused.
    public private(set) var startError: SessionCoordinatorStartError?
    private var latestPartialText: String?
    /// Final text of the request being handled: the person's own words, used by the open-application rule.
    private var currentRequestText: String?
    /// Who may have said `currentRequestText`, for the gate. Settled when the turn starts.
    private var currentSpeaker = RequestSpeaker.person
    /// The stop-only microphone open for a request made without holding the shortcut, and the turn it serves.
    private var requestStop: (generation: UInt64, transcript: Transcript, activity: StopListeningActivity, task: Task<Void, Never>)?
    /// What the assistant is saying aloud now, so a stop word of its own is not taken for the person's.
    private var speakingNow: String?
    /// A reply is being read aloud, and nothing is asked: whoever calls now wants to speak, as after it ended.
    public var isReadingAloud: Bool { speakingNow != nil && pendingConfirmation == nil }
    /// Applications explicitly tagged with `@` in the current turn (only the tagged ones, never the catalog).
    private var currentMentionedApplications: [MentionedApplication] = []
    /// The highest score of instructions aimed at the agent found in the screen text read during this
    /// turn (`ScreenInstructionDetector`). Reset when a new turn starts; filled lazily, once per observation.
    private var turnScreenInstructionScore: Double = 0
    /// The observation already scored this turn, so the same screen is never scanned twice.
    private var scoredObservationKey: ScoredObservationKey?
    private var pendingPreparedRoute: PendingPreparedRoute?
    /// The application the current turn opened locally, for the turn's own shortcuts that follow it.
    private var turnOpenedApplication: AppRef?
    /// Where this turn's last Cmd+C was: what a Cmd+V would paste came from there.
    private var turnCopiedIn: AppRef?
    /// The screen the turn's last local step acted on: nobody waits for the one after it, and the place is still that one. Nil after a
    /// step that goes somewhere else.
    private var turnActedOn: ObservationUpdate?
    /// It was closed, and still had its windows to make.
    private var turnLaunchedIt = false
    /// The shortcut kept from an application that never came forward, and what the turn was told: nobody waits for it twice.
    private var refusedShortcut: (step: UUID, result: StepFlowResult)?
    /// When the words being heard now began.
    private var speechStart = SpeechStart()
    /// The item this turn's last step chose (clicked, typed into, filled, pressed by accessibility): the only one a
    /// deleting key may land on (`DeletingKeyGuard`).
    /// Where the person's own words ask to go in this turn, when the local grammar alone reads it (`PersonNavigation`).
    private var turnNavigation: PersonNavigation?
    private var turnSubject: ScreenElement?
    /// The field where this turn's own keys just selected text; nil again as soon as anything else is done.
    private var turnSelectedField: ScreenElement?
    /// The application in which the current turn's own "new item" shortcut (Cmd+N) just ran.
    private var turnCreatedItemApplication: AppRef?
    /// The item this request makes with that shortcut, as far as it went.
    private var turnItem: NewItemMade?
    /// The text for that item, asked for while the application that takes it still opens.
    private var turnItemText: ItemText?
    /// The texts that were in front when that shortcut was pressed: never the new item.
    private var turnTextsBefore: [ScreenElement] = []
    /// The field this turn found empty and wrote in: what is there now is its own.
    private var turnEmptyField: ScreenElement?
    /// The application in front when the person began this request.
    private var turnFrontBefore: AppRef?
    /// What a clause that ran while the person spoke left for the rest of the same request.
    private var spokenPart: SpokenPart?
    /// When the last speech ended: what its clauses left is not for the words of the next one.
    private var lastSpeechEnd = Date.distantPast
    /// What the planner is told when the app has no item of the requested kind (see `itemPlace`).
    private var turnMissingItemNotice: String?
    /// Cached Command-N menu item titles keyed by application PID.
    private var commandNMenuTitleCache: [Int32: String] = [:]
    /// What this turn typed into fields the planner sees only by their length; the planner is told.
    private var typedIntoHiddenFields = HiddenFieldTyping()
    /// Where each step of this turn was taken, by step, for the planner's next rounds. In memory, this turn only.
    private var turnScenes: [UUID: StepScene] = [:]
    /// The next round's answer, asked for before the screen settled, and the turn it belongs to.
    private var earlyRound: (call: EarlyPlannerRound, turn: UInt64)?
    /// The last step of this turn that ran, and whether the screen changed with it (`RepeatedStepGuard`).
    private var lastStepChangedScreen = true
    /// Where its text was read back, when it wrote one (`SeenDone`).
    private var lastStepWrittenField: ScreenElement?
    /// The last journal entry when the current turn began; nil when the journal was empty. What the planner is
    /// shown as done is only what came after it (`currentTurnHistory`).
    private var turnJournalBaseline: UUID?
    /// What the clause this request goes on with already did (`Transcript.continuesLastAction`).
    private var turnStepsDoneWhileSpeaking: [Action] = []
    /// The local steps this turn did.
    private var turnLocalSteps: [Action] = []
    /// M8: the kind of new item the turn's request asks for, when it asks for one (`NewItemRequest.requestedKind`).
    private var turnRequestedNewItem: NewItemKind?
    /// M8: a step of this turn sent Cmd+N (the request's own or the planner's) and it went through.
    private var turnPressedNewItemShortcut = false
    /// M8: the open item a step of this turn was kept from writing into; it never counts as the new one.
    private var turnRefusedOpenItem: ScreenElement?
    /// M16: what the request asked to fill in that is never typed ("Não preencho senha nem cartão."), until said.
    private var turnWithheldDataNotice: String?
    /// N2: the kinds of withheld data the turn's request asks to fill in; the model's question is kept from asking
    /// for them.
    private var turnWithheldKinds: [WithheldRequestData.Kind] = []
    /// M17: the request and the exchanges a turn continues, when it answers the model's question.
    private var turnConversation: OpenQuestion?
    /// M17: the model's question a turn ended with, waiting for the person's answer (the next request).
    private var openQuestion: OpenQuestion?
    /// The item this turn is about, when the person chose it at "Which one: …?" (`ItemQuestion`).
    private var turnChosenItem: ItemButtonFinder.Item?
    /// The one liked or saved before it, that "não, o de baixo" takes the act from (`ItemQuestion.done`).
    private var turnWrongItem: ItemButtonFinder.Item?
    /// Where the mouse was when the turn's request was routed (`pointerForItem`).
    private var turnPointer: Point?

    /// M17: a turn that ended with the model's question. The next request is the answer to it: that turn goes on
    /// with the request that was asked, the question and the answer, instead of starting from the answer alone.
    struct OpenQuestion: Sendable {
        /// The request the question was about, in the person's words.
        var request: String
        /// Earlier questions of the same request and their answers, oldest first.
        var exchanges: [PlannerRoundPolicy.Exchange]
        /// The question still waiting for an answer.
        var question: String
        /// Who may have asked, or answered before, whoever of them is less trusted: an answer does not vouch for a request.
        var speaker: RequestSpeaker
        var expiresAt: ContinuousClock.Instant
        /// What the model is told with the answer, for a question of the assistant's own (`WritingPlan.hint`).
        var hint: String?
        /// The videos or songs it asked about: an answer that says which one needs no model.
        var offer: ShownByName.Offer?
    }

    /// A new item that the request asks for, made by its own shortcut.
    private struct NewItemMade {
        var kind: NewItemKind
        var application: AppRef
        /// All that this request typed in it.
        var holds: String?
        /// It could not be made, or never showed itself: nothing of this request is typed for it any more.
        var isLost = false
    }

    /// What goes in that item.
    private struct ItemText {
        var title: String?
        /// Said word for word, with nothing for a model to write.
        var words: String?
        /// All of it is the person's own words.
        var isDictated = false
        var stream: AsyncThrowingStream<String, Error>?
        var isFromScreen = false
        /// What the model was asked (`WritingExcuse`).
        var asked = ""
        /// The same text, asked for once more.
        var again: () -> AsyncThrowingStream<String, Error>? = { nil }
    }

    /// "Cria uma nota" and "abre as Notas" may run while the person still says "… e escreve um poema": the rest of that speech is
    /// for the item, or for the application, that its beginning brought.
    private struct SpokenPart {
        /// When the clause was cut from the speech, which began before that.
        var cutAt: Date
        /// When what it asked for was there: a busy Mac may take long, and they may wait to see it before going on.
        var doneAt: Date
        var item: NewItemMade?
        var opened: AppRef?
        var launched = false
        var frontBefore: AppRef?
        var filled: ScreenElement?
        /// The longest silence before the next clause of the same speech.
        static let silence: TimeInterval = 20
    }

    /// What the person hears after refusing.
    static var declinedMessage: String { appText("Ok, não fiz isso.", "OK, I didn't do that.") }

    /// M17: how long a question waits for its answer; a request after that is a new one.
    static let openQuestionLifetime: Duration = .seconds(180)

    public init(
        dependencies: Dependencies,
        configuration: SessionCoordinatorConfiguration = SessionCoordinatorConfiguration(),
        applicationResolver: (any FastPathApplicationResolving)? = nil,
        system: HostSystem = .current
    ) {
        self.init(
            dependencies: dependencies,
            configuration: configuration,
            applicationResolver: applicationResolver,
            system: system,
            timeSource: .continuous
        )
    }

    /// Internal: the same coordinator with every limit of the loop on `timeSource` from the start (tests).
    init(
        dependencies: Dependencies,
        configuration: SessionCoordinatorConfiguration = SessionCoordinatorConfiguration(),
        applicationResolver: (any FastPathApplicationResolving)? = nil,
        system: HostSystem = .current,
        timeSource: TextModelWaitClock
    ) {
        self.timeSource = timeSource
        self.dependencies = dependencies
        self.configuration = configuration
        self.system = system
        self.applicationResolver = applicationResolver
        self.interruptDetector = ExecutionInterruptDetector(
            doubleEscapeWindow: configuration.doubleEscapeWindow,
            interruptOnMouseMove: configuration.interruptOnMouseMove,
            interruptOnMouseClick: configuration.interruptOnMouseClick,
            interruptOnKeyPress: configuration.interruptOnKeyPress
        )
    }

    // MARK: - Public API

    /// The concrete pipeline used by the app-shell invocation bridge.
    public var invocationVoicePipeline: VoicePipeline? {
        dependencies.voice as? VoicePipeline
    }

    /// Subscribes to monotonic timing events for latency measurement.
    public func subscribeTiming() async -> AsyncStream<LoopTimingEvent> {
        await timingBus.subscribe()
    }

    /// Updates silent mode at runtime.
    public func setSilentMode(_ silent: Bool) async {
        configuration.silentMode = silent
        if silent {
            await dependencies.voice.stopSpeaking()
        }
    }

    /// Starts listening to `voice.events` and `userActivity` streams. Idempotent
    /// while running, but single-use across a stop (L-R7-3): once `stop()` ran,
    /// further `start()` calls refuse and record `.alreadyStopped` in `startError`
    /// (the `VoiceIO` streams are single-consumer and cannot be re-subscribed).
    public func start(monitorVoice: Bool = true) {
        if hasStopped {
            startError = .alreadyStopped
            return
        }
        guard !isStarted else { return }
        isStarted = true

        // Not monitoring: whoever reads the voice already is its only reader. Taking `events` here would
        // start a second reading on a voice that begins one on access, and the two would split what is said.
        if monitorVoice {
            let voiceEvents = dependencies.voice.events
            voiceMonitorTask = Task { [weak self] in
                for await event in voiceEvents {
                    if Task.isCancelled { break }
                    await self?.handleVoiceEvent(event)
                }
            }
        }

        // Voice failures mid-listening ride the dedicated `errors` stream, not `events`:
        // without this subscription the coordinator would stay in `.listening` forever.
        let voiceErrors = dependencies.voice.errors
        voiceErrorMonitorTask = Task { [weak self] in
            for await error in voiceErrors {
                if Task.isCancelled { break }
                await self?.handleVoiceFailure(error)
            }
        }

        if let userActivity = dependencies.userActivity {
            activityMonitorTask = Task { [weak self] in
                for await event in userActivity {
                    if Task.isCancelled { break }
                    await self?.handleUserInputEvent(event)
                }
            }
        }
    }

    /// Stops background monitors, cancels any active turn, and hides the overlay. Idempotent
    /// and terminal (L-R7-3): after `stop()` this instance cannot be restarted — build a new
    /// coordinator for a new session (`SessionAssembly.makeSession` already does).
    ///
    /// `quietly`: it only judged words in doubt, and never took them. Nothing of it was shown, said or listened to, and by now
    /// the pill and the microphone may be of somebody who called: both are left alone. Whoever called looks at the same screen
    /// next, so its own look is over when this returns.
    public func stop(quietly: Bool = false) async {
        hasStopped = true
        isStarted = false
        if quietly { for cleanup in pendingTerminalCleanups { await cleanup.value } }
        // Fence and cancel in-flight detached terminal cleanups first (L-R6-3): stop()
        // must never let a late cleanup speak/teardown after shutdown.
        invalidateTerminalCleanups()
        voiceMonitorTask?.cancel()
        voiceMonitorTask = nil
        voiceErrorMonitorTask?.cancel()
        voiceErrorMonitorTask = nil
        activityMonitorTask?.cancel()
        activityMonitorTask = nil
        interruptedResetTask?.cancel()
        interruptedResetTask = nil
        escapeHintTask?.cancel()
        escapeHintTask = nil
        warmUpTask?.cancel()
        warmUpTask = nil
        endVerification()

        resolvePendingConfirmation(.cancelled)
        let observes = activeTurnTask != nil || panelSpeech != nil
        await cancelActiveTurnAndWait()
        guard !quietly else {
            dependencies.executor.stopMonitoring()
            if observes { await cancelPanelSpeech() }
            hasLeftQuietly = true
            return
        }
        await cancelPanelSpeech()
        await endListeningForStop()
        await dependencies.stopListener?.close()
        // The cancelled turn's body is abandoned, not awaited: its own clean-up may come after this returns.
        continuousRun = nil
        continuousRunGeneration = nil
        await dependencies.voice.stopSpeaking()
        await dependencies.voice.stopListening()
        launchDetachedObserverTeardown(token: nextTerminalCleanupToken())
        dependencies.executor.stopMonitoring()
        await transition(to: .idle, detail: nil)
        await dependencies.overlay.hide()
    }

    /// Triggers listening mode and runs parallel warm-up (observer + router) without blocking listening.
    public func beginListening(locale: String? = nil) async {
        if let confirm = dependencies.confirmPresent, !(await confirm()) {
            diagnose("listening skipped: session is not present")
            return
        }
        guard !hasStopped else { return }
        // New turn opens: fence off any detached terminal cleanup still in flight from a
        // previous turn so its late steps never reach the shared ports (L-R5-3).
        invalidateTerminalCleanups()
        // L-R7-1: the fresh listening window owns a fresh generation. The previous
        // (possibly watchdog-expired) generation stays fenced in
        // `expiredTurnGenerations` for the abandoned body, while the new generation
        // is clean — so a voice failure during THIS listening window is handled
        // instead of being dropped as belonging to the expired turn, and a stale
        // `transition(expectedGeneration:)` from the old turn can no longer land.
        activeTurnGeneration &+= 1
        endVerification()
        lastInterruptedGeneration = nil
        interruptedResetTask?.cancel()
        interruptedResetTask = nil

        if activeTurnTask != nil {
            await cancelActiveTurnAndWait()
        }
        // A continuous loop's stop-only microphone is closed before the request microphone opens.
        if continuousRun != nil { await dependencies.stopListener?.close() }

        panelSpeechWasCancelled = false
        let turnID = UUID()
        let startedAt = ContinuousClock().now
        activeTurnID = turnID
        activeTurnClock = TurnClock(turnID: turnID, startedAt: startedAt)
        latestPartialText = nil

        let generation = activeTurnGeneration
        await transition(to: .listening, detail: nil, expectedGeneration: generation)
        await emitTiming(stage: .trigger, detail: "listen")

        // Parallel warm-up: never blocks listening.
        warmUpTask?.cancel()
        let observer = dependencies.observer
        let router = dependencies.router
        warmUpTask = Task { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    await observer.beginActiveObservation()
                }
                group.addTask {
                    await router.warmUp()
                }
                group.addTask {
                    if let obs = try? await observer.currentObservation() {
                        await self?.storeWarmUpObservation(obs, for: turnID)
                    }
                }
            }
        }

        let targetLocale = locale ?? configuration.defaultLocale
        do {
            try await openMicrophone(locale: targetLocale)
        } catch is CancellationError {
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
        } catch {
            guard canContinueGeneration(generation) else { return }
            let specific = dependencies.voiceFailureMessage?(error)
            await publishFailure(
                error,
                detail: appText("Não consegui iniciar a escuta.", "I couldn't start listening."),
                message: specific,
                expectedGeneration: generation
            )
        }
    }

    /// ``stop()`` closes only a microphone that is open: one on its way would open after it, with nobody left to close it.
    private func openMicrophone(locale: String) async throws {
        guard !hasStopped else { throw CancellationError() }
        try await dependencies.voice.startListening(locale: locale, format: configuration.defaultAudioFormat)
        if hasStopped { await dependencies.voice.stopListening() }
    }

    /// Goes on listening after a request ended, unless another one started meanwhile. False when it did not.
    public func listenAgain() async -> Bool {
        guard state == .idle, !hasStopped else { return false }
        await beginListening()
        return state == .listening
    }

    /// Nobody said anything else: the microphone closes, and nothing is told to be interrupted.
    public func endListening() async {
        guard state == .listening else { return }
        let generation = activeTurnGeneration
        await dependencies.voice.stopListening()
        guard activeTurnGeneration == generation, state == .listening else { return }
        launchDetachedTeardownIfActive(generation: generation)
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
    }

    /// The panel opened for speech with its own microphone, so `beginListening` never runs: reads the screen and
    /// warms the model connections now, beside the microphone, so a plan can start while the person still talks.
    ///
    /// Returns at once. `handsOverPartials`: the panel calls `speculate(partial:)` itself (held shortcut).
    public func beginPanelSpeech(handsOverPartials: Bool) {
        guard !hasStopped else { return }
        isPanelListening = true
        guard panelSpeech == nil else { return }
        panelSpeechWasCancelled = false
        endVerification()
        var speech = PanelSpeech(handsOverPartials: handsOverPartials, hasScreen: activeTurnTask != nil)
        let id = speech.id
        let router = dependencies.router
        let observer = dependencies.observer
        speech.preparation = Task { [weak self] in
            // On as the capsule opens, so it is ready by the time the person stops talking.
            await observer.beginActiveObservation()
            guard !Task.isCancelled else {
                await self?.endObservationIfIdle()
                return
            }
            async let connections: Void = router.warmUp()
            await self?.readScreenForPanelSpeech(id)
            await connections
        }
        panelSpeech = speech
    }

    /// The panel closed or turned into the typing field before the speech became a request: the screen reading and
    /// the model call started for it end now.
    public func cancelPanelSpeech() async {
        guard !hasLeftQuietly else { return }
        lastSpeechEnd = Date()
        let speech = panelSpeech
        panelSpeech = nil
        isPanelListening = false
        panelSpeechWasCancelled = true
        speech?.preparation?.cancel()
        speech?.resuming?.cancel()
        speech?.pause?.cancel()
        pendingPreparedRoute = nil
        await dependencies.router.cancelSpeculation()
        await endObservationIfIdle()
    }

    private func endObservationIfIdle() async {
        guard activeTurnTask == nil, panelSpeech == nil else { return }
        await dependencies.observer.endActiveObservation()
    }

    /// The screen read as the panel opened is old by the end of the phrase. It is read again when the words stop changing,
    /// at most twice a phrase, so that the request finds it read instead of waiting for it.
    private func readScreenAtThePause(after transcript: Transcript) {
        guard let speech = panelSpeech, speech.hasScreen, activeTurnTask == nil, !transcript.isFinal else { return }
        speech.pause?.cancel()
        panelSpeech?.pause = nil
        guard speech.readings < Self.readingsPerPhrase, speech.readText != transcript.text else { return }
        let id = speech.id
        let ready = timeSource.now().advanced(by: transcript.endsSegment ? .zero : Self.speechPause)
        panelSpeech?.pause = Task { [weak self, timeSource] in
            if !transcript.endsSegment { guard (try? await timeSource.sleep(ready)) != nil else { return } }
            guard !Task.isCancelled else { return }
            await self?.readScreen(forSpeech: id, saying: transcript.text)
        }
    }

    private func readScreen(forSpeech id: UUID, saying text: String) async {
        guard panelSpeech?.id == id, activeTurnTask == nil, panelSpeech?.readText != text else { return }
        // Counted before the wait, so that a second one never starts beside it.
        panelSpeech?.readings += 1
        panelSpeech?.readText = text
        guard await !dependencies.observer.readWhileSpeaking(), panelSpeech?.id == id else { return }
        panelSpeech?.readings -= 1
    }

    /// The phrase became a request: the next one in the same panel counts from zero.
    private func endPhrase() {
        guard let speech = panelSpeech else { return }
        speech.pause?.cancel()
        let now = ProcessCPU.milliseconds()
        diagnose("speech readings=\(speech.readings) cpuMs=\(now - speech.cpuAtStart)")
        panelSpeech?.pause = nil
        panelSpeech?.readings = 0
        panelSpeech?.readText = nil
        panelSpeech?.cpuAtStart = now
    }

    private func readScreenForPanelSpeech(_ id: UUID) async {
        guard let observation = try? await currentObservationForLoop(), !Task.isCancelled,
              panelSpeech?.id == id, activeTurnTask == nil else { return }
        currentObservation = observation
        panelSpeech?.hasScreen = true
        guard let waiting = panelSpeech?.waiting else { return }
        let resuming = Task { await self.prepareRoute(forPartial: waiting) }
        panelSpeech?.resuming = resuming
        await resuming.value
        if panelSpeech?.id == id { panelSpeech?.resuming = nil }
    }

    /// Handles a partial or final transcript without blocking the caller for the whole turn.
    ///
    /// - Partials trigger router speculation only (never execute actions).
    /// - Finals during a pending confirmation are checked for yes/no before barge-in.
    /// - Finals during an active turn (without yes/no confirmation) barge in by cancelling the previous turn.
    public func handleTranscript(_ transcript: Transcript) async {
        if !transcript.isFinal, transcript.text.contains(where: \.isLetter) { speechStart.heardWords(at: timeSource.now()) }
        let saidSince = transcript.isFinal ? speechStart.end() : nil
        await processIncomingTranscript(transcript, awaitCompletion: false, saidSince: saidSince)
    }

    /// The words heard so far ended in a request that came here by another way (`runTurn`).
    public func endUtterance() {
        _ = speechStart.end()
        lastSpeechEnd = Date()
        // The shortcut came up over a question a clause of it already raised: the answer gets a microphone now.
        isPanelListening = false
        listenForAnswer()
    }

    /// Runs a finalized transcript to completion as a managed root turn task.
    ///
    /// Convenient for text triggers and deterministic tests. `createdItemApplication`: the app in which a new
    /// note, window or tab of this same request was already created while the person spoke (live speech). The
    /// rest of the request may then be written straight into it, as when the turn's own Cmd+N ran.
    public func runTurn(transcript: Transcript, createdItemApplication: AppRef? = nil) async {
        // Words in doubt that were left before their turn began.
        if hasStopped, transcript.goesOn == .perhaps { return }
        await processIncomingTranscript(transcript, awaitCompletion: true, createdItemApplication: createdItemApplication)
    }

    /// A clause said while the shortcut is still held, as a turn of its own. A plan drafted from what was said so far is
    /// for the final alone: the clause makes its own, and the draft ends here.
    public func runClauseTurn(transcript: Transcript) async {
        pendingPreparedRoute = nil
        await processIncomingTranscript(transcript, awaitCompletion: true)
    }

    /// Immediately cancels the active turn root task, transitions to `.interrupted`,
    /// holds that state for `interruptedDisplayDuration` (~1.5 s), then transitions to `.idle`.
    ///
    /// `keepsMicrophone`: the person is still holding the shortcut and talking (a stop said in the middle of a held
    /// request). The microphone and the recognizer belong to that hold, so they stay open; only the turn stops.
    public func interrupt(source: InterruptSource, keepsMicrophone: Bool = false) async {
        endVerification()
        guard isInterruptibleState || activeTurnTask != nil else { return }
        // Idempotency under concurrency: the first interrupt marks the bumped generation
        // synchronously (below, before any await), so a duplicate that enters during the
        // first one's teardown awaits returns here instead of publishing a second event.
        guard lastInterruptedGeneration != activeTurnGeneration else { return }

        // Interrupt fences off detached terminal cleanups still in flight (L-R5-3).
        invalidateTerminalCleanups()

        if activeTurnTask != nil || state == .thinking || state == .acting || state == .awaitingConfirmation {
            panelSpeech?.stoppedWork = true
        }

        let wasActive = activeTurnTask != nil
            || state == .listening
            || state == .thinking
            || state == .acting
            || state == .awaitingConfirmation
        let closesStopListener = continuousRun != nil

        interruptedResetTask?.cancel()
        interruptedResetTask = nil
        warmUpTask?.cancel()
        warmUpTask = nil

        activeTurnGeneration &+= 1
        endVerification()
        lastInterruptedGeneration = activeTurnGeneration
        // A plan drafted for a request that stops here is never used; without waiting for its end.
        pendingPreparedRoute = nil
        turnItemText = nil
        Task { [router = dependencies.router] in await router.cancelSpeculation() }
        let capturedTurnID = activeTurnID
        let taskToCancel = activeTurnTask
        activeTurnTask = nil
        if let taskToCancel { stoppedTurnTask = taskToCancel }

        resolvePendingConfirmation(.cancelled)
        taskToCancel?.cancel()
        // The stop-only microphone closes with the loop, before anything else may open the microphone.
        if closesStopListener { await dependencies.stopListener?.close() }
        await endListeningForStop()

        // Detached observer teardown with the 100 ms budget: a non-cooperative observer must
        // not hold the interrupt path hostage after state is published (L-R5-3). The token is
        // the one minted by `invalidateTerminalCleanups` above, so this cleanup is the current
        // one until the next turn/interrupt fences it off.
        launchDetachedObserverTeardown(token: terminalCleanupToken)

        // Emit the terminal timing marker before the first teardown await. The cancelled child
        // may otherwise finish first and clear the active clock, which would drop turnFinished.
        if let capturedTurnID {
            await emitTiming(stage: .turnFinished, turnID: capturedTurnID, detail: "interrupted:\(source.rawValue)")
        }

        diagnose("interrupted source=\(source.rawValue) reason=\(wasActive ? "duringTurn" : "idle")")
        // Publish interruption and switch state before awaiting slow teardown so UI reflects it immediately.
        await dependencies.eventBus.publish(.interrupted(source))
        await transition(to: .interrupted, detail: Self.interruptDetail(for: source))

        let stopVoiceTask = Task {
            await self.dependencies.voice.stopSpeaking()
        }
        if !keepsMicrophone, state == .listening || wasActive {
            await dependencies.voice.stopListening()
        }
        if let taskToCancel {
            await taskToCancel.value
            if stoppedTurnTask == taskToCancel { stoppedTurnTask = nil }
            // Over the words of the stop, unless another request took the pill since.
            if turnStoppedHalfway, activeTurnGeneration == lastInterruptedGeneration { await showStoppedHalfway() }
            turnStoppedHalfway = false
        }
        await stopVoiceTask.value

        if activeTurnID == capturedTurnID {
            activeTurnID = nil
            activeTurnClock = nil
        }

        scheduleInterruptedReset()
    }

    /// Exposed for `InputDriver.userActivity` consumers and unit tests.
    public func handleUserInputEvent(_ event: UserInputEvent) async {
        // Always track Escape presses so Esc×2 stays accurate across rapid transitions.
        if case .escapePressed = event {
            // A continuous loop stops on the first Esc: it only repeats a step the person asked for, and stopping
            // it is always safe.
            if continuousRun != nil, activeTurnTask != nil {
                _ = interruptDetector.consume(event)
                await interrupt(source: .escapeKey)
                return
            }
            guard let source = interruptDetector.consume(event) else {
                await showEscapeAgainHint()
                return
            }
            // The closing notice is said with the request over, whatever the state shows.
            guard isInterruptibleState || noticeSpeech != nil else { return }
            await interrupt(source: source)
            return
        }

        guard state == .acting, let source = interruptDetector.consume(event) else { return }
        await interrupt(source: source)
    }

    /// Handles a fatal listening failure from `VoiceIO.errors` (microphone/STT died
    /// mid-listen). Publishes `.failure` and moves to `.error` through the same
    /// `publishFailure` path as turn failures; stale errors arriving after a newer
    /// turn opened are dropped by the generation fence captured at delivery time.
    public func handleVoiceFailure(_ error: VersaillesError) async {
        let generation = activeTurnGeneration
        guard !expiredTurnGenerations.contains(generation) else { return }
        let specific = dependencies.voiceFailureMessage?(error)
        await publishFailure(
            error,
            detail: appText("A escuta foi interrompida.", "Listening was interrupted."),
            message: specific,
            expectedGeneration: generation
        )
    }

    /// Handles a `VoiceEvent` produced by `VoiceIO`.
    public func handleVoiceEvent(_ event: VoiceEvent) async {
        switch event {
        case let .transcript(transcript):
            await handleTranscript(transcript)
        case .endpointReached:
            await emitSpeechEndedOnce(detail: "endpoint")
        case .bargeInDetected:
            // While confirmation is pending, do not cancel on energy alone: wait for the transcript
            // so "sim"/"não" can resolve the confirmation instead of aborting the turn.
            if pendingConfirmation != nil {
                await dependencies.voice.stopSpeaking()
                return
            }
            if activeTurnTask != nil || state == .acting || state == .thinking {
                await interrupt(source: .voice)
            } else {
                await dependencies.voice.stopSpeaking()
            }
        case .userSpeechStarted:
            speechStart.heardVoice(at: timeSource.now())
        case .speechStarted, .speechFinished:
            break
        }
    }

    /// Returns whether an action step is currently executing (useful for concurrency invariants).
    public var isCurrentlyExecutingStep: Bool {
        isExecutingStep
    }

    /// What ran last was stopped, and nothing began since: true from the first moment of the stop.
    public var wasStopped: Bool { lastInterruptedGeneration == activeTurnGeneration }

    /// Returns whether a confirmation request is currently pending.
    public var hasPendingConfirmation: Bool {
        pendingConfirmation != nil
    }

    /// The question on the screen, for whoever takes a moment to read an answer to it (``handleAnswer(_:to:)``).
    public var pendingQuestion: UUID? { pendingConfirmation?.id }

    /// Whether `text` can only be an answer to that question.
    public func isAnswer(_ text: String) -> Bool { ConfirmationMatcher.isAnswer(text, to: pendingConfirmation?.act) }

    /// What is said now answers something: a confirmation, or the model's question that ended the turn before.
    public var isAsking: Bool {
        pendingConfirmation != nil || openQuestion.map { timeSource.now() < $0.expiresAt } == true
            || dependencies.recentRequest.question(now: timeSource.now()).map { $0.done == nil } == true
    }

    /// Who the safety gate takes a request for. One that answers a question is made by two voices, who asked and who answers,
    /// and the less trusted counts: asking in two goes is never easier than asking at once.
    private static func whoCounts(_ speaker: RequestSpeaker, answering question: OpenQuestion?, _ whichOne: ItemAnswered?) -> RequestSpeaker {
        whichOne?.speaker(speaker) ?? question.map { speaker.lessTrusted($0.speaker) } ?? speaker
    }

    /// "Para" said where nothing of it reaches a turn: the question ends all the same.
    public func dropWhichOne() { _ = dependencies.recentRequest.takeQuestion(now: timeSource.now(), wasOpen: true) }

    /// What `transcript` says to "Which one: …?", when that is what it does. The question is over either way: what is not
    /// understood is a request like any other, and is not asked about again. Over sound, only words measured as somebody's
    /// in the room answer.
    private func answerToWhichOne(_ transcript: Transcript) -> ItemAnswered? {
        guard transcript.measured != .loudspeaker else { return nil }
        let isOpen = transcript.origin == .openMicrophone
        // Called by name, the words were taken a moment ago too.
        guard let question = dependencies.recentRequest.takeQuestion(now: timeSource.now(), wasOpen: isOpen || transcript.origin == .wakePhrase),
              pendingConfirmation == nil,
              !isOpen || transcript.isDeliberate || transcript.measured?.isSomebodyNear == true
                || transcript.conversation == nil && transcript.soundWhileSaid == false,
              let (answer, isNamed, reply) = Self.reply(to: question, in: transcript),
              // "Para tudo" takes the request back by stopping, as with no question.
              reply != .refuses || !Self.isImmediateStopCommand(normalized: TextNormalizer.normalize(answer.text)) else { return nil }
        diagnose("which one answered refused=\(reply == .refuses)")
        return ItemAnswered(question: question, reply: reply, heard: answer, isNamed: isNamed)
    }

    /// "Versailles, o do Caio" is "o do Caio", said to the assistant and to nobody else in the room. Where it was heard stays what it
    /// was: the name makes nobody more trusted.
    private static func reply(to question: ItemQuestion, in transcript: Transcript) -> (answer: Transcript, isNamed: Bool, reply: ItemQuestion.Reply)? {
        var answer = transcript
        let words = WakePhraseDetector(settings: .load()).wordsAfterTheName(in: transcript.text)
        if let words { answer.text = words }
        return question.reply(to: answer.text, isOpen: transcript.origin == .openMicrophone && words == nil).map { (answer, words != nil, $0) }
    }

    /// "Não, o da Débora" to a question about an item refuses it and does the same to another one, as if it had been chosen: who
    /// asked first still counts, and the gate asks again.
    private func another(_ transcript: Transcript, than act: ItemAct?) -> ItemAnswered? {
        guard let act, let own = act.item, case .item? = turnIntent, let screen = currentObservation?.snapshot, let asked = currentRequestText,
              let (request, isLoose) = act.another(in: transcript.text, isOpen: transcript.origin == .openMicrophone) else { return nil }
        let finder = ItemButtonFinder(screen)
        guard !finder.mayBeAnother(request), case let .press(item) = finder.find(request),
              // A word alone is the name of who wrote one of them, and never what a post says.
              !isLoose || ItemQuestion.names(item, in: request),
              finder.again(own, for: request.action)?.button.id != item.button.id,
              let question = ItemQuestion(request, said: asked, by: currentSpeaker, items: [own, item], on: screen) else { return nil }
        return ItemAnswered(question: question, reply: .picks(.item(item)), heard: transcript)
    }

    /// Words said to the question `id`. It may be gone when they get here: an answer is then nobody's, and no request. Returns the turn
    /// of a request that took its place, for whoever has another one waiting.
    @discardableResult
    public func handleAnswer(_ transcript: Transcript, to id: UUID) async -> Task<Void, Never>? {
        // A stop that got here first is for these words too: they were on their way when it came.
        guard lastInterruptedGeneration != activeTurnGeneration else { return nil }
        guard pendingConfirmation?.id == id || !ConfirmationMatcher.isAnswer(transcript.text, to: endedQuestion?.id == id ? endedQuestion?.act : nil)
            || StopPhrases.stopsTheAssistant(transcript.text) else {
            diagnose("confirmation answer ignored reason=theQuestionIsGone")
            return nil
        }
        let before = activeTurnGeneration
        await handleTranscript(transcript)
        return activeTurnGeneration == before ? nil : activeTurnTask
    }

    /// Resolves the currently pending confirmation from a physical/UI action if one is active.
    public func resolveConfirmation(id: UUID, approved: Bool) {
        guard pendingConfirmation?.id == id else { return }
        resolvePendingConfirmation(approved ? .approved : .declined)
    }

    // MARK: - Turn Dispatch

    /// The first Esc while a request runs (thinking or acting): the pill says, for the Esc×2 window, that a second
    /// Esc stops it, then gets its own words back unless the state moved on meanwhile.
    private func showEscapeAgainHint() async {
        await drawing?.value
        guard activeTurnTask != nil, state == .thinking || state == .acting else { return }
        let hintState = state
        let sequence = stateSequence
        let previous = lastOverlayDetail
        diagnose("escape hint shown state=\(hintState.rawValue)")
        await dependencies.overlay.show(state: hintState, detail: SpokenMessages.pressEscapeAgainToStop())
        escapeHintTask?.cancel()
        let clock = timeSource
        let deadline = clock.now().advanced(by: configuration.doubleEscapeWindow)
        escapeHintTask = Task { [weak self] in
            do { try await clock.sleep(deadline) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.endEscapeAgainHint(state: hintState, sequence: sequence, previous: previous)
        }
    }

    private func endEscapeAgainHint(state hintState: AgentState, sequence: UInt64, previous: String?) async {
        await drawing?.value
        guard state == hintState, stateSequence == sequence else { return }
        await dependencies.overlay.show(state: hintState, detail: previous)
    }

    private var isInterruptibleState: Bool {
        switch state {
        case .listening, .thinking, .acting, .awaitingConfirmation:
            return true
        case .idle, .interrupted, .error:
            return false
        }
    }

    /// Something of the assistant is under way, or was just stopped: a stop is for it, never for a player.
    private var isAtWork: Bool { hasWorkToStop || state == .interrupted }

    /// Something runs, a question waits, or this same speech just stopped something. Shown as stopped is not enough: a
    /// pause after "cancela" shows it with nothing stopped, and "a reunião das três" may still come.
    private var hasWorkToStop: Bool {
        activeTurnTask != nil || continuousRun != nil || pendingConfirmation != nil
            || state == .thinking || state == .acting || state == .awaitingConfirmation
            || openQuestion.map { timeSource.now() < $0.expiresAt } == true
            || panelSpeech?.stoppedWork == true
    }

    /// Read from the journal, which every session of the app writes: the "pare" usually comes in a new one.
    private func justActed() async -> Bool {
        guard let last = await dependencies.journal.entries().last else { return false }
        return Date().timeIntervalSince(last.recordedAt) <= configuration.stopAfterStepWindow
    }

    /// What is a stop only because of what goes on. "Versailles, pode cancelar" is about what runs. "Pode cancelar" asks for
    /// nothing with no name in a microphone left open, where it is said to somebody there, nor right after the assistant's
    /// last step, which is over, unless a button that cancels is in front. At any other time it may be about such a button.
    private func isAStopNow(_ transcript: Transcript) async -> Bool {
        let normalized = TextNormalizer.normalize(transcript.text)
        // "Hold on a second", "cancele isso": over sound, a video may have said it.
        guard !hasWorkToStop else {
            return StopPhrases.isAboutWhatRuns(normalized: normalized) || !transcript.mayBeTheLoudspeaker && StopPhrases.onlyStopsTheWork(transcript.text)
        }
        let words = TextNormalizer.words(normalized)
        guard StopPhrases.asksOnlyToCancel(normalized: words.dropFirst(Addressing.lengthOfTheName(words)).joined(separator: " ")) else {
            return false
        }
        if transcript.origin == .openMicrophone, !Addressing.saysTheName(words) { return true }
        guard state != .interrupted else { return true }
        guard await justActed() else { return false }
        // What that step opened may be what the person wants cancelled.
        guard let screen = await screenAfterTheLastStep() else { return true }
        return !StopPhrases.showsACancel(on: screen)
    }

    /// The last reading of the screen. One still on its way is waited for and left where it is, for the request that may follow.
    private func screenAfterTheLastStep() async -> AccessibilitySnapshot? {
        if let pending = verification, let left = await pending.value { return left.snapshot }
        return try? await currentObservationForLoop().snapshot
    }

    /// A request that starts no turn still ends: whoever waits for the session to come to rest is told (the test
    /// mode sat for 45 s on a "pausa" that published no state at all, 21/12/2026).
    private func endRequestWithNothingToDo() async {
        endVerification()
        guard state == .idle else {
            await transition(to: .idle, detail: nil)
            return
        }
        await dependencies.eventBus.publish(.stateChanged(.idle))
    }

    /// "pausa" alone with nothing of the assistant running: the player on screen, or the system's media key, when
    /// there is a sign that something plays; otherwise nothing at all. No model is asked.
    private func pausePlayer(
        turnID: UUID, turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async {
        await dependencies.router.cancelSpeculation()
        await dependencies.voice.stopSpeaking()
        if state == .listening { await dependencies.voice.stopListening() }
        let observation = try? await screenForNewRequest().update
        let playing = await dependencies.mediaPlayback?.isAudioPlaying()
        guard canContinueGeneration(generation) else { return }
        if let observation { currentObservation = observation }
        var steps: [Action] = []
        if ScreenIntentResolver.somethingIsPlaying(on: observation?.snapshot, audioPlaying: playing),
           case let .actions(actions) = ScreenIntentResolver().resolve(
               .media(.pause), on: observation?.snapshot, audioPlaying: playing) {
            steps = actions
        }
        var detail = "stopped"
        if !steps.isEmpty {
            await transition(to: .thinking, detail: nil, expectedGeneration: generation)
            detail = "done"
        }
        for action in steps {
            var step = ActionStep(
                id: UUID(), action: action, origin: .fastPath,
                provenance: TurnRouterEngine.provenance(
                    for: action, snapshot: observation?.snapshot, snapshotGeneration: observation?.generation))
            step.movesThePlayer = ScreenIntentResolver.movesThePlayer(action, for: .media(.pause), on: observation?.snapshot)
            let result = await runSingleStep(
                step, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation)
            guard case .continueTurn = result else {
                detail = "stopped"
                if case let .failure(_, userMessage, _, _) = result {
                    detail = "failed"
                    await presentFailure(userMessage, generation: generation)
                }
                break
            }
        }
        guard canContinueGeneration(generation) else { return }
        launchDetachedTeardownIfActive(generation: generation)
        await emitTiming(stage: .turnFinished, turnID: turnID, detail: detail)
        if state == .idle {
            await endRequestWithNothingToDo()
        } else {
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
        }
    }

    private func storeWarmUpObservation(_ observation: ObservationUpdate, for turnID: UUID) {
        guard activeTurnID == turnID, currentObservation == nil else { return }
        currentObservation = observation
    }

    private func processIncomingTranscript(
        _ transcript: Transcript, awaitCompletion: Bool, createdItemApplication: AppRef? = nil,
        saidSince: ContinuousClock.Instant? = nil
    ) async {
        if let confirm = dependencies.confirmPresent, !(await confirm()) {
            diagnose("turn dropped: session is not present")
            return
        }
        if !transcript.isFinal {
            // The draft starts from the words the final will be read as.
            let isAnswer = pendingConfirmation != nil || openQuestion != nil
            await handlePartialTranscript(isAnswer ? transcript : FastPathEngine(appResolver: applicationResolver).asAnOrder(FastPathEngine().restored(transcript)))
            return
        }

        finalTranscriptsReceived += 1
        ownSpeech = UUID()
        currentMentionedApplications = transcript.mentionedApplications
        let pendingSpeculation = self.pendingPreparedRoute
        self.pendingPreparedRoute = nil

        // "Versailles recebeu dez milhões de visitantes": the name was only the subject, and nothing is asked. "Versailles, arrasou" is said
        // to it. Over the sound of this Mac, that and a remark with the order only after it may be a video's ("Versailles, acabou o café,
        // abre o site").
        if transcript.origin == .wakePhrase, CalledByName.tellsAboutTheName(transcript.text)
            && (transcript.mayBeTheLoudspeaker || SmallTalk.read(transcript.text) == nil) || transcript.mayBeTheLoudspeaker
            && CalledByName.reading(of: transcript.text, paused: true) != .request
            && (LongerSentence.asksAfterARemark(transcript.text) || CalledByName.saysOnlyHow(transcript.text, paused: true)) {
            diagnose("set aside reason=aboutTheName")
            await dependencies.router.cancelSpeculation()
            if activeTurnTask == nil, pendingConfirmation == nil { await endRequestWithNothingToDo() }
            return
        }

        // Words that answer it are for the assistant.
        let isUnaddressed = transcript.goesOn == .perhaps
        // "Para baixo", said to a question, answers nothing: the page moves, and the question goes on waiting.
        let way = isUnaddressed ? nil : FastPathEngine().wayAlone(in: transcript)
        if let way, pendingConfirmation != nil { return await scrollUnderTheQuestion(way) }
        var whichOne = isUnaddressed || way != nil ? nil : answerToWhichOne(transcript)

        // Stop and exact confirmation replies are handled before turn startup. The transcript
        // event is published in these branches here; for a new turn it is published inside the
        // managed turn task, after `activeTurnTask` has already been registered.
        let normalized = TextNormalizer.normalize(transcript.text)

        // 0. A stop with nothing of the assistant running has nothing to stop: "pausa", "para" or "pare" alone
        // pause what is playing (a turn of its own, below), and any other ends right here.
        var pausesPlayer = false
        // "Pausa", said to "which of the videos?", is of what plays: the question is forgotten, and is no work to stop.
        if openQuestion?.offer != nil, !isUnaddressed, transcript.measured != .loudspeaker, StopPhrases.isBarePause(normalized: normalized, config: .default),
           !StopPhrases.isBareAssistantStop(normalized: normalized, config: .default) { openQuestion = nil }
        // Read once: with something running or a question on the screen, "cancela" stops whatever comes after it.
        let unfollows = asksToUnfollow(transcript)
        // "Pode cancelar esse", right after something done, may be of that: the model reads it. A stop said alone never comes marked
        // (`mayGoOn`).
        var stops = false
        if !unfollows, !isUnaddressed {
            stops = StopPhrases.isStop(normalized: normalized, config: .default, isAtWork: hasWorkToStop,
                                       isQuestion: StopPhrases.endsAsAQuestion(transcript.text))
            if !stops { stops = await isAStopNow(transcript) }
        }
        if stops, !isAtWork, whichOne == nil {
            var isBare = StopPhrases.isBarePause(normalized: normalized, config: .default)
            // "pare" just after the assistant's last step is for the assistant, which already finished: the key
            // toggles, and would start what the person wants stopped.
            if isBare, StopPhrases.isBareAssistantStop(normalized: normalized, config: .default),
               await justActed() {
                isBare = false
            }
            if state == .idle || state == .error {
                guard isBare else {
                    openQuestion = nil
                    await dependencies.eventBus.publish(.transcript(transcript))
                    await endRequestWithNothingToDo()
                    return
                }
                pausesPlayer = true
            } else if isBare, state == .listening {
                // Its own microphone heard the word: a player to pause, or else the listening is what stops.
                let playing = await dependencies.mediaPlayback?.isAudioPlaying()
                pausesPlayer = !isAtWork && ScreenIntentResolver.somethingIsPlaying(
                    on: currentObservation?.snapshot, audioPlaying: playing)
            }
        }

        // A sentence of a video that starts as a stop does ("espera que eu vou te mostrar") stops nothing, and asks for nothing.
        let isBareStop = StopPhrases.stopsTheAssistant(transcript.text)
        if transcript.measured == .loudspeaker, !isBareStop, stops || unfollows {
            diagnose("stop ignored reason=loudspeaker")
            return
        }

        // 1. Unambiguous stop commands ("para", "pare", "interrompe", "stop", "halt", "abort")
        // always interrupt immediately, even while confirmation is pending: there, a longer one that a video may have said
        // does not.
        var stopsNow = !pausesPlayer && whichOne == nil && !unfollows && Self.isImmediateStopCommand(normalized: normalized)
        if stopsNow, !isBareStop, pendingConfirmation != nil { stopsNow = await !mayBeThisMacsOwnSound(transcript) }
        if stopsNow {
            openQuestion = nil
            await dependencies.eventBus.publish(.transcript(transcript))
            if isInterruptibleState || activeTurnTask != nil {
                await interrupt(source: .voice, keepsMicrophone: transcript.providerID == LiveSpeechCoordinator.clauseProviderID || dependencies.keepsMicrophoneOnVoiceStop?() == true)
            } else if state == .idle {
                await endRequestWithNothingToDo()
            }
            return
        }

        // 2. Check pending confirmation rule ("sim"/"não") BEFORE treating a final utterance as barge-in.
        let answer: (PendingConfirmation) async -> StretchEnd = { [self] pending in
            var transcript = transcript
            // Said with the name, in a microphone that heard the name too: the rest is the answer.
            if transcript.origin == .openMicrophone,
               let words = WakePhraseDetector(settings: .load()).wordsAfterTheName(in: transcript.text),
               ConfirmationMatcher.isAnswer(words, to: pending.act) || pending.act?.isCorrected(by: words) == true {
                transcript.text = words
                transcript.origin = .wakePhrase
            }
            let classification = ConfirmationMatcher.classify(
                transcript.text,
                to: pending.act,
                evaluation: pending.evaluation,
                voiceAllowed: pending.voiceAllowed,
                expectedTerms: pending.expectedTerms
            )
            if classification == .approve || classification == .reject, transcript.origin != .shortcut, transcript.origin != .typed,
               isOwnVoice(transcript.text, began: saidSince, over: pending) {
                diagnose("confirmation answer ignored reason=ownVoice")
                return .turnOver
            }
            // What this Mac said answers nothing, not even no.
            if transcript.measured == .loudspeaker {
                diagnose("confirmation answer ignored reason=loudspeaker")
                return .turnOver
            }
            // A request that a video may have made does not take the place of the question.
            if classification == .bargeIn, await mayBeThisMacsOwnSound(transcript) {
                diagnose("confirmation answer ignored reason=soundPlaying")
                return .turnOver
            }
            // With the shortcut held, the question is the one there was when it went down (`answer(_:to:)`).
            if classification == .approve, transcript.origin != .shortcut, transcript.origin != .typed,
               let saidSince, saidSince < pending.since {
                await sayHowToAnswer(pending.id, reason: "saidBeforeTheQuestion")
                return .turnOver
            }
            if classification == .approve, let missing = await missing(transcript, pending) {
                await sayHowToAnswer(pending.id, reason: missing.rawValue)
                return .turnOver
            }
            guard pendingConfirmation?.id == pending.id else { return .turnOver }
            switch classification {
            case .approve:
                await dependencies.eventBus.publish(.transcript(transcript))
                resolvePendingConfirmation(.approved)
                return .turnOver
            case .reject:
                await dependencies.eventBus.publish(.transcript(transcript))
                resolvePendingConfirmation(.declined)
                return .turnOver
            case .nonAuthorizingAffirmative:
                // Never barge in on an affirmative that policy refuses to accept via voice.
                await dependencies.eventBus.publish(.transcript(transcript))
                await sayHowToAnswer(pending.id, reason: "notByVoice")
                return .turnOver
            case .bargeIn:
                // Words that may be for somebody else choose nothing.
                whichOne = isUnaddressed ? nil : another(transcript, than: pending.act)
                // "Não, obrigado", "não reposta": it is only a no, and asks for nothing else.
                if whichOne == nil, pending.act?.isRefused(by: transcript.text) == true {
                    await dependencies.eventBus.publish(.transcript(transcript))
                    resolvePendingConfirmation(.declined)
                    return .turnOver
                }
                // Compound or unrelated text counts as "não" for the pending action and then
                // starts a fresh turn with that same sentence. Record the decline before the
                // generation bump below: once the new turn owns the generation, the old turn's
                // post-confirmation guard returns `.stopTurnInterrupted` ahead of the journal
                // record and the decline would be lost.
                let declinedStep = pending.request.step
                resolvePendingConfirmation(.declined)
                await dependencies.journal.record(
                    step: declinedStep,
                    outcome: .skipped(reason: "confirmation declined"),
                    duration: .zero,
                    effectApplied: false
                )
                await dependencies.eventBus.publish(
                    .stepFinished(declinedStep, .skipped(reason: "confirmation declined"))
                )
                // Nor does a request begin after a stop that came meanwhile.
                guard lastInterruptedGeneration != activeTurnGeneration else { return .turnOver }
            }
            return .goesOn
        }
        if let pending = pendingConfirmation {
            switch await answer(pending) {
            case .goesOn: break
            case .turnOver: return
            }
        }

        await take(
            transcript, awaitCompletion: awaitCompletion, createdItemApplication: createdItemApplication, pendingSpeculation: pendingSpeculation,
            isUnaddressed: isUnaddressed, way: way, whichOne: whichOne, pausesPlayer: pausesPlayer, stops: stops)
    }

    /// The second part of `processIncomingTranscript`: the words are no answer to a question of the screen. They stop what runs, or are a request.
    private func take(
        _ transcript: Transcript,
        awaitCompletion: Bool,
        createdItemApplication: AppRef?,
        pendingSpeculation: PendingPreparedRoute?,
        isUnaddressed: Bool,
        way: Action?,
        whichOne: ItemAnswered?,
        pausesPlayer: Bool,
        stops: Bool
    ) async {
        // 3. Remaining stop phrases (e.g. "cancela", "pode parar") interrupt when no confirmation is pending.
        // Said to the model's question, "cancela" and "espera" drop the request: the turn says so and ends.
        // Words that may be for somebody else are no answer, and the question still waits for one.
        let continuedQuestion = isUnaddressed || way != nil ? nil : openQuestion.flatMap { asked -> OpenQuestion? in
            let engine = FastPathEngine(appResolver: applicationResolver)
            if let offer = asked.offer, RecentConversation.isAnotherOrder(transcript, than: offer, with: engine) { return nil }
            return timeSource.now() < asked.expiresAt
                && !RecentConversation.isAnotherRequest(transcript.text, than: asked.request, question: asked.question, with: engine) ? asked : nil
        }
        let refusesQuestion = continuedQuestion != nil && RequestRefusal.dropsRequest(transcript.text)
        if !pausesPlayer, !refusesQuestion, whichOne == nil, stops {
            openQuestion = nil
            await dependencies.eventBus.publish(.transcript(transcript))
            if isInterruptibleState || activeTurnTask != nil {
                await interrupt(source: .voice, keepsMicrophone: transcript.providerID == LiveSpeechCoordinator.clauseProviderID || dependencies.keepsMicrophoneOnVoiceStop?() == true)
            } else if state == .idle {
                await endRequestWithNothingToDo()
            }
            return
        }

        // M17: a request right after the model's question is its answer; the turn goes on with what was asked.
        if !isUnaddressed, way == nil { openQuestion = nil }

        // "Resumo que está escrito aqui": from here on, the model and the safety gate read it as it was said. The answer to a
        // question stays as it was heard.
        let said = continuedQuestion == nil && whichOne == nil ? rightAfter(transcript) : transcript
        // Nor is an order read into words that nobody knows whom they are for.
        let goesOn = isUnaddressed || continuedQuestion == nil && !pausesPlayer && whichOne == nil
            && dependencies.recentRequest.conversation.mayAnswer(transcript.text, locale: transcript.locale, now: timeSource.now())
        let heard = continuedQuestion == nil && !goesOn && whichOne == nil
            ? FastPathEngine().restored(said, inABrowser: applicationResolver?.isBrowserInFront()) : said
        // "mais 10" right after a skip: from here on, the request is the whole one it stands for. "Por gentileza" is no part of an order that
        // this Mac does by itself; anything else goes on as it was said.
        let transcript = whichOne?.transcript ?? (continuedQuestion != nil || pausesPlayer || goesOn ? heard : FastPathEngine(appResolver: applicationResolver).asAnOrder(
            FastPathEngine().wholeRequest(heard, after: dependencies.recentRequest.line(now: timeSource.now())) ?? heard))

        // Only a new turn replaces the person's request: a "sim"/"não" to a confirmation, or a stop, is not a
        // request, and the turn's next steps keep being judged with the original words (rodada 4).
        // Every earlier answer goes with it: a "não" said two questions ago still takes the request back.
        currentRequestText = continuedQuestion.map { asked in
            ([asked.request] + asked.exchanges.map(\.answer) + [transcript.text]).joined(separator: "\n")
        } ?? transcript.text
        // Until the turn reads whether this Mac plays sound, a call by name is judged as if it did.
        currentSpeaker = Self.whoCounts(transcript.speaker(soundPlaying: nil), answering: continuedQuestion, whichOne)
        // A new request starts a new reading: the previous turn's page score does not carry over here (the
        // gate's taint tracker keeps the session-wide record).
        turnScreenInstructionScore = 0
        scoredObservationKey = nil

        // 4. Barge-in/new turn. Register `activeTurnTask` before the first await in this path.
        // The new root task itself cancels and waits for the previous root, preserving strict
        // serial execution without reopening the startup race. Opening the new turn fences off
        // any detached terminal cleanup still in flight from the previous turn (L-R5-3).
        invalidateTerminalCleanups()
        interruptedResetTask?.cancel()
        interruptedResetTask = nil
        warmUpTask?.cancel()
        warmUpTask = nil

        activeTurnGeneration &+= 1
        let generation = activeTurnGeneration
        let previousTurnTask = activeTurnTask
        // Reuse the speculative clock only when there is no prior root turn. During barge-in
        // the existing clock belongs to the turn being cancelled and must never be recycled.
        let reusesSpeculativeClock = previousTurnTask == nil
        let turnID = reusesSpeculativeClock ? (activeTurnID ?? UUID()) : UUID()
        let clock = reusesSpeculativeClock
            ? (activeTurnClock ?? TurnClock(turnID: turnID, startedAt: ContinuousClock().now))
            : TurnClock(turnID: turnID, startedAt: ContinuousClock().now)
        activeTurnID = turnID
        var updatedClock = clock
        if updatedClock.speechEndedAt == nil {
            updatedClock.speechEndedAt = ContinuousClock().now
        }
        activeTurnClock = updatedClock
        latestPartialText = nil

        // Reuse only on exact final identity (RT3b-aligned): a partial that is merely a
        // prefix of a longer final must re-route, so newly spoken words are never dropped.
        // A draft made before part of the request ran would do that part again.
        let preparedRoute = continuedQuestion != nil || whichOne != nil || transcript.continuesLastAction ? nil : pendingSpeculation.flatMap { pending in
            Self.preparedRoute(pending, appliesToFinalTranscript: transcript.text) ? pending.route : nil
        }
        let publishesBargeInInterruption = previousTurnTask != nil
        let turnTask = Task { [weak self, whichOne] in
            guard let self else { return }
            await self.executeTurn(
                transcript: transcript,
                heard: heard,
                turnID: turnID,
                generation: generation,
                previousTurnTask: previousTurnTask,
                publishesBargeInInterruption: publishesBargeInInterruption,
                preparedRoute: preparedRoute,
                createdItemApplication: createdItemApplication,
                continuedQuestion: continuedQuestion,
                whichOne: whichOne,
                pausesPlayer: pausesPlayer
            )
        }
        activeTurnTask = turnTask

        if awaitCompletion {
            await turnTask.value
        }
    }

    /// `transcript`, marked when it has no name and comes right after an exchange: the model is then told of it. The same for a draft
    /// and for the final, or the draft would never be used.
    private func rightAfter(_ transcript: Transcript) -> Transcript {
        guard transcript.goesOn == nil, transcript.origin == .openMicrophone,
              dependencies.recentRequest.conversation.isRightAfter(now: timeSource.now()) else { return transcript }
        var transcript = transcript
        transcript.goesOn = .surely
        return transcript
    }

    /// What a yes that does not count is short of.
    private enum MissingProof: String {
        case notKnownToBeThePerson
        /// Said with the name before it, it would count.
        case theName
    }

    /// What a yes in `transcript` lacks to answer `pending` (`SpokenApproval`), if anything. The transcript knows what was
    /// heard while its words were said; when nobody watched, the question did.
    private func missing(_ transcript: Transcript, _ pending: PendingConfirmation) async -> MissingProof? {
        if transcript.origin == .shortcut || transcript.origin == .typed { return nil }
        // Who measured the words when they were heard knows best; only words nobody measured are measured here.
        var measured = transcript.measured
        if measured == nil {
            let quiet: Bool = switch (transcript.conversation, transcript.soundWhileSaid) {
            case (.silence, _), (nil, false): true
            case (.playing, _), (nil, true): false
            case (nil, nil): await pending.quiet?.wasQuiet() ?? false
            }
            measured = quiet ? .silence : await measure(transcript.text, transcript.wordTimes)
        }
        return missing(transcript.origin, transcript.text, measured: measured, pending)
    }

    private func missing(_ origin: RequestOrigin, _ words: String, measured: MeasuredVoice?, _ pending: PendingConfirmation) -> MissingProof? {
        func counts(_ origin: RequestOrigin) -> Bool {
            SpokenApproval.counts(origin, inSilence: measured == .silence, inTheRoom: measured == .room, requestedBy: currentSpeaker,
                                  evaluation: pending.evaluation, words: words, act: pending.act)
        }
        if counts(origin) { return nil }
        return pending.evaluation?.voiceApproval == .byName && counts(.wakePhrase) ? .theName : .notKnownToBeThePerson
    }

    /// An output left open that plays nothing, as a paused video's, is silence.
    private func measure(_ words: String, _ times: [UInt64]?) async -> MeasuredVoice? {
        guard let times, !times.isEmpty else { return nil }
        return await dependencies.measureVoice?(words, times)
    }

    /// The loudspeaker's last word is still in the room this long after it.
    private static let echoTail: Duration = .milliseconds(500)

    /// Whether an answer may be the assistant's own voice: the question it reads out has these very words, and it was
    /// not over when they began.
    private func isOwnVoice(_ words: String, began: ContinuousClock.Instant?, over pending: PendingConfirmation) -> Bool {
        guard let aloud = pending.aloud else { return false }
        if let end = pending.aloudUntil, let began, began >= end + Self.echoTail { return false }
        func spaced(_ text: String) -> String { " " + WakeText.tokens(in: text).map(\.normalized).joined(separator: " ") + " " }
        return spaced(aloud).contains(spaced(words))
    }

    private func questionWasRead(_ id: UUID) {
        guard pendingConfirmation?.id == id else { return }
        pendingConfirmation?.aloudUntil = timeSource.now()
    }

    /// The question says what answers it by voice: the word, alone or after the name, once a microphone hears it and only if a
    /// yes could count; or the shortcut.
    private func inviteSpokenAnswer(to id: UUID) async {
        guard let pending = pendingConfirmation, pending.id == id, turnRequest?.transcript.origin != .typed else { return }
        let needed = SpokenApproval.needed(pending.evaluation, voiceAllowed: pending.voiceAllowed)
        guard needed >= .byName else { return await inviteTheShortcut(to: id) }
        let hears: Bool
        if turnRequest?.transcript.conversation != nil || voiceMonitorTask != nil {
            hears = true
        } else if requestStop != nil {
            hears = await dependencies.stopListener?.isListening == true
        } else {
            hears = false
        }
        guard hears else { return }
        // A request made over sound is not approved in silence (`SpokenApproval.counts`).
        if currentSpeaker == .loudspeaker, await dependencies.mediaPlayback?.isAnySoundPlaying() == false {
            return await inviteTheShortcut(to: id)
        }
        guard pendingConfirmation?.id == id else { return }
        await dependencies.overlay.inviteSpokenAnswer(SpokenMessages.answerByVoice(after: needed == .alone ? nil : calledName), to: id)
    }

    /// Nothing is said when no shortcut can be held, or when only the button answers.
    private func inviteTheShortcut(to id: UUID) async {
        guard pendingConfirmation?.id == id else { return }
        let text = configuration.answerShortcut.flatMap { shortcut in
            wordsWithTheShortcut().map { SpokenMessages.answerWithTheShortcut(shortcut, saying: $0) }
        }
        if let text { await dependencies.overlay.inviteSpokenAnswer(text, to: id) }
    }

    /// The name the person chose to call by.
    private var calledName: String { WakeSettings.load().phrases.first ?? "Versailles" }

    /// A yes that does not count leaves the question where it is; the pill says, once, what answers it.
    private func sayHowToAnswer(_ id: UUID, reason: String) async {
        diagnose("confirmation answer ignored reason=\(reason)")
        guard pendingConfirmation?.id == id, pendingConfirmation?.gaveHint == false else { return }
        pendingConfirmation?.gaveHint = true
        await dependencies.overlay.showConfirmationHint(
            reason == MissingProof.theName.rawValue ? SpokenMessages.howToConfirm(calling: calledName)
                : SpokenMessages.howToConfirm(shortcut: configuration.answerShortcut, saying: wordsWithTheShortcut()))
    }

    private func wordsWithTheShortcut() -> String? {
        pendingConfirmation.flatMap {
            SpokenApproval.example(evaluation: $0.evaluation, voiceAllowed: $0.voiceAllowed, terms: $0.expectedTerms,
                                   portuguese: SpokenMessages.isPortuguese(Locale.preferredLanguages))
        }
    }

    // MARK: - Answer with the shortcut held

    /// The shortcut went down over a question: every other microphone of the session closes, and the assistant stops
    /// reading the question aloud. Nothing is cancelled. Returns the question being answered, nil when none waits, or when
    /// it is not `expected`.
    public func beginHeldAnswer(for expected: UUID? = nil) async -> UUID? {
        guard let id = pendingConfirmation?.id, endedQuestion?.id != id, expected == nil || expected == id else { return nil }
        pendingConfirmation?.gaveHint = false
        isAnsweringHeld = true
        if let requestStop, requestStop.activity == .request { stopListeningPaused = (requestStop.transcript, requestStop.generation) }
        await dependencies.voice.stopSpeaking()
        await endListeningForStop(leavingItFor: .heldAnswer)
        await dependencies.voice.stopListening()
        return id
    }

    /// The words said with the shortcut held, for the question that was on the screen when it went down and for no other.
    /// Words that are no answer are left to whoever asked: the question stays until they run as a request.
    public func answer(_ transcript: Transcript, to id: UUID) async -> HeldAnswerEnding {
        let said = transcript.text.contains { $0.isLetter || $0.isNumber }
        let isAsked = pendingConfirmation?.id == id && endedQuestion?.id != id
        let normalized = TextNormalizer.normalize(transcript.text)
        let stops = !asksToUnfollow(transcript)
            && (StopPhrases.isStop(normalized: normalized, config: .default, isAtWork: isAsked)
                || StopPhrases.isRequestAtRest(normalized: normalized, config: .default))
        if let pending = pendingConfirmation, isAsked {
            guard said else {
                await sayHowToAnswer(id, reason: "noWords")
                return .taken
            }
            let reading = ConfirmationMatcher.classify(transcript.text, to: pending.act, evaluation: pending.evaluation,
                                                       voiceAllowed: pending.voiceAllowed, expectedTerms: pending.expectedTerms)
            let refuses = pending.act?.isRefused(by: transcript.text) == true && another(transcript, than: pending.act) == nil
            guard stops || refuses || reading != .bargeIn else { return .request }
            await processIncomingTranscript(transcript, awaitCompletion: false)
            return .taken
        }
        guard questionExpired(id) else { return .closed }
        return !said || stops || ConfirmationMatcher.isAnswer(transcript.text, to: endedQuestion?.act) ? .expired : .request
    }

    /// Whether the question ended because nobody answered in time.
    public func questionExpired(_ id: UUID) -> Bool {
        guard let endedQuestion else { return false }
        return endedQuestion.id == id && endedQuestion.outcome == .expired
    }

    /// The microphone of the answer is closed: a request that goes on listens for "pare" again, and a question that is
    /// still there for its answer.
    public func endHeldAnswer() {
        isAnsweringHeld = false
        // What was said with it down and did not count then is not an answer said without it either.
        pendingConfirmation?.since = timeSource.now()
        defer { listenForAnswer() }
        guard let paused = stopListeningPaused else { return }
        stopListeningPaused = nil
        guard activeTurnGeneration == paused.generation, activeTurnTask != nil, requestStop == nil else { return }
        listenForStop(during: paused.transcript, generation: paused.generation)
    }

    /// Whether words said without the name, in an open microphone, may be what this Mac is playing. Only read when an
    /// answer arrives; a Mac that cannot tell counts as playing.
    private func mayBeThisMacsOwnSound(_ transcript: Transcript) async -> Bool {
        guard transcript.origin == .openMicrophone, transcript.measured?.isSomebodyNear != true else { return false }
        if let conversation = transcript.conversation { return conversation == .playing }
        if transcript.soundWhileSaid == true { return true }
        guard let playback = dependencies.mediaPlayback else { return false }
        return await playback.isAnySoundPlaying() != false
    }

    private static func preparedRoute(
        _ pending: PendingPreparedRoute,
        appliesToFinalTranscript finalText: String
    ) -> Bool {
        let partial = TextNormalizer.normalize(pending.partialText)
        let final = TextNormalizer.normalize(finalText)
        guard !partial.isEmpty, !final.isEmpty else { return false }
        return final == partial
    }

    /// Live speech (hold to talk) keeps its partials in the panel; this hands them over for speculation only
    /// (router payload and planner draft), without publishing them again. Never executes anything.
    ///
    /// Nothing is speculated while a turn runs (an early clause, or the final): the words would be drafted over a
    /// screen that turn is changing, and paid for in vain.
    public func speculate(partial transcript: Transcript) async {
        guard !transcript.isFinal, activeTurnTask == nil else { return }
        await handlePartialTranscript(transcript, publishes: false)
    }

    private func handlePartialTranscript(_ transcript: Transcript, publishes: Bool = true) async {
        let finalsAtStart = finalTranscriptsReceived
        latestPartialText = transcript.text
        if publishes { await dependencies.eventBus.publish(.transcript(transcript)) }

        if activeTurnClock == nil {
            let turnID = UUID()
            activeTurnID = turnID
            activeTurnClock = TurnClock(turnID: turnID, startedAt: ContinuousClock().now)
            await emitTiming(stage: .trigger, detail: "partial")
        }

        if activeTurnClock?.sawFirstPartial == false {
            activeTurnClock?.sawFirstPartial = true
            await emitTiming(stage: .firstPartial, detail: "len:\(transcript.text.count)")
        }

        // The session's own microphone is open: what a closed panel gave up says nothing about these words.
        if publishes, panelSpeech == nil, state == .listening { panelSpeechWasCancelled = false }
        // The panel hands this one over itself, or gave the speech up.
        if panelSpeechWasCancelled || (publishes && panelSpeech?.handsOverPartials == true) { return }
        readScreenAtThePause(after: transcript)
        // An earlier partial being taken up for the screen that just arrived goes first.
        if let resuming = panelSpeech?.resuming { await resuming.value }

        // Held partials only: a final or a turn that came in during the waits above makes this one stale, and a draft
        // started from it now would outlive the routing that should have used or dropped it.
        if !publishes, activeTurnTask != nil || finalTranscriptsReceived != finalsAtStart { return }
        await prepareRoute(forPartial: transcript)
    }

    /// Speculation never executes actions and never barges in during a pending confirmation.
    ///
    /// Before the panel's screen reading arrives there is nothing to plan on. The words may not change again after
    /// it does, so they are taken up then: here, when it arrives during the wait on the router, or by
    /// `readScreenForPanelSpeech`.
    private func prepareRoute(forPartial transcript: Transcript) async {
        // What is said now answers the model's question: it goes on with that request, in a call of its own. A plan
        // drafted from these words alone would never be used, and a "não" is not sent anywhere.
        let answersWhichOne = dependencies.recentRequest.question(now: timeSource.now()).flatMap { Self.reply(to: $0, in: transcript) } != nil
        if answersWhichOne || openQuestion.map({ timeSource.now() < $0.expiresAt }) == true {
            pendingPreparedRoute = nil
            await dependencies.router.cancelSpeculation()
            return
        }
        // What this Mac answers by itself is worth no draft.
        if dependencies.recentRequest.conversation.mayAnswer(transcript.text, locale: transcript.locale, now: timeSource.now())
            || SmallTalk.read(transcript.text) != nil {
            pendingPreparedRoute = nil
            await dependencies.router.cancelSpeculation()
            return
        }
        let finalsAtStart = finalTranscriptsReceived
        var transcript = transcript
        // The same words again, still without a screen: the pause after them counts all the same.
        if let waiting = panelSpeech?.waiting, waiting.endsSegment, SpokenWords.same(waiting.text, transcript.text) {
            transcript.endsSegment = true
        }
        panelSpeech?.waiting = nil
        // Capture the observation ONCE, before any await (L-R5-1): snapshot, image, frame, metadata and
        // generation all come from this same capture, so an update landing during a suspension can never mix
        // one frame's pixels with another's geometry.
        var observation = observationToPlanOn
        var preparedRoute = await prepareRoute(forPartial: transcript, on: observation)
        if panelSpeech != nil, observation == nil, observationToPlanOn != nil,
           activeTurnTask == nil, finalTranscriptsReceived == finalsAtStart {
            observation = observationToPlanOn
            preparedRoute = await prepareRoute(forPartial: transcript, on: observation)
        }
        if panelSpeechWasCancelled {
            // Given up during the waits above: a draft armed by them must not outlive the panel.
            await dependencies.router.cancelSpeculation()
            return
        }
        guard finalTranscriptsReceived == finalsAtStart else {
            // The final came in meanwhile and has its own route: nothing armed from these words may start later.
            await dependencies.router.cancelSpeculation()
            return
        }
        pendingPreparedRoute = preparedRoute.map { PendingPreparedRoute(partialText: transcript.text, route: $0) }
        if observation == nil, observationToPlanOn == nil { panelSpeech?.waiting = transcript }
        if activeTurnClock?.sawSpeculation == false {
            activeTurnClock?.sawSpeculation = true
            await emitTiming(stage: .speculation, detail: "router")
        }
    }

    /// The screen in front as far as the words being said are concerned: none while a new opening is still reading it.
    private var observationToPlanOn: ObservationUpdate? {
        panelSpeech?.hasScreen == false ? nil : currentObservation
    }

    private func prepareRoute(forPartial transcript: Transcript, on observation: ObservationUpdate?) async -> PreparedRoute? {
        // What is written straight into the field the person is in, or is about a text already written, has no draft either.
        let earlier = whatCameBefore(transcript)
        let engine = FastPathEngine(appResolver: applicationResolver)
        let isWritten = RecentConversation.writing(
            transcript.text, after: earlier, with: engine,
            on: observation?.snapshot).map { asked, text in WritingPlan(asked, about: text, on: observation) != .asUsual } == true
        if isWritten || engine.textPlace(in: transcript.text) != nil {
            await dependencies.router.cancelSpeculation()
            return nil
        }
        var context = RoutingContext(
            snapshot: observation?.snapshot,
            screenImage: observation?.image,
            // The request being said has not done anything yet, and what earlier ones did is not "done" here.
            history: [],
            iteration: 0,
            remainingSteps: configuration.maxStepsPerTurn,
            remainingTime: configuration.turnTimeLimit,
            isConfirmationPending: pendingConfirmation != nil,
            // Whoever opened the panel to talk is talking to the assistant.
            sessionOpen: state == .listening || activeTurnTask != nil || panelSpeech != nil,
            snapshotGeneration: observation?.generation,
            // Geometry and metadata travel with the image/snapshot from the same observation.
            screenImageFrameInPoints: observation?.imageFrameInPoints,
            observationMetadata: observation?.metadata
        )
        context.earlier = earlier
        context.pictureCheck = pictureCheck(for: observation)
        context.speech = panelSpeech?.id ?? ownSpeech
        return await dependencies.router.speculate(transcript: rightAfter(transcript), context: context)
    }

    // MARK: - Observation Integration

    private func currentObservationForLoop() async throws -> ObservationUpdate {
        if let detailed = dependencies.observer as? any DetailedObserver {
            let observation = try await detailed.currentDetailedObservation()
            if !observation.measurement.reusedSnapshot { diagnose(Self.readingLine(observation.measurement)) }
            return portableUpdate(from: observation)
        }
        return try await dependencies.observer.currentObservation()
    }

    /// Where the time of a whole reading went: the tree, and what was waited for after it (the picture and its checks).
    private static func readingLine(_ measurement: ObservationMeasurement) -> String {
        func milliseconds(_ duration: Duration?) -> String { duration.map { "\(Int($0 / .milliseconds(1)))" } ?? "-" }
        return "screen read ms=\(milliseconds(measurement.snapshotDuration)) tree=\(milliseconds(measurement.treeDuration))"
            + " after=\(milliseconds(measurement.pictureWait)) picture=\(measurement.imageIncluded ? "yes" : "no")"
    }

    /// The next step is already decided and needs no element: wait only for what it needs. Nil to re-observe in
    /// full (no application to wait for, one that did not get ready in time, or an observer that cannot tell).
    private func awaitReady(
        for next: Action, after action: Action, result: ActionExecutionResult, generation: UInt64
    ) async -> StepFlowResult? {
        let brought: AppRef? = if case let .activate(app) = action { app } else { result.openedApplication }
        guard let app = brought else { return nil }
        let typing = if case .typeText = next { true } else { false }
        let started = ContinuousClock().now
        guard let readiness = await dependencies.observer.readiness(of: app, forTyping: typing) else { return nil }
        guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
        guard case let .ready(update) = readiness else {
            // Brought forward with no window, or still coming: the full wait and reading, as for any other step.
            diagnose("ready next=\(LoopDiagnostics.verb(of: next)) ready=no")
            return nil
        }
        var screen: ObservationUpdate?
        // Typing and opening an address are judged on the screen as it is (page instructions, payment fields): it is
        // read, without the wait. A shortcut is judged on the application, window and focus alone.
        var shortCheck = false
        if case let .press(combo) = next, SuspiciousPagePolicy.leavesThePage(combo) {
            screen = update
            shortCheck = true
        } else {
            screen = try? await currentObservationForLoop()
        }
        guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
        currentObservation = screen
        observationIsPartial = shortCheck
        let spent = started.duration(to: ContinuousClock().now).components
        let milliseconds = Int(spent.seconds) * 1000 + Int(spent.attoseconds / 1_000_000_000_000_000)
        diagnose("ready next=\(LoopDiagnostics.verb(of: next)) ready=yes read=\(shortCheck ? "no" : "yes") ms=\(milliseconds)")
        await emitTiming(stage: .snapshotUpdated, detail: "ready")
        return screen == nil ? nil : .continueTurn
    }

    /// The last step of a local plan went out: the request ends now, and the screen is read behind it. Only a failure
    /// is said. A new request waits for this reading; Escape, a stop and the shortcut pressed again cancel it at once.
    private func verifyBehind(_ action: Action, generation: UInt64) {
        verification?.cancel()
        // The screen read before the action is not the screen any more.
        currentObservation = nil
        verification = Task { [weak self] in
            // Read for a request that ended: a picture of it is for nobody yet.
            await self?.verify(generation: generation) { try await self?.reobserveForLoop(after: action, picture: false) }
        }
    }

    /// The last step was a click. Ends the request at the first sign that it did something, and leaves the reading of the
    /// screen, already waiting with the usual ceiling, behind it (`verifyBehind`). With no sign until that reading comes,
    /// it is what the step ends with, as for any other. Nil when the request ends on the sign.
    private func changeOrReading(
        after action: Action, since watch: ScreenWatch, picture: Bool, generation: UInt64
    ) async throws -> ObservationUpdate? {
        let started = timeSource.now()
        let reading = Task { try await self.reobserveForLoop(after: action, picture: picture) }
        let first = ObserverValueWaiter<ScreenChangeSign?>()
        let watching = Task { [observer = dependencies.observer] in
            if let sign = await observer.firstChange(since: watch) { first.complete(sign) }
        }
        let read = Task {
            _ = await reading.result
            first.complete(nil)
        }
        let sign = await withTaskCancellationHandler { await first.wait() } onCancel: {
            reading.cancel()
            first.complete(nil)
        }
        watching.cancel()
        read.cancel()
        guard let sign, !Task.isCancelled, activeTurnGeneration == generation else {
            if Task.isCancelled || activeTurnGeneration != generation { reading.cancel() }
            return try await reading.value
        }
        diagnose(SettleListening.changeLine(action, sign, after: started.duration(to: timeSource.now())))
        verification?.cancel()
        currentObservation = nil
        verification = Task { [weak self] in
            await withTaskCancellationHandler {
                await self?.verify(generation: generation) { try await reading.value }
            } onCancel: { reading.cancel() }
        }
        return nil
    }

    private func verify(
        generation: UInt64, _ read: () async throws -> ObservationUpdate?
    ) async -> ObservationUpdate? {
        do {
            guard let updated = try await read() else { return nil }
            guard !Task.isCancelled else { return nil }
            // A new request took this reading over, and takes the screen from here.
            guard activeTurnGeneration == generation else { return updated }
            verification = nil
            currentObservation = updated
            observationLacksPicture = true
            forgetWhereItIsPrivate(updated)
            return updated
        } catch is CancellationError {
            return nil
        } catch {
            guard !Task.isCancelled, activeTurnGeneration == generation else { return nil }
            verification = nil
            let reason = error as? ScreenOutOfReach
            // All that was asked went out, and whoever locked the screen knows it.
            if reason == .locked { return nil }
            await presentFailure(reason?.message() ?? appText("Não consegui observar a tela depois dessa ação.", "I couldn't read the screen after that action."), generation: generation)
            return nil
        }
    }

    /// The screen a new request starts from. Right behind another one it is the screen that one leaves: its reading,
    /// already waiting for the change with the usual ceiling, is waited for instead of reading what was there before it.
    /// That one came without a picture.
    private func screenForNewRequest() async throws -> (update: ObservationUpdate, lacksPicture: Bool) {
        if let pending = verification {
            let left = await withTaskCancellationHandler { await pending.value } onCancel: { pending.cancel() }
            if verification == pending { verification = nil }
            try Task.checkCancellation()
            if let left { return (left, true) }
        }
        return (try await currentObservationForLoop(), false)
    }

    /// A model is about to be asked about the screen in hand: it is read again, with its picture.
    private func takePictureIfMissing(generation: UInt64) async {
        guard observationLacksPicture,
              let whole = try? await (observationIsOutdated ? dependencies.observer.readNow() : currentObservationForLoop()),
              !Task.isCancelled, activeTurnGeneration == generation else { return }
        currentObservation = whole
    }

    /// The glance; for a request that loses nothing by it, what the system knows when the browser takes too long to answer.
    private func glance(for need: ScreenNeed) async -> (update: ObservationUpdate, isUnanswered: Bool)? {
        guard need.goesOnUnanswered else { return await dependencies.observer.glance().map { ($0, false) } }
        enum Answer: Sendable { case came(ObservationUpdate?), late }
        let first = ObserverValueWaiter<Answer>()
        let asking = Task { [observer = dependencies.observer] in
            let update = await observer.glance()
            first.complete(.came(update))
            return update
        }
        let limit = Task { [timeSource] in
            guard (try? await timeSource.sleep(timeSource.now().advanced(by: ScreenNeed.patience))) != nil else { return }
            first.complete(.late)
        }
        defer { limit.cancel() }
        let answer = await withTaskCancellationHandler { await first.wait() } onCancel: { first.complete(.came(nil)) }
        if case let .came(update) = answer { return update.map { ($0, false) } }
        // Nobody waits for it any more, and it holds nothing the next reading needs.
        if let front = await dependencies.observer.frontNow(), ScreenlessRequest.isEnoughUnanswered(front.snapshot, for: need) {
            asking.cancel()
            return (front, true)
        }
        // The system does not know enough: the application's answer is waited for after all.
        let update = await withTaskCancellationHandler { await asking.value } onCancel: { asking.cancel() }
        return update.map { ($0, false) }
    }

    /// Opening an application or an address, alone or as the first of two parts, the system's volume and media keys, a
    /// browser's own new tab and close tab, and going to another tab or part of the page: the application in front, its
    /// window and the focus are enough to judge them, and the tree is read only behind the step. Nil: the screen is read
    /// as usual.
    private func glanceForNewRequest(_ transcript: Transcript) async -> (update: ObservationUpdate, isUnanswered: Bool)? {
        pageRead = nil
        guard let router = dependencies.router as? any ScreenlessRouting else { return nil }
        var context = RoutingContext(history: await currentTurnHistory(), sessionOpen: true)
        if PlayerControls.playsOrPauses(transcript) {
            context.audioPlaying = await dependencies.mediaPlayback?.isAudioPlaying()
        }
        let need = router.screenNeed(transcript, context: context)
        if case let .navigation(navigation) = need { turnNavigation = navigation }
        guard ![.wholeScreen, .controls, .tree].contains(need) else { return nil }
        let started = timeSource.now()
        guard let glance = await glance(for: need),
              glance.isUnanswered || ScreenlessRequest.isEnough(glance.update.snapshot, for: need),
              // A player in front is where the person listens: the screen is read, as for any other request.
              PlayByName.read(transcript, front: nil) == nil
              || PlayByName.read(transcript, front: glance.update.snapshot.app, windowTitle: glance.update.snapshot.windowTitle) != nil
        else {
            diagnose("glance used=no")
            return nil
        }
        if !glance.isUnanswered, ScreenlessRequest.mayListMedia(glance.update.snapshot), PlayByName.read(transcript, front: nil)?.page != nil {
            // Something to play, over a page: what it lists comes before any search, unless the page takes long to say it.
            pageRead = await pageInTime()
            if pageRead != nil || Task.isCancelled {
                diagnose("glance used=no reason=mayBeListed")
                return nil
            }
            diagnose("page read late")
        }
        // Where the request before this one leaves the screen changes nothing for this one.
        endVerification()
        diagnose("glance used=\(glance.isUnanswered ? "system" : "yes") ms=\(Int(started.duration(to: timeSource.now()) / .milliseconds(1)))")
        return glance
    }

    /// Whether the last word is written as a name and is, whole, that of an installed app.
    private static func endsWithAnAppsName(_ text: String, _ applications: (any FastPathApplicationResolving)?) -> Bool {
        guard let last = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).last, last.first?.isUppercase == true else { return false }
        return applications?.resolveExactApplication(named: String(last)) != nil
    }

    /// Whether `transcript`, heard by the open microphone, is no request by itself: it came in only for what it sounds like.
    private static func isTalk(_ transcript: Transcript) -> Bool {
        guard transcript.origin == .openMicrophone else { return false }
        let decision = FastPathEngine().evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        return !OpenMicrophoneFilter.isForTheAssistant(transcript.text, route: decision.route)
    }

    /// Whether the screen may make `asked` a request about its player; and the controls in front, when the player's bar is
    /// among them and nothing else has to be read. A place that a page has too ("vai pro final") is the media's only right
    /// after another request about the media, or in full screen: a page inside a window moves as fast as ever.
    private func readForAPlayer(_ asked: PlayerRequest?, followsMedia: Bool) async -> (mayBe: Bool, update: ObservationUpdate?) {
        guard let asked else { return (false, nil) }
        guard let router = dependencies.router as? any ScreenlessRouting else { return (true, nil) }
        let needsFullScreen = asked.needsUse && !followsMedia
        if needsFullScreen, let glance = await dependencies.observer.glance(), PlayerControls.isAPageInAWindow(glance.snapshot) {
            return (false, nil)
        }
        guard let read = await dependencies.observer.controls() else { return (true, nil) }
        if needsFullScreen, PlayerControls.isAPageInAWindow(read.snapshot) { return (false, nil) }
        guard PlayerControls.presence(in: read.snapshot) == .player,
              !needsFullScreen || PlayerControls.fillsTheWindow(read.snapshot),
              router.settles(asked.whole, on: read.snapshot, context: RoutingContext(sessionOpen: true)) else { return (true, nil) }
        endVerification()
        return (true, read)
    }

    /// The request goes on as `transcript`: what is judged, remembered and answered from here on is that.
    private func readRequest(as transcript: Transcript, generation: UInt64) {
        guard activeTurnGeneration == generation else { return }
        currentRequestText = transcript.text
        turnRequest = (transcript, generation)
        noteWhatIsAsked(transcript)
    }

    /// The page in front, which may already list what is to be played, as it was read before any search.
    private var pageRead: PageRead?
    private enum PageRead: Sendable {
        case tree(ObservationUpdate)
        /// What was being read already, or what the request before this one leaves.
        case whole(ObservationUpdate, lacksPicture: Bool)
    }

    /// Its tree and no more than that, or the reading already on its way. Nil when neither came in the time a search may wait for it
    /// (`PlayByName.pageWait`): the search opens on what the glance said, and nothing is left reading the page it leaves.
    private func pageInTime() async -> PageRead? {
        let first = ObserverValueWaiter<PageRead?>()
        let asking = Task {
            if let tree = await dependencies.observer.tree() { return first.complete(.tree(tree)) }
            // Given up on, it does not read the whole of the page instead.
            guard !Task.isCancelled else { return }
            first.complete((try? await screenForNewRequest()).map { .whole($0.update, lacksPicture: $0.lacksPicture) })
        }
        let limit = Task { [timeSource] in
            guard (try? await timeSource.sleep(timeSource.now().advanced(by: PlayByName.pageWait))) != nil else { return }
            first.complete(nil)
        }
        defer {
            limit.cancel()
            asking.cancel()
        }
        return await withTaskCancellationHandler { await first.wait() } onCancel: { first.complete(nil) }
    }

    /// The player's button or bar, or a tab by its title: the controls in front are read first, and used when the one
    /// asked for is clearly among them (`ScreenlessRouting.settles`). Then, and for an item by its place, the whole tree with
    /// no picture, used when no model has to be asked. Nil: the screen is read whole, as usual.
    private func screenWithoutPicture(_ transcript: Transcript) async -> (update: ObservationUpdate, isControls: Bool)? {
        guard let router = dependencies.router as? any ScreenlessRouting else { return nil }
        var context = RoutingContext(history: await currentTurnHistory(), sessionOpen: true)
        if PlayerControls.playsOrPauses(transcript) {
            context.audioPlaying = await dependencies.mediaPlayback?.isAudioPlaying()
        }
        let need = router.screenNeed(transcript, context: context)
        var page: ObservationUpdate?
        if case let .tree(update) = pageRead { page = update }
        guard need == .controls || need == .tree || page != nil else { return nil }
        for isControls in need == .controls ? [true, false] : [false] {
            let started = timeSource.now()
            let read: ObservationUpdate?
            if let page { read = page } else { read = isControls ? await dependencies.observer.controls() : await dependencies.observer.tree() }
            guard let read else { return nil }
            let isEnough = isControls ? router.settles(transcript, on: read.snapshot, context: context)
                : router.needsNoModel(transcript, on: read.snapshot, context: context)
            diagnose("\(isControls ? "controls" : "tree") used=\(isEnough ? "yes" : "no")"
                + " ms=\(Int(started.duration(to: timeSource.now()) / .milliseconds(1)))")
            guard isEnough else { continue }
            endVerification()
            return (read, isControls)
        }
        return nil
    }

    private func endVerification() {
        verification?.cancel()
        verification = nil
    }

    private func reobserveForLoop(
        after action: Action, asking next: NextRoundAhead? = nil, picture: Bool = true, bringing app: AppRef? = nil
    ) async throws -> ObservationUpdate {
        if let next, let observer = dependencies.observer as? any EarlyReadingObserver {
            let (readings, handOut) = AsyncStream<EarlyReading>.makeStream()
            async let asking: Void = askAhead(next, readings)
            defer { handOut.finish() }
            let observation = try await observer.reobserveDetailed(after: action) { handOut.yield($0) }
            handOut.finish()
            await asking
            diagnose(SettleListening.logLine(action, observation.measurement))
            return portableUpdate(from: observation)
        }
        if let detailed = dependencies.observer as? any DetailedObserver {
            let observation = if let app {
                try await detailed.reobserveDetailed(after: action, picture: picture, bringing: app)
            } else {
                try await detailed.reobserveDetailed(after: action, picture: picture)
            }
            diagnose(SettleListening.logLine(action, observation.measurement))
            return portableUpdate(from: observation)
        }
        return try await dependencies.observer.reobserve(after: action, picture: picture)
    }

    /// Asks for the next round on the first screen seen after the step, when the answer being run has nothing after it.
    /// One call per round at most; a change announced after that screen ends it.
    private func askAhead(_ next: NextRoundAhead, _ readings: AsyncStream<EarlyReading>) async {
        guard let router = dependencies.router as? any EarlyRoundPlanning else { return }
        for await reading in readings {
            guard case let .screen(observation) = reading else {
                if earlyRound?.turn == next.generation { earlyRound?.call.drop(.changed) }
                continue
            }
            let update = portableUpdate(from: observation)
            guard next.answer.endedAfter(next.taken), canAskAhead(next), next.mayBeAsked(on: update.snapshot) else { continue }
            var scene = turnScenes[next.step.id]
            let role = scene?.targetRole
            scene?.effect = Self.effect(
                of: next.step.action, on: role,
                changedScreen: ContinuousScreenChange.changed(before: currentObservation, after: update)
            )
            let (context, _) = await plannerRoundContext(
                iteration: next.round, replanReason: nil, note: nil, executedSteps: next.executedSteps,
                turnDeadline: next.turnDeadline, ahead: (update, next.step.id, scene)
            )
            guard canAskAhead(next) else { return }
            let asked = await router.earlyRound(transcript: next.transcript, context: context)
            guard canAskAhead(next) else {
                asked?.drop(.turnEnded)
                return
            }
            // One left by an abandoned turn is of no use to anyone.
            earlyRound?.call.drop(.turnEnded)
            earlyRound = asked.map { ($0, next.generation) }
        }
        // Interrupted: the call ends now, however long the observer takes to come back.
        if Task.isCancelled, earlyRound?.turn == next.generation { earlyRound?.call.drop(.turnEnded) }
    }

    private func canAskAhead(_ next: NextRoundAhead) -> Bool {
        !Task.isCancelled && activeTurnGeneration == next.generation
    }

    /// Lets go of the early call, used or not, and says in the log what came of it.
    private func closeEarlyRound(_ round: Int, turn: UInt64) {
        guard let early = earlyRound, early.turn == turn else { return }
        earlyRound = nil
        early.call.drop(.turnEnded)
        diagnose(early.call.logLine(round: round))
    }

    /// The picture was checked when it was taken; the request may leave a decision call later.
    private func pictureCheck(for observation: ObservationUpdate?) -> ScreenPictureCheck? {
        guard let observation, observation.image != nil else { return nil }
        return ScreenPictureCheck { [observer = dependencies.observer] in
            await observer.mayStillSendPicture(of: observation)
        }
    }

    private func portableUpdate(from observation: ScreenObservation) -> ObservationUpdate {
        var update = observation.update
        if update.generation == nil || update.generation == 0 {
            update.generation = observation.generation
        }
        if update.metadata == nil {
            update.metadata = observation.metadata
        }
        return update
    }

    // MARK: - Root Turn Execution

    private func executeTurn(
        transcript: Transcript,
        heard: Transcript,
        turnID: UUID,
        generation: UInt64,
        previousTurnTask: Task<Void, Never>?,
        publishesBargeInInterruption: Bool,
        preparedRoute: PreparedRoute?,
        createdItemApplication: AppRef? = nil,
        continuedQuestion: OpenQuestion? = nil,
        whichOne: ItemAnswered? = nil,
        pausesPlayer: Bool = false
    ) async {
        defer {
            if activeTurnGeneration == generation {
                activeTurnTask = nil
                activeTurnID = nil
                activeTurnClock = nil
            }
            // L-R6-1: keep an expired generation fenced while it is still the active
            // generation. Removing it here would let the abandoned body resume during
            // the next listening window (no generation bump yet) and launch a teardown
            // into the newer turn. Older generations are pruned at this point: any
            // newer turn's generation check already fences them.
            expiredTurnGenerations = expiredTurnGenerations.filter { $0 == activeTurnGeneration }
            finishedTurnIDs.remove(turnID)
        }

        // Read once, as the request arrives: what the request itself starts playing later does not count.
        if transcript.origin == .wakePhrase, let playback = dependencies.mediaPlayback {
            let playing = await playback.isAnySoundPlaying()
            if activeTurnGeneration == generation {
                currentSpeaker = Self.whoCounts(transcript.speaker(soundPlaying: playing), answering: continuedQuestion, whichOne)
            }
        }

        await dependencies.eventBus.publish(.transcript(heard))

        if let previousTurnTask {
            previousTurnTask.cancel()
            if publishesBargeInInterruption {
                diagnose("interrupted source=voice reason=newRequest")
                await dependencies.eventBus.publish(.interrupted(.voice))
            }
            await previousTurnTask.value
            await dependencies.voice.stopSpeaking()
        }
        // One that was stopped a moment ago may still be typing the end of a change. Once this one is stopped too, it is this one that is
        // waited for.
        if activeTurnGeneration == generation {
            await stoppedTurnTask?.value
            turnStoppedHalfway = false
        }

        await emitSpeechEndedOnce(detail: "final")
        turnRequest = (transcript, generation)
        // Words in doubt are nobody's request yet, and the listening for the name goes on: this microphone would take its place.
        if transcript.goesOn != .perhaps { listenForStop(during: transcript, generation: generation) }

        // Every request listens to the screen, however it came in (the panel never goes through `beginListening`).
        // Starting returns at once: nothing waits for the notifications to be registered.
        // The words may say that a light reading is enough: the whole one, started now, would only hold it up.
        let needsWholeScreen: Bool
        if createdItemApplication == nil, continuedQuestion == nil, transcript.goesOn != .perhaps, let router = dependencies.router as? any ScreenlessRouting {
            let context = RoutingContext(history: await currentTurnHistory(), sessionOpen: true)
            needsWholeScreen = router.screenNeed(transcript, context: context) == .wholeScreen
                && FastPathEngine().playerRequest(transcript) == nil
        } else {
            needsWholeScreen = true
        }
        await dependencies.observer.beginActiveObservation(readingAhead: needsWholeScreen)

        // Non-cooperative watchdog: the turn body races its own deadline through unstructured
        // tasks feeding a stream, so the first finisher wins and the loser is abandoned
        // (cancelled, never awaited). At the limit the root is cancelled and the final state
        // and timing marker are forced below, even if a child dependency ignores cancellation
        // indefinitely; every late guard in the abandoned body fails on `Task.isCancelled`
        // or the generation check, so nothing executes past the deadline.
        let (raceStream, raceContinuation) = AsyncStream.makeStream(of: Bool.self)
        let turnBody = Task { [weak self] in
            guard let self else {
                raceContinuation.yield(false)
                return
            }
            await self.performTurn(
                transcript: transcript,
                turnID: turnID,
                generation: generation,
                preparedRoute: preparedRoute,
                createdItemApplication: createdItemApplication,
                continuedQuestion: continuedQuestion,
                whichOne: whichOne,
                pausesPlayer: pausesPlayer
            )
            raceContinuation.yield(false)
        }
        let watchdogClock = timeSource
        let watchdogDeadline = watchdogClock.now().advanced(by: configuration.turnTimeLimit)
        let deadlineTask = Task { [weak self] in
            do {
                try await watchdogClock.sleep(watchdogDeadline)
                await self?.expireTurnForTimeLimit(turnID: turnID, generation: generation)
                raceContinuation.yield(true)
            } catch {
                // The sleep is cancelled when the body finishes first; nothing to expire.
            }
        }
        await withTaskCancellationHandler {
            for await _ in raceStream { break }
        } onCancel: {
            turnBody.cancel()
            deadlineTask.cancel()
        }
        turnBody.cancel()
        deadlineTask.cancel()
        raceContinuation.finish()
        // The one thing that is not left behind: a text typed over another goes to its end, a moment later, and what comes next would type
        // in the middle of it, or take the focus from it.
        if (dependencies.executor as? any ChangingText)?.isChangingText == true { await turnBody.value }
        // However the turn ended (done, cancelled, failed), the observation ends with it, once.
        defer {
            if tornDownGeneration != generation { launchDetachedTeardownIfActive(generation: generation) }
        }

        // Said before the stop microphone closes, so that "pare" reaches the notice as it reaches any reply.
        let hitTheLimit = expiredTurnGenerations.contains(generation) && activeTurnGeneration == generation
        if hitTheLimit { await endAtTheTimeLimit(transcript, turnID: turnID, generation: generation) }
        await endListeningForStop(of: generation, leavingItFor: .nextRequest)
        if hitTheLimit { return }

        if !finishedTurnIDs.contains(turnID), activeTurnGeneration == generation {
            let detail = Task.isCancelled ? "cancelled" : "completed"
            await emitTiming(stage: .turnFinished, turnID: turnID, detail: detail)
        }
    }

    /// The one ending of a turn at its time limit, whether its alarm saw the time pass or the turn itself did. The pill
    /// says so, then the voice, and the turn stays open until the words are over: what follows a turn silences it.
    private func endAtTheTimeLimit(_ transcript: Transcript, turnID: UUID, generation: UInt64) async {
        activeTurnTask?.cancel()
        // Letting go of the screen is not waited for, so a slow observer holds nothing back.
        if tornDownGeneration != generation { launchDetachedObserverTeardown(token: nextTerminalCleanupToken()) }
        // Nobody is told of words in doubt that the model never took, nor of a limit after the turn told how it ended.
        let isNobodys = nobodyWaits(for: transcript)
        let tells = !isNobodys && overAtTheLimitGeneration != generation
        if tells { await dependencies.eventBus.publish(.assistantSpeech(Self.timeLimitNotice)) }
        if !finishedTurnIDs.contains(turnID) {
            await emitTiming(stage: .turnFinished, turnID: turnID, detail: "limit")
        }
        if tells {
            await drawing?.value
            guard activeTurnGeneration == generation else { return }
            await dependencies.overlay.show(state: .error, detail: Self.timeLimitNotice)
            if configuration.speakReplies, !configuration.silentMode, activeTurnGeneration == generation {
                await sayNotice(Self.timeLimitNotice)
            }
        }
        if state != .interrupted, !isNobodys {
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
        }
    }

    /// Says a closing notice for a turn that was cancelled at its limit, so in a task of its own. Returns when the words
    /// are over, when a newer request or an interruption cuts them, or after `noticeLimit`.
    private func sayNotice(_ text: String) async {
        let (over, end) = AsyncStream.makeStream(of: Void.self)
        let voice = dependencies.voice
        let locale = configuration.defaultLocale
        let speech = Task {
            // Told apart from the voice: one that never answers a cut must not keep the turn.
            await withTaskCancellationHandler {
                if !Task.isCancelled { try? await voice.speak(text, voice: nil, locale: locale) }
                end.finish()
            } onCancel: {
                end.finish()
            }
        }
        let clock = timeSource
        let deadline = clock.now().advanced(by: Self.noticeLimit)
        let tooLong = Task {
            if (try? await clock.sleep(deadline)) != nil { speech.cancel() }
        }
        noticeSpeech = speech
        speakingNow = text
        // The turn is already cancelled, and could not wait here by itself.
        await Task { for await _ in over {} }.value
        tooLong.cancel()
        if noticeSpeech == speech { noticeSpeech = nil }
        if speakingNow == text { speakingNow = nil }
    }

    private func expireTurnForTimeLimit(turnID: UUID, generation: UInt64) {
        guard activeTurnID == turnID,
              activeTurnGeneration == generation,
              returnedTurnGeneration != generation,
              activeTurnTask != nil else { return }
        // Read as the time runs out, and only then: the work cancelled here marks the turn over too, and may do so
        // before its ending runs.
        if !expiredTurnGenerations.contains(generation), finishedTurnIDs.contains(turnID) {
            overAtTheLimitGeneration = generation
        }
        expiredTurnGenerations.insert(generation)
        activeTurnTask?.cancel()
    }

    private static var timeLimitNotice: String {
        appText("Atingi o limite de tempo deste turno.", "I reached the time limit for this request.")
    }

    /// Words in doubt that the model never took: nobody waits for them, and nobody is told how they ended.
    private func nobodyWaits(for transcript: Transcript) -> Bool {
        transcript.goesOn == .perhaps && state == .idle
    }

    /// The turn saw that its time is up before the alarm set for it ran, as on a busy computer or one just woken. It
    /// rings that alarm itself, so the limit has one ending (`endAtTheTimeLimit`).
    private func reachTimeLimit(generation: UInt64) {
        guard let activeTurnID else { return }
        expireTurnForTimeLimit(turnID: activeTurnID, generation: generation)
    }

    private func cancellationFinishDetail(generation: UInt64) -> String {
        expiredTurnGenerations.contains(generation) ? "limit" : "cancelled"
    }

    private func performTurn(
        transcript: Transcript,
        turnID: UUID,
        generation: UInt64,
        preparedRoute: PreparedRoute?,
        createdItemApplication: AppRef? = nil,
        continuedQuestion: OpenQuestion? = nil,
        whichOne: ItemAnswered? = nil,
        pausesPlayer: Bool = false
    ) async {
        defer { returnedTurnGeneration = generation }
        let turnDeadline = timeSource.now().advanced(by: configuration.turnTimeLimit)
        endPhrase()
        var executedSteps = 0
        turnOpenedApplication = nil
        turnCopiedIn = nil
        turnActedOn = nil
        turnLaunchedIt = false
        refusedShortcut = nil
        turnItemText = nil
        turnMissingItemNotice = nil
        turnTextsBefore = []
        // The beginning of this same request may have run while the rest was being said.
        let spoken = takeSpokenPart(for: transcript)
        turnItem = spoken?.item
        turnEmptyField = spoken?.filled
        defer { keepSpokenPart(of: transcript, generation: generation) }
        forgetTheLastTurn(for: transcript, continuedQuestion: continuedQuestion, pausesPlayer: pausesPlayer)
        turnCreatedItemApplication = createdItemApplication ?? turnItem.flatMap { $0.isLost ? nil : $0.application }
        // M17: the request this turn serves is the one the question was about, answered now.
        let requestText = continuedQuestion?.request ?? transcript.text
        turnConversation = continuedQuestion.map { asked in
            var conversation = asked
            conversation.exchanges.append(PlannerRoundPolicy.Exchange(question: asked.question, answer: transcript.text))
            conversation.question = ""
            return conversation
        }
        let answeredText = continuedQuestion == nil ? transcript.text : requestText + "\n" + transcript.text
        turnRequestedNewItem = NewItemKind.requested(in: answeredText)
        turnTypedByTheModel = ""
        turnPressedNewItemShortcut = turnItem?.isLost == false
        if turnRequestedNewItem != nil, turnItem == nil, let opened = spoken?.opened {
            // "Abre as Notas" ran, and "cria uma nota…" is for what may still be opening.
            (turnOpenedApplication, turnLaunchedIt) = (opened, spoken?.launched == true)
        }
        turnRefusedOpenItem = nil
        turnWithheldKinds = WithheldRequestData.kinds(in: answeredText)
        turnWithheldDataNotice = SpokenMessages.withheldData(turnWithheldKinds)
        if transcript.continuesLastAction {
            // What ran while these words were being said is a step of this request: it stays in its history.
            await dependencies.router.cancelSpeculation()
            turnStepsDoneWhileSpeaking = turnLocalSteps
        } else {
            turnJournalBaseline = await dependencies.journal.entries().last?.id
            turnStepsDoneWhileSpeaking = []
            turnLocalSteps = []
            turnWasOnMoney = false
            turnPageLookedAt = nil
        }
        typedIntoHiddenFields.reset()
        turnScenes.removeAll()

        // Nobody said that these are for the assistant: only the model takes them (`executePlannerLoop`), and nothing here answers them.
        // Until it does nothing says that there is a request: an answer being read stays, and the open window is not renewed. For any
        // other words there is one from here on, the ones answered without leaving this function too: the application goes on
        // listening only after a turn that was seen to think or to act.
        let isUnaddressed = transcript.goesOn == .perhaps
        if !pausesPlayer {
            // Also when it already thinks: the last request does while its failure is read aloud, and the pill still has those words.
            if !isUnaddressed { await showThinking(detail: nil, expectedGeneration: generation) }
            // Logged from here, not from the main thread that logs "session state=thinking": the two apart show a busy
            // main thread (field test 1.6, 21/12/2026: 3.0 s from the Enter to "thinking").
            diagnoseMark("thinking")
        }

        // "Cancela" or "deixa pra lá" to the model's question ends the request here; the model is not asked again. A bare
        // "não" goes to the model, and `currentRequestText` no longer releases what was asked before it.
        if whichOne?.reply == .refuses || continuedQuestion != nil && RequestRefusal.dropsRequest(transcript.text) {
            turnConversation = nil
            diagnose("request refused after a question")
            launchDetachedTeardownIfActive(generation: generation)
            await presentNotice(Self.declinedMessage, generation: generation)
            guard canContinueGeneration(generation) else { return }
            await emitTiming(stage: .turnFinished, turnID: turnID, detail: "declined")
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
            return
        }

        if pausesPlayer {
            // "Pare" is no exchange either: the sum before it still goes on.
            turnIsSmallTalk = true
            await pausePlayer(turnID: turnID, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                              generation: generation)
            return
        }

        if createdItemApplication == nil, continuedQuestion == nil, !transcript.continuesLastAction, !isUnaddressed,
           await answerGoingOn(transcript, turnID: turnID, generation: generation) { return }
        if createdItemApplication == nil, continuedQuestion == nil, !transcript.continuesLastAction, !isUnaddressed,
           await answerSmallTalk(transcript, turnID: turnID, generation: generation) { return }

        var transcript = transcript, preparedRoute = preparedRoute
        let isANewRequest = createdItemApplication == nil && turnConversation == nil && whichOne == nil && !transcript.continuesLastAction && !isUnaddressed
        if isANewRequest, let meant = heardAsRedo(transcript) ?? heardAsOneMoreItem(transcript) {
            transcript.text = meant
            readRequest(as: transcript, generation: generation)
            // Drafted from the words as they were heard.
            preparedRoute = nil
            await dependencies.router.cancelSpeculation()
        }
        // Read before what may be of a player or of the screen: "continua", after some text, is of the text.
        let writing = isANewRequest ? whatIsAskedOfAText(transcript) : nil
        // "Volta como estava", after a change of a text.
        let goingBack = isANewRequest && mayBeAboutAText(transcript) ? dependencies.recentRequest.conversation.goingBack(
            transcript, now: timeSource.now(), with: FastPathEngine(appResolver: applicationResolver)) : nil

        let place = isANewRequest && turnItem == nil && goingBack == nil ? namedPlace(in: transcript) : nil
        let isOfAText = writing != nil || place != nil || goingBack != nil

        // "Vai pro meio", "pula 10": about the media only if a player is there, which the screen says.
        // "Vai para o Mail" said of the app stays the app's, even over a video in full screen.
        let asked = createdItemApplication == nil && turnConversation == nil && !isOfAText && !isUnaddressed
            ? FastPathEngine().playerRequest(transcript).flatMap { $0.isHeardWrong && Self.endsWithAnAppsName(transcript.text, applicationResolver) ? nil : $0 } : nil
        let ofTheirText = isANewRequest && asked == nil ? whatIsAskedOfTheirText(transcript) : nil
        let isAboutAText = writing != nil || ofTheirText != nil || goingBack != nil
        await decide(
            transcript, turnID: turnID, generation: generation, preparedRoute: preparedRoute, createdItemApplication: createdItemApplication,
            whichOne: whichOne, turnDeadline: turnDeadline, executedSteps: &executedSteps, spoken: spoken, requestText: requestText,
            isUnaddressed: isUnaddressed, isANewRequest: isANewRequest, writing: writing, goingBack: goingBack, place: place, asked: asked,
            ofTheirText: ofTheirText, isAboutAText: isAboutAText)
    }

    /// The second part of `performTurn`: the screen is read, and the request is decided on it and served.
    private func decide(
        _ transcript: Transcript,
        turnID: UUID,
        generation: UInt64,
        preparedRoute: PreparedRoute?,
        createdItemApplication: AppRef?,
        whichOne: ItemAnswered?,
        turnDeadline: ContinuousClock.Instant,
        executedSteps: inout Int,
        spoken: SpokenPart?,
        requestText: String,
        isUnaddressed: Bool,
        isANewRequest: Bool,
        writing: (asked: WritingRequest, text: RecentConversation.Text?)?,
        goingBack: GoingBack?,
        place: TextPlace?,
        asked: PlayerRequest?,
        ofTheirText: WritingRequest?,
        isAboutAText: Bool
    ) async {
        var transcript = transcript
        let asSaid = transcript

        do {
            try Task.checkCancellation()

            // Ensure we have a current observation before routing.
            let followsMedia = dependencies.recentRequest.wasMedia(now: timeSource.now())
            let (initialObservation, mayBeAPlayers) = try await firstScreen(
                for: transcript, asked: asked, followsMedia: followsMedia, createdItemApplication: createdItemApplication,
                isAboutAText: isAboutAText, place: place)
            turnFrontBefore = spoken?.frontBefore ?? initialObservation.metadata?.focusedApp ?? initialObservation.snapshot.app

            let takeWhichOne: (ItemAnswered, inout Int) async throws -> StretchEnd = { [self] whichOne, executedSteps in
                let screen = initialObservation.snapshot
                switch whichOne.reply {
                case _ where !whichOne.question.isAbout(screen): break
                case let .picks(.item(item)): (turnChosenItem, turnWrongItem) = (item, whichOne.question.wrong)
                case .picks(.pointed): turnChosenItem = whichOne.question.pointed(at: await pointerForItem(), on: screen)
                case let .doubts(items):
                    await askWhichOther(of: items, whichOne.question, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation)
                    return .turnOver
                case .refuses: break
                }
                try Task.checkCancellation()
                if turnChosenItem == nil {
                    diagnose("which one: another page, or the mouse on none")
                    guard whichOne.heard.origin != .openMicrophone || whichOne.isNamed else {
                        // Without the question and the name, the open microphone takes these words for a talk.
                        await dependencies.router.cancelSpeculation()
                        launchDetachedTeardownIfActive(generation: generation)
                        guard canContinueGeneration(generation) else { return .turnOver }
                        await emitTiming(stage: .turnFinished, turnID: turnID, detail: "ignored")
                        await transition(to: .idle, detail: nil, expectedGeneration: generation)
                        return .turnOver
                    }
                    transcript = whichOne.heard
                    readRequest(as: transcript, generation: generation)
                    turnWithheldKinds = WithheldRequestData.kinds(in: transcript.text)
                    turnWithheldDataNotice = SpokenMessages.withheldData(turnWithheldKinds)
                }
                return .goesOn
            }
            if let whichOne {
                switch try await takeWhichOne(whichOne, &executedSteps) {
                case .goesOn: break
                case .turnOver: return
                }
            }

            if turnItem == nil, createdItemApplication == nil, turnRequestedNewItem == nil, let opened = spoken?.opened,
               let instruction = DirectWriteRequest.instruction(fromRemainder: Self.droppingLeadingConnector(transcript.text)) {
                // Live speech opened the application, and the rest only writes: it is for a new item there.
                (turnOpenedApplication, turnLaunchedIt) = (opened, spoken?.launched == true)
                switch await makePage(for: instruction, of: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation) {
                case .ready: break
                case .ended: return
                case .model: (turnOpenedApplication, turnLaunchedIt) = (nil, false)
                }
            }
            let endAfterWriting: (DirectWriteOutcome) async -> Void = { [self] outcome in
                // Never routed, so nobody else drops a plan drafted from the partials.
                await dependencies.router.cancelSpeculation()
                switch outcome {
                case .stopped:
                    return
                case .finished:
                    guard canContinueGeneration(generation) else { return }
                    launchDetachedTeardownIfActive(generation: generation)
                    await emitTiming(stage: .turnFinished, turnID: turnID, detail: "done")
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                    return
                }
            }
            // Live speech already created the note this request writes into: the rest is written
            // straight into it, before any routing, when that app is still in front with an empty editable
            // field in focus. Otherwise the request is routed as usual.
            if createdItemApplication != nil || turnItem != nil,
               let outcome = await directWriteIfReady(
                   transcript: transcript, turnDeadline: turnDeadline,
                   executedSteps: &executedSteps, generation: generation, afterLiveSpeech: true
               ) {
                return await endAfterWriting(outcome)
            }

            // M17: the answer to the model's question goes on with the request that was asked, never as a request
            // of its own ("a de cima" means nothing without "apaga a nota …" and the question).
            let goOnAfterAQuestion: (OpenQuestion, inout Int) async -> Void = { [self] conversation, executedSteps in
                await dependencies.router.cancelSpeculation()
                var asked = transcript
                asked.text = requestText
                if let offer = conversation.offer, let play = PlayByName.read(asked, front: nil), let screen = currentObservation?.snapshot,
                   let video = offer.picked(by: transcript.text, on: screen) {
                    diagnose("play which one answered")
                    await playShown(video.element, of: play, transcript: asked, turnDeadline: turnDeadline,
                                    executedSteps: &executedSteps, generation: generation)
                    return
                }
                diagnose("planner continues after a question exchanges=\(conversation.exchanges.count)")
                turnWritesWhereTheyAre = conversation.hint != nil
                await handOffToPlanner(
                    transcript: asked, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                    generation: generation, note: PlannerRoundPolicy.answeredQuestionNote(conversation.exchanges), hint: conversation.hint
                )
                return
            }
            if let conversation = turnConversation { return await goOnAfterAQuestion(conversation, &executedSteps) }

            if let goingBack, await putBack(goingBack, turnID: turnID, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation) { return }
            if let place, await write(in: place, transcript: transcript, turnID: turnID, turnDeadline: turnDeadline,
                                      executedSteps: &executedSteps, generation: generation) { return }
            let answerAboutAText: (inout Int) async -> StretchEnd = { [self] executedSteps in
                var readings = writing == nil ? [] : [whatIsAskedOfAText(transcript, on: currentObservation?.snapshot)].compactMap { $0 }
                if let (asked, text) = readings.first, let text, await isElsewhere(text, for: asked) {
                    // What was written in one note goes in no other, nor to the model because of it.
                    for index in turnEarlier.indices { turnEarlier[index].text = nil }
                    diagnose("text asked of another field")
                    readings = [whatIsAskedOfAText(transcript, on: currentObservation?.snapshot)].compactMap { $0 }
                }
                guard canContinueGeneration(generation) else { return .turnOver }
                // "Mais um parágrafo" is more of what they have there, before it is a new text.
                if let ofTheirText, readings.first?.text == nil { readings.insert((ofTheirText, nil), at: 0) }
                for (asked, text) in readings
                where await write(asked, about: text, transcript: transcript, turnID: turnID, turnDeadline: turnDeadline,
                                  executedSteps: &executedSteps, generation: generation) { return .turnOver }
                // "Versailles, agora em inglês", with no text to change, nor a draft in view: the name was only talked about.
                if transcript.origin == .wakePhrase, CalledByName.saysOnlyHow(transcript.text, paused: true), WritingPlan.drafts(on: currentObservation).isEmpty {
                    diagnose("set aside reason=noTextToChange")
                    await dependencies.router.cancelSpeculation()
                    await endUnaddressed(refused: false, generation: generation)
                    return .turnOver
                }
                // "Um poema maior" is a new one, with none there.
                if let ofTheirText, !readings.contains(where: { $0.asked.kind == .compose }),
                   await askToChange(ofTheirText, transcript: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation) { return .turnOver }
                return .goesOn
            }
            if isAboutAText {
                switch await answerAboutAText(&executedSteps) {
                case .goesOn: break
                case .turnOver: return
                }
            } else if isANewRequest, place == nil, dependencies.recentRequest.conversation.isForSomebodyThere(
                transcript, on: currentObservation?.snapshot, now: timeSource.now(), with: FastPathEngine(appResolver: applicationResolver, system: system)) {
                // Said too late for the text it would change, and of nothing else that is there: no model is asked whom it was for.
                diagnose("set aside reason=tooLateForTheText")
                await dependencies.router.cancelSpeculation()
                return await endUnaddressed(refused: false, generation: generation)
            }
            // A model that goes on with the item made while the person spoke is held to it as to one of its own.
            turnRequestedNewItem = turnRequestedNewItem ?? turnItem?.kind
            // "Resume essa página nas notas" too is for a new note, and not for the one the application opens on.
            if isANewRequest, turnRequestedNewItem == nil, transcript.origin.isDeliberate || !transcript.mayBeTheLoudspeaker,
               let asked = FastPathEngine(appResolver: applicationResolver, system: system).placeForWhatIsShown(in: transcript.text),
               WritingPlan.editor(on: currentObservation, named: .named(asked.name)) == nil { turnRequestedNewItem = asked.kind }

            // A request about a position or a control of a player whose controls are hidden: the pointer brings
            // them back and the screen is read again, before anyone decides on it.
            var routingObservation = initialObservation
            var route = preparedRoute
            // A picture has the shape of a video too: the words are the media's for good once its controls show up.
            var isAGuess = false
            let readAsAPlayers: (PlayerRequest) async throws -> StretchEnd = { [self] asked in
                let presence = PlayerControls.presence(in: initialObservation.snapshot)
                if presence != .none, !asked.needsUse || followsMedia || PlayerControls.fillsTheWindow(initialObservation.snapshot) {
                    diagnose("words of a player read whole; player=\(presence == .player ? "yes" : "maybe")")
                    isAGuess = presence == .shapeOfOne
                    transcript = asked.whole
                    readRequest(as: transcript, generation: generation)
                    // Drafted from the words as they were said.
                    route = nil
                    await dependencies.router.cancelSpeculation()
                    try Task.checkCancellation()
                } else if asked.isHeardWrong ? Self.isTalk(asSaid) : !asSaid.isDeliberate && asSaid.soundWhileSaid != false
                            && asSaid.measured == nil && !(asked.needsUse && scrollsByItself(asSaid)) {
                    // They passed the open microphone over this Mac's sound only as words for a player, and nobody measured
                    // that a person said them. "Vai pro final" that the grammar scrolls by itself passes as any scroll does.
                    diagnose("set aside reason=noPlayer")
                    await dependencies.router.cancelSpeculation()
                    launchDetachedTeardownIfActive(generation: generation)
                    guard canContinueGeneration(generation) else { return .turnOver }
                    await emitTiming(stage: .turnFinished, turnID: turnID, detail: "ignored")
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                    return .turnOver
                }
                return .goesOn
            }
            if let asked, mayBeAPlayers {
                switch try await readAsAPlayers(asked) {
                case .goesOn: break
                case .turnOver: return
                }
            }
            // Nor does the pointer move for them.
            let inAPost = isUnaddressed ? (video: nil, isMeant: false) : await videoWithoutControls(transcript, on: initialObservation.snapshot)
            if let video = inAPost.video {
                guard try await showControls(of: video, for: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation) else { return }
                routingObservation = currentObservation ?? initialObservation
                route = nil
                await dependencies.router.cancelSpeculation()
            }
            if !isUnaddressed, !inAPost.isMeant, let player = await playerToLookAt(for: transcript, on: initialObservation.snapshot) {
                guard try await bringUpControls(of: player, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation) else { return }
                routingObservation = currentObservation ?? initialObservation
                diagnose("player looked at before the media key; found=\(PlayerControls.playerThatSaysNothing(in: routingObservation.snapshot) == nil)")
                route = nil
                await dependencies.router.cancelSpeculation()
            }
            // What only plays on needs no bar: "coloca a música de novo", with the player stopped.
            var playsOn = FastPathEngine().whenStopped(transcript) == .playsOn
            if playsOn { playsOn = ScreenIntentResolver.isStopped(on: initialObservation.snapshot, audioPlaying: await dependencies.mediaPlayback?.isAudioPlaying()) }
            let need = isUnaddressed || inAPost.isMeant || playsOn ? nil : PlayerControls.need(of: transcript)
            turnIsAboutPlayer = need != nil
            // Without a player nor words that name the media, the time may be of something else, and so may the picture clicked on.
            turnSeeksAPlace = need?.isPosition == true
                && (FastPathEngine().namesTheMedia(transcript) || PlayerControls.player(in: initialObservation.snapshot) != nil)
            turnSawItStarted = need?.isPosition == true ? await mayHaveStarted(on: initialObservation.snapshot) : false
            let bringUpWhatIsMissing: (PlayerControls.Need, inout Int) async throws -> StretchEnd = { [self] need, executedSteps in
                var revealed = false
                // Words that name the media say that one is there, whatever its shape.
                let player = need == .position && !isAGuess ? PlayerControls.likelyPlayer(in: initialObservation.snapshot)
                    : PlayerControls.player(in: initialObservation.snapshot)
                if let player {
                    for action in PlayerControls.reveal(over: player, in: initialObservation.snapshot) {
                        let step = ActionStep(
                            id: UUID(), action: action, origin: .fastPath,
                            provenance: TurnRouterEngine.provenance(
                                for: action, snapshot: initialObservation.snapshot,
                                snapshotGeneration: initialObservation.generation))
                        // Nothing is read between one move and the next: only what is there at the end counts.
                        let result = await runSingleStep(
                            step, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                            reobserveAfter: false, picture: false)
                        switch result {
                        case .continueTurn:
                            revealed = true
                        case .stopTurnInterrupted:
                            launchDetachedTeardownIfActive(generation: generation)
                            return .turnOver
                        case .stopTurnCleanly, .stopTurnLimitReached:
                            launchDetachedTeardownIfActive(generation: generation)
                            await emitTiming(stage: .turnFinished, turnID: turnID,
                                             detail: result.isStopTurnLimitReached ? "limit" : "stopped")
                            await transition(to: .idle, detail: nil, expectedGeneration: generation)
                            return .turnOver
                        case let .failure(_, userMessage, _, _):
                            launchDetachedTeardownIfActive(generation: generation)
                            await presentFailure(userMessage, generation: generation)
                            guard canContinueGeneration(generation) else { return .turnOver }
                            await emitTiming(stage: .turnFinished, turnID: turnID, detail: "failed")
                            await transition(to: .idle, detail: nil, expectedGeneration: generation)
                            return .turnOver
                        }
                    }
                }
                try Task.checkCancellation()
                if revealed {
                    // A fresh reading, never one prefetched before the pointer moved. The wait for the controls is over: only a
                    // player slow to draw them is waited for as after any step.
                    routingObservation = try await dependencies.observer.readNow()
                    if PlayerControls.isMissing(need, in: routingObservation.snapshot) {
                        routingObservation = try await reobserveForLoop(after: .wait(milliseconds: 0), picture: false)
                    }
                    currentObservation = routingObservation
                    observationLacksPicture = true
                    diagnose("player controls revealed found=\(!PlayerControls.isMissing(need, in: routingObservation.snapshot))")
                    // Drafted from the screen without the controls.
                    route = nil
                    await dependencies.router.cancelSpeculation()
                }
                if case .captions = need, revealed, PlayerControls.presence(in: routingObservation.snapshot) == .player,
                   PlayerControls.isMissing(need, in: routingObservation.snapshot) {
                    // The controls are up and none is the captions': the model looks for it, once.
                    await dependencies.router.cancelSpeculation()
                    await handOffToPlanner(transcript: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                                           generation: generation, onlyAnswer: SpokenMessages.captionsButtonNotFound())
                    return .turnOver
                }
                if isAGuess, need.isPosition, PlayerControls.isMissing(need, in: routingObservation.snapshot) {
                    // A picture after all: the words are what they were.
                    diagnose("no player controls came; words as said")
                    transcript = asSaid
                    readRequest(as: transcript, generation: generation)
                    turnIsAboutPlayer = false
                    turnSeeksAPlace = false
                } else if need.isPosition, PlayerControls.isMissing(need, in: routingObservation.snapshot) {
                    // No bar to click on: the planner looks and acts; a decision among what is there is a guess.
                    if !turnSawItStarted { turnSawItStarted = await mayHaveStarted(on: routingObservation.snapshot) }
                    diagnose("player bar missing; player=\(player == nil ? "none" : "found") revealed=\(revealed) "
                        + "started=\(turnSawItStarted ? "yes" : "maybe"); asking the text model")
                    await dependencies.router.cancelSpeculation()
                    turnAwaitsItsBar = true
                    await handOffToPlanner(
                        transcript: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                        note: turnSawItStarted ? PlayerControls.missingBarNote : PlayerControls.notStartedNote)
                    return .turnOver
                }
                return .goesOn
            }
            if let need, PlayerControls.isMissing(need, in: initialObservation.snapshot),
               need != .relativePosition || PlayerControls.player(in: initialObservation.snapshot) != nil {
                switch try await bringUpWhatIsMissing(need, &executedSteps) {
                case .goesOn: break
                case .turnOver: return
                }
            }

            // What other people will read is not chosen on half a page: it is read once more, and what is still in doubt is asked.
            if case let .item(request)? = turnIntent, turnChosenItem == nil, routingObservation.snapshot.truncated,
               case let finder = ItemButtonFinder(routingObservation.snapshot), case let pointer = await pointerForItem(),
               finder.needsTheRest(of: request) || finder.mayBeAnother(request, pointer: pointer),
               let again = try? await dependencies.observer.readNow() {
                try Task.checkCancellation()
                routingObservation = again
                currentObservation = again
                turnReadItsPageAgain = true
                diagnose("item page read again cut=\(again.snapshot.truncated)")
                route = nil
                await dependencies.router.cancelSpeculation()
            }

            // A single-use second decision: when the first action of a batch was refused because its target
            // changed, nothing has been done yet, so the request is routed again from the new screen.
            let redecisionReason = try await routeAndExecute(
                transcript: transcript,
                turnID: turnID,
                observation: routingObservation,
                preparedRoute: route,
                turnDeadline: turnDeadline,
                executedSteps: &executedSteps,
                generation: generation
            )
            let decideAgain: (String, inout Int) async throws -> Void = { [self] redecisionReason, executedSteps in
                await transition(to: .thinking, detail: nil, expectedGeneration: generation)
                let isUnderWindow = ActionExecutor.isUnderWindow(redecisionReason)
                if isUnderWindow || ActionExecutor.isOutOfReach(redecisionReason), turnIsAboutPlayer {
                    // Another window: the pointer over the player brings nothing back, and the bar's own steps were tried.
                    // Out of reach: the pointer was there already, and every other way to the bar was tried.
                    diagnose("player control \(isUnderWindow ? "under another window" : "out of reach"); asking the text model")
                    await handOffToPlanner(
                        transcript: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                        generation: generation, note: isUnderWindow ? PlayerControls.underWindowNote : PlayerControls.coveredNote)
                    return
                }
                if ActionExecutor.isCovered(redecisionReason), turnIsAboutPlayer {
                    try await uncoverPlayer(for: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                                            generation: generation)
                }
                // The video put its buttons away between the reading and the press.
                if inAPost.isMeant, let screen = currentObservation?.snapshot, let video = await videoWithoutControls(transcript, on: screen).video {
                    guard try await showControls(of: video, for: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation) else { return }
                }
                guard let newObservation = currentObservation else {
                    guard canContinueGeneration(generation) else { return }
                    return await endWithUntoldFailure(generation: generation)
                }
                let stillRefused = try await routeAndExecute(
                    transcript: transcript,
                    turnID: turnID,
                    observation: newObservation,
                    preparedRoute: nil,
                    redecisionReason: redecisionReason,
                    turnDeadline: turnDeadline,
                    executedSteps: &executedSteps,
                    generation: generation
                )
                if stillRefused != nil {
                    diagnose("player control still covered; asking the text model")
                    await handOffToPlanner(
                        transcript: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                        generation: generation, note: PlayerControls.coveredNote)
                }
            }
            if let redecisionReason { try await decideAgain(redecisionReason, &executedSteps) }
        } catch is CancellationError {
            launchDetachedTeardownIfActive(generation: generation)
            await emitTiming(stage: .turnFinished, turnID: turnID, detail: cancellationFinishDetail(generation: generation))
        } catch VersaillesError.cancelled {
            launchDetachedTeardownIfActive(generation: generation)
            await emitTiming(stage: .turnFinished, turnID: turnID, detail: cancellationFinishDetail(generation: generation))
        } catch {
            guard !Task.isCancelled, activeTurnGeneration == generation else { return }
            if isUnaddressed, state == .idle { return await endUnaddressed(refused: false, generation: generation) }
            if let reason = error as? ScreenOutOfReach {
                turnUntoldFailure = reason.message()
                return await endWithUntoldFailure(generation: generation)
            }
            launchDetachedTeardownIfActive(generation: generation)
            await publishFailure(error, detail: appText("Não consegui concluir o pedido.", "I couldn't complete the request."), expectedGeneration: generation)
            await emitTiming(stage: .turnFinished, turnID: turnID, detail: "error")
        }
    }

    /// What the turn before left, and what is known of this one from its words alone.
    private func forgetTheLastTurn(for transcript: Transcript, continuedQuestion: OpenQuestion?, pausesPlayer: Bool) {
        turnSubject = nil
        turnSelectedField = nil
        turnNavigation = nil
        turnUntoldFailure = nil
        turnIsAboutPlayer = false
        turnSeeksAPlace = false
        turnSawItStarted = false
        turnAwaitsItsBar = false
        turnSkip = nil
        noteWhatIsAsked(continuedQuestion == nil && !pausesPlayer ? transcript : nil)
        turnEarlier = whatCameBefore(transcript)
        turnTexts = turnEarlier.compactMap(\.text)
        turnTextsInReach = textsInReach(of: transcript)
        turnTimesForgotten = dependencies.recentRequest.conversation.timesForgotten
        turnReply = nil
        turnReadItsPageAgain = false
        turnDialogChanged = false
        (turnAskedHere, turnAskedHereIsRead, turnOnlyChecks) = (nil, false, false)
        (turnScreenAsked, lastLook, turnPressOpened) = (nil, nil, false)
        (turnChosenItem, turnWrongItem) = (nil, nil)
        turnPointer = nil
        pointerLeft = nil
        turnThread = nil
        turnText = nil
        turnTextField = nil
        turnTextPlace = nil
        turnOwnText = nil
        turnOwnTextIsThere = false
        turnSelectionBefore = nil
        // A request that was stopped changed a text, and it was not kept: what comes before it is no longer what is there.
        if turnChange != nil { dependencies.recentRequest.conversation.forgetChanges() }
        (turnChange, turnChangesLeft) = (nil, nil)
        turnWritesWhereTheyAre = false
        turnCursor = .asTheyLeftIt
        turnFilledField = nil
        turnFoundItsText = false
        turnIsSmallTalk = false
    }

    /// The screen a turn is decided on, read as far as its words need, and whether they may be a player's.
    private func firstScreen(
        for transcript: Transcript, asked: PlayerRequest?, followsMedia: Bool, createdItemApplication: AppRef?,
        isAboutAText: Bool, place: TextPlace?
    ) async throws -> (observation: ObservationUpdate, mayBeAPlayers: Bool) {
        let initialObservation: ObservationUpdate
        let (mayBeAPlayers, playersControls) = await readForAPlayer(asked, followsMedia: followsMedia)
        if let read = playersControls {
            try Task.checkCancellation()
            initialObservation = read
            currentObservation = read
            observationIsPartial = true
            observationIsControls = true
            await emitTiming(stage: .snapshotUpdated, detail: "controls")
        } else if !mayBeAPlayers, createdItemApplication == nil, turnConversation == nil, !isAboutAText, place == nil,
           let glance = await glanceForNewRequest(transcript) {
            try Task.checkCancellation()
            initialObservation = glance.update
            currentObservation = glance.update
            observationIsPartial = true
            observationIsGlance = true
            observationIsUnanswered = glance.isUnanswered
            await emitTiming(stage: .snapshotUpdated, detail: "glance")
        } else if !mayBeAPlayers, createdItemApplication == nil, turnConversation == nil, !isAboutAText, place == nil,
                  let read = await screenWithoutPicture(transcript) {
            pageRead = nil
            try Task.checkCancellation()
            initialObservation = read.update
            currentObservation = read.update
            observationIsPartial = read.isControls
            observationIsControls = read.isControls
            await emitTiming(stage: .snapshotUpdated, detail: read.isControls ? "controls" : "tree")
        } else {
            let screen: (update: ObservationUpdate, lacksPicture: Bool)
            if case let .whole(update, lacksPicture) = pageRead { screen = (update, lacksPicture) } else { screen = try await screenForNewRequest() }
            pageRead = nil
            try Task.checkCancellation()
            initialObservation = screen.update
            currentObservation = screen.update
            observationLacksPicture = screen.lacksPicture
            await emitTiming(stage: .snapshotUpdated, detail: "initial")
        }
        return (initialObservation, mayBeAPlayers)
    }

    /// "E menos 200?", "e em Londres?": goes on with what this Mac has just answered, with no screen and no model. False:
    /// the request is decided as any other.
    private func answerGoingOn(_ transcript: Transcript, turnID: UUID, generation: UInt64) async -> Bool {
        let conversation = dependencies.recentRequest.conversation
        guard let told = await conversation.answer(transcript.text, locale: transcript.locale, now: timeSource.now()),
              canContinueGeneration(generation) else { return false }
        await dependencies.router.cancelSpeculation()
        diagnose("answered from the last answer")
        launchDetachedTeardownIfActive(generation: generation)
        if let shown = await showAnswer(PlannerAnswer(text: told.text, readsScreen: false), isComplete: true, generation: generation) {
            turnReply = .answered(shown)
            turnText = .init(whole: shown)
            turnThread = told.thread
            await speakReply(shown, generation: generation)
        }
        guard canContinueGeneration(generation) else { return true }
        await emitTiming(stage: .turnFinished, turnID: turnID, detail: "answered")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
        return true
    }

    /// "Valeu", "quem é você?": a few words back, with no screen and no model. False: the request is decided as any other.
    private func answerSmallTalk(_ transcript: Transcript, turnID: UUID, generation: UInt64) async -> Bool {
        guard let talk = SmallTalk.read(transcript.text) else { return false }
        await dependencies.router.cancelSpeculation()
        diagnose("small talk")
        launchDetachedTeardownIfActive(generation: generation)
        let reply = dependencies.recentRequest.conversation.reply(to: talk, now: timeSource.now())
        turnIsSmallTalk = true
        await drawing?.value
        guard canContinueGeneration(generation) else { return true }
        if talk.kind.isCourtesy {
            await dependencies.overlay.showCourtesy(reply)
        } else {
            await dependencies.overlay.showAnswer(reply, isComplete: true)
        }
        // "Era só isso, obrigada" may be for whoever came to the door: aloud, only to who called.
        let isCalled = transcript.origin != .openMicrophone || Addressing.saysTheName(TextNormalizer.words(TextNormalizer.normalize(transcript.text)))
        if !talk.kind.isCourtesy || isCalled { await speakReply(reply, generation: generation) }
        guard canContinueGeneration(generation) else { return true }
        await emitTiming(stage: .turnFinished, turnID: turnID, detail: "answered")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
        return true
    }

    /// Keeps what this turn was for the next one to lean on, as it ends (`RecentConversation`).
    private func rememberTurn(ending detail: String?) async {
        guard !turnIsSmallTalk, let said = turnRequest?.transcript, turnRequest?.generation == activeTurnGeneration else { return }
        let conversation = dependencies.recentRequest.conversation, now = timeSource.now()
        // With a local last step the screen after it is still to come: the place is the one it acted on, or the app it opened.
        let screen = currentObservation ?? turnActedOn, app = screen?.snapshot.app ?? turnOpenedApplication
        let isPrivate = screen.map(Self.isPrivate) ?? Self.isPrivate(app)
        // Talk nobody asked for, and what the person took back, say nothing about what comes next.
        if ["ignored", "declined"].contains(detail) || detail?.hasPrefix("interrupted") == true {
            if let screen { forgetWhereItIsPrivate(screen) }
            if turnChange != nil { conversation.forgetChanges() }
            return
        }
        if suspiciousPage.markedFront != nil || turnScreenInstructionScore >= SafetyPolicy.default.injectionTaintThreshold
            || SurfaceClassifier.isPasswordManagerSurface(app: app) || !turnWithheldKinds.isEmpty {
            conversation.forget()
            return
        }
        let wakeWords = Set(FastPathEngine().config.wakeWordVariants)
        let outcome: RecentConversation.Exchange.Outcome
        var thread = turnThread
        if thread == nil, case let .answered(text)? = turnReply {
            thread = conversation.thread(of: said.text, answered: text, locale: said.locale, wakeWords: wakeWords)
        }
        // A sum or the time comes from no page.
        if thread == nil, isPrivate { return conversation.forgetExchanges() }
        if thread == nil, await isAboutMoney() {
            conversation.forgetWhatWasSaid()
            return
        }
        if let turnReply {
            outcome = turnReply
            if case .answered = turnReply {
                // "Mais 10" is now of the answer, not of the skip before it. "Não, o de baixo" is still of "já está curtido".
                if dependencies.recentRequest.question(now: timeSource.now())?.wasAlreadySo == true { dependencies.recentRequest.forgetLine() } else { dependencies.recentRequest.forget() }
            }
        } else {
            let steps = await currentTurnHistory().filter { $0.outcome == .success }.compactMap(shortLine)
            outcome = steps.isEmpty ? .notDone : .did(Array(steps.prefix(4)))
        }
        turnText?.keepOwner(from: turnEarlier.compactMap(\.text))
        let earlier = turnText.flatMap { textBefore($0, asked: said.text) }
        if var typed = turnText, let left = await textLeft(of: typed, with: earlier?.whole, typedIn: turnTextPlace) {
            (typed.whole, typed.start, typed.isMoreOfTheLast) = (left.whole, left.start, left.isMoreOfAnother)
            if left.isMoreOfAnother, let earlier {
                // A line more in a text of the person's leaves it theirs, and the title above it is still its title.
                (typed.isOfThePerson, typed.hasTitle) = (typed.isOfThePerson || earlier.isOfThePerson, earlier.hasTitle)
            }
            turnText = typed
        }
        if turnText?.isAPieceOfAnother == true { turnText = nil }
        let exchange = RecentConversation.Exchange(said: said.text, outcome: outcome, thread: thread, text: turnText)
        if outcome == .notDone, turnPageLookedAt == nil, let snapshot = currentObservation?.snapshot, let provider = dependencies.gateContextEnrichmentProvider {
            // No step made the gate look at the page, and what was asked there may be about money. It is kept once that is known.
            lateLook = Task.detached(priority: .utility) { [begun = turnTimesForgotten, cleared = conversation.timesCleared] in
                if await Self.isOfMoney(snapshot, provider) { return conversation.forgetWhatWasSaid() }
                conversation.note(exchange, at: now, begun: begun, cleared: cleared)
            }
            return
        }
        conversation.note(exchange, at: now, begun: turnTimesForgotten, changes: turnChangesLeft ?? changesOfTheText(after: conversation.changes(now: now)))
        turnChange = nil
        diagnose("conversation exchanges=\(conversation.exchanges(now: now).count)")
        if turnReply == nil, turnText == nil, let screen { forgetWhereItIsPrivate(screen) }
        if case let .clock(_, language)? = thread {
            // The next words may bring a place: its name has to be known before they are judged.
            let places = conversation.clock.places
            Task.detached(priority: .utility) { await places.prepare(language) }
        }
    }

    /// Whether this turn may be about a bank's page or a checkout. The gate looked at the page under each step: only what was told
    /// or typed from a later reading needs another look, which takes a moment on a long page.
    private func isAboutMoney() async -> Bool {
        if turnWasOnMoney { return true }
        guard turnReply != nil || turnText != nil, let observation = currentObservation, observation.generation != turnPageLookedAt,
              let provider = dependencies.gateContextEnrichmentProvider else { return false }
        return await Self.isOfMoney(observation.snapshot, provider)
    }

    private static func isOfMoney(_ snapshot: AccessibilitySnapshot, _ provider: any StepGateContextEnrichmentProvider) async -> Bool {
        isOfMoney(await look(at: snapshot, provider))
    }

    private static func look(at snapshot: AccessibilitySnapshot, _ provider: any StepGateContextEnrichmentProvider) async -> StepGateContextEnrichment {
        // Only the page is asked about: the step is never run.
        await provider.enrichment(for: ActionStep(id: UUID(), action: .wait(milliseconds: 0), origin: .fastPath), snapshot: snapshot)
    }

    private static let moneyFlows: Set<SensitiveFlow> = [.banking, .checkout]

    /// Whether the page shows that money moves there. What only its name suggests is for the gate to ask about.
    private static func isOfMoney(_ enrichment: StepGateContextEnrichment) -> Bool {
        !enrichment.sensitiveFlows.subtracting(enrichment.hintedFlows).isDisjoint(with: moneyFlows)
    }

    /// A password manager, a password being typed or a terminal in front: no talk of somebody nearby takes that to a model.
    private static func isPrivate(_ screen: ObservationUpdate) -> Bool {
        TurnRouterEngine.showsSecrets(RoutingContext(snapshot: screen.snapshot, observationMetadata: screen.metadata))
            || isPrivate(screen.snapshot.app) || isPrivate(screen.metadata?.focusedApp)
    }

    private static func isPrivate(_ app: AppRef?) -> Bool {
        SurfaceClassifier.isPasswordManagerSurface(app: app) || SurfaceClassifier.isShellSurface(app: app)
    }

    /// Nothing said before is gone on with once such a place, a bank's page or a checkout is in front. The page is asked about
    /// behind the request, which waits for none of this, and even when its session is over by then.
    private func forgetWhereItIsPrivate(_ screen: ObservationUpdate) {
        let conversation = dependencies.recentRequest.conversation
        if Self.isPrivate(screen) { return conversation.forgetExchanges() }
        if let looked = turnPageLookedAt, looked != 0, screen.generation == looked {
            // The gate has already told what this one is about.
            if turnWasOnMoney { conversation.forgetExchanges() }
            return
        }
        guard let provider = dependencies.gateContextEnrichmentProvider, let kept = conversation.lastKept else { return }
        Task {
            // What was said since then was kept with a look at its own place.
            guard await Self.isOfMoney(screen.snapshot, provider), conversation.lastKept == kept else { return }
            conversation.forgetExchanges()
        }
    }

    /// A step done, with the name of what it acted on in place of a reference that says nothing later.
    private func shortLine(_ entry: JournalEntry) -> String? {
        guard var line = entry.redactedLine else { return nil }
        if let reference = line.range(of: #"@[^\s"]+"#, options: .regularExpression) {
            line.replaceSubrange(reference, with: turnScenes[entry.stepID]?.targetName.map { "\"\($0.prefix(40))\"" } ?? "a control")
        }
        // An address is longer than what it says, and "Cambar%C3%A1+do+" is no place: what was searched for is kept whole.
        return String(line.prefix(line.hasPrefix("open-url ") ? 240 : 80))
    }

    /// Routes the request from `observation` and runs the chosen route.
    ///
    /// Returns a reason when the caller should route once more: the first action of the batch was refused
    /// because its approved target changed. Later actions never ask for it, because routing the whole
    /// request again would repeat the ones already done.
    private func routeAndExecute(
        transcript: Transcript,
        turnID: UUID,
        observation: ObservationUpdate,
        preparedRoute: PreparedRoute?,
        redecisionReason: String? = nil,
        turnDeadline: ContinuousClock.Instant,
        executedSteps: inout Int,
        generation: UInt64
    ) async throws -> String? {
        try Task.checkCancellation()
        let history = await currentTurnHistory()
        var observation = observation
        turnChosenName = await nameOfTheChosen(for: transcript, on: observation.snapshot)
        if observationLacksPicture {
            var words = RoutingContext(history: history, sessionOpen: true)
            (words.chosenName, words.isChosenNameAsked) = (turnChosenName, true)
            if PlayerControls.playsOrPauses(transcript) {
                words.audioPlaying = await dependencies.mediaPlayback?.isAudioPlaying()
            }
            words.pointer = await pointerForItem()
            words.chosenItem = turnChosenItem
            // Its controls did not show up: whoever looks for them needs the picture.
            let isLeftToTheModel = await videoWithoutControls(transcript, on: observation.snapshot).video != nil && VideosOnScreen.request(in: transcript)?.act != .play
            let needsNoModel = !isLeftToTheModel && (dependencies.router as? any ScreenlessRouting)?
                .needsNoModel(transcript, on: observation.snapshot, context: words) == true
            if !needsNoModel {
                await takePictureIfMissing(generation: generation)
                try Task.checkCancellation()
                observation = currentObservation ?? observation
            }
        }
        await keepWhatIsAlreadySo(transcript, on: observation.snapshot)
        if await onlyTakesBack(on: observation.snapshot, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation) { return nil }
        if transcript.goesOn == .perhaps {
            var isPrivate = Self.isPrivate(observation), forgets = isPrivate
            if !isPrivate, let provider = dependencies.gateContextEnrichmentProvider {
                let page = await Self.look(at: observation.snapshot, provider)
                // A word in the name of the page is enough to keep words in doubt from a model, unless it is only of a headline. So is what the
                // window shows, with no word of it in the name.
                isPrivate = page.showsMoney || !page.sensitiveFlows.subtracting(page.headlineFlows).isDisjoint(with: Self.moneyFlows)
                forgets = Self.isOfMoney(page)
            }
            if isPrivate {
                diagnose("words in doubt over a private place: asked of no model")
                if forgets { dependencies.recentRequest.conversation.forgetExchanges() }
                await endUnaddressed(refused: false, generation: generation)
                return nil
            }
            try Task.checkCancellation()
        }
        let remainingTime = remainingDuration(until: turnDeadline)
        // The picture is of the whole display, and what is beside the window in front was looked at by nobody. For words in doubt the list
        // of that window is enough to tell whom they are for; once they are taken, the next rounds see what those of any request do.
        let pictured = transcript.goesOn == .perhaps ? nil : observation
        var routingContext = RoutingContext(
            snapshot: typedIntoHiddenFields.annotating(observation.snapshot),
            screenImage: pictured?.image,
            history: history,
            iteration: 0,
            remainingSteps: max(0, configuration.maxStepsPerTurn - executedSteps),
            remainingTime: remainingTime,
            isConfirmationPending: false,
            sessionOpen: state == .listening || state == .thinking || state == .acting || state == .awaitingConfirmation,
            snapshotGeneration: observation.generation,
            replanReason: redecisionReason,
            // Geometry and metadata travel with the image/snapshot from the same observation.
            screenImageFrameInPoints: pictured?.imageFrameInPoints,
            observationMetadata: observation.metadata
        )
        routingContext.earlier = turnEarlier
        routingContext.pictureCheck = pictureCheck(for: pictured)
        if PlayerControls.playsOrPauses(transcript) {
            routingContext.audioPlaying = await dependencies.mediaPlayback?.isAudioPlaying()
        }
        turnPointer = await pointerForItem()
        routingContext.pointer = turnPointer
        routingContext.chosenItem = turnChosenItem
        routingContext.chosenName = turnChosenName
        routingContext.writesInAnItem = turnItem != nil
        // "mais" right after a scroll of an earlier turn scrolls again, for `RecentRequest.window` only.
        routingContext.recentRequestLine = dependencies.recentRequest.line(now: timeSource.now())
        turnMediaPosition = await mediaPosition(on: observation.snapshot)
        routingContext.mediaPosition = turnMediaPosition
        routingContext.plannerHint = await newItemHint(for: transcript, generation: generation)
        try Task.checkCancellation()

        let route = try await dependencies.router.route(
            transcript: transcript,
            context: routingContext,
            preparedRoute: preparedRoute
        )
        try Task.checkCancellation()

        switch route {
        case .ignore:
            await emitTiming(stage: .routeDecided, detail: "ignore")
            // L-R7-2: recheck generation/expiry after the await before any effect.
            guard canContinueGeneration(generation) else { return nil }
            if turnUntoldFailure != nil {
                await endWithUntoldFailure(generation: generation)
                return nil
            }
            if transcript.goesOn == .perhaps {
                await endUnaddressed(refused: false, generation: generation)
                return nil
            }
            launchDetachedTeardownIfActive(generation: generation)
            await emitTiming(stage: .turnFinished, turnID: turnID, detail: "ignored")
            await transition(to: .idle, detail: nil, expectedGeneration: generation)

        case let .local(steps, spokenReply):
            await emitTiming(stage: .routeDecided, detail: "local")
            return await executeBatchRoute(
                transcript: transcript,
                steps: steps,
                spokenReply: spokenReply,
                turnDeadline: turnDeadline,
                executedSteps: &executedSteps,
                mayRedecide: redecisionReason == nil,
                handsOff: redecisionReason != nil && PlayerControls.need(of: transcript) != nil,
                generation: generation
            )

        case let .decision(steps, spokenReply):
            await emitTiming(stage: .routeDecided, detail: "decision")
            return await executeBatchRoute(
                transcript: transcript,
                steps: steps,
                spokenReply: spokenReply,
                turnDeadline: turnDeadline,
                executedSteps: &executedSteps,
                mayRedecide: redecisionReason == nil,
                handsOff: redecisionReason != nil && PlayerControls.need(of: transcript) != nil,
                generation: generation,
                // Decision batch: the model chose the target from screen content, so the
                // gate must see screen text/image in the prompt exactly like planner steps.
                screenTextInPrompt: observationCarriesScreenText(observation)
            )

        case let .planner(stream):
            await emitTiming(stage: .routeDecided, detail: "planner")
            await executePlannerLoop(
                transcript: transcript,
                initialStream: stream,
                initialScreenTextInPrompt: observationCarriesScreenText(observation),
                turnDeadline: turnDeadline,
                executedSteps: &executedSteps,
                // A second decision is the turn's one new attempt, whichever route it lands on.
                mayReplanAfterFailure: redecisionReason == nil,
                generation: generation
            )

        case let .continuous(request):
            await emitTiming(stage: .routeDecided, detail: "continuous")
            await runContinuously(request, transcript: transcript, turnID: turnID, turnDeadline: turnDeadline,
                                  generation: generation)
        }
        return nil
    }

    /// The request was to be decided again and cannot be: what failed is said, and the turn ends. `spoken`: how a voice says it, when what is drawn has
    /// something of the screen in it.
    private func endWithUntoldFailure(spoken: String? = nil, generation: UInt64) async {
        launchDetachedTeardownIfActive(generation: generation)
        await presentFailure(turnUntoldFailure ?? SpokenMessages.targetChanged(), spoken: spoken, generation: generation)
        guard canContinueGeneration(generation) else { return }
        await emitTiming(stage: .turnFinished, detail: "failed")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
    }

    /// Something was drawn over the control of the player (its video, a cover of hidden controls): the pointer goes over the
    /// player and down to its bar, and the controls alone are read again.
    private func uncoverPlayer(
        for transcript: Transcript, turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async throws {
        guard let covered = currentObservation, let player = PlayerControls.player(around: covered.snapshot) else { return }
        for action in PlayerControls.reveal(over: player, in: covered.snapshot) {
            guard case .continueTurn = await runSingleStep(
                ActionStep(id: UUID(), action: action, origin: .fastPath,
                           provenance: TurnRouterEngine.provenance(
                               for: action, snapshot: covered.snapshot, snapshotGeneration: covered.generation)),
                turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation, reobserveAfter: false)
            else { return }
        }
        try Task.checkCancellation()
        if let router = dependencies.router as? any ScreenlessRouting, let controls = await dependencies.observer.controlsNow(),
           activeTurnGeneration == generation,
           router.settles(transcript, on: controls.snapshot, context: RoutingContext(sessionOpen: true)) {
            currentObservation = controls
            observationIsPartial = true
            observationIsControls = true
            diagnose("player uncovered reading=controls")
            return
        }
        let screen = try await reobserveForLoop(after: .wait(milliseconds: 0), picture: false)
        guard activeTurnGeneration == generation else { return }
        currentObservation = screen
        observationLacksPicture = true
        diagnose("player uncovered reading=tree")
    }

    /// A model that took a place of the media over brought its bar up, or started the media: the bar takes it there, with no other round.
    /// `startedBy`: the click was on the picture, and the controls are given time to be drawn. True when the turn ended.
    private func seekWithTheBarThatCameUp(
        for transcript: Transcript, startedBy isTheStart: Bool, turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async -> Bool {
        func isThere() -> Bool { currentObservation.map { PlayerControls.isSettledByTheBar(transcript, on: $0.snapshot) } == true }
        do {
            if isTheStart {
                for look in 0..<Self.looksForAStartedPlayer where !isThere() {
                    guard activeTurnGeneration == generation, let screen = currentObservation?.snapshot else { return true }
                    if look == 0, let player = PlayerControls.likelyPlayer(in: screen) {
                        guard try await bringUpControls(of: player, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation)
                        else { return true }
                    } else {
                        let wait = ActionStep(id: UUID(), action: .wait(milliseconds: PlayerControls.startMilliseconds), origin: .fastPath)
                        let result = await runSingleStep(
                            wait, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation, reobserveAfter: false, picture: false)
                        guard await goesOn(after: result, generation: generation) else { return true }
                        currentObservation = try await dependencies.observer.readNow()
                        observationLacksPicture = true
                    }
                }
                diagnose("media started by the click on its picture; bar=\(isThere())")
            }
            guard activeTurnGeneration == generation else { return true }
            guard let screen = currentObservation, isThere(), let turnID = activeTurnID else { return false }
            // Refused there, it is the model's again.
            turnAwaitsItsBar = false
            diagnose("the bar came up; the place asked for is taken on it")
            return try await routeAndExecute(
                transcript: transcript, turnID: turnID, observation: screen, preparedRoute: nil, turnDeadline: turnDeadline,
                executedSteps: &executedSteps, generation: generation) == nil
        } catch {
            guard Task.isCancelled || activeTurnGeneration != generation else { return false }
            launchDetachedTeardownIfActive(generation: generation)
            return true
        }
    }

    /// Whether the media on `screen` was started already, for all that can be told: a click on its picture would then pause it. With its
    /// controls away, what the Mac plays and no other tab does is it; and so it counts when nobody can say whether anything plays.
    private func mayHaveStarted(on screen: AccessibilitySnapshot) async -> Bool {
        guard PlayerControls.mayNotHaveStarted(in: screen) else { return true }
        guard let sounds = await dependencies.mediaPlayback?.isAudioPlaying() else { return true }
        return sounds && !ScreenIntentResolver.anotherMayTakeTheKey(on: screen)
    }

    /// A player is drawn, and starts, within a second or two of the click on its picture.
    private static let looksForAStartedPlayer = 3

    /// Returns a reason when the request should be decided again (see `routeAndExecute`). `handsOff`: it already was, and
    /// what is refused once more goes to the text model instead of ending here.
    private func executeBatchRoute(
        transcript: Transcript,
        steps: [ActionStep],
        spokenReply: String?,
        turnDeadline: ContinuousClock.Instant,
        executedSteps: inout Int,
        mayRedecide: Bool,
        handsOff: Bool = false,
        generation: UInt64,
        screenTextInPrompt: Bool = false
    ) async -> String? {
        // No step and a reply: the router has something to tell the person instead of an action (a question
        // about which app was meant). It goes on the pill, not only to the speaker, which may be off.
        if steps.isEmpty, let reply = spokenReply?.trimmingCharacters(in: .whitespacesAndNewlines), !reply.isEmpty {
            guard !Task.isCancelled, activeTurnGeneration == generation else { return nil }
            if let play = PlayByName.read(transcript, front: nil),
               let offer = currentObservation.flatMap({ ShownByName($0.snapshot).offer(for: play) }), offer.question() == reply {
                await endAsking(reply, asked: transcript.text, hint: nil, offer: offer, generation: generation)
                return nil
            }
            let asks = keepTheQuestion(about: transcript)
            if asks { rememberAsking(reply) }
            launchDetachedTeardownIfActive(generation: generation)
            await presentFailure(reply, generation: generation)
            guard canContinueGeneration(generation) else { return nil }
            // As the model's question: the typing field waits for the answer.
            await emitTiming(stage: .turnFinished, detail: asks ? "ask" : "replied")
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
            return nil
        }
        if let step = steps.first, step.rationale == PlayByName.rationale,
           let play = PlayByName.read(transcript, front: nil) {
            await playNamed(play, opening: step, transcript: transcript, turnDeadline: turnDeadline,
                            executedSteps: &executedSteps, generation: generation)
            return nil
        }
        if let step = steps.first, step.rationale == PlayByName.shownRationale, let play = PlayByName.read(transcript, front: nil),
           case let .click(.element(id), _, _) = step.action,
           let video = currentObservation?.snapshot.elements.first(where: { $0.id == id }) {
            await playShown(video, of: play, by: step, transcript: transcript, turnDeadline: turnDeadline,
                            executedSteps: &executedSteps, generation: generation, screenTextInPrompt: screenTextInPrompt)
            return nil
        }
        if let step = steps.first, step.rationale == SearchThenOrder.rationale, case let .openURL(page) = step.action,
           let chain = SearchThenOrder(page: page, request: transcript.text) {
            await searchThenOrder(chain, opening: step, transcript: transcript, turnDeadline: turnDeadline,
                                  executedSteps: &executedSteps, generation: generation)
            return nil
        }
        if let step = steps.first, step.rationale == ItemDeletion.rationale {
            return await deleteItem(transcript.text, opening: step, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                                    mayRedecide: mayRedecide, generation: generation)
        }
        if case let .item(request)? = turnIntent, let step = steps.first, step.rationale == ItemFlow.rationale {
            return await actOnItem(request, opening: step, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                                   mayRedecide: mayRedecide, generation: generation)
        }
        // A player that was stopped when the request came, and is to play from the point it is taken to.
        let playsFromThere = steps.count == 1 && steps[0].origin == .fastPath && FastPathEngine().whenStopped(transcript) == .playsFromThere
            && ScreenIntentResolver.playButton(on: currentObservation?.snapshot) != nil
        // The tab a close by name is about, as it was on the screen the request was routed from.
        let tabToClose = steps.contains { $0.rationale == TabCommands.closeRationale }
            ? elementPressed(by: steps.first?.action) : nil
        // Looked at once the key is out, which may go to something else.
        let playerToStop = steps.count == 1 && steps[0].action == ScreenIntentResolver.mediaKey && PlayerControls.playOrPauseOfTheVideo(transcript) == .pause
            ? currentObservation.flatMap { PlayerControls.playerThatSaysNothing(in: $0.snapshot) } : nil
        for (index, step) in steps.enumerated() {
            guard !Task.isCancelled, activeTurnGeneration == generation else { return nil }
            if wasDoneWhileSpeaking(step) { continue }
            if [TabCommands.closeRationale, NamedClose.inFrontRationale].contains(step.rationale) {
                let confirmed = step.rationale == NamedClose.inFrontRationale
                    ? await confirmsPageStillInFront(generation: generation)
                    : await confirmsTabInFront(tabToClose, generation: generation)
                guard !Task.isCancelled, activeTurnGeneration == generation else { return nil }
                if !confirmed {
                    diagnose("step refused action=press reason=tabNotConfirmedInFront")
                    let outcome: ActionOutcome = .failed(reason: "Tab asked to close is not confirmed in front")
                    await dependencies.journal.record(step: step, outcome: outcome, duration: .zero, effectApplied: false)
                    await dependencies.eventBus.publish(.stepFinished(step, outcome))
                    launchDetachedTeardownIfActive(generation: generation)
                    await presentFailure(SpokenMessages.tabNotConfirmed(), generation: generation)
                    guard canContinueGeneration(generation) else { return nil }
                    await emitTiming(stage: .turnFinished, detail: "failed")
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                    return nil
                }
            }
            let readiness = await placeNewItem(step, of: transcript, onlyMakes: true, turnDeadline: turnDeadline,
                                               executedSteps: &executedSteps, generation: generation)
            if case .ended = readiness { return nil }
            if case .model = readiness {
                guard !Task.isCancelled, activeTurnGeneration == generation else { return nil }
                // The planner is given a screen, waited for and read in full.
                if observationIsPartial,
                   let updated = try? await (index > 0 ? reobserveForLoop(after: steps[index - 1].action) : currentObservationForLoop()) {
                    guard !Task.isCancelled, activeTurnGeneration == generation else { return nil }
                    currentObservation = updated
                }
                await handOffToPlanner(
                    transcript: transcript,
                    turnDeadline: turnDeadline,
                    executedSteps: &executedSteps,
                    generation: generation
                )
                return nil
            }
            // What was dictated for the item just made goes in it, or nowhere.
            if await endsWithoutTheItem(step, before: steps[(index + 1)...], generation: generation) { return nil }
            if await openItemKept(from: step, generation: generation) != nil {
                // M8: a batch has no new round to make the item first; nothing is written into the one open.
                diagnose("step refused action=\(LoopDiagnostics.verb(of: step.action)) origin=\(step.origin.rawValue) reason=newItemNotCreated; batch stopped")
                let outcome: ActionOutcome = .failed(reason: Self.newItemNotCreatedReason)
                await dependencies.journal.record(step: step, outcome: outcome, duration: .zero, effectApplied: false)
                await dependencies.eventBus.publish(.stepFinished(step, outcome))
                launchDetachedTeardownIfActive(generation: generation)
                await presentFailure(SpokenMessages.newItemNotCreated(), generation: generation)
                guard canContinueGeneration(generation) else { return nil }
                await emitTiming(stage: .turnFinished, detail: "failed")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return nil
            }
            let afterwards = playsFromThere ? .reobserve : playerToStop != nil ? .goOn
                : AfterStep(after: step, next: index + 1 < steps.count ? steps[index + 1] : nil)
            var result = await runSingleStep(
                step, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                screenTextInPrompt: screenTextInPrompt, picture: false, afterwards: afterwards
            )
            // The application changed its window or focus after it looked ready: the executor saw it and sent nothing, and
            // the screen was read again after the whole wait. The step is judged and tried on that one, once.
            if case .failure(_, _, true, _) = result, index > 0, case .readOnceReady = AfterStep(after: steps[index - 1], next: step) {
                diagnose("step again action=\(LoopDiagnostics.verb(of: step.action)) reason=changedAfterReady")
                result = await runSingleStep(
                    step, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                    screenTextInPrompt: screenTextInPrompt, picture: false, afterwards: afterwards
                )
            }
            switch result {
            case .continueTurn:
                continue
            case .stopTurnCleanly, .stopTurnLimitReached:
                launchDetachedTeardownIfActive(generation: generation)
                await emitTiming(stage: .turnFinished, detail: result.isStopTurnLimitReached ? "limit" : "stopped")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return nil
            case .stopTurnInterrupted:
                launchDetachedTeardownIfActive(generation: generation)
                return nil
            case let .failure(reason, userMessage, true, _) where (mayRedecide || handsOff) && index == 0:
                turnUntoldFailure = userMessage
                return reason
            case let .failure(_, userMessage, _, _):
                launchDetachedTeardownIfActive(generation: generation)
                await presentFailure(userMessage, generation: generation)
                guard canContinueGeneration(generation) else { return nil }
                await emitTiming(stage: .turnFinished, detail: "failed")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return nil
            }
        }

        guard !Task.isCancelled, activeTurnGeneration == generation else { return nil }
        if let playerToStop, await !stops(
            playerToStop, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation) { return nil }
        guard !Task.isCancelled, activeTurnGeneration == generation else { return nil }
        if playsFromThere, await !playFromThere(turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation) { return nil }
        guard !Task.isCancelled, activeTurnGeneration == generation else { return nil }
        if let spokenReply, !spokenReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // On the pill as well as spoken: what was done ("Pesquisei no navegador"), never silence.
            await presentNotice(spokenReply, generation: generation, state: .acting)
        }
        // L-R7-2 (PROBE 2): `speakReply` above is a suspension point — a watchdog-expired
        // or superseded turn must not launch teardown nor drop the next turn's state.
        guard canContinueGeneration(generation) else { return nil }
        launchDetachedTeardownIfActive(generation: generation)
        await emitTiming(stage: .turnFinished, detail: "done")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
        return nil
    }

    /// The media was taken to a point, and is to play from there: the player's own button, once, and only when the screen read after the
    /// click still says that it is stopped. The bar may have started it, and the button would then pause it. False when the turn ended here.
    private func playFromThere(turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64) async -> Bool {
        guard let button = ScreenIntentResolver.playButton(on: currentObservation?.snapshot) else {
            diagnose("play from there pressed=no")
            return true
        }
        diagnose("play from there pressed=yes")
        var press = step(on: .performElementAction(button.id, name: "AXPress"), origin: .fastPath)
        press.movesThePlayer = ScreenIntentResolver.movesThePlayer(press.action, for: .media(.play), on: currentObservation?.snapshot)
        let pressed = await runSingleStep(
            press, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation, picture: false, afterwards: .verifyBehind)
        return await goesOn(after: pressed, generation: generation)
    }

    // MARK: - Play by name

    /// Opens the video search, presses the result that carries the name, or else the first one, and waits for the sound (`PlayByName`), with
    /// no model. What is not clear goes to the planner with the page already open. Every wait ends with the turn.
    private func playNamed(
        _ play: PlayByName, opening: ActionStep, transcript: Transcript,
        turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async {
        askedHere(transcript, executedSteps)
        let soundBefore = await dependencies.mediaPlayback?.isAudioPlaying()
        if !wasDoneWhileSpeaking(opening) {
            let opened = await runSingleStep(
                opening, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                reobserveAfter: false)
            guard await goesOn(after: opened, generation: generation) else { return }
        }

        var watch = PlayByName.Watch(play)
        var byName = true, isAGuess = false
        let ceiling = min(turnDeadline, timeSource.now().advanced(by: PlayByName.resultsWait))
        var chosen: ScreenElement?
        var readings = 0
        watching: while canContinueGeneration(generation) {
            if let update = try? await dependencies.observer.readNow(), canContinueGeneration(generation) {
                currentObservation = update
                readings += 1
                switch watch.read(update.snapshot) {
                case let .chosen(element):
                    chosen = element
                    break watching
                case let .first(element):
                    (chosen, byName) = (element, false)
                    isAGuess = !play.resembles(element, on: update.snapshot)
                    break watching
                case .none:
                    break watching
                case .waiting:
                    break
                }
            }
            guard timeSource.now() < ceiling,
                  (try? await timeSource.sleep(timeSource.now().advanced(by: PlayByName.pollInterval))) != nil
            else { break }
        }
        guard canContinueGeneration(generation) else { return }
        let why = chosen == nil ? " reason=\(watch.miss.rawValue)" : ""
        diagnose("play by name chosen=\(chosen == nil ? "no" : isAGuess ? "ask" : byName ? "yes" : "first") readings=\(readings)\(why)")
        if isAGuess {
            // Nothing there says anything like it: which one is for the person to say, with the list open.
            let items = currentObservation.map { ShownByName($0.snapshot).items } ?? []
            await endAsking(SpokenMessages.searchOpenedWhichOne(), asked: transcript.text, hint: nil,
                            offer: ShownByName.Offer(items: items), generation: generation)
            return
        }
        guard let chosen else {
            await handOffToPlanner(transcript: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                                   generation: generation, note: PlayByName.resultsNote)
            return
        }

        await press(chosen, of: play, by: step(on: .click(target: .element(chosen.id), button: .left, count: 1), origin: .planner),
                    soundBefore: soundBefore, transcript: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                    generation: generation, noteIfNotPressed: PlayByName.resultsNote)
    }

    /// Presses what the page in front already lists (`ShownByName`) and waits for it to play. No search is opened.
    private func playShown(
        _ video: ScreenElement, of play: PlayByName, by chosen: ActionStep? = nil, transcript: Transcript,
        turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64, screenTextInPrompt: Bool = false
    ) async {
        let soundBefore = await dependencies.mediaPlayback?.isAudioPlaying()
        guard canContinueGeneration(generation) else { return }
        diagnose("play by name chosen=shown")
        await press(video, of: play, by: chosen ?? step(on: .click(target: .element(video.id), button: .left, count: 1), origin: .planner),
                    soundBefore: soundBefore, transcript: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                    generation: generation, screenTextInPrompt: screenTextInPrompt)
    }

    /// The press on what was chosen, and the wait for it to play. What does not go so is the planner's.
    private func press(
        _ chosen: ScreenElement, of play: PlayByName, by press: ActionStep, soundBefore: Bool?, transcript: Transcript,
        turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64, noteIfNotPressed: String? = nil,
        screenTextInPrompt: Bool = false
    ) async {
        let results = currentObservation?.snapshot
        let isHere = askedHere(transcript, executedSteps)?.isOn == true
        let pressed = await runSingleStep(
            press, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
            screenTextInPrompt: screenTextInPrompt, reobserveAfter: false)
        // The press did not happen (the page moved under the choice, say) and nothing refused it: the screen as it
        // is now is the model's.
        if case .failure(_, _, _, false) = pressed {
            _ = await readScreenAnew(generation: generation)
            guard canContinueGeneration(generation) else { return }
            await handOffToPlanner(transcript: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                                   generation: generation, note: noteIfNotPressed)
            return
        }
        guard await goesOn(after: pressed, generation: generation) else { return }
        // Nil: the system cannot say what sounds, and the press is taken as it is.
        if let soundBefore {
            var playing = await playbackStarted(
                soundBefore: soundBefore, screenBefore: results, acted: true, pressed: chosen.frame, turnDeadline: turnDeadline,
                generation: generation, wait: PlayByName.startWait)
            if !playing, canContinueGeneration(generation), await readScreenAnew(generation: generation),
               let snapshot = currentObservation?.snapshot {
                // With no player there yet, the page is still opening: it gets the second wait first.
                if !soundBefore, isHere, openedInSilence(since: results), newestLook.map(AskedHere.hasAPlayer) == true {
                    await finishHere(telling: nil, generation: generation)
                    return
                }
                // A video that did not start by itself: its own play button, once, and only on its own page.
                if let app = results?.app, let button = play.playButton(on: snapshot, pressed: chosen, in: app) {
                    let again = await runSingleStep(
                        step(on: .performElementAction(button.id, name: "AXPress"), origin: .planner),
                        turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                        reobserveAfter: false)
                    guard await goesOn(after: again, generation: generation) else { return }
                }
                // A page still opening gets its time too.
                playing = await playbackStarted(
                    soundBefore: soundBefore, screenBefore: results, acted: true, pressed: chosen.frame, turnDeadline: turnDeadline,
                    generation: generation)
            }
            guard canContinueGeneration(generation) else { return }
            if !playing {
                _ = await readScreenAnew(generation: generation)
                guard canContinueGeneration(generation) else { return }
                if !soundBefore, isHere, openedInSilence(since: results) {
                    await finishHere(telling: nil, generation: generation)
                    return
                }
                turnPressOpened = results.flatMap { results in newestLook.map { PlaybackRequest.isAnotherScreen($0, than: results) } } == true
                turnOnlyChecks = !soundBefore && turnPressOpened
                await handOffToPlanner(
                    transcript: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                    generation: generation, note: PlaybackRequest.note)
                return
            }
        }
        guard canContinueGeneration(generation) else { return }
        // On the pill only, so that the person sees when it is not the one: no model and no voice gets the page's words.
        let title = PlayByName.shownTitle(chosen)
        if !title.isEmpty {
            await showActing(detail: SpokenMessages.playing(title: title), expectedGeneration: generation)
            guard canContinueGeneration(generation) else { return }
        }
        launchDetachedTeardownIfActive(generation: generation)
        await emitTiming(stage: .turnFinished, detail: "done")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
    }

    // MARK: - One item of the screen

    /// The step the person last said yes to, and the question they answered.
    private var lastApproved: (step: UUID, question: String)?
    /// The step being run on an item: a question about it knows what it asks.
    private var itemStep: (id: UUID, flow: ItemFlow)?
    /// What that yes was for, for the other ways of doing the same (`deleteItem`).
    private var lastYes: SafetyEvaluation?
    /// Nothing of the last step reached the application: another way of doing it is no repetition.
    private var lastStepSentNothing = false
    /// The step on an item that got its yes and is judged again on a new reading, and what the yes was for.
    private var approvedItemStep: (id: UUID, evaluation: SafetyEvaluation?)?
    /// The step that deletes items and got its yes, how many that yes was for, and how their list calls the first one when the reading does not say.
    private var approvedCount: (id: UUID, items: Int, first: String?)?
    /// How its list calls the line that "esse arquivo" is about, when the reading hides that.
    private var turnChosenName: String?
    /// The step whose item was not where it had been, and was looked for by its name: only once.
    private var itemLookedFor: UUID?

    /// Where the person points, for "esse": asked only for a request about an item, or about the video in one.
    private func pointerForItem() async -> Point? {
        if case .item? = turnIntent { return await dependencies.executor.pointerSurroundings().pointer }
        guard let request = turnRequest?.transcript, VideosOnScreen.request(in: request) != nil else { return nil }
        if let pointerLeft { return pointerLeft }
        return await dependencies.executor.pointerSurroundings().pointer
    }

    /// Where the person had the pointer before it was brought to a video of theirs, in this turn.
    private var pointerLeft: Point??

    /// "Coloca o vídeo da Ana em tela cheia": hers, when its controls are not there yet. Only the pointer over it brings them.
    private func videoWithoutControls(_ transcript: Transcript, on screen: AccessibilitySnapshot) async -> (video: VideosOnScreen.Video?, isMeant: Bool) {
        guard let request = VideosOnScreen.request(in: transcript) else { return (nil, false) }
        let videos = VideosOnScreen(screen)
        guard !videos.videos.isEmpty else { return (nil, false) }
        let heard = request.act == .pause ? await dependencies.mediaPlayback?.isAudioPlaying() == true : false
        guard case let (video?, why) = videos.choose(request, pointer: await pointerForItem(), looks: pointerLeft == nil, heard: heard) else { return (nil, false) }
        return (why == .hiding || videos.move(request.act, on: video) == .hidden ? video : nil, true)
    }

    /// Brings up the controls of `video`. One that only seemed to play leaves the request to another, which may hide its own too: that is
    /// the last one looked at. False when the turn ended on the way.
    private func showControls(
        of video: VideosOnScreen.Video, for transcript: Transcript, turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async throws -> Bool {
        guard try await bringUpControls(of: video.surface, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation) else { return false }
        guard let screen = currentObservation?.snapshot else { return true }
        let hidden = await videoWithoutControls(transcript, on: screen).video
        diagnose("video controls revealed found=\(hidden == nil)")
        guard let hidden, hidden.surface.frame != video.surface.frame else { return true }
        return try await bringUpControls(of: hidden.surface, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation)
    }

    /// The pointer goes over `player`, and the screen is read again. False when the turn ended on the way.
    private func bringUpControls(
        of player: ScreenElement, turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async throws -> Bool {
        guard let screen = currentObservation else { return true }
        if executedSteps == 0, turnScreenAsked == nil { turnScreenAsked = screen.snapshot }
        if pointerLeft == nil { pointerLeft = await dependencies.executor.pointerSurroundings().pointer }
        for action in PlayerControls.reveal(over: player, in: screen.snapshot) {
            let step = ActionStep(id: UUID(), action: action, origin: .fastPath, provenance: TurnRouterEngine.provenance(
                for: action, snapshot: screen.snapshot, snapshotGeneration: screen.generation))
            // Nothing is read between one move and the next: only what is there at the end counts.
            let result = await runSingleStep(step, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation, reobserveAfter: false)
            guard await goesOn(after: result, generation: generation) else { return false }
        }
        try Task.checkCancellation()
        currentObservation = try await dependencies.observer.readNow()
        observationLacksPicture = true
        return true
    }

    /// "Pausa o vídeo", "continua o vídeo", with the buttons of the player in front away: the media key goes to what sounds, which may be
    /// something else. With nothing heard, with a tab behind or a floating player that plays, or to play it, the player is looked at first.
    private func playerToLookAt(for transcript: Transcript, on screen: AccessibilitySnapshot) async -> ScreenElement? {
        guard let command = PlayerControls.playOrPauseOfTheVideo(transcript), let player = PlayerControls.playerThatSaysNothing(in: screen) else { return nil }
        if command == .play || ScreenIntentResolver.anotherMayTakeTheKey(on: screen) { return player }
        return await dependencies.mediaPlayback?.isAudioPlaying() == false ? player : nil
    }

    /// The media key went for "pausa o vídeo" while `player`, in front, had its buttons away. One that stops shows them again by itself; the
    /// pointer goes to one that does not, and its own button is pressed when it still offers to stop. False when the turn ended here.
    private func stops(
        _ player: ScreenElement, turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async -> Bool {
        do {
            for look in 0..<Self.looksAtAPausedPlayer {
                if look > 0 {
                    let wait = await runSingleStep(
                        step(on: .wait(milliseconds: PlayerControls.revealMilliseconds / 2), origin: .fastPath), turnDeadline: turnDeadline,
                        executedSteps: &executedSteps, generation: generation, reobserveAfter: false, picture: false)
                    guard await goesOn(after: wait, generation: generation) else { return false }
                }
                let now = try await dependencies.observer.readNow()
                guard canContinueGeneration(generation) else { return false }
                currentObservation = now
                observationLacksPicture = true
                // One that offers to stop may only be late to change its button, and pressed then it would play again.
                if PlayerControls.playerThatSaysNothing(in: now.snapshot) == nil,
                   ScreenIntentResolver.pauseButton(ofThePlayerAmong: now.snapshot.elements) == nil { break }
            }
            if let now = currentObservation?.snapshot, PlayerControls.playerThatSaysNothing(in: now) != nil {
                guard try await bringUpControls(of: player, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation)
                else { return false }
            }
        } catch { return canContinueGeneration(generation) }
        guard let button = ScreenIntentResolver.pauseButton(ofThePlayerAmong: currentObservation?.snapshot.elements ?? []) else {
            diagnose("video in front after the media key: stopped")
            return true
        }
        diagnose("video in front after the media key: still playing; its own button")
        var press = step(on: .performElementAction(button.id, name: "AXPress"), origin: .fastPath)
        press.movesThePlayer = ScreenIntentResolver.movesThePlayer(press.action, for: .media(.pause), on: currentObservation?.snapshot)
        let pressed = await runSingleStep(
            press, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation, picture: false, afterwards: .verifyBehind)
        return await goesOn(after: pressed, generation: generation)
    }

    private static let looksAtAPausedPlayer = 3

    /// The turn ends asking which item: a short answer goes on with it (`ItemQuestion`). An answer is not asked about again.
    /// Returns whether a question waits.
    private func keepTheQuestion(about transcript: Transcript) -> Bool {
        guard turnChosenItem == nil, case let .item(request)? = turnIntent, !request.lacksText, let screen = currentObservation?.snapshot,
              case let .several(items) = ItemButtonFinder(screen).find(request, pointer: turnPointer),
              let question = ItemQuestion(request, said: transcript.text, by: currentSpeaker, items: items, on: screen) else { return false }
        dependencies.recentRequest.ask(question, at: timeSource.now())
        return true
    }

    /// "Já está curtido" may be about another than the one meant: "não, o de baixo" then does it there.
    private func keepWhatIsAlreadySo(_ transcript: Transcript, on screen: AccessibilitySnapshot) async {
        guard case let .item(request)? = turnIntent, [.like, .save].contains(request.action), case let pointer = await pointerForItem(), case let finder = ItemButtonFinder(screen),
              case let .alreadyDone(item) = turnChosenItem.map({ finder.find(chosen: $0, for: request) }) ?? finder.find(request, pointer: pointer),
              let question = ItemQuestion(correcting: request, done: item, wasAlreadySo: true, said: transcript.text, by: currentSpeaker, on: screen) else { return }
        dependencies.recentRequest.ask(question, at: timeSource.now())
    }

    /// The conversation keeps that this was asked. Not the words, when they are of the ones it never keeps: it would forget
    /// everything, and with it the question, before anybody answers.
    private func rememberAsking(_ question: String) {
        let asked = RecentConversation.Exchange.Outcome.asked(question)
        turnReply = RecentConversation.isSensitive(.init(said: "", outcome: asked, thread: nil)) ? nil : asked
    }

    /// The acts that others will see in what was asked for, and whose items were said for each. A request for one item alone says it by
    /// itself; in any other, only an act with a name counts.
    private var askedOfItems: [(request: ItemRequest, owners: [[String]])] {
        if case let .item(request)? = turnIntent { return request.action.isSeenByOthers ? [(request, [request.which.name].compactMap(\.self))] : [] }
        guard let text = currentRequestText else { return [] }
        let isTyped = turnRequest?.transcript.origin == .typed
        return ItemRequest.Action.allCases.filter(\.isSeenByOthers).map { ItemRequest.mention(of: $0, in: text, isTyped: isTyped) }.filter { !$0.owners.isEmpty }
    }

    /// The model may be the one that finds the item. The question says whose it is all the same, and half a page is as little to go by.
    /// Somebody else's than who was said is asked about before other people see it, whatever the words of the request release.
    private func knowingTheItem(_ step: ActionStep, pressing button: ScreenElement?, asking question: String?) -> (step: ActionStep, question: String?) {
        guard question == nil, step.origin == .planner, Self.presses(step.action), let button, let screen = currentObservation?.snapshot else { return (step, question) }
        guard let (flow, owners) = askedOfItems.lazy.compactMap({ asked in
            ItemFlow(asked.request, button: button.id, on: screen).map { ($0, asked.owners) }
        }).first else { return (step, question) }
        let request = flow.request, finder = ItemButtonFinder(screen), isAlone = turnIntent == .item(request)
        let isToDo = request.action == .comment || flow.item.isDone == request.undoes
        // In a sentence of any other kind the name may be of who writes in a chat: only what is known to be by somebody else is asked about.
        let isAnothers = (isAlone || flow.item.isPerson) && !owners.isEmpty && owners.allSatisfy { finder.isAnothers(flow.item, than: $0, in: currentRequestText) }
        guard isAnothers || isAlone && request.action.publishes && isToDo else { return (step, question) }
        var known = step
        known.mayBeAnotherItem = isAnothers || finder.mayBeAnother(request, pointer: turnPointer)
        // Done already, the press takes it back: the gate's own question says which button that is.
        guard isToDo || flow.item.isDone == nil else { return (known, question) }
        itemStep = (step.id, flow)
        return (known, flow.question())
    }

    /// The question of a reply held only because its screen came cut again: were that all of it, the press would go. Asked about now, it is
    /// asked once, for all of it, and a yes covers sending that text there (`actOnItem`).
    private func questionOfAll(_ step: ActionStep, heldBy decision: StepGateDecision, in context: StepGateContext) async -> String? {
        guard step.opensAReply, case .confirm = decision, context.snapshot?.truncated == true, let itemStep, itemStep.id == step.id else { return nil }
        var whole = context
        whole.snapshot?.truncated = false
        guard case .allow = await dependencies.gate.evaluate(step: step, context: whole) else { return nil }
        return itemStep.flow.question(ofAll: true)
    }

    /// A scroll over a button presses nothing, nor does a Tab from it.
    private static func presses(_ action: Action) -> Bool {
        switch action {
        case .click, .performElementAction: true
        case let .press(combo): combo.modifiers.isEmpty && ["return", "space"].contains(combo.key)
        default: false
        }
    }

    /// The button of an item that a click by position lands on: whose it is counts as much as when the model names the button.
    private func itemButton(under action: Action, hits: [ObservedHit]) -> ScreenElement? {
        guard case let .click(.point(point), _, _) = action else { return nil }
        let asked = askedOfItems
        guard !asked.isEmpty, let screen = currentObservation?.snapshot else { return nil }
        let finder = ItemButtonFinder(screen)
        return asked.lazy.compactMap { finder.button(at: point, hitting: hits.first?.id, for: $0.request.action) }.first
    }

    /// `step` after its yes, on the screen as it is now: the yes is for the item of the question, wherever it is by then. Only after a
    /// question, so what asks none is as quick as it was. Nil when that item is not there: nothing is pressed, and the person hears it.
    private func onTheItemAskedAbout(_ step: ActionStep, generation: UInt64) async -> ActionStep? {
        guard var flow = itemStep?.flow else { return step }
        var asked: ItemFlow.Asked?
        // Once more when it is not there: the page may be drawing, or have been read only halfway.
        for isLast in [false, true] {
            if let update = try? await dependencies.observer.readNow(), canContinueGeneration(generation) {
                currentObservation = update
                asked = flow.buttonAskedAbout(on: update.snapshot)
            }
            if case .press? = asked { break }
            guard !isLast, (try? await timeSource.sleep(timeSource.now().advanced(by: ItemFlow.pollInterval))) != nil else { break }
        }
        guard canContinueGeneration(generation) else { return nil }
        guard case let .press(button)? = asked else {
            diagnose("item gone after the yes stage=\(flow.stage.rawValue)")
            let outcome: ActionOutcome = .failed(reason: "the item asked about is not there any more")
            await dependencies.journal.record(step: step, outcome: outcome, duration: .zero, effectApplied: false)
            await dependencies.eventBus.publish(.stepFinished(step, outcome))
            let message = switch asked {
            case .alreadyDone?: flow.alreadyDoneMessage()
            case .none: appText("Não consegui observar a tela.", "I couldn't read the screen.")
            default: flow.goneMessage()
            }
            await presentFailure(message, generation: generation)
            return nil
        }
        itemStep = (step.id, flow)
        var again = step
        again.action = switch step.action {
        case let .click(_, side, count): .click(target: .element(button.id), button: side, count: count)
        case let .performElementAction(_, name): .performElementAction(button.id, name: name)
        case .press: ItemFlow.press(button)
        default: step.action
        }
        again.provenance = StepProvenance(
            referencedElementIDs: [button.id], textFromScreen: step.provenance?.textFromScreen == true,
            snapshotGeneration: currentObservation?.generation ?? 0)
        return again
    }

    /// Whether `step` already has the yes for all that `evaluation` asks about.
    private func hasItsYes(_ step: ActionStep, for evaluation: SafetyEvaluation?) -> Bool {
        guard let approved = approvedItemStep, approved.id == step.id else { return false }
        approvedItemStep = nil
        guard let now = evaluation, let then = approved.evaluation else { return evaluation == nil }
        return now.risk <= then.risk && Set(now.reasons).isSubset(of: then.reasons)
            && (now.voiceConfirmationAllowed || !then.voiceConfirmationAllowed)
    }

    /// Presses the button of an item and goes on with what it opens (`ItemFlow`), with no model. Each step has its own
    /// verdict, and those after the first are held to what the person asked, as the model's are. What does not show up
    /// ends the turn with words that say how far it went. Returns a reason when the request should be decided again.
    private func actOnItem(
        _ request: ItemRequest, opening: ActionStep, turnDeadline: ContinuousClock.Instant,
        executedSteps: inout Int, mayRedecide: Bool, generation: UInt64
    ) async -> String? {
        guard let before = currentObservation?.snapshot, let button = elementPressed(by: opening.action),
              var flow = ItemFlow(request, button: button.id, on: before) else {
            turnUntoldFailure = SpokenMessages.targetChanged()
            await endWithUntoldFailure(generation: generation)
            return nil
        }
        var next: ActionStep? = opening
        // A quick reading may leave a draft out: held on it, the press is decided again on the whole screen.
        if observationIsControls { next?.opensAReply = false }
        // A comment asks once, when it is sent.
        if request.action == .comment { next?.mayBeAnotherItem = false }
        while let step = next {
            next = nil
            itemStep = (step.id, flow)
            let result = await runSingleStep(
                step, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                reobserveAfter: false, asking: flow.question(), mayDecideAgain: mayRedecide && step.id == opening.id)
            // Asked about, it was read again.
            if let now = itemStep, now.id == step.id { flow = now.flow }
            if step.id == opening.id, mayRedecide, case let .failure(reason, userMessage, true, _) = result {
                turnUntoldFailure = userMessage
                return reason
            }
            guard await goesOn(after: result, generation: generation) else { return nil }
            let ceiling = min(turnDeadline, timeSource.now().advanced(by: ItemFlow.wait))
            var end: ItemFlow.Move = .wait
            while canContinueGeneration(generation) {
                if let update = try? await dependencies.observer.readNow(), canContinueGeneration(generation) {
                    currentObservation = update
                    end = flow.read(update.snapshot)
                    guard end == .wait else { break }
                }
                guard timeSource.now() < ceiling,
                      (try? await timeSource.sleep(timeSource.now().advanced(by: ItemFlow.pollInterval))) != nil else { break }
            }
            guard canContinueGeneration(generation) else { return nil }
            diagnose("item action=\(request.action.rawValue) stage=\(flow.stage.rawValue) move=\(end.name)")
            switch end {
            case let .run(action):
                var following = self.step(on: action, origin: .planner)
                // The menu's "Repostar" is the act the person has just said yes to. So is sending a reply, when what they answered was
                // this very question, with this text and whose item it is, and not whether to open it.
                let answered = lastApproved.flatMap { $0.step == opening.id ? $0.question : nil }
                following.finishesWhatWasApproved = answered != nil && (flow.stage == .choosing || flow.stage == .publishing && answered == flow.question())
                following.mayBeAnotherItem = flow.stage == .publishing && opening.mayBeAnotherItem && !following.finishesWhatWasApproved
                next = following
            case .done:
                var said = flow.doneMessage()
                if let wrong = turnWrongItem {
                    turnWrongItem = nil
                    switch await takeBack(request, from: wrong, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation) {
                    case .undone: said = flow.movedMessage(from: wrong)
                    case .failed: said += " " + Self.takenBack(.failed, from: wrong)
                    case .unneeded: break
                    }
                    guard canContinueGeneration(generation) else { return nil }
                }
                // "Não, o de baixo" said now takes it back and does it there.
                if let screen = currentObservation?.snapshot, let transcript = turnRequest?.transcript, case let finder = ItemButtonFinder(screen),
                   let done = finder.again(flow.item, for: request.action) {
                    dependencies.recentRequest.ask(
                        ItemQuestion(correcting: request, done: done, said: transcript.text, by: currentSpeaker, on: screen), at: timeSource.now())
                }
                await presentNotice(said, generation: generation, state: .acting)
                guard canContinueGeneration(generation) else { return nil }
                launchDetachedTeardownIfActive(generation: generation)
                await emitTiming(stage: .turnFinished, detail: "done")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
            case .wait, .stop:
                turnUntoldFailure = flow.unfinishedMessage()
                await endWithUntoldFailure(generation: generation)
            }
        }
        return nil
    }

    /// "Não, o de baixo", and that one was so before: there is nothing to press there, and what the wrong one got comes off all the same. False
    /// when nothing has to come off: the request is answered as any other.
    private func onlyTakesBack(
        on screen: AccessibilitySnapshot, turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async -> Bool {
        guard let wrong = turnWrongItem, let chosen = turnChosenItem, case let .item(request)? = turnIntent,
              case let .alreadyDone(item) = ItemButtonFinder(screen).find(chosen: chosen, for: request) else { return false }
        turnWrongItem = nil
        let taken = await takeBack(request, from: wrong, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation)
        guard canContinueGeneration(generation) else { return true }
        guard taken != .unneeded else { return false }
        diagnose("item action=\(request.action.rawValue) already so; taken back from the other=\(taken == .undone)")
        let name = request.item(named: item.name, isPerson: item.isPerson, portuguese: SpokenMessages.isPortuguese())
        await presentNotice(SpokenMessages.itemWasAlreadySo(request, name) + " " + Self.takenBack(taken, from: wrong), generation: generation, state: .acting)
        guard canContinueGeneration(generation) else { return true }
        launchDetachedTeardownIfActive(generation: generation)
        await emitTiming(stage: .turnFinished, detail: "done")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
        return true
    }

    /// "Não, o que fala do jogo", and more than one does: what the denied one got comes off now, whichever it was, and that is asked.
    private func askWhichOther(
        of items: [ItemButtonFinder.Item], _ corrected: ItemQuestion, turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async {
        var said = ""
        if let wrong = corrected.wrong {
            let taken = await takeBack(corrected.request, from: wrong, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation)
            guard canContinueGeneration(generation) else { return }
            if taken != .unneeded { said = Self.takenBack(taken, from: wrong) + " " }
        }
        guard let screen = currentObservation?.snapshot,
              let question = ItemQuestion(corrected.request, said: corrected.said, by: currentSpeaker, items: items, on: screen) else { return }
        diagnose("which other one candidates=\(question.items.count)")
        said += SpokenMessages.chooseItem(question.items.map { ($0.name, $0.isPerson) })
        dependencies.recentRequest.ask(question, at: timeSource.now())
        rememberAsking(said)
        launchDetachedTeardownIfActive(generation: generation)
        await presentFailure(said, generation: generation)
        guard canContinueGeneration(generation) else { return }
        await emitTiming(stage: .turnFinished, detail: "ask")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
    }

    private static func takenBack(_ taken: ItemFlow.TakenBack, from wrong: ItemButtonFinder.Item) -> String {
        SpokenMessages.itemTakenBack(from: wrong.isPerson ? wrong.name : "", isUndone: taken == .undone)
    }

    /// The like that went to the wrong one comes off, when it is still there and still on.
    private func takeBack(
        _ request: ItemRequest, from wrong: ItemButtonFinder.Item, turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async -> ItemFlow.TakenBack {
        var undo = request
        undo.undoes = !request.undoes
        guard let screen = currentObservation?.snapshot, let same = ItemButtonFinder(screen).still(wrong, for: request.action), let isDone = same.isDone else { return .failed }
        guard isDone != request.undoes else { return .unneeded }
        guard var flow = ItemFlow(undo, button: same.button.id, on: screen) else { return .failed }
        var step = self.step(on: ItemFlow.press(same.button), origin: .fastPath)
        step.rationale = ItemFlow.rationale
        itemStep = (step.id, flow)
        guard case .continueTurn = await runSingleStep(
            step, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation, reobserveAfter: false, asking: flow.question())
        else { return .failed }
        let ceiling = min(turnDeadline, timeSource.now().advanced(by: ItemFlow.wait))
        while canContinueGeneration(generation) {
            if let update = try? await dependencies.observer.readNow(), canContinueGeneration(generation) {
                currentObservation = update
                if flow.read(update.snapshot) == .done { return .undone }
            }
            guard timeSource.now() < ceiling,
                  (try? await timeSource.sleep(timeSource.now().advanced(by: ItemFlow.pollInterval))) != nil else { break }
        }
        return .failed
    }

    /// The name of a file is in a field, and the reading hides what is in fields: its list is asked, only when the words may be about that one.
    private func nameOfTheChosen(for transcript: Transcript, on screen: AccessibilitySnapshot) async -> String? {
        guard let list = ItemDeletion.listToAsk(transcript.text, on: screen), case let .items(1, name)? = await dependencies.executor.selection(in: list) else { return nil }
        return name.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
    }

    /// "Apaga essa nota" (`ItemDeletion`), with no model: what the item or its application offers to delete it, one way after another while
    /// nothing was sent, and then its list, until it is not there. Returns a reason when the request should be decided again.
    private func deleteItem(
        _ request: String, opening: ActionStep, turnDeadline: ContinuousClock.Instant,
        executedSteps: inout Int, mayRedecide: Bool, generation: UInt64
    ) async -> String? {
        guard var screen = currentObservation?.snapshot, var item = ItemDeletion(request, on: screen, calling: turnChosenName, of: system), !item.needsItsName else {
            turnUntoldFailure = SpokenMessages.targetChanged()
            await endWithUntoldFailure(generation: generation)
            return nil
        }
        var way = item.next(on: screen)?.way
        var step = opening
        while true {
            // What a refusal before the step leaves as it is.
            lastStepSentNothing = true
            let result = await runSingleStep(
                step, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation, reobserveAfter: false)
            guard canContinueGeneration(generation) else { return nil }
            if step.id == opening.id, mayRedecide, case let .failure(reason, userMessage, true, _) = result {
                turnUntoldFailure = userMessage
                return reason
            }
            // The question may have waited, and the item gone to another place of its list.
            if let now = currentObservation?.snapshot, let same = item.again(on: now) { item = same }
            let isChoosing = way == nil, hasItsYes = !isChoosing && lastApproved?.step == step.id
            var next: (way: ItemDeletion.Way, action: Action)?
            var isAsked = false, isAnothers = false
            switch result {
            case .failure where lastStepSentNothing:
                guard !isChoosing else { break }
                // The next way takes what is there by then, which has to be the same item still.
                let update = try? await dependencies.observer.readNow()
                guard canContinueGeneration(generation) else { return nil }
                if let update { (currentObservation, screen) = (update, update.snapshot) }
                if update != nil, let same = item.again(on: screen) {
                    item = same
                    next = item.next(after: way, on: screen)
                } else { isAnothers = true }
            case .continueTurn, .failure:
                // An answer that never came may be of something done.
                let started = item
                var isDone = false
                await watchTheList(turnDeadline: turnDeadline, generation: generation) { now in
                    screen = now
                    if isChoosing {
                        guard let chosen = started.chosen(on: now) else { return false }
                        item = chosen
                        isDone = true
                    } else {
                        isDone = started.isGone(from: now)
                        isAsked = !isDone && ItemDeletion.isAsking(now)
                    }
                    return isDone || isAsked
                }
                guard canContinueGeneration(generation) else { return nil }
                if isDone, !isChoosing {
                    diagnose("item deletion way=\(way.map { "\($0)" } ?? "-") outcome=gone")
                    let place = ItemLists(screen).whereDeletedThingsStay(besides: item.list(on: screen))
                    let canUndo = place == nil ? await dependencies.executor.offersToUndoADeletion(in: item.app) : false
                    await presentNotice(item.doneMessage(place: place, canUndo: canUndo), spoken: item.doneMessage(place: nil, canUndo: false, isSpoken: true),
                                        generation: generation, state: .acting)
                    guard canContinueGeneration(generation) else { return nil }
                    launchDetachedTeardownIfActive(generation: generation)
                    await emitTiming(stage: .turnFinished, detail: "done")
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                    return nil
                }
                next = isDone ? item.next(on: screen) : nil
            default:
                _ = await goesOn(after: result, generation: generation)
                return nil
            }
            guard let next else {
                let outcome = isAsked ? "asked" : isAnothers ? "changed" : lastStepSentNothing ? "notSent" : "stillThere"
                diagnose("item deletion way=\(way.map { "\($0)" } ?? "choosing") outcome=\(outcome)")
                turnUntoldFailure = isAsked ? item.askingMessage() : isAnothers ? SpokenMessages.targetChanged() : item.failedMessage()
                await endWithUntoldFailure(spoken: isAsked || isAnothers ? nil : item.failedMessage(isSpoken: true), generation: generation)
                return nil
            }
            var following = self.step(on: next.action, origin: opening.origin)
            following.rationale = ItemDeletion.rationale
            // The question was about deleting this item, by whatever way.
            if hasItsYes { approvedItemStep = (following.id, lastYes) }
            following.mayBeAnotherItem = item.mayBeAnother && !hasItsYes
            if next.way == .key { turnSubject = item.row }
            (way, step) = (next.way, following)
        }
    }

    /// Reads the screen until `isDone`, for as long as an item may take to leave its list.
    private func watchTheList(turnDeadline: ContinuousClock.Instant, generation: UInt64, until isDone: (AccessibilitySnapshot) -> Bool) async {
        let ceiling = min(turnDeadline, timeSource.now().advanced(by: ItemDeletion.wait))
        while canContinueGeneration(generation) {
            if let update = try? await dependencies.observer.readNow(), canContinueGeneration(generation) {
                currentObservation = update
                if isDone(update.snapshot) { return }
            }
            guard timeSource.now() < ceiling,
                  (try? await timeSource.sleep(timeSource.now().advanced(by: ItemDeletion.pollInterval))) != nil else { return }
        }
    }

    /// The item a refused Delete key was meant for, deleted by an action of its own. In the notes the line stays chosen while the cursor is in
    /// the text, where the key takes a letter. Only when the words ask to delete a thing kept on its own, and nothing of a text was selected.
    private func ownDeletion(insteadOf step: ActionStep) -> ActionStep? {
        guard case let .press(combo) = step.action, combo.modifiers.isSubset(of: [.command]), turnSelectedField == nil,
              let screen = currentObservation?.snapshot else { return nil }
        let asked = ItemDeletion(currentRequestText, on: screen, of: system), action: Action?
        if let turnSubject {
            let isAsked = DeletingKeyGuard.asksForAnItem(currentRequestText, on: screen) && ItemDeletion.mayBeOf(currentRequestText, theLineWith: turnSubject, on: screen)
            action = isAsked ? ItemDeletion.ownAction(ofTheLineWith: turnSubject, on: screen) : nil
        } else {
            action = asked?.action(.own, on: screen)
        }
        guard let action else { return nil }
        var own = self.step(on: action, origin: step.origin)
        // The doubt about which one they mean goes with it, and so does a line that is not the one the words tell.
        own.mayBeAnotherItem = step.mayBeAnotherItem || asked.map { $0.mayBeAnother || $0.action(.own, on: screen) != action } == true
        return own
    }

    /// `step`, which deletes something, after its yes or a refusal, on the screen as it is now: the yes is for the item of the question, and an
    /// application may give its line to another one. Nil when it is not there, or is no longer the one chosen: nothing goes, and the person hears it.
    private func onWhatItDeletes(_ step: ActionStep, _ deleted: ItemsToDelete, generation: UInt64) async -> ActionStep? {
        // Once more when it is not there: the list may be drawing.
        for isLast in [false, true] {
            if let update = try? await dependencies.observer.readNow(), canContinueGeneration(generation) {
                currentObservation = update
                if case let .same(line) = deleted.place(on: update.snapshot) {
                    guard !Self.elementReferences(in: step.action).isEmpty else {
                        if turnSubject != nil, let line { turnSubject = line }
                        return step
                    }
                    if let line, let again = Self.step(step, on: line, generation: update.generation) { return again }
                }
            }
            guard !isLast, canContinueGeneration(generation),
                  (try? await timeSource.sleep(timeSource.now().advanced(by: ItemDeletion.pollInterval))) != nil else { break }
        }
        guard canContinueGeneration(generation) else { return nil }
        let outcome: ActionOutcome = .failed(reason: "the item to delete is not there any more, or is not the one chosen")
        await dependencies.journal.record(step: step, outcome: outcome, duration: .zero, effectApplied: false)
        await dependencies.eventBus.publish(.stepFinished(step, outcome))
        await presentAnotherItem(generation: generation)
        return nil
    }

    /// Nothing was deleted: another item is there now, or another one is chosen. What comes next would take that one.
    private func presentAnotherItem(generation: UInt64) async {
        diagnose("deletion refused reason=anotherItem")
        await presentFailure(SpokenMessages.targetChanged(), generation: generation)
    }

    /// Opens the search, presses the result asked by position and hands the model only what has no local way.
    private func searchThenOrder(
        _ chain: SearchThenOrder, opening: ActionStep, transcript: Transcript,
        turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async {
        if !wasDoneWhileSpeaking(opening) {
            let opened = await runSingleStep(
                opening, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                reobserveAfter: false)
            guard await goesOn(after: opened, generation: generation) else { return }
        }

        let pick = chain.pick
        var watch = pick.map { SearchThenOrder.Watch(chain, $0.reference) }
        let ceiling = min(turnDeadline, timeSource.now().advanced(by: SearchThenOrder.resultsWait))
        var chosen: ElementID?
        var readings = 0
        watching: while canContinueGeneration(generation) {
            if let update = try? await dependencies.observer.readNow(), canContinueGeneration(generation) {
                currentObservation = update
                readings += 1
                switch watch?.read(update.snapshot) {
                case let .chosen(element):
                    chosen = element
                    break watching
                case .none?:
                    break watching
                case .waiting:
                    break
                case nil:
                    // No position asked: the model only needs the page to be there.
                    if chain.showsResults(update.snapshot) { break watching }
                }
            }
            guard timeSource.now() < ceiling,
                  (try? await timeSource.sleep(timeSource.now().advanced(by: SearchThenOrder.pollInterval))) != nil
            else { break }
        }
        guard canContinueGeneration(generation) else { return }
        let why = chosen == nil ? " reason=\(watch?.miss ?? "noPosition")" : ""
        diagnose("search then order chosen=\(chosen == nil ? "no" : "yes") readings=\(readings)\(why)")

        var left = chain.orders
        if let chosen {
            let pressed = await runSingleStep(
                step(on: .click(target: .element(chosen), button: .left, count: 1), origin: .planner),
                turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                reobserveAfter: false)
            if case .failure(_, _, _, false) = pressed {
                // The press did not happen and nothing refused it: the whole order is still to do.
            } else {
                guard await goesOn(after: pressed, generation: generation) else { return }
                guard let after = pick?.after else {
                    launchDetachedTeardownIfActive(generation: generation)
                    await emitTiming(stage: .turnFinished, detail: "done")
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                    return
                }
                left = after
            }
            _ = await readScreenAnew(generation: generation)
            guard canContinueGeneration(generation) else { return }
        }
        var rest = transcript
        rest.text = left
        // What is left may have a local way of its own ("rola pra baixo", "em tela cheia").
        if let steps = await localSteps(for: rest) {
            _ = await executeBatchRoute(
                transcript: rest, steps: steps, spokenReply: nil, turnDeadline: turnDeadline,
                executedSteps: &executedSteps, mayRedecide: false, generation: generation)
            return
        }
        await handOffToPlanner(transcript: rest, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                               generation: generation, note: SearchThenOrder.resultsNote)
    }

    /// The router's own steps for words that need no model, on the screen in hand; nil when they do.
    private func localSteps(for transcript: Transcript) async -> [ActionStep]? {
        guard let local = dependencies.router as? any LeftoverRouting, local.hasLocalPath(transcript) else { return nil }
        let observation = currentObservation
        let context = RoutingContext(
            snapshot: typedIntoHiddenFields.annotating(observation?.snapshot), screenImage: observation?.image,
            history: await currentTurnHistory(), sessionOpen: true, snapshotGeneration: observation?.generation,
            screenImageFrameInPoints: observation?.imageFrameInPoints, observationMetadata: observation?.metadata)
        guard case let .local(steps, _)? = try? await dependencies.router.route(
            transcript: transcript, context: context), !steps.isEmpty else { return nil }
        return steps
    }

    /// A step on the screen in hand.
    private func step(on action: Action, origin: ActionOrigin) -> ActionStep {
        ActionStep(
            id: UUID(), action: action, origin: origin,
            provenance: TurnRouterEngine.provenance(
                for: action, snapshot: currentObservation?.snapshot, snapshotGeneration: currentObservation?.generation))
    }

    /// Whether the request goes on after a step of its own; when not, the turn is ended here as the step asks.
    private func goesOn(after result: StepFlowResult, generation: UInt64) async -> Bool {
        switch result {
        case .continueTurn:
            return true
        case .stopTurnInterrupted:
            launchDetachedTeardownIfActive(generation: generation)
        case .stopTurnCleanly, .stopTurnLimitReached:
            launchDetachedTeardownIfActive(generation: generation)
            await emitTiming(stage: .turnFinished, detail: result.isStopTurnLimitReached ? "limit" : "stopped")
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
        case let .failure(_, userMessage, _, _):
            launchDetachedTeardownIfActive(generation: generation)
            await presentFailure(userMessage, generation: generation)
            guard canContinueGeneration(generation) else { return false }
            await emitTiming(stage: .turnFinished, detail: "failed")
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
        }
        return false
    }

    /// The element of the screen in hand that `action` presses.
    private func elementPressed(by action: Action?) -> ScreenElement? {
        guard case let .performElementAction(id, _)? = action else { return nil }
        return currentObservation?.snapshot.elements.first { $0.id == id }
    }

    /// Whether the tab pressed is the one in front, on a screen read now: what is in hand after the press may be old
    /// or partial. Read once more when the screen does not say so yet. Without that proof nothing is closed.
    private func confirmsTabInFront(_ tab: ScreenElement?, generation: UInt64) async -> Bool {
        guard let tab else { return false }
        for wait in [0, 150] {
            guard let updated = try? await reobserveForLoop(after: .wait(milliseconds: wait), picture: false),
                  activeTurnGeneration == generation else { return false }
            currentObservation = updated
            observationLacksPicture = true
            if TabStrip.isInFront(tab, in: updated.snapshot) { return true }
        }
        return false
    }

    /// Whether what was in front on the screen the request was routed from still is, on a screen read now: its tab, or
    /// the window's title when no strip was read.
    private func confirmsPageStillInFront(generation: UInt64) async -> Bool {
        guard let before = currentObservation?.snapshot else { return false }
        if let tab = TabStrip.strips(in: before).filter({ !$0.isInPage }).flatMap(\.tabs).first(where: TabStrip.isSelected) {
            return await confirmsTabInFront(tab, generation: generation)
        }
        guard let updated = try? await reobserveForLoop(after: .wait(milliseconds: 0), picture: false),
              activeTurnGeneration == generation else { return false }
        currentObservation = updated
        observationLacksPicture = true
        guard updated.snapshot.app.pid == before.app.pid, let was = before.windowTitle, let now = updated.snapshot.windowTitle else { return false }
        return TabSearch.comparable(was) == TabSearch.comparable(now)
    }

    /// Whether what was in front as the model was asked about words in doubt still is. Nothing shows that they are being judged, so
    /// whoever is there goes on working, and a key goes to the window of the moment.
    private func isStillInFront(_ asked: AccessibilitySnapshot?, generation: UInt64) async -> Bool {
        guard let asked else { return false }
        let now: AccessibilitySnapshot
        if let glance = await dependencies.observer.glance() {
            now = glance.snapshot
        } else {
            // No window, a dialog of the system or a password field: the glance leaves them to a whole reading.
            guard let whole = try? await reobserveForLoop(after: .wait(milliseconds: 0), picture: false),
                  activeTurnGeneration == generation, !Self.isPrivate(whole) else { return false }
            currentObservation = whole
            observationLacksPicture = true
            now = whole.snapshot
        }
        if let isTheSame = FrontWindow.isTheSame(now, as: asked) { return isTheSame }
        if let tab = FrontWindow.tab(of: asked), let isSelected = await dependencies.observer.isStillSelected(tab) { return isSelected }
        return FrontWindow.hasTheSameTitle(now, as: asked)
    }

    /// The words were for somebody else in the room. Nothing is shown, said or kept of them, and the open window goes on.
    /// `refused`: the model said so. With no answer of it, nothing says that people are talking there.
    private func endUnaddressed(refused: Bool, generation: UInt64) async {
        guard canContinueGeneration(generation) else { return }
        if refused { dependencies.recentRequest.conversation.noteNotForIt() }
        launchDetachedTeardownIfActive(generation: generation)
        await emitTiming(stage: .turnFinished, detail: "ignored")
        guard canContinueGeneration(generation) else { return }
        currentRequestText = nil
        await endRequestWithNothingToDo()
    }

    // The long functions of a turn hand their stretches to functions of their own, and to closures where a stretch shares many
    // variables with the rest. The compiler copies an async function once for each place where it may wait, so what one costs to
    // build grows with its waits times its size. A closure, and not a local function, whose async calls the compiler may take for
    // ones that leave the actor.

    /// What a stretch leaves for the function it is a part of.
    private enum StretchEnd {
        case goesOn
        /// The turn ended in it, or is no longer the one in course.
        case turnOver
    }

    /// The same, for a step of the model's answer.
    private enum PlannedStepEnd {
        case goesOn
        /// Nothing else to see to for this one: on to the next of the answer.
        case nextStep
        /// The turn ended in it, or is no longer the one in course.
        case turnOver
    }

    /// How the reading of one answer of the model ended.
    private enum AnswerEnd {
        case wasRead
        /// It came too late, and another one is on its way.
        case askedAgain
        /// The turn ended in it, or is no longer the one in course.
        case turnOver
    }

    /// The model serves words that nobody knew whom they were for: from here on they are the assistant's, if what was in front as they
    /// were said still is.
    private func take(
        wordsInDoubt transcript: Transcript, on routedScreen: AccessibilitySnapshot?, isUnaddressed: inout Bool, generation: UInt64
    ) async -> StretchEnd {
        guard await isStillInFront(routedScreen, generation: generation) else {
            diagnose("words in doubt: what was in front is not there any more")
            await endUnaddressed(refused: false, generation: generation)
            return .turnOver
        }
        if let mayTake = dependencies.mayTakeWordsInDoubt, await !mayTake() {
            await endUnaddressed(refused: false, generation: generation)
            return .turnOver
        }
        guard canContinueGeneration(generation) else { return .turnOver }
        isUnaddressed = false
        // The first that anybody sees of them.
        await transition(to: .thinking, detail: transcript.text, expectedGeneration: generation)
        listenForStop(during: transcript, generation: generation)
        return .goesOn
    }

    private func executePlannerLoop(
        transcript: Transcript,
        initialStream: AsyncThrowingStream<PlannedStep, Error>,
        initialScreenTextInPrompt: Bool,
        turnDeadline: ContinuousClock.Instant,
        executedSteps: inout Int,
        mayReplanAfterFailure: Bool,
        // The model answers once; when that does not finish the request, this is what the person is told.
        onlyAnswer: String? = nil,
        generation: UInt64
    ) async {
        var iteration = 0
        defer { closeEarlyRound(iteration + 1, turn: generation) }
        let asksAhead = dependencies.observer is any EarlyReadingObserver && dependencies.router is any EarlyRoundPlanning
        var currentStream: AsyncThrowingStream<PlannedStep, Error>? = initialStream
        var streamScreenTextInPrompt = initialScreenTextInPrompt
        var failureReplanUsed = !mayReplanAfterFailure
        // A step of this request ran while the person still spoke: something was done, though no step runs now.
        var foundDoneWhileSpeaking = false
        var pendingFailureReplanReason: String?
        // Why a step was refused, until another step works or the person has been told.
        var untoldRefusal: String?
        // What the person was last told a failed step meant, for when no new plan follows.
        var lastFailureMessage: String?
        // Why the planner said the request cannot be done; shown on the pill.
        var cannotReason: String?
        // The whole answer to a question, once its line closed.
        var finalAnswer: PlannerAnswer?
        // Hard ceiling on `continuePlanner` calls per turn (brief R4): at most `maxSteps + 1`.
        // The clock alone is not a bound — an empty immediate stream spins the loop until the
        // deadline (probe S5: 277,826 calls in ~700 ms).
        var continueCalls = 0
        let maxContinueCalls = configuration.maxStepsPerTurn + 1
        // Executable actions seen in the current stream iteration; reset per iteration and
        // used to detect a planner that keeps answering without making any progress.
        var streamExecutableActions = 0
        var consecutiveNoProgress = 0
        // A planner step of THIS turn already wrote a long text (`PlannerRoundPolicy`): after it, a failed step
        // ends the turn instead of a new round, which would write the text again (field log 5.0, 21/12/2026).
        var wroteLongText = false
        // M8: a step of the plan could not be read. The steps after it in the same answer are kept, not run
        // blind, and ONE new round is asked for that step; the kept steps run after it (`answerThenKept`).
        var unreadableRepairUsed = false
        // That round was asked for a whole answer with nothing readable in it, and not for a step.
        var unreadWholeAnswer = false
        var pendingPlannerNote: String?
        var pendingKeptSteps: [PlannedStep]?
        var keptStepIDs: Set<UUID> = []
        // M1: one new try per round when a call writes nothing in time (`TextModelRetry`: the next text model, or
        // the same one on a new connection). The round whose new try is spent.
        var lateRetryRound: Int?
        // What the round now being read was asked with, to ask it again the same way.
        var roundReplanReason: String?
        var roundPlannerNote: String?
        var roundKeptSteps: [PlannedStep]?
        // M8: a step was kept from writing into the item already open; the one new round for it is spent.
        var newItemRepairUsed = false
        // M13: what the person was told a failed step meant, while no step after it has worked.
        // A step the request was decided again for already failed: `done` with nothing after it is no answer.
        var unrecoveredFailure = turnUntoldFailure
        // The first answer may be a plan drafted while the person spoke, on a screen read before this one. Its
        // steps carry that screen's generation, and none runs before it holds on the screen in front.
        let routedGeneration = currentObservation?.generation
        let routedScreen = currentObservation?.snapshot
        var draftMovedFocus = false
        var draftScreenScored = false
        // A request to play something is done when it plays (`PlaybackRequest`). Nil `soundBefore`: not such a
        // request, or the system cannot say, and `done` is taken as it is.
        let soundBefore = PlaybackRequest.mightAsk(transcript.text)
            ? await dependencies.mediaPlayback?.isAudioPlaying() : nil
        // Asked only whether what was pressed plays, the model starts on the page that opened.
        let screenBefore = (turnPressOpened ? turnScreenAsked : nil) ?? currentObservation?.snapshot
        let stepsBefore = executedSteps
        // A click of this request landed on something that may start the media.
        var actedOnThePage = false
        // The same, with something else sounding before the request.
        var pressedOverSound = false
        // "Toca Queen e abre o Notas": the sound does not end this one, and one click left over from before it is forgiven.
        let restAfterPlaying = soundBefore == false ? PlaybackRequest.orderAfterPlaying(transcript.text) : nil
        let soundIsAllItAsks = PlaybackRequest.asksOnlyToPlay(transcript.text)
        // For one thing of this screen, the press on it is the end, and no step leaves the screen.
        let here = onlyAnswer == nil ? askedHere(transcript, executedSteps) : nil
        // What the words ask, part by part, when the grammar reads all of it: seen done, no round is asked only to hear so.
        let parts = onlyAnswer == nil && soundBefore == nil ? (dependencies.router as? any RequestReading)?.seenDone(transcript) : nil
        var pressesForNothing = 0
        // What was asked for was pressed, and the screen changed with it.
        var isOpen = turnPressOpened
        var leavingRefused = false
        // Seen to play before the rest of the request took another window to the front.
        var wasSeenToPlay = false
        var forgaveAClick = false
        var playbackRounds = 0
        var opened: [Action] = []
        /// The last step that acted; a wait does not count.
        var lastActed: Action?
        // The same step with where it was taken, so that a new round does not do it again.
        var worked: [RepeatedStepGuard.Worked] = []
        var screenBeforeLastActed: AccessibilitySnapshot?
        var repeatRefused = false
        var pictureRefused = false
        // The click on the picture of a media that may not have been started: one, and then its bar is looked for.
        var pictureClick: UUID?
        // The screen before the last page was opened, and whether its results were already waited for.
        var screenBeforeOpening: AccessibilitySnapshot?
        var resultsAwaited = false
        var waits = WaitingAnswers(request: transcript.text)
        // Nobody knows yet whether the words are for the assistant: the first line of the model that serves them says that they are.
        var isUnaddressed = transcript.goesOn == .perhaps
        // "Quanto custa isso?", "dá pra ver o preço", "me explica isso", and what goes on with an answer. Words in return for anything else ("que barulho")
        // are only talk.
        let mayBeAnswered = transcript.text.contains("?") || StandaloneQuestion.searchWords(transcript.text).isQuestion || LongerSentence.hasAQuestion(transcript.text)
            || LongerSentence.asksForWords(transcript.text) || turnEarlier.last.map { $0.isAboutAnAnswer || $0.asks } == true
        // What the model ends with is held against what was seen: one new round for the whole request.
        var ends = EndCheck.Watch(request: transcript.text, copiesBefore: dependencies.clipboardChanges?(), after: turnEarlier.last, system: system)

        while let stream = currentStream, !Task.isCancelled, activeTurnGeneration == generation {
            if timeSource.now() >= turnDeadline { return reachTimeLimit(generation: generation) }
            if executedSteps >= configuration.maxStepsPerTurn {
                await handleTurnLimitReached(message: appText("Atingi o limite de passos deste turno.", "I reached the step limit for this request."), generation: generation)
                return
            }

            var sawTerminal = false
            var shouldAskAndListen = false
            // The model's question, for the pill: what is spoken is also written.
            var askedQuestion: String?
            var shouldReplan = false
            // A step of this answer changed the screen. The answer goes on (its `done`, the text it is writing,
            // the keys after a Cmd+N were planned for that new screen); only a step that points at the old
            // screen (an element or a point) ends it, and the next round plans from the new one.
            var screenChangedSinceAnswer = false
            var waitedThisAnswer = false
            var actedThisAnswer = false
            var clickedThePage = false
            let screenWhenAnswered = currentObservation?.snapshot
            waits.see(screenWhenAnswered)
            ends.asked(round: iteration, on: screenWhenAnswered)
            // Read ahead only where the next round can be asked for early.
            let answer = asksAhead ? PlannerAnswerAhead(stream) : nil
            var stepsTaken = 0
            // Steps the model wrote in THIS answer that started on the screen (the request's own local steps do not
            // count: they are in the history the new try is asked with). While it is 0, a late answer can be asked
            // again without repeating anything that acted.
            var modelStepsRunThisAnswer = 0
            // What of this answer already ran, and the fields it typed into since a step that can move things.
            var ranThisAnswer: [Action] = []
            // This answer went on, by name, on a screen the model has not seen (`StepByName`).
            var goesByName = false
            var writtenFields: [ScreenElement] = []
            // M8: the unreadable lines of this answer, and what came after the first one (held, not run).
            var unreadableLines: [PlannerLineError] = []
            var heldAfterUnreadable: [PlannedStep] = []
            // What the model answered in this round, for the log: verbs and a size, never the text.
            var replyVerbs: [String] = []
            var replyCharacters = 0
            var replyFromModel = false
            let replyRound = iteration
            defer {
                if replyFromModel {
                    diagnose(LoopDiagnostics.plannerReplyLine(round: replyRound, verbs: replyVerbs, characters: replyCharacters))
                }
            }

            // Every `return` in the reading of the answer ends the turn; one that gets to its end, or asks for the answer again, says so.
            var afterReading = AnswerEnd.turnOver
            let read: (inout Int) async -> Void = { [self] executedSteps in do {
                reading: for try await plannedStep in answer?.steps ?? stream {
                    stepsTaken += 1
                    try Task.checkCancellation()
                    guard activeTurnGeneration == generation else { return }

                    if activeTurnClock?.sawFirstPlannerLine == false {
                        activeTurnClock?.sawFirstPlannerLine = true
                        await emitTiming(stage: .firstPlannerLine, detail: "iter:\(iteration)")
                    }

                    if isUnaddressed {
                        switch plannedStep {
                        case .control(.notForIt), .control(.done), .lineError: break
                        case .answering where !mayBeAnswered, .control(.answer) where !mayBeAnswered:
                            // Talk, and not an answer that could not be read.
                            unreadableLines.removeAll()
                            break reading
                        case .action, .named, .answering, .control:
                            switch await take(wordsInDoubt: transcript, on: routedScreen, isUnaddressed: &isUnaddressed, generation: generation) {
                            case .goesOn: break
                            case .turnOver: return
                            }
                        }
                    }

                    switch plannedStep {
                    case let .action(step) where keptStepIDs.contains(step.id):
                        // Kept from an earlier answer (M8): already counted in that answer's reply line.
                        break
                    case let .action(step) where step.origin == .planner:
                        replyFromModel = true
                        replyVerbs.append(LoopDiagnostics.verb(of: step.action))
                        replyCharacters += ((try? step.action.line(on: system))?.count ?? 0) + 1
                    case let .named(step):
                        replyFromModel = true
                        replyVerbs.append("named-" + step.verb)
                    case .control(.done):
                        replyFromModel = true
                        replyVerbs.append("done")
                        replyCharacters += 5
                    case .control(.ask):
                        replyFromModel = true
                        replyVerbs.append("ask")
                    case .control(.cannot):
                        replyFromModel = true
                        replyVerbs.append("cannot")
                    case let .control(.answer(answer)):
                        replyFromModel = true
                        replyVerbs.append("answer")
                        replyCharacters += answer.text.count
                    case .control(.notForIt):
                        replyFromModel = true
                        replyVerbs.append(PlannerPromptBuilder.notForItLine)
                    case .lineError:
                        replyFromModel = true
                        replyVerbs.append("invalid")
                    case .action, .answering:
                        break
                    }

                    // A refusal, a failure or a step already told about is what the end of this request says. Words that may be for
                    // somebody else in the room are never pushed on: a question about them is the careful end.
                    let mayDoubt = onlyAnswer == nil && untoldRefusal == nil && unrecoveredFailure == nil && !foundDoneWhileSpeaking
                        && transcript.goesOn != .perhaps
                    if case let .answering(answer) = plannedStep {
                        // A step refused on the way is what the person will be told: no answer is begun over it. Nor is one that
                        // will be asked for again. A refusal waits to be whole: what comes after it may be what takes it back.
                        guard untoldRefusal == nil, unreadableLines.isEmpty,
                              !mayDoubt || ends.isSpent
                                || !EndCheck.mayRefuse(answer.text) && doubt(.answer(answer.text), ends, worked: worked) == nil else { continue }
                        await showAnswer(answer, isComplete: false, generation: generation)
                        continue
                    }

                    if case let .lineError(lineError) = plannedStep {
                        // Nobody is told of an answer to words that may not be for the assistant.
                        if unreadableRepairUsed, isUnaddressed { return await endUnaddressed(refused: true, generation: generation) }
                        let stopAtTheUnreadable: (PlannerLineError, Int) async -> Void = { [self] lineError, executedSteps in
                            // The one new round for an unreadable step is spent: stop here, before anything
                            // after this line runs.
                            diagnose("planner round=\(iteration) unreadable step again line=\(lineError.lineNumber); turn stopped")
                            launchDetachedTeardownIfActive(generation: generation)
                            await presentFailure(
                                !unreadWholeAnswer ? PlannerRoundPolicy.unreadableAgainMessage()
                                    : executedSteps == 0 ? SpokenMessages.plannerGaveNoAction() : PlannerRoundPolicy.unreadableAfterStepsMessage(),
                                generation: generation
                            )
                            guard canContinueGeneration(generation) else { return }
                            await emitTiming(stage: .turnFinished, detail: unreadWholeAnswer ? "nothing-done" : "failed")
                            await transition(to: .idle, detail: nil, expectedGeneration: generation)
                            return
                        }
                        if unreadableRepairUsed { return await stopAtTheUnreadable(lineError, executedSteps) }
                        // M8: the steps after an unreadable one may depend on it (a new document before the text
                        // written into it): from here on they are kept, not run, and decided at the answer's end.
                        unreadableLines.append(lineError)
                        continue
                    }
                    if !unreadableLines.isEmpty {
                        switch plannedStep {
                        case .action:
                            heldAfterUnreadable.append(plannedStep)
                            continue
                        case .control(.done):
                            heldAfterUnreadable.append(plannedStep)
                            break reading
                        case .named:
                            // The screen it is for comes from steps that did not run.
                            break reading
                        case .control, .lineError, .answering:
                            // `ask`, `answer` and `cannot` end the turn with words of their own, as before.
                            heldAfterUnreadable.removeAll()
                            unreadableLines.removeAll()
                        }
                    }

                    // Written before the screen was there, `done` stands only when the loop sees it is so: else it is as if it was not written.
                    if goesByName, case .control(.done) = plannedStep,
                       !isSeenDone(parts, worked, before: screenBeforeLastActed), worked.last?.changedScreen != true || doubt(.done, ends, worked: worked) != nil {
                        diagnose("planner round=\(iteration) done written ahead of the screen and not seen; one new round")
                        break reading
                    }

                    // An end the screen does not bear out never reaches the person: one new round. `done` waits for the
                    // answer to be over.
                    if mayDoubt, !ends.isSpent, let end = EndCheck.End(plannedStep), let found = doubt(end, ends, worked: worked) {
                        diagnose("planner round=\(iteration) end doubted reason=\(found.name); one new round")
                        pendingPlannerNote = PlannerRoundPolicy.joinedNotes(pendingPlannerNote, ends.spend(on: found, of: plannedStep))
                        consecutiveNoProgress = 0
                        shouldReplan = true
                        break reading
                    }

                    var stepToTake: ActionStep?
                    switch plannedStep {
                    case .control(.done), .control(.notForIt):
                        sawTerminal = true
                        break

                    case let .control(.ask(question)):
                        sawTerminal = true
                        shouldAskAndListen = true
                        // N2: never ask for what is never filled in; what is left of the question, or the notice.
                        let asked = withheldDataFiltered(question)
                        let shown = AnswerText.withoutPasswords(asked.map(withheldDataPrefixed) ?? withheldDataAlone())
                        askedQuestion = shown
                        turnReply = .asked(shown)
                        // M17: the next request is the answer to this question.
                        openQuestion = OpenQuestion(
                            request: turnConversation?.request ?? transcript.text,
                            exchanges: turnConversation?.exchanges ?? [],
                            question: asked ?? shown,
                            speaker: currentSpeaker,
                            expiresAt: timeSource.now().advanced(by: Self.openQuestionLifetime)
                        )
                        await speakReply(shown, generation: generation)
                        break

                    case let .control(.cannot(reason)):
                        sawTerminal = true
                        cannotReason = AnswerText.withoutPasswords(Self.visiblePlannerReason(reason))
                        break

                    case let .control(.answer(answer)):
                        sawTerminal = true
                        finalAnswer = answer
                        break

                    case .lineError, .answering:
                        // Handled above (M8); never reached.
                        continue

                    case let .action(step) where wasDoneWhileSpeaking(step):
                        foundDoneWhileSpeaking = true
                        continue

                    case let .action(step) where excuse(in: step, for: transcript.text) != nil:
                        // Asked for a text, the model wrote to the person: that is for the pill.
                        sawTerminal = true
                        finalAnswer = excuse(in: step, for: transcript.text)
                        break

                    case let .action(step):
                        stepToTake = step

                    case let .named(named):
                        goesByName = true
                        stepToTake = stepFound(for: named, after: worked.last, leaving: screenBeforeLastActed)
                    }
                    if goesByName, !sawTerminal {
                        var refusal: String? = stepToTake == nil ? "notThere" : nil
                        if let stepToTake, await !runsUnseen(stepToTake) { refusal = "risk" }
                        guard activeTurnGeneration == generation else { return }
                        if let refusal {
                            diagnose("planner round=\(iteration) cut: step by name reason=\(refusal); one new round")
                            pendingPlannerNote = PlannerRoundPolicy.joinedNotes(pendingPlannerNote, PlannerRoundPolicy.cutAnswerNote(ran: ranThisAnswer))
                            shouldReplan = true
                            break reading
                        }
                    }

                    let take: (ActionStep, inout Int) async -> PlannedStepEnd = { [self] planned, executedSteps in
                        var step = planned
                        let isDraftStep = step.origin == .planner && Self.isPlanned(step, before: routedGeneration)
                        if isDraftStep {
                            if !draftScreenScored {
                                draftScreenScored = true
                                scoreScreenOfDraft(step)
                            }
                            guard let carried = draftStepCarriedOver(
                                step, routed: routedScreen, focusIsThePlanned: !draftMovedFocus
                            ) else {
                                diagnose("planner draft cut action=\(LoopDiagnostics.verb(of: step.action)): "
                                    + "it does not hold on the screen in front")
                                shouldReplan = true
                                return .goesOn
                            }
                            step = carried
                        } else if screenChangedSinceAnswer || keptStepIDs.contains(step.id), step.origin != .fastPath,
                           PlannerRoundPolicy.pointsAtEarlierScreen(step.action) {
                            // M11: cut only when the change touched what the step points at (gone, moved, another
                            // role). A new value elsewhere (a calculator's display) leaves it as it was planned.
                            guard let carried = plannerStepCarriedOver(step, written: writtenFields) else {
                                diagnose("planner round=\(iteration) cut: step for the screen before the last change")
                                pendingPlannerNote = PlannerRoundPolicy.joinedNotes(
                                    pendingPlannerNote, PlannerRoundPolicy.cutAnswerNote(ran: ranThisAnswer)
                                )
                                shouldReplan = true
                                return .goesOn
                            }
                            if carried.provenance?.snapshotGeneration != step.provenance?.snapshotGeneration {
                                diagnose("planner round=\(iteration) step kept after the screen change: its target did not change")
                            }
                            step = carried
                        }
                        if let here, here.isOn, step.origin == .planner, here.request.leaves(
                            step.action, on: currentObservation?.snapshot, told: turnEarlier.last.map { $0.isAnswer ? $0.told : [] } ?? [], isOpen: isOpen) {
                            // Never run and never in the journal: what was pointed at is on this screen.
                            let verb = LoopDiagnostics.verb(of: step.action)
                            if leavingRefused || isOpen && !isSeenStopped {
                                diagnose("step refused action=\(verb) reason=leavesTheScreen; turn finished")
                                await finishHere(telling: whatIsNotDone(isOpen: isOpen, asksToPlay: soundBefore == false, worked), generation: generation)
                                return .turnOver
                            }
                            leavingRefused = true
                            diagnose("step refused action=\(verb) reason=leavesTheScreen; one new round")
                            turnOnlyChecks = turnOnlyChecks || isOpen
                            pendingPlannerNote = PlannerRoundPolicy.joinedNotes(pendingPlannerNote, isOpen ? PlaybackRequest.note : AskedHere.note)
                            shouldReplan = true
                            return .goesOn
                        }
                        if soundBefore != nil, step.origin == .planner, case .wait = step.action,
                           case let .openURL(url)? = lastActed {
                            // A guessed pause for a page to load: read it until its results are there.
                            if resultsAwaited {
                                _ = await readScreenAnew(generation: generation)
                            } else {
                                resultsAwaited = true
                                await awaitResults(of: url, before: screenBeforeOpening, turnDeadline: turnDeadline,
                                                   generation: generation)
                            }
                            guard activeTurnGeneration == generation else { return .turnOver }
                            waitedThisAnswer = true
                            screenChangedSinceAnswer = true
                            streamExecutableActions += 1
                            return .nextStep
                        }
                        if let openItem = await openItemKept(from: step, generation: generation) {
                            // M8: the request asks for a new item and this step would write into the one already
                            // open, with text in it. It never runs; one new round is told to create the item first.
                            let verb = LoopDiagnostics.verb(of: step.action)
                            turnRefusedOpenItem = openItem
                            let outcome: ActionOutcome = .failed(reason: Self.newItemNotCreatedReason)
                            await dependencies.journal.record(step: step, outcome: outcome, duration: .zero, effectApplied: false)
                            await dependencies.eventBus.publish(.stepFinished(step, outcome))
                            guard activeTurnGeneration == generation else { return .turnOver }
                            guard !newItemRepairUsed, let kind = turnRequestedNewItem else {
                                diagnose("step refused action=\(verb) reason=newItemNotCreated again; turn stopped")
                                launchDetachedTeardownIfActive(generation: generation)
                                await presentFailure(SpokenMessages.newItemNotCreated(), generation: generation)
                                guard canContinueGeneration(generation) else { return .turnOver }
                                await emitTiming(stage: .turnFinished, detail: "failed")
                                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                                return .turnOver
                            }
                            newItemRepairUsed = true
                            diagnose("step refused action=\(verb) reason=newItemNotCreated kind=\(kind.rawValue); one new round")
                            pendingPlannerNote = PlannerRoundPolicy.joinedNotes(
                                pendingPlannerNote, PlannerRoundPolicy.newItemFirstNote(kind: kind, refusedVerb: verb, on: system)
                            )
                            shouldReplan = true
                            return .goesOn
                        }
                        if step.origin == .planner, !keptStepIDs.contains(step.id), RepeatedStepGuard.refuses(
                            step.action, scene: scene(of: step.action, on: currentObservation),
                            focusTakesText: focusTakesText, after: worked.last, before: worked.dropLast(), round: iteration,
                            request: transcript.text
                        ) {
                            // Never run and never in the journal: the history already has the step, as done.
                            let verb = LoopDiagnostics.verb(of: step.action)
                            if repeatRefused {
                                // Asked once more, the model still sees nothing else to do: the request ends, and the person is told.
                                diagnose("step refused action=\(verb) reason=repeated again; turn finished")
                                await presentNotice(SpokenMessages.repeatedOnce(times: RepeatedStepGuard.timesAsked(transcript.text) ?? 1), generation: generation, state: .acting)
                                sawTerminal = true
                                return .goesOn
                            }
                            repeatRefused = true
                            diagnose("step refused action=\(verb) reason=repeated; one new round")
                            pendingPlannerNote = PlannerRoundPolicy.joinedNotes(
                                pendingPlannerNote, RepeatedStepGuard.note(for: step.action, request: transcript.text)
                            )
                            shouldReplan = true
                            return .goesOn
                        }
                        let isOnThePicture = step.origin == .planner && turnSeeksAPlace
                            && PlayerControls.isOnThePicture(step.action, in: currentObservation?.snapshot)
                        if isOnThePicture, pictureClick == nil, !turnSawItStarted, let screen = currentObservation?.snapshot,
                           await !mayHaveStarted(on: screen) {
                            diagnose("click on the picture let through: nothing says that the media was started")
                            pictureClick = step.id
                        } else if isOnThePicture {
                            // "The middle of the video" is a time: a click on the picture only plays or pauses it. Never run.
                            guard !pictureRefused else {
                                diagnose("step refused action=click reason=onThePicture again; turn stopped")
                                launchDetachedTeardownIfActive(generation: generation)
                                await presentFailure(turnUntoldFailure ?? SpokenMessages.plannerGaveNoAction(), generation: generation)
                                guard canContinueGeneration(generation) else { return .turnOver }
                                await emitTiming(stage: .turnFinished, detail: "failed")
                                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                                return .turnOver
                            }
                            pictureRefused = true
                            diagnose("step refused action=click reason=onThePicture; one new round")
                            pendingPlannerNote = PlannerRoundPolicy.joinedNotes(pendingPlannerNote, PlayerControls.pictureNote)
                            shouldReplan = true
                            return .goesOn
                        }
                        let rest = Self.isNewItemShortcut(step.action) ? restForItem(of: transcript) : nil
                        switch await placeNewItem(step, of: transcript, onlyMakes: rest != nil, writing: rest, turnDeadline: turnDeadline,
                                                  executedSteps: &executedSteps, generation: generation) {
                        case .ready:
                            break
                        case .model:
                            guard activeTurnGeneration == generation else { return .turnOver }
                            return .nextStep
                        case .ended:
                            return .turnOver
                        }
                        streamExecutableActions += 1
                        if step.origin != .fastPath { modelStepsRunThisAnswer += 1 }
                        let writtenField = fieldWritten(by: step.action)
                        if case .openURL = step.action {
                            screenBeforeOpening = currentObservation?.snapshot
                            resultsAwaited = false
                        }
                        let doneBefore = executedSteps
                        let screenBeforeStep = currentObservation?.snapshot
                        // Silent before a request to play: from the first step that acts on, sound is the proof that it is done.
                        let asksToPlay = soundBefore == false && step.origin == .planner
                            && PlaybackRequest.asks(transcript.text, opened: opened)
                        let waitsForSound = asksToPlay && soundIsAllItAsks
                        // With something else sounding, only the screen tells: what was pressed opened and plays.
                        let playsOverSound = soundBefore == true && soundIsAllItAsks && step.origin == .planner
                            && PlaybackRequest.asks(transcript.text, opened: opened)
                        if waitsForSound, actedOnThePage, await dependencies.mediaPlayback?.isAudioPlaying() == true {
                            await finishPlaying(round: iteration, generation: generation)
                            return .turnOver
                        }
                        let act = here == nil && parts == nil || step.origin != .planner ? nil : screenBeforeStep.map { screen in
                            (screen, RepeatedStepGuard.Worked(action: step.action, scene: scene(of: step.action, on: currentObservation), changedScreen: false, round: iteration))
                        }
                        let isTheAct = act.map { here?.request.isIt($1, on: $0) == true } == true
                        let mayBeTheLast = act.map { parts?.mayBeTheLast($1, on: $0) == true } == true
                        let mayStartTheMedia = isTheAct || mayStartTheMedia(step.action)
                        let copiesBeforeStep = step.origin == .planner && EndCheck.copies(step.action) ? dependencies.clipboardChanges?() : nil
                        // So much forward or back counts from where the media is, and this step may move it: the bar that comes up later would do
                        // it twice. A place of the media stays where it is.
                        if turnAwaitsItsBar, step.origin == .planner, step.id != pictureClick, !PlayerControls.leavesTheMediaThere(step.action),
                           PlayerControls.countsFromWhereItIs(transcript) { turnAwaitsItsBar = false }
                        // A local step of a compound request came from no prompt at all: no screen text
                        // went into it, exactly as for the same step on the `.local` route.
                        let flow = await runSingleStep(
                            step,
                            turnDeadline: turnDeadline,
                            executedSteps: &executedSteps,
                            generation: generation,
                            // A draft read the earlier screen, whatever this one carries.
                            screenTextInPrompt: step.origin == .fastPath ? false : streamScreenTextInPrompt || isDraftStep,
                            next: answer.flatMap { answer in
                                // After a click of a request to play, the answer is held until the wait for the sound is over,
                                // and dropped with the request if it plays.
                                // Nor after the press that is all that was asked for, or the last part of what was.
                                mayAskAhead(after: step, of: transcript, continueCalls: continueCalls) && onlyAnswer == nil && !isTheAct && !mayBeTheLast ? NextRoundAhead(
                                    transcript: transcript, step: step, round: iteration + 1,
                                    executedSteps: doneBefore + 1, turnDeadline: turnDeadline, generation: generation,
                                    answer: answer, taken: stepsTaken
                                ) : nil
                            }
                        )
                        let stepWorked: (inout Int) async -> PlannedStepEnd = { [self] executedSteps in
                            untoldRefusal = nil
                            // A wait does nothing on the screen: it does not make up for a step that failed (M13).
                            if case .wait = step.action {} else { unrecoveredFailure = nil }
                            if isDraftStep, PlannerRoundPolicy.movesFocus(step.action) { draftMovedFocus = true }
                            if step.origin != .fastPath, PlannerRoundPolicy.writesLongText(step.action) {
                                wroteLongText = true
                            }
                            ranThisAnswer.append(step.action)
                            switch step.action {
                            case .openURL, .openApplication: opened.append(step.action)
                            default: break
                            }
                            if case .wait = step.action {
                                waitedThisAnswer = true
                            } else {
                                lastActed = step.action
                                screenBeforeLastActed = screenBeforeStep
                                worked.append(RepeatedStepGuard.Worked(
                                    action: step.action, scene: turnScenes[step.id] ?? StepScene(),
                                    changedScreen: lastStepChangedScreen, pictureChange: currentObservation?.changeRatio,
                                    round: iteration, byModel: step.origin != .fastPath, stepID: step.id
                                ))
                                actedThisAnswer = true
                                // An address it was let open is the one of what was asked for.
                                if case .openURL = step.action, here?.isOn == true { isOpen = true } else if isTheAct, lastStepChangedScreen { isOpen = true }
                            }
                            if let copiesBeforeStep, onlyAnswer == nil, await !wasCopied(since: copiesBeforeStep) {
                                // The rest of the answer would paste, somewhere else, what was in the clipboard before.
                                guard canContinueGeneration(generation) else { return .turnOver }
                                guard !ends.isSpent else {
                                    await tellNotDone(.nothingCopied, round: iteration, generation: generation)
                                    return .turnOver
                                }
                                diagnose("planner round=\(iteration) nothing copied; one new round")
                                turnScenes[step.id]?.effect = .noEffect
                                pendingPlannerNote = PlannerRoundPolicy.joinedNotes(pendingPlannerNote, ends.spend(on: .nothingCopied, of: .control(.done)))
                                shouldReplan = true
                                return .goesOn
                            }
                            if asksToPlay, mayStartTheMedia {
                                actedOnThePage = true
                                clickedThePage = true
                                let pressed = worked.last?.scene.targetFrame
                                if waitsForSound, await playbackStarted(
                                    soundBefore: false, screenBefore: screenBefore, acted: true, pressed: pressed, turnDeadline: turnDeadline,
                                    generation: generation, wait: PlaybackRequest.clickWait
                                ) {
                                    await finishPlaying(round: iteration, generation: generation)
                                    return .turnOver
                                }
                                guard canContinueGeneration(generation) else { return .turnOver }
                                if waitsForSound, let here, here.isOn, let now = newestLook,
                                   here.request.isDone(by: worked.last, on: screenBeforeLastActed, leaving: now), openedInSilence(since: screenBefore) {
                                    // A page with no player yet is still opening: the longer wait comes before the end.
                                    if !AskedHere.hasAPlayer(now), await playbackStarted(
                                        soundBefore: false, screenBefore: screenBefore, acted: true, pressed: pressed, turnDeadline: turnDeadline, generation: generation
                                    ) {
                                        await finishPlaying(round: iteration, generation: generation)
                                        return .turnOver
                                    }
                                    guard canContinueGeneration(generation) else { return .turnOver }
                                    if openedInSilence(since: screenBefore) {
                                        diagnose("planner round=\(iteration) it opened, with nothing heard or seen to play; turn finished")
                                        await finishHere(telling: nil, generation: generation)
                                        return .turnOver
                                    }
                                }
                                wasSeenToPlay = wasSeenToPlay || restAfterPlaying != nil && PlaybackRequest.isSeenToPlay(
                                    on: currentObservation?.snapshot, since: screenBefore, pressed: pressed, earlier: nil)
                            }
                            if playsOverSound, mayStartTheMedia {
                                pressedOverSound = true
                                if PlaybackRequest.hasOpened(soundBefore: true, screenBefore: screenBefore, screen: currentObservation?.snapshot) {
                                    await finishPlaying(round: iteration, generation: generation)
                                    return .turnOver
                                }
                            }
                            var isTheEnd = soundBefore == nil && here?.request.isDone(by: worked.last, on: screenBeforeLastActed, leaving: currentObservation?.snapshot) == true
                            if soundBefore == nil, let here, here.isOn, here.request.isToWatch, isOpen {
                                // "Assiste o segundo vídeo": open and stopped, it still has to be started, and that is all there is to ask.
                                if isTheAct { await awaitAPlayer(turnDeadline: turnDeadline, generation: generation) }
                                guard canContinueGeneration(generation) else { return .turnOver }
                                isTheEnd = here.request.isDone(by: worked.last, on: screenBeforeLastActed, leaving: newestLook) || PlaybackRequest.isSeenToPlay(on: newestLook, since: screenBeforeLastActed, pressed: worked.last?.scene.targetFrame, earlier: nil)
                                turnOnlyChecks = !isTheEnd
                            }
                            // Also after a wait: the page asked for may have been still loading.
                            if isTheEnd || OnePressRequest.isDone(transcript.text, by: worked.last, on: screenBeforeLastActed,
                                                                  leaving: currentObservation?.snapshot, system: system) {
                                diagnose("planner round=\(iteration) the one press asked for is done; turn finished")
                                launchDetachedTeardownIfActive(generation: generation)
                                await emitTiming(stage: .turnFinished, detail: "done")
                                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                                return .turnOver
                            }
                            if turnAwaitsItsBar, turnSeeksAPlace, step.origin == .planner,
                               await seekWithTheBarThatCameUp(
                                   for: transcript, startedBy: pictureClick == step.id, turnDeadline: turnDeadline,
                                   executedSteps: &executedSteps, generation: generation) { return .turnOver }
                            if let turnSkip, step.origin != .fastPath,
                               turnSkip.isDone(on: currentObservation?.snapshot, at: timeSource.now()) {
                                diagnose("planner round=\(iteration) the media went as far as asked; turn finished")
                                launchDetachedTeardownIfActive(generation: generation)
                                await emitTiming(stage: .turnFinished, detail: "done")
                                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                                return .turnOver
                            }
                            switch step.action {
                            case .typeText: if let writtenField { writtenFields.append(writtenField) }
                            case .wait, .moveMouse: break
                            default: writtenFields.removeAll()
                            }
                            // The request's own local steps cite no element, so a new screen does not
                            // make the ones after them stale: they run in order (open, then Cmd+N).
                            if currentObservation?.elementsInvalidated == true, step.origin != .fastPath {
                                screenChangedSinceAnswer = true
                            }
                            return .goesOn
                        }
                        let stepFailed: (String, String, Bool) async -> PlannedStepEnd = { [self] reason, userMessage, refused in
                            // The click before this one may have been the one: a page that opens takes away what was planned on it.
                            if waitsForSound, actedOnThePage, await playbackStarted(
                                soundBefore: false, screenBefore: screenBefore, acted: true, turnDeadline: turnDeadline,
                                generation: generation, wait: PlaybackRequest.clickWait
                            ) {
                                await finishPlaying(round: iteration, generation: generation)
                                return .turnOver
                            }
                            // Nor is a click too many an error when what was pressed is open and plays, seen and not heard.
                            if waitsForSound && actedOnThePage || playsOverSound && pressedOverSound,
                               await readScreenAnew(generation: generation),
                               PlaybackRequest.hasOpened(soundBefore: pressedOverSound, screenBefore: screenBefore, screen: currentObservation?.snapshot) {
                                await finishPlaying(round: iteration, generation: generation)
                                return .turnOver
                            }
                            if here?.isOn == true, soundBefore != true, isOpen, !isSeenStopped {
                                diagnose("planner round=\(iteration) what was asked for is open; the step after it failed, and nothing is said of it")
                                await finishHere(telling: nil, generation: generation)
                                return .turnOver
                            }
                            if let restAfterPlaying, asksToPlay, clickedThePage, !forgaveAClick, !refused,
                               PlaybackRequest.isAClick(step.action), await playbackStarted(
                                   soundBefore: false, screenBefore: screenBefore, acted: true, turnDeadline: turnDeadline,
                                   generation: generation, wait: PlaybackRequest.clickWait
                               ) {
                                // Not a failure to tell: the media opened over what this click was planned on. On to the rest.
                                diagnose("planner round=\(iteration) it plays; on to the rest of the request")
                                forgaveAClick = true
                                pendingFailureReplanReason = reason
                                pendingPlannerNote = PlannerRoundPolicy.joinedNotes(
                                    pendingPlannerNote, PlaybackRequest.playsNote(rest: restAfterPlaying))
                                shouldReplan = true
                                return .goesOn
                            }
                            guard canContinueGeneration(generation) else { return .turnOver }
                            if wroteLongText, !refused {
                                // The text asked for is already on the screen. A new round would plan the
                                // request again from the start and write it a second time (5.0): end here,
                                // and say what is done and that the step after it did not work.
                                diagnose("planner round=\(iteration) failed after the long text; no new round")
                                launchDetachedTeardownIfActive(generation: generation)
                                await presentFailure(PlannerRoundPolicy.failedAfterWritingMessage(), generation: generation)
                                guard canContinueGeneration(generation) else { return .turnOver }
                                await emitTiming(stage: .turnFinished, detail: "failed")
                                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                                return .turnOver
                            }
                            guard !failureReplanUsed else {
                                launchDetachedTeardownIfActive(generation: generation)
                                await presentFailure(userMessage, generation: generation)
                                guard canContinueGeneration(generation) else { return .turnOver }
                                await emitTiming(stage: .turnFinished, detail: "failed")
                                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                                return .turnOver
                            }
                            failureReplanUsed = true
                            if refused { untoldRefusal = userMessage }
                            if ExistingTextProtection.isToldToThePlanner(reason) { pendingPlannerNote = PlannerRoundPolicy.joinedNotes(pendingPlannerNote, reason) }
                            lastFailureMessage = userMessage
                            unrecoveredFailure = userMessage
                            pendingFailureReplanReason = reason
                            shouldReplan = true
                            return .goesOn
                        }
                        switch flow {
                        case .continueTurn:
                            return await stepWorked(&executedSteps)
                        case .stopTurnCleanly, .stopTurnLimitReached:
                            launchDetachedTeardownIfActive(generation: generation)
                            await emitTiming(
                                stage: .turnFinished,
                                detail: flow.isStopTurnLimitReached ? "limit" : "stopped"
                            )
                            await transition(to: .idle, detail: nil, expectedGeneration: generation)
                            return .turnOver
                        case .stopTurnInterrupted:
                            launchDetachedTeardownIfActive(generation: generation)
                            return .turnOver
                        case let .failure(reason, userMessage, _, refused):
                            return await stepFailed(reason, userMessage, refused)
                        }
                    }
                    if let stepToTake {
                        switch await take(stepToTake, &executedSteps) {
                        case .goesOn: break
                        case .nextStep: continue
                        case .turnOver: return
                        }
                    }

                    if sawTerminal || shouldReplan {
                        break
                    }
                }
            } catch is CancellationError {
                launchDetachedTeardownIfActive(generation: generation)
                await emitTiming(stage: .turnFinished, detail: cancellationFinishDetail(generation: generation))
                return
            } catch VersaillesError.cancelled {
                launchDetachedTeardownIfActive(generation: generation)
                await emitTiming(stage: .turnFinished, detail: cancellationFinishDetail(generation: generation))
                return
            } catch VersaillesError.invalidInput where !unreadableLines.isEmpty {
                // So many unreadable lines in a row that the parser gave the answer up: it ends there, and none of what came between
                // them is worth keeping.
                guard !Task.isCancelled, activeTurnGeneration == generation else { return }
                heldAfterUnreadable.removeAll()
            } catch {
                guard !Task.isCancelled, activeTurnGeneration == generation else { return }
                // With no model to tell, they are for nobody here, as they were.
                if isUnaddressed { return await endUnaddressed(refused: false, generation: generation) }
                var message = SpokenMessages.textModelFailure(error, on: system)
                if TextModelRetry.isLate(error) {
                    if lateRetryRound == replyRound {
                        diagnose("planner round=\(replyRound) first text late attempt=2; no new try")
                        message = TextModelRetry.lateAgainMessage()
                    } else if modelStepsRunThisAnswer == 0 {
                        // M1, widened: nothing of this answer acted, so asking the same round
                        // again repeats nothing; the steps done before it are in the history the round is asked
                        // with. One new try per round, on the next text model in the list, or on the same one on a
                        // connection of its own (`TextModelRetry`). The pill says so meanwhile; the turn's own time
                        // limit still bounds the whole.
                        lateRetryRound = replyRound
                        let (context, textInPrompt) = await plannerRoundContext(
                            iteration: replyRound, replanReason: roundReplanReason, note: roundPlannerNote,
                            executedSteps: executedSteps, turnDeadline: turnDeadline
                        )
                        guard canContinueGeneration(generation) else { return }
                        await showThinking(detail: TextModelRetry.retryingMessage(), expectedGeneration: generation)
                        let router = dependencies.router
                        let retried = try? await TextModelRetry.$isSecondAttempt.withValue(true) {
                            try await router.continuePlanner(transcript: transcript, context: context)
                        }
                        guard !Task.isCancelled, activeTurnGeneration == generation else { return }
                        if let retried {
                            diagnose("planner round=\(replyRound) first text late attempt=1; new try attempt=2 "
                                + "kind=\(TextModelRetry.kind(of: error)) steps-before=\(executedSteps)")
                            currentStream = roundKeptSteps.map { PlannerRoundPolicy.answerThenKept(retried, kept: $0) }
                                ?? retried
                            streamScreenTextInPrompt = textInPrompt
                            afterReading = .askedAgain
                            return
                        }
                        diagnose("planner round=\(replyRound) new try attempt=2 not started")
                    } else {
                        diagnose("planner round=\(replyRound) late after \(modelStepsRunThisAnswer) step(s) of this answer; no new try")
                    }
                }
                launchDetachedTeardownIfActive(generation: generation)
                // The text model's own reason (too slow, down, refused key, unreadable answer), never "thinking"
                // without end nor a generic sentence.
                await publishFailure(
                    error, detail: appText("Não consegui preparar as ações.", "I couldn't prepare the actions."),
                    message: message, expectedGeneration: generation
                )
                await emitTiming(stage: .turnFinished, detail: "error")
                return
            }
                afterReading = .wasRead
            }
            await read(&executedSteps)
            switch afterReading {
            case .wasRead: break
            case .askedAgain: continue
            case .turnOver: return
            }

            // Release the consumed stream promptly before starting the next iteration.
            currentStream = nil
            answer?.stop()
            // Not for it, or an answer with nothing in it. One that could not be read says neither: asked for again, as any other, and unseen.
            if isUnaddressed, unreadableLines.isEmpty || timeSource.now() >= turnDeadline { return await endUnaddressed(refused: true, generation: generation) }

            // The same key over and over: what was asked is done, and the model does not see it. Nothing to tell the person.
            if !sawTerminal, !shouldReplan, unreadableLines.isEmpty,
               RepeatedStepGuard.onlyRepeatsAKey(worked, round: iteration, request: transcript.text) {
                diagnose("planner round=\(iteration) the same key alone again; turn finished")
                sawTerminal = true
            }

            // The model wrote no `done`, and none is needed: it ends as if it had.
            if !sawTerminal, !shouldReplan, unreadableLines.isEmpty, actedThisAnswer, untoldRefusal == nil, unrecoveredFailure == nil,
               pendingPlannerNote == nil, isSeenDone(parts, worked, before: screenBeforeLastActed), doubt(.done, ends, worked: worked) == nil {
                diagnose("planner round=\(iteration) every part of the request was seen done; turn finished")
                sawTerminal = true
            }

            if !unreadableLines.isEmpty, !sawTerminal, !shouldReplan {
                let heldActions = heldAfterUnreadable.filter { if case .action = $0 { true } else { false } }
                if heldActions.isEmpty, streamExecutableActions == 0 {
                    // Nothing readable at all: the answer is asked for again, once, and a `done` in it ended nothing.
                    unreadWholeAnswer = true
                    heldAfterUnreadable.removeAll()
                    consecutiveNoProgress = 0
                }
                unreadableRepairUsed = true
                pendingPlannerNote = unreadWholeAnswer ? PlannerRoundPolicy.unreadableAnswerNote(lines: unreadableLines, inDoubt: isUnaddressed)
                    : PlannerRoundPolicy.unreadableStepNote(lines: unreadableLines, kept: heldAfterUnreadable)
                pendingKeptSteps = heldAfterUnreadable
                shouldReplan = true
                let keptVerbs = heldAfterUnreadable.map { step -> String in
                    switch step {
                    case let .action(action): LoopDiagnostics.verb(of: action.action)
                    case .control(.done): "done"
                    default: "other"
                    }
                }
                diagnose(
                    "planner round=\(iteration) unreadable \(unreadWholeAnswer ? "answer" : "step") line=\(unreadableLines[0].lineNumber); "
                        + "kept=[\(keptVerbs.joined(separator: ","))]; one new round"
                )
            }

            // "Abre as Notas e escreve um poema": in a new note, and never in the one it opened on.
            if !sawTerminal, !shouldReplan, iteration == 0, streamExecutableActions > 0, pendingFailureReplanReason == nil,
               turnItem == nil, turnOpenedApplication != nil, let instruction = restForItem(of: transcript)?.plan.instruction,
               case .ended = await makePage(for: instruction, of: transcript, turnDeadline: turnDeadline,
                                            executedSteps: &executedSteps, generation: generation) { return }

            // The request's own local steps are done and only "write …" is left: write it straight into
            // the note they created instead of planning the screen.
            if !sawTerminal, !shouldReplan, iteration == 0, streamExecutableActions > 0,
               pendingFailureReplanReason == nil,
               let outcome = await directWriteIfReady(
                   transcript: transcript, turnDeadline: turnDeadline,
                   executedSteps: &executedSteps, generation: generation
               ) {
                switch outcome {
                case .stopped:
                    return
                case .finished:
                    guard canContinueGeneration(generation) else { return }
                    launchDetachedTeardownIfActive(generation: generation)
                    await emitTiming(stage: .turnFinished, detail: "done")
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                    return
                }
            }

            if !sawTerminal {
                // No-progress detection: a stream that produced no executable action and
                // does not end with a terminal control made no forward progress. Two in a
                // row end the turn with "nothing done" instead of replanning forever.
                if streamExecutableActions == 0 {
                    consecutiveNoProgress += 1
                } else {
                    consecutiveNoProgress = 0
                }
                streamExecutableActions = 0
                let endWithNothingDone: () async -> Void = { [self] in
                    launchDetachedTeardownIfActive(generation: generation)
                    // On the pill too: a spoken-only reply is lost in silent mode.
                    await presentFailure(SpokenMessages.plannerGaveNoAction(), generation: generation)
                    guard canContinueGeneration(generation) else { return }
                    await emitTiming(stage: .turnFinished, detail: "nothing-done")
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                    return
                }
                if consecutiveNoProgress >= 2 { return await endWithNothingDone() }
            } else {
                streamExecutableActions = 0
            }

            let listenForTheAnswer: () async -> Void = { [self] in
                guard !Task.isCancelled, activeTurnGeneration == generation else { return }
                await emitTiming(stage: .turnFinished, detail: "ask")
                // L-R7-2: recheck after the timing await before reopening listening.
                guard canContinueGeneration(generation) else { return }
                if reopensListening {
                    // The question stays in the listening pill until the person answers or closes it.
                    await transition(to: .listening, detail: askedQuestion, expectedGeneration: generation)
                    guard canContinueGeneration(generation) else { return }
                    do {
                        try await openMicrophone(locale: configuration.defaultLocale)
                    } catch {
                        guard canContinueGeneration(generation) else { return }
                        await publishFailure(error, detail: appText("Não consegui retomar a escuta.", "I couldn't start listening again."), expectedGeneration: generation)
                    }
                } else {
                    launchDetachedTeardownIfActive(generation: generation)
                    // No microphone to reopen (text mode, voice off): the question is written on the pill, which
                    // holds it readable before it goes back to idle. A question is no failure: no error icon and
                    // nothing to try again.
                    // (It was already spoken when it was asked.)
                    if let askedQuestion {
                        await presentNotice(askedQuestion, generation: generation, state: .interrupted, speak: false)
                    }
                    guard canContinueGeneration(generation) else { return }
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                }
                return
            }
            if shouldAskAndListen { return await listenForTheAnswer() }

            let tellItCannot: (String) async -> Void = { [self] cannotReason in
                launchDetachedTeardownIfActive(generation: generation)
                // A step refused on the way is the more specific reason.
                await presentFailure(untoldRefusal ?? onlyAnswer ?? cannotReason, generation: generation)
                guard canContinueGeneration(generation) else { return }
                await emitTiming(stage: .turnFinished, detail: "cannot")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return
            }
            if sawTerminal, let cannotReason { return await tellItCannot(cannotReason) }

            let tellTheAnswer: (PlannerAnswer) async -> Void = { [self] finalAnswer in
                launchDetachedTeardownIfActive(generation: generation)
                var answered = false
                if let untoldRefusal {
                    await presentFailure(untoldRefusal, generation: generation)
                } else if let shown = await showAnswer(finalAnswer, isComplete: true, generation: generation) {
                    answered = true
                    turnReply = .answered(shown)
                    if turnText == nil, !UncertainAnswer.declines(shown) {
                        turnText = .init(whole: AnswerText.whole(finalAnswer.text), isFromScreen: finalAnswer.readsScreen)
                    }
                    await speakReply(shown, generation: generation)
                } else {
                    // Nothing in it could be shown.
                    await presentFailure(SpokenMessages.plannerGaveNoAction(), generation: generation)
                }
                guard canContinueGeneration(generation) else { return }
                await emitTiming(stage: .turnFinished, detail: answered ? "answered" : "failed")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return
            }
            if sawTerminal, let finalAnswer { return await tellTheAnswer(finalAnswer) }

            let tellTheOnlyAnswer: (String) async -> Void = { [self] onlyAnswer in
                diagnose("planner had one answer and did not finish; told the person")
                launchDetachedTeardownIfActive(generation: generation)
                await presentFailure(untoldRefusal ?? onlyAnswer, generation: generation)
                guard canContinueGeneration(generation) else { return }
                await emitTiming(stage: .turnFinished, detail: "failed")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return
            }
            // The one answer of a request that gets only one: a question or an answer to the person ended above.
            if let onlyAnswer, !sawTerminal || cannotReason != nil || executedSteps == stepsBefore || unrecoveredFailure != nil {
                return await tellTheOnlyAnswer(onlyAnswer)
            }

            let seeThatItPlays: (Bool, Int) async -> StretchEnd = { [self] soundBefore, executedSteps in
                // The first `done` right after only opening a search is wrong on its face: on to the results.
                // Not when what was opened came after the playing: "toca Queen e abre o Notas".
                let looking = playbackRounds == 0 && PlaybackRequest.onlyLooked(lastActed)
                    && !(restAfterPlaying != nil && actedOnThePage)
                var playing = wasSeenToPlay
                if !looking, !playing {
                    playing = await playbackStarted(
                        soundBefore: soundBefore, screenBefore: screenBefore,
                        // A search that was only opened plays nothing, whatever the page shows.
                        acted: soundBefore ? executedSteps > 0 : actedOnThePage || openedSomething(worked) || !PlaybackRequest.onlyLooked(lastActed),
                        pressed: worked.last?.scene.targetFrame,
                        turnDeadline: turnDeadline, generation: generation
                    )
                }
                guard canContinueGeneration(generation) else { return .turnOver }
                let isHere = here?.isOn == true && !soundBefore
                let rounds = isHere ? PlaybackRequest.roundsHere : PlaybackRequest.extraRounds
                if !playing, !soundBefore, isHere || playbackRounds >= rounds, openedSomething(worked),
                   openedInSilence(since: screenBefore) {
                    // What was asked was pressed, and it opened. A video with no sound is no failure.
                    diagnose("planner done, and it opened with nothing heard or seen to play; turn finished")
                    await finishHere(telling: nil, generation: generation)
                    return .turnOver
                }
                if !playing, playbackRounds < rounds {
                    // The model's `done` is not believed: one more round, from the screen as it is now.
                    playbackRounds += 1
                    diagnose("planner done with nothing playing; new round \(playbackRounds)")
                    if !looking {
                        pendingPlannerNote = PlannerRoundPolicy.joinedNotes(pendingPlannerNote, PlaybackRequest.note)
                        turnOnlyChecks = !soundBefore && restAfterPlaying == nil && openedSomething(worked)
                    }
                    consecutiveNoProgress = 0
                    sawTerminal = false
                } else if !playing {
                    diagnose("planner done with nothing playing; told the person")
                    launchDetachedTeardownIfActive(generation: generation)
                    await presentFailure(
                        PlaybackRequest.notPlayingMessage(opened: executedSteps > 0), generation: generation)
                    guard canContinueGeneration(generation) else { return .turnOver }
                    await emitTiming(stage: .turnFinished, detail: "failed")
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                    return .turnOver
                }
                return .goesOn
            }
            let seeThatItIsDone: (EndCheck.Doubt) async -> StretchEnd = { [self] first in
                // The screen may be a moment behind: it is read again before it is held against the model.
                if first.isReadOnTheScreen {
                    _ = await readScreenAnew(generation: generation)
                    guard canContinueGeneration(generation) else { return .turnOver }
                }
                let found = doubt(.done, ends, worked: worked)
                if let found, !ends.isSpent {
                    diagnose("planner round=\(iteration) done doubted reason=\(found.name); one new round")
                    if case .nothingWritten = found, let step = EndCheck.writing(worked)?.stepID, let at = worked.lastIndex(where: { $0.stepID == step }) {
                        // It may be tried again, in the right place this time.
                        worked[at].changedScreen = false
                        turnScenes[step]?.effect = .noEffect
                    }
                    pendingPlannerNote = PlannerRoundPolicy.joinedNotes(pendingPlannerNote, ends.spend(on: found, of: .control(.done)))
                    consecutiveNoProgress = 0
                    sawTerminal = false
                } else if let found, found.message != nil {
                    await tellNotDone(found, round: iteration, generation: generation)
                    return .turnOver
                }
                return .goesOn
            }
            if sawTerminal, let soundBefore, untoldRefusal == nil, unrecoveredFailure == nil,
               PlaybackRequest.asks(transcript.text, opened: opened) {
                switch await seeThatItPlays(soundBefore, executedSteps) {
                case .goesOn: break
                case .turnOver: return
                }
            } else if sawTerminal, onlyAnswer == nil, untoldRefusal == nil, unrecoveredFailure == nil, !foundDoneWhileSpeaking,
                      let first = doubt(.done, ends, worked: worked) {
                switch await seeThatItIsDone(first) {
                case .goesOn: break
                case .turnOver: return
                }
            }

            let endWithTheAnswer: (Int) async -> Void = { [self] executedSteps in
                launchDetachedTeardownIfActive(generation: generation)
                if let untoldRefusal {
                    await presentFailure(untoldRefusal, generation: generation)
                    guard canContinueGeneration(generation) else { return }
                } else if let unrecoveredFailure {
                    // M13: `done` after a failed step and nothing that worked since (`[wait, done]`): never "Pronto".
                    diagnose("planner done after a failed step; told the person")
                    await presentFailure(
                        withheldDataPrefixed(SpokenMessages.requestNotFinished(reason: unrecoveredFailure)),
                        generation: generation
                    )
                    guard canContinueGeneration(generation) else { return }
                    let finished = "failed"
                    await emitTiming(stage: .turnFinished, detail: finished)
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                    return
                } else if executedSteps == 0, !foundDoneWhileSpeaking {
                    // `done` before a single step was tried: the request is not served, and the pill never
                    // closes in silence over that (the field log, 20/12/2026). It says what was heard: a mishearing
                    // is the usual reason (22/12/2026).
                    await presentFailure(SpokenMessages.requestNotUnderstood(heard: transcript.text), generation: generation)
                    guard canContinueGeneration(generation) else { return }
                }
                if untoldRefusal == nil, executedSteps > 0, let withheld = takeWithheldDataNotice() {
                    // M16: the steps done left out what is never typed; the person reads it instead of "Pronto".
                    await presentNotice(withheld, generation: generation, state: .error)
                    guard canContinueGeneration(generation) else { return }
                }
                let finished = untoldRefusal != nil ? "failed" : executedSteps == 0 && !foundDoneWhileSpeaking ? "nothing-done" : "done"
                await emitTiming(stage: .turnFinished, detail: finished)
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return
            }
            if sawTerminal { return await endWithTheAnswer(executedSteps) }

            guard !Task.isCancelled, activeTurnGeneration == generation else { return }

            if executedSteps >= configuration.maxStepsPerTurn {
                await handleTurnLimitReached(message: appText("Atingi o limite de passos deste turno.", "I reached the step limit for this request."), generation: generation)
                return
            }
            if timeSource.now() >= turnDeadline { return reachTimeLimit(generation: generation) }

            // Waiting and waiting is no plan (`WaitingAnswers`): the turn ends and says so.
            var waitedEnough = false
            if waitedThisAnswer, !actedThisAnswer {
                waitedEnough = waits.waited(before: screenWhenAnswered, after: currentObservation?.snapshot)
                if waits.wasForNothing {
                    pendingPlannerNote = PlannerRoundPolicy.joinedNotes(pendingPlannerNote, PlannerRoundPolicy.waitedForNothingNote(after: lastActed))
                }
            } else {
                waits.acted()
            }
            let stopWaiting: () async -> Void = { [self] in
                diagnose("planner round=\(iteration) only waits answers=\(waits.inARow); turn stopped")
                launchDetachedTeardownIfActive(generation: generation)
                let asked = soundBefore != nil && PlaybackRequest.asks(transcript.text, opened: opened)
                if here?.isOn == true, soundBefore != true, openedSomething(worked) {
                    await finishHere(telling: whatIsNotDone(isOpen: isOpen, asksToPlay: soundBefore == false, worked), generation: generation)
                    return
                }
                await presentFailure(
                    asked ? PlaybackRequest.notPlayingMessage(opened: !opened.isEmpty)
                        : PlannerRoundPolicy.waitedForNothingMessage(),
                    generation: generation
                )
                guard canContinueGeneration(generation) else { return }
                await emitTiming(stage: .turnFinished, detail: "nothing-done")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return
            }
            if waitedEnough { return await stopWaiting() }

            let lookAgain: ((request: AskedHere, isOn: Bool), RepeatedStepGuard.Worked, AccessibilitySnapshot) async -> StretchEnd = {
                [self] here, last, screenBeforeLastActed in
                _ = await readScreenAnew(generation: generation)
                guard canContinueGeneration(generation) else { return .turnOver }
                let isDone = soundBefore == nil && here.request.isDone(by: last, on: screenBeforeLastActed, leaving: currentObservation?.snapshot)
                pressesForNothing += 1
                if isDone || pressesForNothing > PlaybackRequest.roundsHere {
                    diagnose("planner round=\(iteration) the press on what was asked for \(isDone ? "is done" : "changed nothing again"); turn finished")
                    await finishHere(telling: isDone ? nil : soundBefore == nil ? AskedHere.nothingHappenedMessage : PlaybackRequest.notPlayingMessage(opened: false),
                                     generation: generation)
                    return .turnOver
                }
                return .goesOn
            }
            // The press on it changed nothing: the screen is read again, and the model is asked once more and no more.
            if let here, here.isOn, soundBefore != true, actedThisAnswer, let last = worked.last, !last.changedScreen, let screenBeforeLastActed,
               here.request.isIt(last, on: screenBeforeLastActed) {
                switch await lookAgain(here, last, screenBeforeLastActed) {
                case .goesOn: break
                case .turnOver: return
                }
            }

            let endWithNoRoundLeft: () async -> Void = { [self] in
                launchDetachedTeardownIfActive(generation: generation)
                await presentFailure(
                    pendingFailureReplanReason != nil
                        ? appText("Não consegui recuperar o plano depois dessa falha.", "I couldn't recover the plan after that failure.")
                        : SpokenMessages.plannerGaveNoAction(),
                    generation: generation
                )
                guard canContinueGeneration(generation) else { return }
                await emitTiming(stage: .turnFinished, detail: "nothing-done")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return
            }
            guard continueCalls < maxContinueCalls else { return await endWithNoRoundLeft() }
            continueCalls += 1

            let nextIteration = iteration + 1
            let replanReason = pendingFailureReplanReason
            pendingFailureReplanReason = nil
            let plannerNote = pendingPlannerNote
            pendingPlannerNote = nil
            let keptSteps = pendingKeptSteps
            pendingKeptSteps = nil
            // The next round sees the results, not a page still loading (and need not ask to wait for it).
            if soundBefore != nil, !resultsAwaited, case let .openURL(url)? = lastActed {
                resultsAwaited = true
                await awaitResults(of: url, before: screenBeforeOpening, turnDeadline: turnDeadline,
                                   generation: generation)
                guard canContinueGeneration(generation) else { return }
            }
            // The page went on while it was waited for: the model reads it as it is now.
            if let lastLook, let read = currentObservation?.snapshot.capturedAt, lastLook.capturedAt > read {
                _ = await readScreenAnew(generation: generation)
                guard canContinueGeneration(generation) else { return }
            }
            var (nextContext, nextStreamScreenTextInPrompt) = await plannerRoundContext(
                iteration: nextIteration, replanReason: replanReason, note: plannerNote,
                executedSteps: executedSteps, turnDeadline: turnDeadline
            )
            if earlyRound?.turn == generation { nextContext.earlyRound = earlyRound?.call }
            // As in their first round: nobody looked at what is beside the window in front.
            if isUnaddressed { (nextContext.isInDoubt, nextContext.screenImage, nextContext.screenImageFrameInPoints, nextContext.pictureCheck) = (true, nil, nil, nil) }
            defer { closeEarlyRound(nextIteration, turn: generation) }

            do {
                guard let nextStream = try await dependencies.router.continuePlanner(
                    transcript: transcript,
                    context: nextContext
                ) else {
                    if let end = ends.takeBack() {
                        currentStream = AsyncThrowingStream { $0.yield(end); $0.finish() }
                        continue
                    }
                    if isUnaddressed { return await endUnaddressed(refused: false, generation: generation) }
                    let tellOfTheUnreadStep: (Int) async -> Void = { [self] executedSteps in
                        // No model to ask for the unreadable step: the kept steps do not run without it.
                        launchDetachedTeardownIfActive(generation: generation)
                        await presentFailure(
                            executedSteps == 0
                                ? SpokenMessages.plannerGaveNoAction() : PlannerRoundPolicy.unreadableAfterStepsMessage(),
                            generation: generation
                        )
                        guard canContinueGeneration(generation) else { return }
                        await emitTiming(stage: .turnFinished, detail: "nothing-done")
                        await transition(to: .idle, detail: nil, expectedGeneration: generation)
                        return
                    }
                    if keptSteps != nil { return await tellOfTheUnreadStep(executedSteps) }
                    let tellOfTheFailedStep: () async -> Void = { [self] in
                        launchDetachedTeardownIfActive(generation: generation)
                        // No model to plan again: the failed step's own message says what went wrong.
                        await presentFailure(
                            lastFailureMessage ?? appText("Não consegui recuperar o plano depois dessa falha.", "I couldn't recover the plan after that failure."),
                            generation: generation
                        )
                        guard canContinueGeneration(generation) else { return }
                        await emitTiming(stage: .turnFinished, detail: "failed")
                        await transition(to: .idle, detail: nil, expectedGeneration: generation)
                        return
                    }
                    if replanReason != nil { return await tellOfTheFailedStep() }
                    break
                }
                iteration = nextIteration
                roundReplanReason = replanReason
                roundPlannerNote = plannerNote
                roundKeptSteps = keptSteps
                if let keptSteps {
                    keptStepIDs = Set(keptSteps.compactMap { step in
                        if case let .action(action) = step { action.id } else { nil }
                    })
                    currentStream = PlannerRoundPolicy.answerThenKept(nextStream, kept: keptSteps)
                } else {
                    currentStream = nextStream
                }
                streamScreenTextInPrompt = nextStreamScreenTextInPrompt
                if !isUnaddressed { await transition(to: .thinking, detail: nil, expectedGeneration: generation) }
            } catch is CancellationError {
                launchDetachedTeardownIfActive(generation: generation)
                return
            } catch {
                guard !Task.isCancelled, activeTurnGeneration == generation else { return }
                if isUnaddressed { return await endUnaddressed(refused: false, generation: generation) }
                launchDetachedTeardownIfActive(generation: generation)
                if replanReason != nil {
                    await presentFailure(appText("Não consegui recuperar o plano depois dessa falha.", "I couldn't recover the plan after that failure."), generation: generation)
                }
                guard canContinueGeneration(generation) else { return }
                await publishFailure(
                    error, detail: appText("Não consegui continuar o pedido.", "I couldn't continue the request."),
                    message: SpokenMessages.textModelFailure(error, on: system), expectedGeneration: generation
                )
                await emitTiming(stage: .turnFinished, detail: "error")
                return
            }
        }

        guard !Task.isCancelled, activeTurnGeneration == generation else { return }
        if let unrecoveredFailure {
            turnUntoldFailure = unrecoveredFailure
            return await endWithUntoldFailure(generation: generation)
        }
        launchDetachedTeardownIfActive(generation: generation)
        await emitTiming(stage: .turnFinished, detail: "done")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
    }

    /// Reads the screen again, now. `currentObservation()` answers with what was last read while it is recent, so
    /// a wait for a page goes through the reading that follows an action.
    private func readScreenAnew(generation: UInt64) async -> Bool {
        guard let next = try? await reobserveForLoop(after: .wait(milliseconds: 0)),
              canContinueGeneration(generation) else { return false }
        currentObservation = next
        await emitTiming(stage: .snapshotUpdated, detail: "reobserve")
        return true
    }

    private func doubt(_ end: EndCheck.End, _ ends: EndCheck.Watch, worked: [RepeatedStepGuard.Worked]) -> EndCheck.Doubt? {
        if let found = ends.doubt(end, now: currentObservation?.snapshot, worked: worked, copies: dependencies.clipboardChanges?()) {
            return found
        }
        // "Done" over a tab that was asked for by name, with another one still in front: nothing changed for the person.
        guard case .done = end, let now = currentObservation?.snapshot,
              let name = Self.tabNameAsked(ends.request, on: now),
              let selected = TabStrip.strips(in: now).flatMap(\.tabs).first(where: TabStrip.isSelected),
              TabStrip.score(selected, name: TabStrip.words(name)) == 0 else { return nil }
        return .nothingChanged
    }

    /// Whether every part of the request was seen done (`SeenDone`).
    private func isSeenDone(_ parts: SeenDone?, _ worked: [RepeatedStepGuard.Worked], before: AccessibilitySnapshot?) -> Bool {
        parts?.isDone(.init(local: turnLocalSteps, worked: worked, written: lastStepWrittenField, opened: turnOpenedApplication,
                            before: before, now: currentObservation?.snapshot)) == true
    }

    /// The step told by name, on the screen the one before it left; nil when that is not the screen it was written for (`NamesAhead`).
    private func stepFound(for named: StepByName, after last: RepeatedStepGuard.Worked?, leaving before: AccessibilitySnapshot?) -> ActionStep? {
        guard !observationIsPartial, !observationIsGlance, !observationIsControls, observationIsAfterTyping == nil,
              let now = currentObservation, let generation = now.generation,
              NamesAhead.mayLook(on: now.snapshot, after: last, leaving: before, opened: turnOpenedApplication) else { return nil }
        return named.step(on: now.snapshot, generation: generation, system: system)
    }

    /// Whether the gate lets `step` act before the model has seen the screen in front. It is judged once more when it runs, as any other.
    private func runsUnseen(_ step: ActionStep) async -> Bool {
        let screen = currentObservation?.snapshot, target = step.provenance?.referencedElementIDs.first
        let element = screen?.elements.first { $0.id == target }.map { ListItemName.named($0, in: screen) }
        return await dependencies.gate.runsUnseen(step, context: makeGateContext(for: step, resolvedElement: element, screenTextInPrompt: true))
    }

    /// The tab a request asks for by name, as the grammar reads it on the screen in hand.
    private static func tabNameAsked(_ request: String, on snapshot: AccessibilitySnapshot) -> String? {
        let now = Date()
        let transcript = Transcript(
            id: UUID(), text: request, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
            providerID: FastPathEngine.typedProviderID)
        guard case let .tab(.named(name, _))? = FastPathEngine().evaluate(
            transcript: transcript, sessionOpen: true, snapshot: snapshot, lastActionLine: nil).intent
        else { return nil }
        return name
    }

    /// The model had its one more round, and it is still not done: the person hears that, and never "Pronto".
    private func tellNotDone(_ doubt: EndCheck.Doubt, round: Int, generation: UInt64) async {
        diagnose("planner round=\(round) still not done reason=\(doubt.name); told the person")
        launchDetachedTeardownIfActive(generation: generation)
        await presentFailure(doubt.message ?? SpokenMessages.plannerGaveNoAction(), generation: generation)
        guard canContinueGeneration(generation) else { return }
        await emitTiming(stage: .turnFinished, detail: "failed")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
    }

    /// Whether something was put in the clipboard since `count`. The application writes there a moment after the keys: only a
    /// copy that did not happen is waited for.
    private func wasCopied(since count: Int) async -> Bool {
        guard let changes = dependencies.clipboardChanges else { return true }
        for _ in 0..<5 {
            if changes() != count { return true }
            guard (try? await timeSource.sleep(timeSource.now().advanced(by: .milliseconds(100)))) != nil else { return true }
        }
        return changes() != count
    }

    /// Reads the screen until the results of the page opened for `url` are there and stop growing between two
    /// readings, whether or not they hold the words searched (`PlaybackRequest.newList`), or `PlaybackRequest.pageWait` passes.
    private func awaitResults(
        of url: URL, before: AccessibilitySnapshot?, turnDeadline: ContinuousClock.Instant, generation: UInt64
    ) async {
        let ceiling = min(turnDeadline, timeSource.now().advanced(by: PlaybackRequest.pageWait))
        var previous = 0
        var listed: [String] = []
        // Read as it is each time: the wait for the screen to settle, on a page that goes on loading, is most of a second.
        while let update = try? await dependencies.observer.readNow(), canContinueGeneration(generation) {
            currentObservation = update
            await emitTiming(stage: .snapshotUpdated, detail: "reobserve")
            let count = PlaybackRequest.newResults(in: update.snapshot, before: before, openedFor: url)
            let list = PlaybackRequest.newList(in: update.snapshot, before: before)
            let arrived = count > 0 && count <= previous || !list.isEmpty && list == listed
            previous = max(count, arrived ? list.count : 0)
            listed = list
            guard !arrived, timeSource.now() < ceiling,
                  (try? await timeSource.sleep(timeSource.now().advanced(by: PlaybackRequest.pollInterval))) != nil
            else { break }
        }
        diagnose("page results=\(previous)")
    }

    /// A request to play is over the moment it plays: no other step, no other question to the model, no error.
    private func finishPlaying(round: Int, generation: UInt64) async {
        guard canContinueGeneration(generation) else { return }
        diagnose("planner round=\(round) it plays; turn finished")
        launchDetachedTeardownIfActive(generation: generation)
        await emitTiming(stage: .turnFinished, detail: "done")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
    }

    /// Whether the grammar alone takes the words, for something the open microphone obeys over sound.
    private func scrollsByItself(_ said: Transcript) -> Bool {
        FastPathEngine().evaluate(transcript: said, sessionOpen: true, snapshot: nil, lastActionLine: nil).onlyMovesTheScreen(saying: said.text)
    }

    /// Whether `action` clicks what plays when it is clicked: a link, an item of a list or a play button. A sound that comes after
    /// any other click, as the one that closes a notice of cookies, may be the page's own.
    private func mayStartTheMedia(_ action: Action) -> Bool {
        let id: ElementID? = switch action {
        case let .click(.element(id), _, _), let .performElementAction(id, _): id
        default: nil
        }
        guard let id, let element = currentObservation?.snapshot.elements.first(where: { $0.id == id }) else { return false }
        if [.link, .row, .cell].contains(element.role) { return true }
        return [.button, .checkbox].contains(element.role) && ScreenIntentResolver.names(of: element).contains { name in
            !ScreenControlVocabulary.play.union(["assistir", "ouvir", "watch", "listen"]).isDisjoint(with: TextNormalizer.words(name))
        }
    }

    /// Whether what was asked plays, giving it `wait` to start. With silence before, it is looked at as well as listened to, and the first sign is enough.
    private func playbackStarted(
        soundBefore: Bool, screenBefore: AccessibilitySnapshot?, acted: Bool, pressed: Rect? = nil,
        turnDeadline: ContinuousClock.Instant, generation: UInt64, wait: Duration = PlaybackRequest.soundWait
    ) async -> Bool {
        let ceiling = min(turnDeadline, timeSource.now().advanced(by: wait))
        var earlier: AccessibilitySnapshot?
        while canContinueGeneration(generation) {
            let soundNow = await dependencies.mediaPlayback?.isAudioPlaying()
            if soundBefore { _ = await readScreenAnew(generation: generation) }
            let screen = newestLook
            if PlaybackRequest.isPlaying(soundBefore: soundBefore, soundNow: soundNow, acted: acted,
                                         screenBefore: screenBefore, screen: screen, pressed: pressed, earlier: earlier) {
                return true
            }
            guard timeSource.now() < ceiling,
                  (try? await timeSource.sleep(timeSource.now().advanced(by: PlaybackRequest.pollInterval))) != nil
            else { return false }
            if !soundBefore, acted {
                earlier = screen
                lastLook = (try? await dependencies.observer.readNow())?.snapshot ?? lastLook
            }
        }
        return false
    }

    /// Whether what was pressed opened, by the last look at the screen, with nothing there that shows it stopped: only the proof that it plays is missing.
    private func openedInSilence(since before: AccessibilitySnapshot?) -> Bool {
        guard let before, let now = newestLook else { return false }
        return PlaybackRequest.isAnotherScreen(now, than: before) && !PlaybackRequest.isSeenStopped(on: now)
    }

    private var isSeenStopped: Bool { newestLook.map(PlaybackRequest.isSeenStopped) == true }

    /// What the person is told where a request for something on the screen ends by itself. Nil when what was pressed for it `isOpen`: only a video
    /// that was to play, and stands there stopped, is still missing.
    private func whatIsNotDone(isOpen: Bool, asksToPlay: Bool, _ worked: [RepeatedStepGuard.Worked]) -> String? {
        guard isOpen else { return openedSomething(worked) ? AskedHere.notSureMessage : AskedHere.notDoneMessage }
        return asksToPlay && isSeenStopped ? PlaybackRequest.notPlayingMessage(opened: true) : nil
    }

    /// A page still opening shows no player: it is looked at again for a while.
    private func awaitAPlayer(turnDeadline: ContinuousClock.Instant, generation: UInt64) async {
        let ceiling = min(turnDeadline, timeSource.now().advanced(by: PlaybackRequest.clickWait))
        while canContinueGeneration(generation), newestLook.map(AskedHere.hasAPlayer) != true, timeSource.now() < ceiling,
              (try? await timeSource.sleep(timeSource.now().advanced(by: PlaybackRequest.pollInterval))) != nil {
            lastLook = (try? await dependencies.observer.readNow())?.snapshot ?? lastLook
        }
    }

    private var newestLook: AccessibilitySnapshot? {
        guard let look = lastLook, let now = currentObservation?.snapshot else { return lastLook ?? currentObservation?.snapshot }
        return look.capturedAt > now.capturedAt ? look : now
    }

    /// Whether a click the model gave in this request changed the screen.
    private func openedSomething(_ worked: [RepeatedStepGuard.Worked]) -> Bool {
        turnPressOpened || worked.contains { $0.byModel && $0.changedScreen && AfterStep.isClick($0.action) }
    }

    /// Read before the first step: the page a search opened is not the screen the request was said on. Right after an answer, "isso" and "essa
    /// música" may be of what it told, and not of that screen.
    @discardableResult
    private func askedHere(_ transcript: Transcript, _ executedSteps: Int) -> (request: AskedHere, isOn: Bool)? {
        if !turnAskedHereIsRead {
            turnAskedHereIsRead = true
            if executedSteps == 0, turnScreenAsked == nil { turnScreenAsked = currentObservation?.snapshot }
            let isAfterAnAnswer = turnEarlier.last?.isAboutAnAnswer == true
            turnAskedHere = turnScreenAsked.flatMap { screen in
                AskedHere(transcript, on: screen).map { ($0, !(isAfterAnAnswer && $0.mayBeOfAnAnswer) && $0.isOn(screen)) }
            }
        }
        return turnAskedHere
    }

    /// Ends a request for something on the screen: in silence when what was pressed opened, and with why when nothing did.
    private func finishHere(telling message: String?, generation: UInt64) async {
        guard canContinueGeneration(generation) else { return }
        launchDetachedTeardownIfActive(generation: generation)
        if let message {
            await presentFailure(message, generation: generation)
            guard canContinueGeneration(generation) else { return }
        }
        await emitTiming(stage: .turnFinished, detail: message == nil ? "done" : "failed")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
    }

    /// Whether the round after `step` may be asked for before the screen settles. Not after what takes far longer than the
    /// wait to show (a page), nor where the loop has its own way on: results to wait for, a text to write
    /// into the item just created, a limit reached.
    private func mayAskAhead(after step: ActionStep, of transcript: Transcript, continueCalls: Int) -> Bool {
        guard turnCreatedItemApplication == nil, continueCalls < configuration.maxStepsPerTurn else {
            return false
        }
        switch step.action {
        case .openURL, .activate: return false
        // "Abre as Notas e escreve um poema": it is written there, with no round.
        case .openApplication: return step.origin != .fastPath || restForItem(of: transcript) == nil
        default: return true
        }
    }

    /// What a planner round is asked with: the screen as it is now (captured ONCE before the suspension,
    /// L-R6-3: snapshot, image, generation, frame and metadata all from the same observation), the turn's
    /// history and limits; and whether screen text went into the prompt.
    private func plannerRoundContext(
        iteration: Int,
        replanReason: String?,
        note: String?,
        executedSteps: Int,
        turnDeadline: ContinuousClock.Instant,
        ahead: (screen: ObservationUpdate, step: UUID, scene: StepScene?)? = nil
    ) async -> (RoutingContext, Bool) {
        let observation = ahead?.screen ?? currentObservation
        let history = await currentTurnHistory().map { entry in
            var entry = entry
            entry.scene = entry.stepID == ahead?.step ? ahead?.scene : turnScenes[entry.stepID]
            return entry
        }
        // The names of earlier screens are screen text too.
        let screenTextInPrompt = observation.map(observationCarriesScreenText) ?? false
            || history.contains { $0.scene?.targetName != nil || $0.scene?.windowTitle != nil }
        var context = RoutingContext(
            snapshot: typedIntoHiddenFields.annotating(observation?.snapshot),
            screenImage: observation?.image,
            history: history,
            iteration: iteration,
            remainingSteps: max(0, configuration.maxStepsPerTurn - executedSteps),
            remainingTime: remainingDuration(until: turnDeadline),
            isConfirmationPending: false,
            sessionOpen: state == .listening || state == .thinking || state == .acting || state == .awaitingConfirmation,
            snapshotGeneration: observation?.generation,
            replanReason: replanReason,
            // Geometry and metadata travel with the image/snapshot from the same observation.
            screenImageFrameInPoints: observation?.imageFrameInPoints,
            observationMetadata: observation?.metadata
        )
        context.earlier = turnEarlier
        context.pictureCheck = pictureCheck(for: observation)
        // The loop's note and the M2 fact (the app has no such item) share the one `<runtime>` block, once.
        context.plannerNote = [note, turnMissingItemNotice].compactMap { $0 }.joined(separator: "\n")
        if context.plannerNote?.isEmpty == true { context.plannerNote = nil }
        if ahead == nil { turnMissingItemNotice = nil }
        return (context, screenTextInPrompt)
    }

    /// Where a step is taken: the name of what it acts on, the window, and what it types. Never of a password field, and
    /// never the text of a request that names data which is not typed here. The planner redacts it like the screen.
    private func scene(
        of action: Action, element: ScreenElement? = nil, on observation: ObservationUpdate?
    ) -> StepScene {
        let snapshot = observation?.snapshot
        let id = Self.elementReferences(in: action).first
        let element = element ?? snapshot?.elements.first { $0.id == id }
        var scene = StepScene(windowTitle: snapshot?.windowTitle)
        guard let element, !SurfaceClassifier.isSecureTextField(element),
              observation?.metadata?.secureElementIDs.contains(element.id) != true else { return scene }
        scene.targetRole = element.role
        scene.targetFrame = element.frame
        scene.isInDialog = snapshot.map { DialogText.holds(element, in: $0) } ?? false
        scene.targetName = [element.label, element.title, element.placeholder, element.role == .staticText ? element.value : nil]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        switch action {
        case let .typeText(text, _) where turnWithheldKinds.isEmpty: scene.typedText = Self.typedInScene(text)
        case let .setValue(_, value) where turnWithheldKinds.isEmpty: scene.typedText = Self.typedInScene(value)
        default: break
        }
        return scene
    }

    /// Hidden first, then cut: half of a key or of a document number is no longer recognized as one.
    private static func typedInScene(_ text: String) -> String {
        String(PrivacyRedactor().redactText(text).text.prefix(80))
    }

    private var focusTakesText: Bool {
        guard let snapshot = currentObservation?.snapshot, let id = snapshot.focusedElement,
              let focused = snapshot.elements.first(where: { $0.id == id }) else { return false }
        return [.textField, .textArea, .comboBox].contains(focused.role)
    }

    /// What the next rounds are told came of a step that worked. Only a box and the keys that move or dismiss show at once
    /// whether they had an effect. A link, a tab or a button that left the screen as it was may still be opening
    /// something, and told as lost it would be clicked again. A copy, a shortcut or a text says nothing here.
    private static func effect(of action: Action, on role: ElementRole?, changedScreen: Bool) -> StepScene.Effect? {
        let showsAtOnce: Bool
        switch action {
        case .click, .performElementAction:
            showsAtOnce = role == .checkbox || role == .radio
        case let .press(combo) where combo.modifiers.isEmpty:
            showsAtOnce = ["escape", "tab", "up", "down", "left", "right", "page-up", "page-down", "home", "end"].contains(combo.key)
            if !showsAtOnce { return changedScreen ? .screenChanged : nil }
        case .press, .openApplication, .openURL, .activate:
            return changedScreen ? .screenChanged : nil
        default:
            return nil
        }
        return changedScreen ? .screenChanged : showsAtOnce ? .noEffect : .notYet
    }

    // Provenance is read from `ActionStep.provenance` (Core `StepProvenance`), filled by the
    // producer (streaming planner / router). Element-referencing steps with nil provenance are
    // rejected fail-closed in `validateElementReferenceGeneration`; the coordinator never
    // invents a parallel provenance type.

    private func observationCarriesScreenText(_ observation: ObservationUpdate) -> Bool {
        observation.metadata?.containsScreenReadText == true || observation.image != nil
    }

    // Note: `textFromScreen` now comes from `step.provenance` (Core), not from a local
    // overlap heuristic. Steps whose producer predates that contract carry nil provenance
    // and are treated as unknown evidence by the gate (fail-closed), never as clean.

    /// The planner's `cannot` reason as the pill shows it: one line, no control characters, bounded.
    static func visiblePlannerReason(_ reason: String) -> String {
        let flattened = String(String.UnicodeScalarView(reason.unicodeScalars.map { scalar in
            CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) ? " " : scalar
        }))
        let collapsed = flattened.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard collapsed.count > 240 else { return collapsed }
        return String(collapsed.prefix(239)) + "…"
    }

    private func handleTurnLimitReached(message: String, generation: UInt64) async {
        await presentFailure(message, generation: generation)
        // L-R7-2: `speakReply` is a suspension point; never teardown/transition for a
        // superseded or watchdog-expired generation.
        guard canContinueGeneration(generation) else { return }
        launchDetachedTeardownIfActive(generation: generation)
        await emitTiming(stage: .turnFinished, detail: "limit")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
    }

    // MARK: - Single Step Pipeline

    private func runSingleStep(
        _ step: ActionStep,
        turnDeadline: ContinuousClock.Instant,
        executedSteps: inout Int,
        generation: UInt64,
        screenTextInPrompt: Bool = false,
        reobserveAfter: Bool = true,
        picture: Bool = true,
        afterwards: AfterStep = .reobserve,
        next: NextRoundAhead? = nil,
        asking question: String? = nil,
        mayDecideAgain: Bool = false,
        approved: AskedAboutSending? = nil
    ) async -> StepFlowResult {
        guard !Task.isCancelled, activeTurnGeneration == generation else {
            return .stopTurnInterrupted
        }

        if timeSource.now() >= turnDeadline {
            reachTimeLimit(generation: generation)
            return .stopTurnInterrupted
        }

        if executedSteps >= configuration.maxStepsPerTurn {
            await presentFailure(appText("Atingi o limite de passos deste turno.", "I reached the step limit for this request."), generation: generation)
            return .stopTurnLimitReached
        }

        // The drawn cursor of the request before is a window of ours: the check below must not find it over the target.
        await dependencies.executor.pointerGone()
        guard !Task.isCancelled, activeTurnGeneration == generation else {
            return .stopTurnInterrupted
        }
        let step = apart(step, isFirst: executedSteps == 0)

        // 0. The turn's own shortcut right after the turn's own opening goes only to the app it opened, once
        // that app is in front (waited for by event, never a fixed sleep).
        if let refusal = await ensureOpenedApplicationInFront(before: step, generation: generation) {
            return refusal
        }

        // 1. Validate action and @eN references against the current snapshot.
        do {
            try step.action.validate(on: system)
        } catch {
            let reason = "Invalid action: \(String(describing: error))"
            let outcome: ActionOutcome = .failed(reason: reason)
            await dependencies.journal.record(
                step: step,
                outcome: outcome,
                duration: .zero,
                effectApplied: false
            )
            await dependencies.eventBus.publish(.stepFinished(step, outcome))
            return .failure(reason: reason, userMessage: appText("Não consegui validar essa ação.", "I couldn't validate that action."))
        }

        // 1a. A page found carrying instructions aimed at the agent is not acted on, whatever produced the step
        //. Before anything else about the step, so the answer never depends on the route,
        // on which element the model chose, or on whether that element is still on the screen.
        // Not for the person going elsewhere in their own words, which the page has no part in.
        if !isAskedNavigation(step) {
            if observationIsGlance, SuspiciousPagePolicy.actsOnPage(step.action) {
                // Not what the glance was taken for: only the tree tells whether the page may be acted on.
                diagnose("glance not for this step; reading the screen")
                guard let whole = try? await currentObservationForLoop() else {
                    guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
                    return .failure(reason: "screen not read", userMessage: appText("Não consegui observar a tela.", "I couldn't read the screen."))
                }
                guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
                currentObservation = whole
            }
            if !observationIsGlance { await readWholePageIfNeeded() }
            if stepActsOnSuspiciousPage(step) {
                return await refuseForSafety(step, reason: SuspiciousPagePolicy.refusal, generation: generation)
            }
        }

        var resolvedElement: ScreenElement?
        // Set only for a scroll without a target: the area and the point chosen for it.
        var scroll: ScrollChoice?
        // What the observer said about that element (hidden value, password field), read with it.
        let resolvedMetadata: ObservationMetadata?
        // The items of a drag written by their references, proved as a click on each would be.
        let dragged: [ScreenElement?]
        do {
            dragged = try DragByReference.named(by: step, on: currentObservation)
            for end in dragged.compactMap({ $0 }) {
                try await (dependencies.observer as? any DetailedObserver)?.validateElementReferences(
                    in: .click(target: .element(end.id), button: .left, count: 1), generation: step.provenance?.snapshotGeneration ?? 0)
            }
            let directlyResolved = try resolveAndValidateElementReferences(
                in: step.action,
                snapshot: currentObservation?.snapshot
            )
            try validateElementReferenceGeneration(
                in: step.action,
                stepProvenance: step.provenance,
                observation: currentObservation
            )
            // Detailed observers additionally validate against their own generation window
            // (including the settle window in which the portable snapshot may already look
            // fresh). Fail-closed: any throw aborts the step before the gate, same as above.
            if let detailed = dependencies.observer as? any DetailedObserver,
               !Self.elementReferences(in: step.action).isEmpty {
                try await detailed.validateElementReferences(
                    in: step.action,
                    generation: step.provenance?.snapshotGeneration ?? currentObservation?.generation ?? 0
                )
            }
            resolvedElement = directlyResolved ?? implicitFocusedElement(
                for: step.action,
                observation: currentObservation
            )
            resolvedMetadata = currentObservation?.metadata
        } catch {
            guard activeTurnGeneration == generation else { return .stopTurnInterrupted }
            let reason = Self.describeValidationError(error)
            let outcome: ActionOutcome = .failed(reason: reason)
            await dependencies.journal.record(
                step: step,
                outcome: outcome,
                duration: .zero,
                effectApplied: false
            )
            await dependencies.eventBus.publish(.stepFinished(step, outcome))
            return .failure(reason: reason, userMessage: appText("Não encontrei esse elemento na tela.", "I couldn't find that item on the screen."))
        }

        // 1a'. A scroll without a target goes to the area of the front window, not to the keyboard focus: the gate
        // and the executor get that area.
        if case .scroll(.focused, _, _) = step.action {
            let surroundings = await dependencies.executor.pointerSurroundings()
            guard activeTurnGeneration == generation else { return .stopTurnInterrupted }
            let looping = continuousRunGeneration == generation
            scroll = currentObservation.flatMap {
                ScrollAreaChooser.choose(
                    in: $0.snapshot, surroundings: surroundings, lastClick: lastClickPoint,
                    keeping: looping ? continuousScrollAnchor : nil
                )
            }
            if looping, let scroll { continuousScrollAnchor = scroll.anchor }
            // The executor finds the area by its number in the last reading; the focus of a glance has none.
            if observationIsGlance, let window = currentObservation?.snapshot.elements.first(where: { $0.rawRole == "AXWindow" }) {
                scroll?.area = window
            }
            resolvedElement = scroll?.area
        }

        return await settleTexts(
            of: step, on: resolvedElement, scroll: scroll, metadata: resolvedMetadata, dragged: dragged,
            turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
            screenTextInPrompt: screenTextInPrompt, reobserveAfter: reobserveAfter, picture: picture, afterwards: afterwards, next: next,
            asking: question, mayDecideAgain: mayDecideAgain, approved: approved)
    }

    /// The second part of `runSingleStep`: what the step writes, what that takes the place of, and what a deleting key lands on.
    private func settleTexts(
        of step: ActionStep,
        on resolvedElement: ScreenElement?,
        scroll: ScrollChoice?,
        metadata resolvedMetadata: ObservationMetadata?,
        dragged: [ScreenElement?],
        turnDeadline: ContinuousClock.Instant,
        executedSteps: inout Int,
        generation: UInt64,
        screenTextInPrompt: Bool,
        reobserveAfter: Bool,
        picture: Bool,
        afterwards: AfterStep,
        next: NextRoundAhead?,
        asking question: String?,
        mayDecideAgain: Bool,
        approved: AskedAboutSending?
    ) async -> StepFlowResult {
        var step = step
        // 1a''. The order itself is never what is written: "chama de Viagem" gives a name, and "responde que eu topo" the words after it.
        // A dictated comment is taken out of its order before ("que lua linda" is all of it), and goes as it is.
        if step.origin == .planner, step.rationale != ActionStep.directWriteRationale, itemStep?.id != step.id, let request = currentRequestText {
            func written(_ text: String) -> String {
                let words = WordsToWrite.withoutTheOrder(text, asked: request)
                // Nor is any word left out of the ones said for a new item, in its text and in its title.
                guard turnWithheldKinds.isEmpty, takesTheWordsOfAnItem(resolvedElement, asked: request) else { return words }
                return DictatedItem.whole(words, asked: request, after: turnTypedByTheModel)
            }
            switch step.action {
            case let .typeText(text, into): step.action = .typeText(text: written(text), into: into)
            case let .setValue(id, text): step.action = .setValue(id, value: written(text))
            default: break
            }
        }

        // 1b'. What is typed where the person has text takes the place of some of it only as they ask.
        switch await overTheirText(step, in: resolvedElement) {
        case .asItIs: break
        case .below:
            step.userAskedToReplaceText = false
        case let .at(place):
            guard activeTurnGeneration == generation else { return .stopTurnInterrupted }
            step.textPlacement = place
            // Only the title, for the whole of the text.
            if place == .atTop, case let .setValue(id, title) = step.action { step.action = .typeText(text: title, into: .element(id)) }
            if case .instead = place {
                step.takesOnlyItsOwnText = isOnlyItsOwn(place) && isInReach(place)
                step.replacesFieldText = !step.takesOnlyItsOwnText
                step.isOfAnotherText = isOnlyItsOwn(place) && isOfAnotherText(place)
            }
        case .refused:
            guard activeTurnGeneration == generation else { return .stopTurnInterrupted }
            diagnose("step refused action=\(LoopDiagnostics.verb(of: step.action)) reason=losesText")
            let outcome: ActionOutcome = .failed(reason: ExistingTextProtection.lossReason)
            await dependencies.journal.record(step: step, outcome: outcome, duration: .zero, effectApplied: false)
            await dependencies.eventBus.publish(.stepFinished(step, outcome))
            return .failure(reason: ExistingTextProtection.lossReason, userMessage: SpokenMessages.newTextLeftSomeOut(), refused: true)
        }

        // 1b''. The Return after a field of a bar is for that field, and none of the model's takes the place of what is selected in a text.
        if await returnFallsInTheText(step, focused: resolvedElement) {
            guard activeTurnGeneration == generation else { return .stopTurnInterrupted }
            diagnose("step refused action=press reason=returnInText")
            let outcome: ActionOutcome = .failed(reason: ExistingTextProtection.returnReason)
            await dependencies.journal.record(step: step, outcome: outcome, duration: .zero, effectApplied: false)
            await dependencies.eventBus.publish(.stepFinished(step, outcome))
            return .failure(reason: ExistingTextProtection.returnReason, userMessage: SpokenMessages.returnNotSent(), refused: true)
        }

        // 1b. A deleting key lands only on the item this request chose, focused or selected there (G4). A key the
        // person named themselves ("aperta delete") with nothing chosen before it is for the focus they left, which
        // the executor checks like any other key.
        var deletingKeyLanding: DeletingKeyGuard.Landing?
        if case let .press(combo) = step.action, DeletingKeyGuard.deletes(combo, on: currentObservation?.snapshot),
           turnSubject != nil || DeletingKeyGuard.needsSubject(step.origin) {
            func whereItLands(_ subject: ScreenElement) -> DeletingKeyGuard.Landing? {
                currentObservation.flatMap {
                    DeletingKeyGuard.takesTextForAnItem(asked: currentRequestText, selectedIn: turnSelectedField, on: $0)
                        ? nil : DeletingKeyGuard.landing(for: subject, in: $0.snapshot)
                }
            }
            var landing = if let turnSubject { whereItLands(turnSubject) } else { await landingAsked(of: combo, isFirst: executedSteps == 0) }
            // A reading with no time for the whole window may leave the item out: it is read once more before that is a refusal.
            if landing == nil, let turnSubject, currentObservation?.snapshot.truncated == true, let again = try? await dependencies.observer.readNow() {
                guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
                diagnose("deleting key held on half a screen; read again whole=\(!again.snapshot.truncated)")
                currentObservation = again
                landing = whereItLands(turnSubject)
            }
            guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
            if landing == nil, let own = ownDeletion(insteadOf: step) {
                diagnose("deleting key replaced by the item's own action")
                return await runSingleStep(
                    own, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                    screenTextInPrompt: screenTextInPrompt, reobserveAfter: reobserveAfter, picture: picture, afterwards: afterwards, next: next)
            }
            guard let landing else {
                diagnose("step refused action=press reason=deletingKeyOffSubject subject="
                    + (turnSubject == nil ? "none" : "notFocusedOrSelected"))
                let outcome: ActionOutcome = .failed(reason: DeletingKeyGuard.reason)
                await dependencies.journal.record(step: step, outcome: outcome, duration: .zero, effectApplied: false)
                await dependencies.eventBus.publish(.stepFinished(step, outcome))
                return .failure(reason: DeletingKeyGuard.reason, userMessage: DeletingKeyGuard.userMessage, refused: true)
            }
            deletingKeyLanding = landing
        }

        return await judge(
            step, on: resolvedElement, scroll: scroll, metadata: resolvedMetadata, dragged: dragged, deletingKeyLanding: deletingKeyLanding,
            turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
            screenTextInPrompt: screenTextInPrompt, reobserveAfter: reobserveAfter, picture: picture, afterwards: afterwards, next: next,
            asking: question, mayDecideAgain: mayDecideAgain, approved: approved)
    }

    /// The third part of `runSingleStep`: the gate judges the step, once more on a whole reading where the first one was held on less.
    private func judge(
        _ step: ActionStep,
        on resolvedElement: ScreenElement?,
        scroll: ScrollChoice?,
        metadata resolvedMetadata: ObservationMetadata?,
        dragged: [ScreenElement?],
        deletingKeyLanding: DeletingKeyGuard.Landing?,
        turnDeadline: ContinuousClock.Instant,
        executedSteps: inout Int,
        generation: UInt64,
        screenTextInPrompt: Bool,
        reobserveAfter: Bool,
        picture: Bool,
        afterwards: AfterStep,
        next: NextRoundAhead?,
        asking question: String?,
        mayDecideAgain: Bool,
        approved: AskedAboutSending?
    ) async -> StepFlowResult {
        // 2. SafetyGate evaluation with the complete raw-facts context available to the loop.
        // Point actions (click .point, drag endpoints) first resolve the raw-tree hit so the
        // gate can block clicks on Versailles' own confirmation UI or secure fields in mixed
        // trees (item A, rodada 5). No hit surface / no hit: behaviour unchanged, nothing relaxed.
        let endpointHits = await endpointHits(for: step.action)
        let pointHits = endpointHits.compactMap { $0 }
        // What the executor must still find under each point when it acts.
        let underPoints = dragged.indices.map { end in
            DragByReference.approved(
                dragged[end], under: endpointHits.indices.contains(end) ? pointHitElement(endpointHits[end]) : nil, in: currentObservation?.snapshot)
        }
        let approvedTarget = deletingKeyLanding?.holder ?? resolvedElement ?? underPoints[0]
        let approvedDropTarget = underPoints[1]
        var gateContext = await makeGateContext(
            for: step,
            resolvedElement: (deletingKeyLanding?.judged ?? resolvedElement ?? pointHitElement(Self.preferredPointHit(in: pointHits)) ?? dragged[0])
                .map { ListItemName.named($0, in: currentObservation?.snapshot) },
            screenTextInPrompt: screenTextInPrompt,
            pointHits: pointHits
        )
        let isAnItem = step.rationale == ItemDeletion.rationale
        if isAnItem, let turnChosenName, gateContext.again?.selectedItems == nil {
            var again = gateContext.again ?? StepReread()
            again.selectedItems = .init(count: 1, firstName: turnChosenName, isNameHidden: true)
            gateContext.again = again
        }
        // What the list calls the one chosen in it is no "essa foto", which the reading did not tell the model.
        if deletingKeyLanding != nil, let told = gateContext.again?.selectedItems, told.count == 1, let name = told.firstName,
           let thing = AskedDeletion.thing(in: currentRequestText), !AskedDeletion.mayBe(thing, name) {
            diagnose("step refused action=press reason=anotherKindOfItem")
            let outcome: ActionOutcome = .failed(reason: DeletingKeyGuard.reason)
            await dependencies.journal.record(step: step, outcome: outcome, duration: .zero, effectApplied: false)
            await dependencies.eventBus.publish(.stepFinished(step, outcome))
            return .failure(reason: DeletingKeyGuard.reason, userMessage: DeletingKeyGuard.userMessage, refused: true)
        }
        // What it deletes, to be told from another one after its question and right before it goes.
        // "Essa nota" is one, and what is chosen out of sight is not it.
        let deleted = ItemsToDelete(
            step, focus: deletingKeyLanding?.holder ?? resolvedElement,
            told: isAnItem ? nil : gateContext.again?.selectedItems, name: isAnItem ? turnChosenName : nil, on: currentObservation?.snapshot)
        // One more chosen since the question, which only the list itself may know, is not what the yes was for.
        if let approvedCount, approvedCount.id == step.id {
            self.approvedCount = nil
            guard approvedCount.items == deleted?.proof.count, approvedCount.first == deleted?.proof.firstText else {
                await presentAnotherItem(generation: generation)
                return canContinueGeneration(generation) ? .stopTurnCleanly : .stopTurnInterrupted
            }
        }
        let (known, itsQuestion) = knowingTheItem(step, pressing: resolvedElement ?? itemButton(under: step.action, hits: pointHits), asking: question)
        let decision = await dependencies.gate.evaluate(step: known, context: gateContext)
        await emitTiming(stage: .gateEvaluated, detail: Self.gateDetail(for: decision))

        guard !Task.isCancelled, activeTurnGeneration == generation else {
            return .stopTurnInterrupted
        }

        // The glance may only let a step go. Held, refused or asked about, it is judged again on the whole screen.
        if observationIsGlance, !Self.isAllow(decision) {
            diagnose("glance held; reading the screen")
            guard let whole = try? await currentObservationForLoop() else {
                guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
                return .failure(reason: "screen not read", userMessage: appText("Não consegui observar a tela.", "I couldn't read the screen."))
            }
            guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
            currentObservation = whole
            return await runSingleStep(
                step, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                screenTextInPrompt: screenTextInPrompt, reobserveAfter: reobserveAfter, picture: picture, afterwards: afterwards, next: next, asking: question,
                mayDecideAgain: mayDecideAgain)
        }

        // So may the screen from before the typing: Return names no element, so it is judged again on what is there now.
        if let typed = observationIsAfterTyping, !Self.isAllow(decision) {
            diagnose("return held; reading the screen")
            guard let whole = try? await reobserveForLoop(after: typed, picture: false) else {
                guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
                return .failure(reason: "screen not read", userMessage: appText("Não consegui observar a tela.", "I couldn't read the screen."))
            }
            guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
            currentObservation = whole
            observationLacksPicture = true
            return await runSingleStep(
                step, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                screenTextInPrompt: screenTextInPrompt, reobserveAfter: reobserveAfter, picture: picture, afterwards: afterwards, next: next, asking: question,
                mayDecideAgain: mayDecideAgain)
        }

        // The controls alone may only let a step go, too. Another reading numbers its elements anew, so the request is
        // decided again on it.
        if observationIsControls, !Self.isAllow(decision) {
            diagnose("controls held; reading the screen")
            guard let whole = try? await currentObservationForLoop() else {
                guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
                return .failure(reason: "screen not read", userMessage: appText("Não consegui observar a tela.", "I couldn't read the screen."))
            }
            guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
            currentObservation = whole
            return .failure(reason: "held on the controls alone", userMessage: SpokenMessages.targetChanged(), targetChanged: true)
        }

        // Read in part, the screen does not tell whether a reply only opens. It is read once more before asking anybody.
        if mayDecideAgain, !turnReadItsPageAgain, step.opensAReply, currentObservation?.snapshot.truncated == true, case .confirm = decision {
            let again = try? await dependencies.observer.readNow()
            guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
            if let again {
                diagnose("reply held on half a screen; read again whole=\(!again.snapshot.truncated)")
                currentObservation = again
                return .failure(reason: "held on half a screen", userMessage: SpokenMessages.targetChanged(), targetChanged: true)
            }
        }

        // What the executor would refuse anyway is refused now, never after the person said yes.
        // A blocked step keeps the gate's own answer. An element seen at a point but cut from the reading
        // (N6) is refused first, with its own message; an own-UI hit is the gate's to judge.
        // The item a drag names was checked itself, and the executor finds out whether what is there is a part of it.
        let seenButCut = zip(endpointHits, dragged).contains { hit, named in
            hit?.isOwnVersaillesUI == false && pointHitElement(hit) == nil
                && named.map { DragByReference.answers(for: $0, on: currentObservation) } != true
        }
        if !Self.isBlock(decision), let refusal = (seenButCut ? StepRefusal.unseenElement(at: step.action) : nil)
            ?? StepRefusal.check(step.action, target: approvedTarget, application: gateContext.focusedApp) {
            let outcome: ActionOutcome = .failed(reason: refusal.reason)
            await dependencies.journal.record(step: step, outcome: outcome, duration: .zero, effectApplied: false)
            await dependencies.eventBus.publish(.stepFinished(step, outcome))
            return .failure(reason: refusal.reason, userMessage: refusal.userMessage, refused: true)
        }

        // Not before: a step judged again on another reading, above, looks for its item there.
        let given = question
        let question = await questionOfAll(step, heldBy: decision, in: gateContext) ?? itsQuestion
        guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
        return await obey(
            decision, for: step, on: resolvedElement, scroll: scroll, metadata: resolvedMetadata,
            approvedTarget: approvedTarget, approvedDropTarget: approvedDropTarget, gateContext: gateContext, deleted: deleted,
            turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
            screenTextInPrompt: screenTextInPrompt, reobserveAfter: reobserveAfter, picture: picture, afterwards: afterwards, next: next,
            given: given, asking: question, mayDecideAgain: mayDecideAgain, approved: approved)
    }

    /// The fourth part of `runSingleStep`: what the gate said is done, and the person is asked where it asks.
    private func obey(
        _ decision: StepGateDecision,
        for step: ActionStep,
        on resolvedElement: ScreenElement?,
        scroll: ScrollChoice?,
        metadata resolvedMetadata: ObservationMetadata?,
        approvedTarget: ScreenElement?,
        approvedDropTarget: ScreenElement?,
        gateContext: StepGateContext,
        deleted: ItemsToDelete?,
        turnDeadline: ContinuousClock.Instant,
        executedSteps: inout Int,
        generation: UInt64,
        screenTextInPrompt: Bool,
        reobserveAfter: Bool,
        picture: Bool,
        afterwards: AfterStep,
        next: NextRoundAhead?,
        given: String?,
        asking question: String?,
        mayDecideAgain: Bool,
        approved: AskedAboutSending?
    ) async -> StepFlowResult {
        switch decision {
        case .allow:
            break

        case let .confirm(request, evaluation, voiceAllowed, expectedTerms):
            if hasItsYes(step, for: evaluation) { break }
            if turnOnlyChecks, step.origin == .planner {
                diagnose("step skipped action=\(LoopDiagnostics.verb(of: step.action)) reason=onlyChecks")
                let skipped: ActionOutcome = .skipped(reason: "what was asked for is done, and this was only a check of it")
                await dependencies.journal.record(step: step, outcome: skipped, duration: .zero, effectApplied: false)
                await dependencies.eventBus.publish(.stepFinished(step, skipped))
                return .stopTurnCleanly
            }
            // "…, mas ainda não manda": what they asked for is done, and this is what they said not to do. Nothing is said or asked.
            if RefusedStep.isRefused(step, on: approvedTarget, reasons: evaluation?.reasons ?? [], requestText: currentRequestText) {
                diagnose("step skipped action=\(LoopDiagnostics.verb(of: step.action)) reason=refusedByThem")
                let skipped: ActionOutcome = .skipped(reason: "the person said not to do it")
                await dependencies.journal.record(step: step, outcome: skipped, duration: .zero, effectApplied: false)
                await dependencies.eventBus.publish(.stepFinished(step, skipped))
                return .stopTurnCleanly
            }
            var asked = request
            // Only the words of the question: whether to ask, and what a yes allows, are the gate's. About money, the words too: they
            // show the button, and "Seguir Ana?" would hide what it charges.
            if let question, evaluation?.reasons.contains(where: { $0 == .payment || $0 == .purchase }) != true {
                (asked.summary, asked.shown) = (question, nil)
            }
            // A post has its own way to know that it is still the one asked about.
            let sending = question == nil ? askedAboutSending(step, asked, reasons: evaluation?.reasons ?? [], target: approvedTarget, context: gateContext) : nil
            async let hasChanged = watchFields(of: sending)
            // What it deletes is found again by itself, below: the name that a gallery shows over the one chosen is no dialog that answers for it.
            let dialog = deleted != nil ? nil : dialogAsked(by: step, on: approvedTarget, in: gateContext.snapshot, isSending: sending != nil), askedAt = timeSource.now()
            let outcome = if let sending, sending.message != nil, sending == approved { ConfirmationOutcome.approved } else {
                await runConfirmation(
                    request: asked,
                    evaluation: evaluation,
                    voiceAllowed: voiceAllowed,
                    expectedTerms: expectedTerms,
                    generation: generation
                )
            }
            guard !Task.isCancelled, activeTurnGeneration == generation else {
                return .stopTurnInterrupted
            }
            switch outcome {
            case .approved:
                let judgeWhatChanged: (AskedAboutSending, inout Int) async -> StepFlowResult = { [self] sending, executedSteps in
                    guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
                    diagnose("what was asked about changed; judged again")
                    guard let whole = try? await dependencies.observer.readNow() else {
                        guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
                        return .failure(reason: "screen not read", userMessage: appText("Não consegui observar a tela.", "I couldn't read the screen."))
                    }
                    guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
                    currentObservation = whole
                    // Another reading numbers its elements anew. A key goes to whatever has the focus.
                    guard Self.elementReferences(in: step.action).isEmpty else {
                        return .failure(reason: "changed under the question", userMessage: SpokenMessages.targetChanged(), targetChanged: true)
                    }
                    return await runSingleStep(
                        step, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                        screenTextInPrompt: screenTextInPrompt, reobserveAfter: reobserveAfter, picture: picture, afterwards: afterwards, next: next,
                        mayDecideAgain: mayDecideAgain, approved: sending)
                }
                if let sending, sending != approved, await hasChanged?() == true { return await judgeWhatChanged(sending, &executedSteps) }
                // "OK" does what its dialog asks, and the yes was for what that one said: another may have taken its place, with a button just like it.
                let answerTheDialog: (DialogAsked, inout Int) async -> StepFlowResult = { [self] dialog, executedSteps in
                    guard let whole = try? await dependencies.observer.readNow() else {
                        guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
                        return .failure(reason: "screen not read", userMessage: appText("Não consegui observar a tela.", "I couldn't read the screen."))
                    }
                    guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
                    let there = dialog.button(on: whole.snapshot)
                    let isTheSame = DialogText.around(there, in: whole.snapshot).map { DialogText.asksTheSame(dialog.words, $0, after: askedAt.duration(to: timeSource.now())) } == true
                    if !isTheSame {
                        diagnose("the dialog asked about changed; judged again")
                        guard !turnDialogChanged else {
                            let skipped: ActionOutcome = .skipped(reason: "the dialog changed again under the question")
                            await dependencies.journal.record(step: step, outcome: skipped, duration: .zero, effectApplied: false)
                            await dependencies.eventBus.publish(.stepFinished(step, skipped))
                            await presentFailure(SpokenMessages.targetChanged(), generation: generation)
                            return .stopTurnCleanly
                        }
                        turnDialogChanged = true
                    }
                    currentObservation = whole
                    // Another reading numbers its elements anew. A key goes to whatever has the focus.
                    guard let again = Self.elementReferences(in: step.action).isEmpty ? step : there.flatMap({ Self.step(step, on: $0, generation: whole.generation) }) else {
                        return .failure(reason: "changed under the question", userMessage: SpokenMessages.targetChanged(), targetChanged: true)
                    }
                    if isTheSame { (lastApproved, approvedItemStep) = ((step.id, asked.summary), (step.id, evaluation)) }
                    return await runSingleStep(
                        again, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                        screenTextInPrompt: screenTextInPrompt, reobserveAfter: reobserveAfter, picture: picture, afterwards: afterwards, next: next,
                        asking: isTheSame ? given : nil, mayDecideAgain: mayDecideAgain)
                }
                if let dialog { return await answerTheDialog(dialog, &executedSteps) }
                (lastApproved, lastYes) = ((step.id, asked.summary), evaluation)
                if let itemStep, itemStep.id == step.id, itemStep.flow.stage != .writing {
                    guard let again = await onTheItemAskedAbout(step, generation: generation) else {
                        return canContinueGeneration(generation) ? .stopTurnCleanly : .stopTurnInterrupted
                    }
                    approvedItemStep = (step.id, evaluation)
                    return await runSingleStep(
                        again, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                        screenTextInPrompt: screenTextInPrompt, reobserveAfter: reobserveAfter, picture: picture, afterwards: afterwards, next: next, asking: given)
                }
                if let deleted {
                    guard let again = await onWhatItDeletes(step, deleted, generation: generation) else {
                        return canContinueGeneration(generation) ? .stopTurnCleanly : .stopTurnInterrupted
                    }
                    (approvedItemStep, approvedCount) = ((step.id, evaluation), (step.id, deleted.proof.count, deleted.proof.firstText))
                    return await runSingleStep(
                        again, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                        screenTextInPrompt: screenTextInPrompt, reobserveAfter: reobserveAfter, picture: picture, afterwards: afterwards, next: next,
                        asking: given, mayDecideAgain: mayDecideAgain)
                }
            case .declined:
                let skipped: ActionOutcome = .skipped(reason: "confirmation declined")
                await dependencies.journal.record(
                    step: step,
                    outcome: skipped,
                    duration: .zero,
                    effectApplied: false
                )
                await dependencies.eventBus.publish(.stepFinished(step, skipped))
                await selectWhatWasSelected()
                await presentNotice(Self.declinedMessage, generation: generation)
                return .stopTurnCleanly
            case .expired:
                let skipped: ActionOutcome = .skipped(reason: "confirmation expired")
                await dependencies.journal.record(
                    step: step,
                    outcome: skipped,
                    duration: .zero,
                    effectApplied: false
                )
                await dependencies.eventBus.publish(.stepFinished(step, skipped))
                await selectWhatWasSelected()
                await presentFailure(appText("A confirmação expirou, cancelei a ação.", "The confirmation timed out, so I canceled the action."), generation: generation)
                return .stopTurnCleanly
            case .cancelled:
                return .stopTurnInterrupted
            }

        case let .block(reason):
            return await refuseForSafety(step, reason: reason, generation: generation)
        }
        return await carryOut(
            step, on: resolvedElement, scroll: scroll, metadata: resolvedMetadata,
            approvedTarget: approvedTarget, approvedDropTarget: approvedDropTarget, gateContext: gateContext, deleted: deleted,
            turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
            screenTextInPrompt: screenTextInPrompt, reobserveAfter: reobserveAfter, picture: picture, afterwards: afterwards, next: next,
            asking: question, mayDecideAgain: mayDecideAgain)
    }

    /// The fifth part of `runSingleStep`: the step runs, and what it did is written down.
    private func carryOut(
        _ step: ActionStep,
        on resolvedElement: ScreenElement?,
        scroll: ScrollChoice?,
        metadata resolvedMetadata: ObservationMetadata?,
        approvedTarget: ScreenElement?,
        approvedDropTarget: ScreenElement?,
        gateContext: StepGateContext,
        deleted: ItemsToDelete?,
        turnDeadline: ContinuousClock.Instant,
        executedSteps: inout Int,
        generation: UInt64,
        screenTextInPrompt: Bool,
        reobserveAfter: Bool,
        picture: Bool,
        afterwards: AfterStep,
        next: NextRoundAhead?,
        asking question: String?,
        mayDecideAgain: Bool
    ) async -> StepFlowResult {
        let mayBreakTheLine = await mayBreakTheLine(before: step, in: resolvedElement)

        guard !Task.isCancelled, activeTurnGeneration == generation else {
            return .stopTurnInterrupted
        }

        // 3. Serial execution in .acting state.
        let detail: String?
        if case .openApplication = step.action,
           let displayName = gateContext.resolvedApplicationDisplayName,
           !displayName.isEmpty {
            let isForAnItem = step.rationale == ActionStep.itemPlaceRationale
            detail = isForAnItem ? SpokenMessages.openingForItem(displayName) : ActionJournal.sanitizedActionLine(for: .openApplication(name: displayName))
        } else {
            detail = ActionJournal.sanitizedActionLine(for: step.action)
        }
        // Typing does not wait for what is drawn, which protects nothing: the field is checked again before every key.
        let drawsBehind = if case .typeText = step.action { true } else { false }
        if let detail, step.rationale == ActionStep.itemPlaceRationale {
            // Nobody asked for this application by name: the pill tells which one, over whatever it said.
            await showActing(detail: detail, expectedGeneration: generation)
        }
        await transition(to: .acting, detail: detail, expectedGeneration: generation, drawsBehind: drawsBehind)

        if let frame = scroll?.visible ?? resolvedElement?.frame {
            let (overlay, style) = (dependencies.overlay, configuration.highlightStyle)
            if drawsBehind {
                drawBehind { await overlay.highlight(frame, style: style) }
            } else {
                await overlay.highlight(frame, style: style)
            }
        } else if let point = Self.directPoint(for: step.action), !dependencies.executor.drawsPointer {
            await dependencies.overlay.showPointerIntent(at: point)
        }

        // What a change after the last click is told by.
        var watch: ScreenWatch?
        if reobserveAfter, case .untilChange = afterwards {
            watch = await dependencies.observer.watchBeforeAction(on: resolvedElement?.id)
        }

        // What the model selects is only on the way to something that may be asked about.
        if turnSelectionBefore == nil, step.origin == .planner, ExistingTextProtection.Cursor(after: step.action) == .selecting,
           let field = approvedTarget, FieldFinder.isTextField(field), let before = await dependencies.executor.text(in: field) {
            turnSelectionBefore = (field, before)
        }

        // The overlay highlight can yield the actor; recheck cancellation immediately before
        // crossing into the executor, then once more after timing emission.
        guard !Task.isCancelled, activeTurnGeneration == generation else {
            return .stopTurnInterrupted
        }
        isExecutingStep = true
        await emitTiming(stage: .actionStarted, detail: detail)
        guard !Task.isCancelled, activeTurnGeneration == generation else {
            isExecutingStep = false
            return .stopTurnInterrupted
        }
        if let confirm = dependencies.confirmPresent, !(await confirm()) {
            isExecutingStep = false
            diagnose("step stopped: session is not present")
            return .stopTurnInterrupted
        }
        if reobserveAfter, !SettleListening.mayOpenSomething(step.action, target: resolvedElement) {
            await dependencies.observer.listenBeforeAction()
        }
        // Hand over the very element the gate evaluated; the executor acts on it or refuses.
        var marked = ExistingTextProtection.marked(step, request: currentRequestText, mayBeNobody: currentSpeaker == .loudspeaker, mayBeForAnother: currentSpeaker == .overheard)
        marked.mayBreakTheLine = mayBreakTheLine
        marked.deletedItem = deleted?.proof
        await keepWhatIsThere(before: step, in: resolvedElement)
        let target = scroll != nil && observationIsUnanswered ? nil : approvedTarget
        var executionResult = if reobserveAfter, afterwards.endsTheRequest, AfterStep.isClick(step.action) {
            await dependencies.executor.executeLastStep(
                marked, approvedTarget: target, approvedDropTarget: approvedDropTarget,
                approvedApplication: gateContext.focusedApp, openURLWith: urlApplication(for: step),
                scrollPoint: scroll?.point
            )
        } else {
            await dependencies.executor.executeStep(
                marked, approvedTarget: target, approvedDropTarget: approvedDropTarget,
                approvedApplication: gateContext.focusedApp, openURLWith: urlApplication(for: step),
                scrollPoint: scroll?.point
            )
        }
        isExecutingStep = false
        if !executionResult.hiddenBehind.isEmpty, case .click(.element, _, _) = step.action, let hidden = approvedTarget {
            if let clicked = await clickFromUnder(
                executionResult.hiddenBehind, step: step, target: hidden, application: gateContext.focusedApp,
                turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation) {
                executionResult = clicked
                // The page was scrolled since: that is no sign that the click did something.
                watch = nil
            }
            guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
        }
        await emitTiming(stage: .actionFinished, detail: Self.outcomeDetail(for: executionResult.outcome))

        // 4. Record in journal regardless of outcome.
        await dependencies.journal.record(executionResult)
        if continuousRunGeneration == generation, executionResult.outcome == .success {
            continuousGlide?.wheel = executionResult.wheelPoint.flatMap { point in
                gateContext.focusedApp.map { ContinuousGlide.Wheel(point: point, app: $0) }
            }
        }
        lastStepSentNothing = executionResult.outcome != .success && !executionResult.effectApplied
        let observationBefore = currentObservation
        turnScenes[step.id] = scene(of: step.action, element: resolvedElement, on: observationBefore)
        lastStepChangedScreen = true
        lastStepWrittenField = executionResult.writtenField
        executedSteps += 1
        noteTurnLocalProgress(step: step, result: executionResult, frontApplication: gateContext.focusedApp)
        if executionResult.outcome == .success {
            noteFollowUp(of: step)
            if case let .click(target, _, _) = step.action {
                if case let .point(point) = target { lastClickPoint = point } else {
                    lastClickPoint = approvedTarget?.frame?.center
                }
            }
            noteTexts(of: step, into: resolvedElement)
            typedIntoHiddenFields.record(step.action, into: resolvedElement, metadata: resolvedMetadata)
            turnCursor = .init(after: step.action) ?? turnCursor
            if case let .press(combo) = step.action, combo.modifiers == [.command], ["c", "x"].contains(combo.key) {
                turnCopiedIn = combo.key == "c" ? gateContext.focusedApp : nil
            }
            keepTyped(marked, into: resolvedElement, result: executionResult, frontApplication: gateContext.focusedApp)
            if step.rationale != ActionStep.directWriteRationale { await keepWhatIsLeft(after: step.action) }
            if DeletingKeyGuard.choosesItem(step.action), let approvedTarget { turnSubject = approvedTarget }
            switch step.action {
            case let .typeText(text, _), let .setValue(_, text):
                turnFilledField = resolvedElement.flatMap { ExistingTextProtection.isMultiline($0) ? nil : $0 }
                if step.origin == .planner, let request = currentRequestText, takesTheWordsOfAnItem(resolvedElement, asked: request) { turnTypedByTheModel += text + "\n" }
            case .click, .performElementAction, .press, .openApplication, .openURL, .activate: turnFilledField = nil
            default: break
            }
        }
        if case .wait = step.action {} else {
            let selects = executionResult.outcome == .success && DeletingKeyGuard.selectsText(step.action)
            turnSelectedField = selects ? observationBefore.flatMap(DeletingKeyGuard.textField) : nil
        }

        // A stop that waits for a change of text waits until here, where it is known how that ended, and never for the voice further on.
        (dependencies.executor as? any ChangingText)?.resultWasRead()
        if Task.isCancelled || activeTurnGeneration != generation {
            if Self.changesAText(step.action) { dependencies.recentRequest.conversation.forgetChanges() }
            turnStoppedHalfway = executionResult.stoppedHalfway
            return .stopTurnInterrupted
        }

        if let interruptSource = executionResult.interruptSource {
            await triggerPostExecutionInterrupt(source: interruptSource, isHalfway: executionResult.stoppedHalfway, generation: generation)
            return .stopTurnInterrupted
        }

        if executionResult.outcome == .cancelled {
            return .stopTurnInterrupted
        }

        // Another item is there, or is the one chosen. Its own action goes after it, once; a menu or a key would take the other one.
        if let deleted, executionResult.targetChanged, !executionResult.effectApplied {
            guard deleted.isOwn, itemLookedFor != step.id else {
                await presentAnotherItem(generation: generation)
                return canContinueGeneration(generation) ? .stopTurnCleanly : .stopTurnInterrupted
            }
            itemLookedFor = step.id
            guard let again = await onWhatItDeletes(step, deleted, generation: generation) else {
                return canContinueGeneration(generation) ? .stopTurnCleanly : .stopTurnInterrupted
            }
            if lastApproved?.step == step.id { approvedItemStep = (step.id, lastYes) }
            return await runSingleStep(
                again, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                screenTextInPrompt: screenTextInPrompt, reobserveAfter: reobserveAfter, picture: picture, afterwards: afterwards, next: next,
                asking: question, mayDecideAgain: mayDecideAgain)
        }

        // Half of a change is there: nothing else of the request may go on over it.
        if executionResult.stoppedHalfway {
            await showStoppedHalfway()
            await speakReply(SpokenMessages.stoppedHalfway(isSpoken: true), generation: generation)
            return .stopTurnCleanly
        }

        return await readAfter(
            step, on: resolvedElement, result: executionResult, watch: watch, observationBefore: observationBefore,
            generation: generation, reobserveAfter: reobserveAfter, picture: picture, afterwards: afterwards, next: next)
    }

    /// The last part of `runSingleStep`: the screen is read again, and the step ends as its result says.
    private func readAfter(
        _ step: ActionStep,
        on resolvedElement: ScreenElement?,
        result executionResult: ActionExecutionResult,
        watch: ScreenWatch?,
        observationBefore: ObservationUpdate?,
        generation: UInt64,
        reobserveAfter: Bool,
        picture: Bool,
        afterwards: AfterStep,
        next: NextRoundAhead?
    ) async -> StepFlowResult {
        // 5. Re-observe screen after action. Pieces of one direct write skip it: the focused field is the
        // same, the executor checks it again before every key, and the writer observes once at the end.
        guard reobserveAfter else {
            if case let .failed(reason) = executionResult.outcome {
                return .failure(reason: reason, userMessage: reason.contains(ExistingTextProtection.unseenTextReason) ? SpokenMessages.textChangedMeanwhile()
                    : appText("Não consegui concluir essa ação.", "I couldn't complete that action."))
            }
            return .continueTurn
        }
        // An application the request started is still making its windows: only one that was running may end the wait.
        var brought: AppRef?
        if executionResult.outcome == .success {
            switch afterwards {
            case .reobserve, .untilChange:
                break
            case .readOnceReady:
                if case let .activate(app) = step.action { brought = app }
                if executionResult.openedApplicationWasRunning == true { brought = executionResult.openedApplication }
            case .goOn:
                return .continueTurn
            case let .awaitReady(next):
                if let flow = await awaitReady(for: next, after: step.action, result: executionResult,
                                               generation: generation) {
                    return flow
                }
            case .goOnInField:
                if let field = executionResult.writtenField, let typedOn = currentObservation {
                    currentObservation = typedOn.typed(into: field, insteadOf: resolvedElement?.id)
                    observationIsPartial = true
                    observationIsAfterTyping = step.action
                    return .continueTurn
                }
            case .verifyBehind where executionResult.writtenField != nil && observationIsControls:
                // The text read back is the proof. The next request reads the screen for itself.
                endVerification()
                currentObservation = nil
                return .continueTurn
            case .verifyBehind:
                verifyBehind(step.action, generation: generation)
                return .continueTurn
            }
        }
        if executionResult.wasRefusedUntouched, turnIsAboutPlayer, step.origin == .fastPath,
           case let .failed(reason) = executionResult.outcome, ActionExecutor.isCovered(reason) {
            // The screen is as it was, and what comes next reads what it needs: a model, all of it with its picture.
            observationLacksPicture = true
            observationIsOutdated = true
            return .failure(reason: reason, userMessage: SpokenMessages.targetChanged(), targetChanged: true)
        }
        do {
            let updated: ObservationUpdate
            if let watch, executionResult.outcome == .success {
                guard let read = try await changeOrReading(
                    after: step.action, since: watch, picture: picture, generation: generation
                ) else { return .continueTurn }
                updated = read
            } else {
                // Refused before it acted: nothing is on its way, so the screen is read at once.
                updated = try await reobserveForLoop(
                    after: executionResult.wasRefusedUntouched ? .wait(milliseconds: 0) : step.action,
                    asking: executionResult.outcome == .success ? next?.opening(executionResult.openedApplication) : nil, picture: picture,
                    bringing: brought
                )
            }
            currentObservation = updated
            observationLacksPicture = !picture
            if executionResult.outcome == .success {
                lastStepChangedScreen = ContinuousScreenChange.changed(before: observationBefore, after: updated)
                let role = turnScenes[step.id]?.targetRole
                turnScenes[step.id]?.effect = Self.effect(of: step.action, on: role, changedScreen: lastStepChangedScreen)
            }
            await emitTiming(stage: .snapshotUpdated, detail: "reobserve")
        } catch is CancellationError {
            return .stopTurnInterrupted
        } catch {
            // After a failed re-observation the provenance of every element reference is
            // uncertain. Drop the stale observation and fail the batch; the planner route gets
            // exactly one failure-described replan instead of executing blind references.
            // Guarded (L-R7-2 audit): never clear a newer turn's observation.
            if activeTurnGeneration == generation {
                currentObservation = nil
            }
            await emitTiming(stage: .snapshotUpdated, detail: "reobserve-error")
            if let reason = error as? ScreenOutOfReach { return await stopOutOfReach(reason, generation: generation) }
            return .failure(
                reason: "Reobservation failed: \(String(describing: error))",
                userMessage: appText("Não consegui observar a tela depois dessa ação.", "I couldn't read the screen after that action.")
            )
        }

        if case let .failed(reason) = executionResult.outcome {
            guard executionResult.targetChanged else {
                var message = appText("Não consegui concluir essa ação.", "I couldn't complete that action.")
                if case let .openApplication(name) = step.action,
                   let specific = ApplicationOpenFailure.userMessage(appName: name, reason: reason) {
                    message = specific
                } else if ActionExecutor.isTextNotKept(reason) {
                    // N3: written, and gone right after; said simply, never "Pronto".
                    message = SpokenMessages.textNotKept()
                } else if reason.contains(ExistingTextProtection.unseenTextReason) {
                    message = SpokenMessages.textChangedMeanwhile()
                } else if let half = ActionExecutor.windowNotPlaced(reason) {
                    message = SpokenMessages.windowNotPlaced(half)
                }
                return .failure(reason: reason, userMessage: message)
            }
            return .failure(
                reason: reason,
                userMessage: SpokenMessages.targetChanged(),
                targetChanged: true
            )
        }

        return .continueTurn
    }

    /// Where a deleting key may land when this turn acted on no item. The selection is asked about once more: it may be gone since
    /// the screen was read. An application that does not say leaves the turn's own keys as the proof.
    private func landingAsked(of combo: KeyCombo, isFirst: Bool) async -> DeletingKeyGuard.Landing? {
        guard let landing = currentObservation.flatMap({
            DeletingKeyGuard.landing(of: combo, asked: currentRequestText, selectedIn: turnSelectedField, isFirst: isFirst, on: $0)
        }), await dependencies.executor.isSelected(landing.item) != false else { return nil }
        return landing
    }

    /// A target that other windows hide whole and that takes only a real click: the page is scrolled until it comes out
    /// from under them, and it is clicked once, by the same check of the element and of the point. Nil: it cannot be moved
    /// out, and the refusal stands.
    private func clickFromUnder(
        _ windows: [Rect], step: ActionStep, target: ScreenElement, application: AppRef?,
        turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async -> ActionExecutionResult? {
        guard let snapshot = currentObservation?.snapshot, let frame = target.frame,
              let area = ScrollAreaChooser.choose(
                  in: snapshot, surroundings: await dependencies.executor.pointerSurroundings(), lastClick: lastClickPoint,
                  keeping: nil),
              area.visible.contains(frame.center),
              let way = FreePart.shift(of: frame, under: windows, within: area.visible) else { return nil }
        let action = Action.scroll(target: .focused, dx: 0, dy: way.rounded())
        guard (try? action.validate()) != nil, case .continueTurn = await runSingleStep(
            ActionStep(id: UUID(), action: action, origin: .fastPath,
                       provenance: TurnRouterEngine.provenance(
                           for: action, snapshot: snapshot, snapshotGeneration: currentObservation?.generation)),
            turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation, reobserveAfter: false)
        else { return nil }
        diagnose("target under another window; page scrolled")
        guard (try? await timeSource.sleep(timeSource.now().advanced(by: Self.pageScrollPause))) != nil,
              activeTurnGeneration == generation else { return nil }
        if let confirm = dependencies.confirmPresent, !(await confirm()) {
            diagnose("re-click stopped: session is not present")
            return nil
        }
        // Where it has to be now: the executor reads the element again and refuses it anywhere else.
        var moved = target
        moved.frame = Rect(x: frame.minX, y: frame.minY + way.rounded(), width: frame.size.width, height: frame.size.height)
        isExecutingStep = true
        defer { isExecutingStep = false }
        return await dependencies.executor.executeStep(
            ExistingTextProtection.marked(
                step, request: currentRequestText, mayBeNobody: currentSpeaker == .loudspeaker, mayBeForAnother: currentSpeaker == .overheard), approvedTarget: moved,
            approvedDropTarget: nil, approvedApplication: application, openURLWith: nil, scrollPoint: nil)
    }

    /// What a page takes to come to rest after the wheel.
    private static let pageScrollPause: Duration = .milliseconds(250)

    /// What the words of a later turn may go on from: a scroll ("mais"), a change of tab ("próxima"), or this turn's
    /// request when it is one to repeat ("de novo"). Once something else is done, nothing is.
    private func noteFollowUp(of step: ActionStep) {
        let line = try? step.action.line(on: system)
        let done: String?
        switch step.action {
        case .scroll: done = line
        // Waiting, and moving the pointer to bring a player's controls back, do nothing that was asked for.
        case .wait where step.rationale != TabCommands.switchRationale: return
        case .moveMouse: return
        default:
            done = if let line, TabCommands.isSwitchLine(line) { line } else if step.rationale == TabCommands.switchRationale {
                TabCommands.switchedLine
            } else { turnFollowUpLine }
        }
        var seek: RecentRequest.Seek?
        if case .click = step.action, step.origin == .fastPath, let turnIntent {
            seek = ScreenIntentResolver.seek(for: turnIntent, on: currentObservation?.snapshot, from: turnMediaPosition)
        }
        dependencies.recentRequest.note(done, seek: seek, isMedia: turnIsMedia, at: timeSource.now())
    }

    private func noteWhatIsAsked(_ request: Transcript?) {
        turnMediaPosition = nil
        let decision = request.map { FastPathEngine().evaluate(transcript: $0, sessionOpen: true, snapshot: nil, lastActionLine: nil) }
        turnIntent = decision?.intent
        turnIsMedia = switch decision?.intent {
        case .fullScreen, .captions, .media, .skip, .seek, .seekTo: true
        case .some: false
        case nil: request.map { PlaybackRequest.asks($0.text, opened: []) } ?? false
        }
        turnFollowUpLine = decision.flatMap { FollowUpRequest.line(of: $0, saying: request?.text ?? "") }
    }

    /// Where the media is, for a time forward or back asked for right after another: the bar may not have moved yet.
    private func mediaPosition(on snapshot: AccessibilitySnapshot?) async -> Int? {
        guard case .skip? = turnIntent, dependencies.recentRequest.hasSeek(now: timeSource.now()),
              let reading = ScreenIntentResolver.mediaPosition(in: snapshot) else { return nil }
        let playing = await dependencies.mediaPlayback?.isAudioPlaying()
        return dependencies.recentRequest.mediaPosition(reading: reading, playing: playing, now: timeSource.now())
    }

    // MARK: - Continuous loop

    /// A request done in less than this never opens the microphone: nobody could stop it, and opening and closing one
    /// would only make it slower.
    static let requestStopDelay: Duration = .milliseconds(250)

    /// A request made without holding the shortcut (by name, or in the microphone left open) leaves the hands
    /// elsewhere: while it runs, the stop-only microphone of the scroll listens for "pare". It opens beside the turn,
    /// which never waits for it, and closes with it. A session that reads its own microphone already hears the word, and
    /// so does an open conversation, whose microphone this would close; a continuous scroll opens its own.
    private func listenForStop(during transcript: Transcript, generation: UInt64) {
        guard transcript.origin == .wakePhrase || transcript.origin == .openMicrophone, voiceMonitorTask == nil,
              transcript.conversation == nil, !ScreenIntent.isContinuousScroll(transcript.text),
              canContinueGeneration(generation) else { return }
        listen(during: .request, of: transcript, generation: generation)
    }

    /// A request made with the shortcut held keeps no microphone open: one opens when it asks something, only for the
    /// answer, and closes with the question. Not while another one hears the person, and never for a typed request.
    private func listenForAnswer() {
        guard let (transcript, generation) = turnRequest, transcript.origin == .shortcut, transcript.conversation == nil,
              pendingConfirmation?.continuation != nil, requestStop == nil, !isAnsweringHeld, !isPanelListening, voiceMonitorTask == nil,
              canContinueGeneration(generation) else { return }
        listen(during: .question, of: transcript, generation: generation)
    }

    private func listen(during activity: StopListeningActivity, of transcript: Transcript, generation: UInt64) {
        guard let listener = dependencies.stopListener else { return }
        let opening = timeSource.now().advanced(by: Self.requestStopDelay)
        let task = Task { [weak self, timeSource, voice = dependencies.voice, closing = answerMicrophoneClosing] in
            if activity == .request {
                guard (try? await timeSource.sleep(opening)) != nil, !Task.isCancelled else { return }
                await voice.stopListening()
            }
            await closing?.value
            guard !Task.isCancelled else { return }
            let commands = await listener.open(locale: transcript.locale, during: activity)
            guard !Task.isCancelled else {
                await listener.close()
                return
            }
            await self?.answerMicrophoneOpened()
            for await command in commands {
                if case let .answer(answer) = command { await self?.answerPendingConfirmation(answer, of: generation) }
                guard command == .stop, let self, await self.obeysStop(of: generation) else { continue }
                // A task of its own: interrupting ends this one.
                Task { await self.interrupt(source: .voice) }
                return
            }
            if !Task.isCancelled { await self?.answerMicrophoneLost() }
        }
        requestStop = (generation, transcript, activity, task)
    }

    private func answerMicrophoneOpened() async {
        guard let id = pendingConfirmation?.id else { return }
        await inviteSpokenAnswer(to: id)
    }

    /// Nobody hears the answer any more: the question stops asking for it.
    private func answerMicrophoneLost() async {
        guard let id = pendingConfirmation?.id else { return }
        await dependencies.overlay.inviteSpokenAnswer(nil, to: id)
        if turnRequest?.transcript.origin != .typed { await inviteTheShortcut(to: id) }
    }

    /// What voice may not approve still waits for the button, and an answer to nothing is nothing.
    private func answerPendingConfirmation(_ answer: SpokenAnswer, of generation: UInt64) async {
        guard activeTurnGeneration == generation, let pending = pendingConfirmation else { return }
        guard !isOwnVoice(answer.words, began: answer.began, over: pending) else {
            return diagnose("confirmation answer ignored reason=ownVoice")
        }
        switch ConfirmationMatcher.classify(answer.words, to: pending.act, evaluation: pending.evaluation, voiceAllowed: pending.voiceAllowed,
                                            expectedTerms: pending.expectedTerms) {
        case .approve:
            guard answer.began >= pending.since else {
                return await sayHowToAnswer(pending.id, reason: "saidBeforeTheQuestion")
            }
            let quiet = await pending.quiet?.wasQuiet(since: answer.began) ?? false
            guard activeTurnGeneration == generation, pendingConfirmation?.id == pending.id else { return }
            let measured = quiet ? .silence : await measure(answer.words, answer.wordTimes)
            // Answered, or gone, while the words were being compared.
            guard activeTurnGeneration == generation, pendingConfirmation?.id == pending.id else { return }
            if let missing = missing(answer.isByName ? .wakePhrase : .openMicrophone, answer.words, measured: measured, pending) {
                return await sayHowToAnswer(pending.id, reason: missing.rawValue)
            }
            resolvePendingConfirmation(.approved)
        case .reject:
            // A "não" with no name, said before there was a question, was to somebody else.
            guard answer.isByName || answer.began >= pending.since else {
                return diagnose("confirmation answer ignored reason=saidBeforeTheQuestion")
            }
            if !StopPhrases.stopsTheAssistant(answer.words), await measure(answer.words, answer.wordTimes) == .loudspeaker {
                return diagnose("confirmation answer ignored reason=loudspeaker")
            }
            guard activeTurnGeneration == generation, pendingConfirmation?.id == pending.id else { return }
            resolvePendingConfirmation(.declined)
        case .nonAuthorizingAffirmative: await sayHowToAnswer(pending.id, reason: "notByVoice")
        case .bargeIn:
            guard answer.isByName, pending.act?.isCorrected(by: answer.words) == true else { return diagnose("confirmation answer ignored reason=noAnswer") }
            let measured = await measure(answer.words, answer.wordTimes)
            guard activeTurnGeneration == generation, pendingConfirmation?.id == pending.id else { return }
            // "Versailles, não, o da Débora": the question about hers is asked as after the same words with the shortcut held.
            var said = Transcript(
                id: UUID(), text: answer.words, isFinal: true, locale: turnRequest?.transcript.locale ?? configuration.defaultLocale,
                startedAt: Date(), updatedAt: Date(), providerID: "stop-listening", origin: .wakePhrase, wordTimes: answer.wordTimes)
            said.measured = measured
            guard another(said, than: pending.act) != nil else { return resolvePendingConfirmation(.declined) }
            await processIncomingTranscript(said, awaitCompletion: false)
        }
    }

    private func obeysStop(of generation: UInt64) -> Bool {
        guard activeTurnGeneration == generation, activeTurnTask != nil else { return false }
        // The assistant's own voice, heard back.
        guard let speakingNow else { return true }
        return RequestStopSpotter.reading(of: speakingNow, isFinal: true) == .nothing
    }

    /// Closes what `listenForStop` opened, and returns when nothing of it is left open. Nil: of any turn.
    /// `next`: who listens right after, for whom the microphone may go on.
    private func endListeningForStop(of generation: UInt64? = nil, leavingItFor next: MicrophoneHandover? = nil) async {
        await answerMicrophoneClosing?.value
        guard let open = requestStop, generation == nil || open.generation == generation else { return }
        requestStop = nil
        open.task.cancel()
        if let next {
            await dependencies.stopListener?.close(leavingItFor: next)
        } else {
            await dependencies.stopListener?.close()
        }
        await open.task.value
    }

    /// The question is over: the microphone opened only for its answer closes, beside the step it approved.
    private func endListeningForAnswer() {
        guard let open = requestStop, open.activity == .question else { return }
        requestStop = nil
        open.task.cancel()
        answerMicrophoneClosing = Task { [listener = dependencies.stopListener] in
            await listener?.close()
            await open.task.value
        }
    }

    /// Runs one step again and again until the person stops it (`ContinuousActionRunner`). Each step goes
    /// through `runSingleStep`: the same gate, executor, journal and re-observation as any other step.
    ///
    /// The request microphone is closed for the loop and the stop-only one opens in its place; it closes when
    /// the loop ends, however it ends. The pill shows "Rolando… diga pare" the whole time, or how to stop with the
    /// keyboard when that microphone could not open.
    private func runContinuously(
        _ request: ContinuousActionRequest,
        transcript: Transcript,
        turnID: UUID,
        turnDeadline: ContinuousClock.Instant,
        generation: UInt64
    ) async {
        guard canContinueGeneration(generation) else { return }
        // The loop's own listening, which also hears directions, takes the place of the request's.
        await endListeningForStop(of: generation)
        await dependencies.voice.stopListening()
        var commands = AsyncStream<ContinuousVoiceCommand> { $0.finish() }
        var listening = false
        if let listener = dependencies.stopListener {
            commands = await listener.open(locale: transcript.locale)
            listening = await listener.isListening
        }
        let detail = listening ? SpokenMessages.continuousScrolling() : SpokenMessages.continuousScrollingUnheard()
        // Closed before the loop could start: nothing is left open.
        guard canContinueGeneration(generation) else {
            await dependencies.stopListener?.close()
            return
        }
        continuousRun = ContinuousRunStatus(action: request.action, detail: detail, listeningForStop: listening)
        continuousRunGeneration = generation
        continuousScrollAnchor = nil
        continuousGlide = dependencies.executor.glidesScrolls ? ContinuousGlide(startedAt: timeSource.now()) : nil
        await showActing(detail: detail, expectedGeneration: generation)
        diagnose("continuous started action=\(LoopDiagnostics.verb(of: request.action)) stopListening=\(listening)")

        let runner = ContinuousActionRunner(clock: timeSource)
        let reason = await runner.run(request, step: { [weak self] action in
            await self?.runContinuousStep(action, turnDeadline: turnDeadline, generation: generation) ?? .stopped
        }, commands: commands, listening: listening, turned: { [weak self] up in
            Task { await self?.noteContinuousTurn(up: up, generation: generation) }
        })

        let stepsRun = continuousRun?.stepsRun ?? 0
        let lastAction = continuousRun?.action ?? request.action
        // A newer loop may already own the microphone and the status (a request said right after an
        // interruption): only this loop's own are closed and cleared.
        if continuousRunGeneration == generation {
            continuousGlide?.reading?.cancel()
            // "mais" after it scrolls by a whole step, not by a turn of the glide.
            if continuousGlide != nil, stepsRun > 0 {
                noteFollowUp(of: ActionStep(id: UUID(), action: lastAction, origin: .fastPath))
            }
            continuousGlide = nil
            await dependencies.stopListener?.close(leavingItFor: .nextRequest)
            if continuousRunGeneration == generation {
                continuousRun = nil
                continuousRunGeneration = nil
            }
        }
        diagnose("continuous stopped reason=\(reason.rawValue) steps=\(stepsRun)")

        switch reason {
        case .interrupted:
            // Whoever cancelled the turn (Esc, mouse, keyboard, a new request) already says so.
            launchDetachedTeardownIfActive(generation: generation)
        case .stepFailed:
            // `runSingleStep` already said why on the pill when it had something to say.
            guard canContinueGeneration(generation) else { return }
            launchDetachedTeardownIfActive(generation: generation)
            await emitTiming(stage: .turnFinished, turnID: turnID, detail: "continuous-\(reason.rawValue)")
            if state == .acting { await transition(to: .idle, detail: nil, expectedGeneration: generation) }
        case .listeningLost:
            launchDetachedTeardownIfActive(generation: generation)
            await presentFailure(SpokenMessages.continuousListeningLost(), generation: generation)
            guard canContinueGeneration(generation) else { return }
            await emitTiming(stage: .turnFinished, turnID: turnID, detail: "continuous-\(reason.rawValue)")
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
        case .stopPhrase, .endOfContent, .timeLimit:
            guard canContinueGeneration(generation) else { return }
            if reason == .endOfContent, case let .scroll(_, _, dy) = lastAction {
                await presentNotice(SpokenMessages.continuousScrollEnded(up: dy > 0), generation: generation, state: .acting)
                guard canContinueGeneration(generation) else { return }
            }
            launchDetachedTeardownIfActive(generation: generation)
            await emitTiming(stage: .turnFinished, turnID: turnID, detail: "continuous-\(reason.rawValue)")
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
        }
    }

    /// A direction heard by the stop-only microphone turned the loop's scroll ("agora role para cima").
    private func noteContinuousTurn(up: Bool, generation: UInt64) {
        guard continuousRunGeneration == generation, var run = continuousRun,
              case let .scroll(target, dx, dy) = run.action else { return }
        run.action = .scroll(target: target, dx: dx, dy: up ? abs(dy) : -abs(dy))
        continuousRun = run
        diagnose("continuous turned direction=\(up ? "up" : "down")")
    }

    /// One step of the loop (the request's own, or the same scroll turned round), and whether it changed the screen.
    private func runContinuousStep(
        _ action: Action,
        turnDeadline: ContinuousClock.Instant,
        generation: UInt64
    ) async -> ContinuousStepOutcome {
        guard canContinueGeneration(generation) else { return .stopped }
        if continuousGlide != nil, case let .scroll(target, _, dy) = action {
            return await glide(target: target, up: dy > 0, turnDeadline: turnDeadline, generation: generation)
        }
        let before = currentObservation
        let step = continuousStep(action)
        // The loop has its own limits (time, stop phrase, end of page): its steps never use up the turn's.
        var stepsOfThisCall = 0
        let result = await runSingleStep(
            step, turnDeadline: turnDeadline, executedSteps: &stepsOfThisCall, generation: generation
        )
        switch result {
        case .continueTurn:
            continuousRun?.stepsRun += 1
            return .done(screenChanged: ContinuousScreenChange.changed(before: before, after: currentObservation))
        case let .failure(reason, userMessage, _, _):
            _ = reason
            diagnose("continuous step failed")
            await presentFailure(userMessage, generation: generation)
            return .stopped
        case .stopTurnCleanly, .stopTurnInterrupted, .stopTurnLimitReached:
            return .stopped
        }
    }

    private func continuousStep(_ action: Action) -> ActionStep {
        ActionStep(
            id: UUID(), action: action, origin: .fastPath,
            provenance: currentObservation.map {
                StepProvenance(referencedElementIDs: [], textFromScreen: false, snapshotGeneration: $0.generation ?? 0)
            }
        )
    }

    /// One small turn of the wheel of a glide. The first goes through `runSingleStep`, as any step: gate, executor and
    /// journal. The next ones only turn the wheel at the point that one was approved for, while a short reading behind
    /// them, once a second, finds everything still as approved (`readDuringGlide`). Whatever does not is judged by a
    /// whole step again, which refuses, asks or goes around as always. Nothing here waits for the screen to settle.
    private func glide(
        target: ActionTarget, up: Bool, turnDeadline: ContinuousClock.Instant, generation: UInt64
    ) async -> ContinuousStepOutcome {
        guard var glide = continuousGlide else { return .stopped }
        if glide.readingFailed {
            diagnose("continuous step failed")
            await presentFailure(
                appText("Não consegui observar a tela depois dessa ação.", "I couldn't read the screen after that action."),
                generation: generation)
            return .stopped
        }
        let now = timeSource.now()
        let changed = glide.changed
        glide.changed = nil
        if glide.reading == nil, glide.readAt.duration(to: now) >= ContinuousActionRequest.glideReadingInterval {
            glide.reading = Task { [weak self] in await self?.readDuringGlide(up: up, generation: generation) }
        }
        // Nobody knows what is there now: the wheel waits, and goes on from here.
        if glide.approvedAt.duration(to: now) >= ContinuousActionRequest.glideReadingLimit {
            glide.lastTurnAt = now
            continuousGlide = glide
            return .gliding(screenChanged: changed)
        }
        let distance = glide.distance(at: now)
        glide.turns += 1
        let checksWindow = glide.turns % ContinuousActionRequest.glideTurnsPerWindowCheck == 0
        continuousGlide = glide
        guard distance > 0 else { return .gliding(screenChanged: changed) }
        let dy = up ? distance : -distance
        if let wheel = glide.wheel,
           await dependencies.executor.glide(dx: 0, dy: dy, at: wheel.point, in: wheel.app, checksWindow: checksWindow) {
            guard canContinueGeneration(generation) else { return .stopped }
            continuousRun?.stepsRun += 1
            return .gliding(screenChanged: changed)
        }
        guard canContinueGeneration(generation) else { return .stopped }
        continuousGlide?.wheel = nil
        // A reading gives every element a new number: a whole step waits for it, and is judged on it.
        guard continuousGlide?.reading == nil else { return .gliding(screenChanged: changed) }
        // The loop has its own limits (time, stop phrase, end of page): its steps never use up the turn's.
        var stepsOfThisCall = 0
        let result = await runSingleStep(
            continuousStep(.scroll(target: target, dx: 0, dy: dy)), turnDeadline: turnDeadline,
            executedSteps: &stepsOfThisCall, generation: generation, reobserveAfter: false)
        switch result {
        case .continueTurn:
            continuousRun?.stepsRun += 1
            noteFollowUp(of: continuousStep(.scroll(
                target: target, dx: 0, dy: up ? ContinuousActionRequest.scrollStepDistance : -ContinuousActionRequest.scrollStepDistance)))
            return .gliding(screenChanged: changed)
        case let .failure(_, userMessage, _, _):
            diagnose("continuous step failed")
            await presentFailure(userMessage, generation: generation)
            return .stopped
        case .stopTurnCleanly, .stopTurnInterrupted, .stopTurnLimitReached:
            return .stopped
        }
    }

    /// The short reading behind a glide: whether the page moved since the last one, and whether a whole step would be
    /// allowed at once on what is there now, over the same area. When not, the next turn is that whole step.
    private func readDuringGlide(up: Bool, generation: UInt64) async {
        func isRunning() -> Bool {
            !Task.isCancelled && continuousRunGeneration == generation && continuousGlide != nil && canContinueGeneration(generation)
        }
        let update = try? await dependencies.observer.readNow()
        guard isRunning() else { return }
        guard let update else {
            continuousGlide?.readingFailed = true
            return
        }
        let before = continuousGlide?.lastReading
        continuousGlide?.lastReading = update
        continuousGlide?.changed = before == nil || ContinuousScreenChange.changed(before: before, after: update)
        currentObservation = update
        await readWholePageIfNeeded()
        guard isRunning() else { return }
        let isStillApproved = await glideMayGoOn(up: up)
        guard isRunning() else { return }
        if !isStillApproved { continuousGlide?.wheel = nil }
        let now = timeSource.now()
        continuousGlide?.readAt = now
        continuousGlide?.approvedAt = now
        continuousGlide?.reading = nil
    }

    private func glideMayGoOn(up: Bool) async -> Bool {
        guard let wheel = continuousGlide?.wheel, let snapshot = currentObservation?.snapshot,
              snapshot.app.pid == wheel.app.pid else { return false }
        let step = continuousStep(.scroll(target: .focused, dx: 0, dy: up ? 1 : -1))
        guard !stepActsOnSuspiciousPage(step) else { return false }
        let surroundings = await dependencies.executor.pointerSurroundings()
        guard let scroll = ScrollAreaChooser.choose(
            in: snapshot, surroundings: surroundings, lastClick: lastClickPoint, keeping: continuousScrollAnchor),
              scroll.visible.contains(wheel.point) else { return false }
        let context = await makeGateContext(for: step, resolvedElement: scroll.area, screenTextInPrompt: false)
        guard Self.isAllow(await dependencies.gate.evaluate(step: step, context: context)) else { return false }
        return await dependencies.executor.wheelReaches(scroll.area, at: wheel.point)
    }

    /// The page moves under the question on the screen: what it asks about may be further down. Judged as any scroll is, and no turn of its own.
    private func scrollUnderTheQuestion(_ way: Action) async {
        guard let turnID = activeTurnID, let observation = currentObservation else { return }
        let step = ActionStep(
            id: UUID(), action: way, origin: .fastPath,
            provenance: TurnRouterEngine.provenance(for: way, snapshot: observation.snapshot, snapshotGeneration: observation.generation))
        let surroundings = await dependencies.executor.pointerSurroundings()
        guard !stepActsOnSuspiciousPage(step), let scroll = ScrollAreaChooser.choose(
            in: observation.snapshot, surroundings: surroundings, lastClick: lastClickPoint, keeping: nil) else { return }
        let context = await makeGateContext(for: step, resolvedElement: scroll.area, screenTextInPrompt: false)
        guard Self.isAllow(await dependencies.gate.evaluate(step: step, context: context)), activeTurnID == turnID, pendingConfirmation != nil else { return }
        if let confirm = dependencies.confirmPresent, !(await confirm()) {
            diagnose("question scroll stopped: session is not present")
            return
        }
        let result = await dependencies.executor.executeStep(
            step, approvedTarget: scroll.area, approvedDropTarget: nil, approvedApplication: context.focusedApp, openURLWith: nil, scrollPoint: scroll.point)
        diagnose("scrolled under the question")
        await dependencies.journal.record(step: step, outcome: result.outcome, duration: result.duration, effectApplied: result.effectApplied)
    }

    // MARK: - Safety refusal

    /// Refuses `step` for safety: journal, events, the sentence on the pill and aloud, held as long as an error.
    private func refuseForSafety(_ step: ActionStep, reason: String, generation: UInt64) async -> StepFlowResult {
        let code = LoopDiagnostics.blockCode(forMessage: reason)
        diagnose("step blocked action=\(LoopDiagnostics.verb(of: step.action)) origin=\(step.loggedOrigin) reason=\(code)")
        diagnose("interrupted source=safety reason=\(code)")
        let skipped: ActionOutcome = .skipped(reason: reason)
        await dependencies.journal.record(
            step: step,
            outcome: skipped,
            duration: .zero,
            interruptSource: .safety,
            effectApplied: false
        )
        await dependencies.eventBus.publish(.stepFinished(step, skipped))
        await dependencies.eventBus.publish(.interrupted(.safety))
        await transition(to: .interrupted, detail: reason, expectedGeneration: generation)
        await speakReply(reason, generation: generation)
        // The sentence says why the step was refused: it stays up as long as an error does.
        scheduleInterruptedReset(hold: max(configuration.interruptedDisplayDuration, configuration.explanationDisplayDuration))
        return .stopTurnInterrupted
    }

    /// The screen was locked, or the system opened a permission window, in the middle of a request: no step reaches anything
    /// any more, and no model is asked about a screen that is not there. Whoever locked it knows, and is told nothing aloud.
    private func stopOutOfReach(_ reason: ScreenOutOfReach, generation: UInt64) async -> StepFlowResult {
        diagnose("interrupted source=screen reason=\(reason.rawValue)")
        await transition(to: .interrupted, detail: reason.message(), expectedGeneration: generation)
        if reason != .locked { await speakReply(reason.message(), generation: generation) }
        scheduleInterruptedReset(hold: max(configuration.interruptedDisplayDuration, configuration.explanationDisplayDuration))
        return .stopTurnInterrupted
    }

    // MARK: - Suspicious page

    private func readForSuspiciousPage(_ observation: ObservationUpdate?) {
        if suspiciousPage.observe(observation) {
            diagnose("suspicious page marked source=screen signals=[\(suspiciousPage.signals.joined(separator: ","))]")
        }
    }

    /// The first step on a document waits (bounded) for the reading of its whole tree, so text cut from the
    /// observation (past its bound, or in a box with no area) still counts, for this rule and for the gate's. A long page
    /// is read on behind: each step looks at what is known by then, without waiting for more.
    private func readWholePageIfNeeded() async {
        if let document = suspiciousPage.needsFullReading,
           let scanner = dependencies.observer as? any PageInstructionScanning,
           let snapshot = currentObservation?.snapshot {
            let started = timeSource.now()
            defer { diagnose("page sweep waited ms=\(Int(started.duration(to: timeSource.now()) / .milliseconds(1)))") }
            switch await Self.boundedFullReading(scanner, snapshot: snapshot, limit: Self.fullPageReadingWait) {
            case .late:
                // The next step on this document asks again (the reading goes on in the observer).
                diagnose("suspicious page full reading late")
            case let .read(reading):
                if suspiciousPage.merge(fullReading: reading?.assessment, isWhole: reading?.isWhole ?? true, for: document) {
                    diagnose("suspicious page marked source=fullTree signals=[\(suspiciousPage.signals.joined(separator: ","))]")
                }
            }
        }
    }

    /// Whether `step` is the navigation the person's own words ask for (`PersonNavigation`).
    private func isAskedNavigation(_ step: ActionStep) -> Bool {
        step.origin == .fastPath && turnNavigation?.isDone(by: step.action, on: currentObservation?.snapshot) == true
    }

    /// Whether `step` acts on the page in front and that page carries instructions aimed at the agent.
    private func stepActsOnSuspiciousPage(_ step: ActionStep) -> Bool {
        SuspiciousPagePolicy.blocks(
            step.action,
            page: suspiciousPage.markedFront,
            targetApplication: targetApplication(of: step.action)
        )
    }

    private enum FullPageReading: Sendable {
        /// The reading came; nil when the tree could not be read.
        case read(PageInstructionScan?)
        /// It did not come within the wait.
        case late
    }

    private static func boundedFullReading(
        _ scanner: any PageInstructionScanning,
        snapshot: AccessibilitySnapshot,
        limit: Duration
    ) async -> FullPageReading {
        // Not a task group: a group waits for every child, and the reading cannot be cancelled once the
        // observer started it. The first of the two answers wins; the other is dropped.
        let first = ObserverValueWaiter<FullPageReading>()
        Task { first.complete(.read(await scanner.pageInstructionScan(for: snapshot))) }
        let timer = Task {
            try? await Task.sleep(for: limit)
            first.complete(.late)
        }
        let answer = await withTaskCancellationHandler {
            await first.wait()
        } onCancel: {
            first.complete(.late)
        }
        timer.cancel()
        return answer
    }

    /// The application an element-referencing step lands in, when the observation says; nil for keys, typing
    /// into the focus and points, which land in the application in front.
    private func targetApplication(of action: Action) -> AppRef? {
        guard let observation = currentObservation else { return nil }
        for id in Self.elementReferences(in: action) {
            if let owner = observation.metadata?.elementOwners[id] { return owner }
            if let app = observation.snapshot.elements.first(where: { $0.id == id })?.app { return app }
        }
        return nil
    }

    // MARK: - Gate Context

    private func makeGateContext(
        for step: ActionStep,
        resolvedElement: ScreenElement?,
        screenTextInPrompt: Bool,
        pointHits: [ObservedHit] = []
    ) async -> StepGateContext {
        let observation = currentObservation
        let snapshot = observation?.snapshot
        var resolvedBundleID: String?
        var resolvedDisplayName: String?
        var nameFromRequest = false
        if case let .openApplication(name) = step.action {
            // A page of the Settings of Windows is judged as the Settings.
            let isPage = system == .windows && FastPathConfig.windowsSettingsPage(named: name) != nil
            if let application = applicationResolver?.resolveExactApplication(named: isPage ? "Settings" : name) {
                resolvedBundleID = application.bundleID
                resolvedDisplayName = application.displayName
                nameFromRequest = Self.applicationNamed(in: currentRequestText, names: [application.displayName, name])
                    || currentMentionedApplications.contains {
                        $0.bundleID.caseInsensitiveCompare(application.bundleID) == .orderedSame
                    }
            } else if let mentioned = currentMentionedApplications.first(where: {
                $0.bundleID.caseInsensitiveCompare(name) == .orderedSame
                    || $0.displayName.caseInsensitiveCompare(name) == .orderedSame
            }) {
                resolvedBundleID = mentioned.bundleID
                resolvedDisplayName = mentioned.displayName
                nameFromRequest = true
            }
        }
        let enrichment = await dependencies.gateContextEnrichmentProvider?.enrichment(
            for: step,
            snapshot: snapshot
        )
        if let enrichment, let observation {
            turnWasOnMoney = turnWasOnMoney || Self.isOfMoney(enrichment)
            turnPageLookedAt = observation.generation
        }
        let metadata = observation?.metadata
        var context = StepGateContext(
            snapshot: snapshot,
            focusedApp: metadata?.focusedApp ?? snapshot?.app,
            elementOwner: elementOwner(for: step.action, resolvedElement: resolvedElement, observation: observation, pointHits: pointHits),
            focusedElement: metadata?.focusedElement,
            elementOwners: metadata?.elementOwners ?? [:],
            secureElementIDs: metadata?.secureElementIDs ?? [],
            focusedElementIsSecure: metadata?.focusedElementIsSecure ?? false,
            ownVersaillesElementIDs: metadata?.ownVersaillesElementIDs ?? [],
            containsScreenReadText: metadata?.containsScreenReadText ?? false,
            screenTextSource: metadata?.screenTextSource,
            screenTextInPrompt: screenTextInPrompt,
            now: Date(),
            // The page in front, once marked, keeps its score for every step a model planned from the screen, even
            // when the instructions are out of this observation (whole-tree reading, earlier turn).
            injectionProbability: Self.higherScore(
                enrichment?.injectionProbability,
                screenTextInPrompt
                    ? Self.higherScore(screenInstructionScore(for: observation), suspiciousPage.markedFrontScore)
                    : nil
            ),
            clipboard: enrichment?.clipboard,
            resolvedElement: resolvedElement,
            pointHitIsSecure: pointHits.contains(where: \.isSecure),
            pointHitIsOwnVersaillesUI: pointHits.contains(where: \.isOwnVersaillesUI),
            url: enrichment?.url ?? explicitURL(in: step.action),
            effectiveInput: enrichment?.effectiveInput,
            sensitiveFlows: enrichment?.sensitiveFlows ?? [],
            expectedConfirmationTerms: enrichment?.expectedConfirmationTerms ?? [],
            stepProvenance: step.provenance,
            resolvedApplicationBundleID: resolvedBundleID,
            resolvedApplicationDisplayName: resolvedDisplayName,
            applicationNameFromUserRequest: nameFromRequest,
            userRequestText: currentRequestText,
            turnID: activeTurnID,
            speaker: currentSpeaker,
            isWebPage: enrichment?.isWebPage ?? false
        )
        context.frontApplicationWasOpenedByThisRequest = turnOpenedApplication.map {
            Self.sameApplication(metadata?.focusedApp ?? snapshot?.app, $0)
        } ?? false
        context.frontApplicationWasCopiedFromByThisRequest = turnCopiedIn.map { Self.sameApplication(metadata?.focusedApp ?? snapshot?.app, $0) } ?? false
        context.linkAddress = enrichment?.linkAddress
        context.again = enrichment?.again
        context.followsSensitiveApplication = sensitiveApplicationSeenAt.map {
            timeSource.now() - $0 < Self.sensitiveApplicationMemory
        } ?? false
        return context
    }

    /// How long an address is still judged as beside the password manager or the terminal that was in front.
    private static let sensitiveApplicationMemory = Duration.seconds(60)

    private func noteSensitiveApplication(_ observation: ObservationUpdate?) {
        guard let observation else { return }
        let front = [observation.metadata?.focusedApp, observation.snapshot.app]
        if front.contains(where: { SurfaceClassifier.isPasswordManagerSurface(app: $0) || SurfaceClassifier.isShellSurface(app: $0) }) {
            sensitiveApplicationSeenAt = timeSource.now()
        }
    }

    /// The score of instructions aimed at the agent in the screen text this turn sent to the model.
    ///
    /// The step being judged comes after that reading, so the highest score seen in the turn applies, even
    /// when the page changed since (a click scrolled the injected text away). Each observation is scanned
    /// once; the scan is local and deterministic (no model, no network).
    private func screenInstructionScore(for observation: ObservationUpdate?) -> Double {
        if let observation {
            let key = ScoredObservationKey(observation)
            if key != scoredObservationKey {
                scoredObservationKey = key
                let assessment = ScreenInstructionDetector.assess(snapshot: observation.snapshot)
                turnScreenInstructionScore = max(turnScreenInstructionScore, assessment.probability)
            }
        }
        return turnScreenInstructionScore
    }

    private static func higherScore(_ first: Double?, _ second: Double?) -> Double? {
        switch (first, second) {
        case let (first?, second?):
            if first.isNaN || second.isNaN { return .nan }
            return max(first, second)
        case let (first?, nil): return first
        case let (nil, second?): return second
        case (nil, nil): return nil
        }
    }

    /// Whether one of the names appears as whole words in the person's own request. Screen text never
    /// reaches this check, so a name that only the screen showed does not count.
    private static func applicationNamed(in requestText: String?, names: [String]) -> Bool {
        guard let requestText else { return false }
        let request = " \(TextNormalizer.normalize(requestText)) "
        return names.contains { name in
            let candidate = TextNormalizer.normalize(name)
            return !candidate.isEmpty && request.contains(" \(candidate) ")
        }
    }

    private func elementOwner(
        for action: Action,
        resolvedElement: ScreenElement?,
        observation: ObservationUpdate?,
        pointHits: [ObservedHit] = []
    ) -> AppRef? {
        if let resolvedElement {
            // A restrictive point hit (secure / own Versailles UI, L-R5-4) overrides the
            // snapshot element's own app: the gate must see the most restrictive
            // endpoint's owner, never the harmless element's.
            if let preferred = Self.preferredPointHit(in: pointHits),
               resolvedElement.id == preferred.id,
               Self.restrictiveness(of: preferred) > 0 {
                let hitOwner = preferred.owner
                return hitOwner
            }
            if let owner = observation?.metadata?.elementOwners[resolvedElement.id] {
                return owner
            }
            if let app = resolvedElement.app {
                return app
            }
        }
        for id in Self.elementReferences(in: action) {
            if let owner = observation?.metadata?.elementOwners[id] {
                return owner
            }
        }
        if Self.targetsFocusedElement(action) {
            return observation?.metadata?.focusedElement?.owner
        }
        // Raw-tree point hit owner (item A): a `.point` click/drag has no element reference,
        // so the hit owner is the only ownership fact the gate can block on. For a drag the
        // MOST RESTRICTIVE endpoint wins (L-R5-4): a secure/own-UI endpoint's owner is the
        // elementOwner, never the unconstrained first endpoint's.
        return Self.preferredPointHit(in: pointHits)?.owner
    }

    /// Raw-tree hits for point-carrying actions, gathered before gate evaluation (item A).
    /// One entry per endpoint, nil where nothing was found.
    /// Clicks/drags by point hit-test both endpoints (drag origin and destination) against the
    /// observer's unfiltered raw snapshot via `DetailedObserver.hitTest(_:)`, so own
    /// Versailles UI and system dialogs pruned from the planner snapshot still reach the gate.
    /// Without a `DetailedObserver` or without hits, returns `[]` and behaviour is unchanged --
    /// nothing relaxes; the hit facts only ever add conservative secure/own-UI signals.
    private func endpointHits(for action: Action) async -> [ObservedHit?] {
        guard let detailed = dependencies.observer as? any DetailedObserver else { return [] }
        let points = Self.pointEndpoints(in: action)
        guard !points.isEmpty else { return [] }
        var hits: [ObservedHit?] = []
        for point in points {
            hits.append(await detailed.hitTest(point))
        }
        return hits
    }

    /// Resolves a hit id back to the planner-facing snapshot element when it survives pruning;
    /// a pruned own-UI hit resolves to `nil` (its `isOwnVersaillesUI` fact still reaches the gate).
    private func pointHitElement(_ hit: ObservedHit?) -> ScreenElement? {
        guard let hit else { return nil }
        return currentObservation?.snapshot.elements.first(where: { $0.id == hit.id })
    }

    /// The most restrictive hit wins (L-R5-4): secure beats own-UI beats unconstrained; ties
    /// (both endpoints equally restrictive, or none restrictive) keep the first endpoint.
    /// `resolvedElement` and `elementOwner` are derived from the winner so a drag onto a
    /// secure field / own Versailles UI never reports the harmless other endpoint.
    private static func preferredPointHit(in hits: [ObservedHit]) -> ObservedHit? {
        hits.max { lhs, rhs in restrictiveness(of: lhs) < restrictiveness(of: rhs) }
    }

    private static func restrictiveness(of hit: ObservedHit) -> Int {
        if hit.isSecure { return 2 }
        if hit.isOwnVersaillesUI { return 1 }
        return 0
    }

    private static func pointEndpoints(in action: Action) -> [Point] {
        switch action {
        case let .click(.point(point), _, _):
            return [point]
        case let .scroll(.point(point), _, _):
            return [point]
        case let .typeText(_, .some(.point(point))):
            return [point]
        case let .drag(from, to):
            return [from, to]
        default:
            return []
        }
    }

    private func explicitURL(in action: Action) -> URL? {
        guard case let .openURL(url) = action else { return nil }
        return url
    }

    // MARK: - Confirmation Flow

    /// What a yes to a step that sends is for: the question as it was drawn and, whole, the message it may show only the beginning of.
    private struct AskedAboutSending: Equatable {
        var question: String
        var message: StepSurroundings.OutgoingMessage?
        /// Where that is written, to be asked again.
        var fields: [ScreenElement]
        /// In a window with no page, its title says with whom the conversation is.
        var hasTitle: Bool

        static func == (one: Self, other: Self) -> Bool { one.question == other.question && one.message == other.message }
    }

    /// The dialog that a press answers, as it was when it was asked about.
    private struct DialogAsked {
        var words: String
        var pressed: ScreenElement

        /// The button that was asked about, on another reading: where it was, or the only one of that name in a dialog.
        func button(on snapshot: AccessibilitySnapshot) -> ScreenElement? {
            if let same = snapshot.elements.first(where: { ElementIdentity.mismatch(approved: pressed, live: $0, approvedValueIsRedacted: true) == nil }) { return same }
            let alike = snapshot.elements.filter {
                $0.role == pressed.role && $0.title == pressed.title && $0.label == pressed.label && DialogText.holds($0, in: snapshot)
            }
            return alike.count == 1 ? alike[0] : nil
        }
    }

    /// Nil when `step` presses nothing or no dialog is there. An item has its own way to be found again after the yes, and so does a message written
    /// in the dialog, where other words come and go ("Rascunho salvo").
    private func dialogAsked(by step: ActionStep, on target: ScreenElement?, in snapshot: AccessibilitySnapshot?, isSending: Bool) -> DialogAsked? {
        switch step.action {
        case .click, .performElementAction, .press: break
        default: return nil
        }
        guard itemStep?.id != step.id, let snapshot,
              let pressed = target ?? snapshot.elements.first(where: { $0.id == snapshot.focusedElement || $0.isFocused }),
              let words = DialogText.around(pressed, in: snapshot), !(isSending && DialogText.holdsAField(around: pressed, in: snapshot)) else { return nil }
        return DialogAsked(words: words, pressed: pressed)
    }

    /// The same press on `button`, of a newer reading.
    private static func step(_ step: ActionStep, on button: ScreenElement, generation: UInt64?) -> ActionStep? {
        var again = step
        switch step.action {
        case let .click(_, side, count): again.action = .click(target: .element(button.id), button: side, count: count)
        case let .performElementAction(_, name): again.action = .performElementAction(button.id, name: name)
        default: return nil
        }
        again.provenance = StepProvenance(
            referencedElementIDs: [button.id], textFromScreen: step.provenance?.textFromScreen == true, snapshotGeneration: generation ?? 0)
        return again
    }

    private func askedAboutSending(
        _ step: ActionStep, _ request: ConfirmationRequest, reasons: [SafetyReason], target: ScreenElement?, context: StepGateContext
    ) -> AskedAboutSending? {
        guard !Set(reasons).isDisjoint(with: [.send, .submit, .sharing]), let target, let snapshot = context.snapshot else { return nil }
        let focus = snapshot.elements.first { $0.id == snapshot.focusedElement }
        return AskedAboutSending(
            question: request.onScreen,
            message: StepSurroundingsReader.read(step, target: target, focus: focus, flows: context.sensitiveFlows, again: context.again, in: snapshot).outgoing,
            fields: StepSurroundingsReader.fieldsSent(by: step, from: target, in: snapshot),
            hasTitle: ScreenTree(snapshot).page(of: target) == nil)
    }

    private func watchFields(of sending: AskedAboutSending?) async -> (@Sendable () async -> Bool)? {
        guard let sending else { return nil }
        return await dependencies.observer.watchFields(sending.fields, title: sending.hasTitle)
    }

    private func runConfirmation(
        request asked: ConfirmationRequest,
        evaluation: SafetyEvaluation?,
        voiceAllowed: Bool,
        expectedTerms: [String],
        generation: UInt64
    ) async -> ConfirmationOutcome {
        // M16: whoever confirms reads first what will be left empty ("Não preencho senha nem cartão.").
        var shown = asked
        shown.summary = withheldDataPrefixed(asked.summary)
        // What was read from the screen is only drawn: it is not said, kept, nor taken for the echo of the question.
        shown.shown = asked.shown.map { shown.summary.dropLast(asked.summary.count) + $0 }
        let drawn = shown
        shown.shown = nil
        let request = shown
        let (voiceStream, voiceContinuation) = AsyncStream.makeStream(
            of: ConfirmationOutcome.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        // Install BEFORE publishing .confirmationRequested so immediate replies never race.
        installPendingConfirmation(
            request: request,
            evaluation: evaluation,
            voiceAllowed: voiceAllowed,
            expectedTerms: SpokenApproval.terms(for: request, evaluation: evaluation, given: expectedTerms),
            continuation: voiceContinuation
        )
        let shouldSpeak = configuration.speakReplies && !configuration.silentMode
        pendingConfirmation?.aloud = shouldSpeak ? request.summary : nil
        let act = itemStep.flatMap { $0.id == asked.step.id ? $0.flow.act(askedAs: asked.summary) : nil }
            ?? SafetyStepGate.resolveElement(for: asked.step, in: currentObservation?.snapshot).flatMap(ItemAct.init(of:))
        pendingConfirmation?.act = act
        var expected = ExpectedAnswer(aloud: shouldSpeak ? request.summary : nil)
        expected.act = act
        await dependencies.stopListener?.expectAnswer(expected)

        await transition(to: .awaitingConfirmation, detail: request.summary, expectedGeneration: generation)
        await dependencies.eventBus.publish(.confirmationRequested(request))

        let timeoutDuration = Self.effectiveConfirmationTimeout(
            expiresAt: request.expiresAt,
            fallback: configuration.confirmationTimeout
        )

        let overlay = dependencies.overlay
        let voice = dependencies.voice
        let locale = configuration.defaultLocale

        // Start confirmation prompt speech without blocking overlay/voice resolution.
        speakingNow = shouldSpeak ? request.summary : nil
        let speechTask: Task<Void, Never>? = shouldSpeak ? Task {
            try? await voice.speak(request.summary, voice: nil, locale: locale)
            questionWasRead(request.id)
        } : nil

        // The coordinator owns the expiration timer. Overlay, voice and timeout feed an
        // unbounded stream through unstructured tasks; the first outcome wins and the loser is
        // abandoned rather than awaited, so a non-cooperative overlay cannot delay expiration.
        let (outcomeStream, outcomeContinuation) = AsyncStream.makeStream(of: ConfirmationOutcome.self)

        let overlayTask = Task {
            let approved = await overlay.requestConfirmation(drawn)
            outcomeContinuation.yield(Task.isCancelled ? .cancelled : (approved ? .approved : .declined))
        }
        listenForAnswer()
        let invitation = Task { await inviteSpokenAnswer(to: request.id) }
        let voiceResolutionTask = Task {
            for await result in voiceStream {
                outcomeContinuation.yield(result)
                break
            }
        }
        let confirmationClock = timeSource
        let confirmationDeadline = confirmationClock.now().advanced(by: timeoutDuration)
        let timeoutTask = Task {
            do {
                try await confirmationClock.sleep(confirmationDeadline)
                outcomeContinuation.yield(.expired)
            } catch {
                // Cancellation of the loser needs no outcome.
            }
        }

        let outcome = await withTaskCancellationHandler {
            for await result in outcomeStream {
                return result
            }
            return .cancelled
        } onCancel: {
            speechTask?.cancel()
            voiceContinuation.yield(.cancelled)
            voiceContinuation.finish()
            outcomeContinuation.yield(.cancelled)
        }

        endedQuestion = (request.id, outcome, act)
        overlayTask.cancel()
        invitation.cancel()
        endListeningForAnswer()
        voiceResolutionTask.cancel()
        timeoutTask.cancel()
        speechTask?.cancel()
        voiceContinuation.finish()
        outcomeContinuation.finish()
        await dependencies.voice.stopSpeaking()
        speakingNow = nil

        if outcome == .expired {
            // Dismissal is best-effort and deliberately not awaited: even an overlay that ignores
            // cancellation cannot keep the turn alive past its own confirmation deadline.
            Task.detached(priority: .userInitiated) {
                await overlay.hide()
            }
        }

        clearPendingConfirmation(id: request.id)
        if pendingConfirmation == nil { await dependencies.stopListener?.expectAnswer(nil) }
        return outcome
    }

    private func installPendingConfirmation(
        request: ConfirmationRequest,
        evaluation: SafetyEvaluation?,
        voiceAllowed: Bool,
        expectedTerms: [String],
        continuation: AsyncStream<ConfirmationOutcome>.Continuation
    ) {
        // Finish any stale continuation defensively.
        pendingConfirmation?.continuation?.yield(.cancelled)
        pendingConfirmation?.continuation?.finish()
        pendingConfirmation = PendingConfirmation(
            id: request.id,
            request: request,
            evaluation: evaluation,
            voiceAllowed: voiceAllowed,
            expectedTerms: expectedTerms,
            continuation: continuation,
            quiet: dependencies.mediaPlayback.map { [timeSource] in QuietWatch($0, now: timeSource.now) },
            since: timeSource.now()
        )
        if let quiet = pendingConfirmation?.quiet { Task { await quiet.start() } }
    }

    private func resolvePendingConfirmation(_ outcome: ConfirmationOutcome) {
        guard let continuation = pendingConfirmation?.continuation else { return }
        pendingConfirmation?.continuation = nil
        continuation.yield(outcome)
        continuation.finish()
    }

    private func clearPendingConfirmation(id: UUID) {
        guard pendingConfirmation?.id == id else { return }
        pendingConfirmation?.continuation?.yield(.cancelled)
        pendingConfirmation?.continuation?.finish()
        pendingConfirmation = nil
    }

    // MARK: - Local Steps In Order & Direct Writing

    private func diagnose(_ line: String) {
        dependencies.diagnostics?(line)
    }

    private func rememberPlannedScreen(_ observation: ObservationUpdate?) {
        guard let observation, let generation = observation.generation, generation > 0,
              recentScreens.last?.generation != generation else { return }
        recentScreens.removeAll { $0.generation == generation }
        recentScreens.append((generation, observation.snapshot))
        if recentScreens.count > recentScreensKept {
            recentScreens.removeFirst(recentScreens.count - recentScreensKept)
        }
    }

    /// The step addressed to the screen as it is now, or nil when the change touched what it points at (or the
    /// screen it was planned on is no longer known): then the answer is cut there, as before.
    private func plannerStepCarriedOver(_ step: ActionStep, written: [ScreenElement]) -> ActionStep? {
        guard let observation = currentObservation, let nowGeneration = observation.generation else { return nil }
        guard let planned = step.provenance?.snapshotGeneration, planned > 0 else { return nil }
        if planned == nowGeneration { return step }
        guard let earlier = recentScreens.last(where: { $0.generation == planned })?.snapshot else { return nil }
        return PlannerRoundPolicy.carriedOver(
            step, plannedOn: earlier, now: observation.snapshot, nowGeneration: nowGeneration, written: written
        )
    }

    /// Whether `step` was planned on a screen read before the one its turn was routed on.
    private static func isPlanned(_ step: ActionStep, before routedGeneration: UInt64?) -> Bool {
        guard let planned = step.provenance?.snapshotGeneration, planned > 0,
              let routedGeneration else { return false }
        return planned < routedGeneration
    }

    /// `plannerStepCarriedOver` for a step of a plan drafted while the person spoke (`draftCarriedOver`).
    private func draftStepCarriedOver(
        _ step: ActionStep, routed: AccessibilitySnapshot?, focusIsThePlanned: Bool
    ) -> ActionStep? {
        guard let routed, let observation = currentObservation, let nowGeneration = observation.generation,
              let earlier = plannedScreen(of: step) else { return nil }
        return PlannerRoundPolicy.draftCarriedOver(
            step, plannedOn: earlier, routed: routed, now: observation.snapshot, nowGeneration: nowGeneration,
            focusIsThePlanned: focusIsThePlanned
        )
    }

    /// The model read the earlier screen: instructions aimed at the agent there count for this turn too.
    private func scoreScreenOfDraft(_ step: ActionStep) {
        guard let earlier = plannedScreen(of: step) else { return }
        turnScreenInstructionScore = max(
            turnScreenInstructionScore, ScreenInstructionDetector.assess(snapshot: earlier).probability
        )
    }

    private func plannedScreen(of step: ActionStep) -> AccessibilitySnapshot? {
        guard let planned = step.provenance?.snapshotGeneration, planned > 0 else { return nil }
        return recentScreens.last { $0.generation == planned }?.snapshot
    }

    /// The field a typing step writes into, as it is now: the one it names, or the focus.
    private func fieldWritten(by action: Action) -> ScreenElement? {
        guard case let .typeText(_, target) = action, let snapshot = currentObservation?.snapshot else { return nil }
        let field: ElementID?
        switch target {
        case let .element(id): field = id
        case nil, .focused: field = snapshot.focusedElement
        case .point: field = nil
        }
        return snapshot.elements.first { $0.id == field }
    }

    /// What the current turn did, for the planner. The planner's prompt calls the history "steps done: never
    /// repeat them", so showing it what an earlier turn did made a repeated request look done already, and
    /// the planner answered `done` with nothing done (the field log, 20/12/2026). The journal itself keeps
    /// everything; only what the planner is shown is scoped.
    private func currentTurnHistory() async -> [JournalEntry] {
        let entries = await dependencies.journal.entries()
        // The baseline entry gone means the journal dropped it for age: everything left is newer.
        guard let baseline = turnJournalBaseline, let index = entries.lastIndex(where: { $0.id == baseline }) else {
            return entries
        }
        return Array(entries[(index + 1)...])
    }

    /// The request's own local step that ran while the person was still speaking: never done twice.
    private func wasDoneWhileSpeaking(_ step: ActionStep) -> Bool {
        step.origin == .fastPath && turnStepsDoneWhileSpeaking.contains(step.action)
    }

    /// Logs how long after the end of speech (or the start of the turn, for typed text) a milestone came.
    private func diagnoseMark(_ mark: String) {
        guard let clock = activeTurnClock else { return }
        let origin = clock.speechEndedAt ?? clock.startedAt
        diagnose("turn mark=\(mark) ms=\(TextModelCallReport.milliseconds(origin.duration(to: clock.clock.now)))")
    }

    static func sameApplication(_ lhs: AppRef?, _ rhs: AppRef) -> Bool {
        guard let lhs else { return false }
        if let left = lhs.bundleID, let right = rhs.bundleID {
            return left.caseInsensitiveCompare(right) == .orderedSame
        }
        return lhs.pid == rhs.pid
    }

    /// The request's own local `open-url` right after its own opening ("open <app>, go to <site>…")
    /// goes to the app it opened, which the platform uses only when that app opens such URLs (a browser).
    /// Every other `open-url`, the planner's included, keeps its default handler.
    private func urlApplication(for step: ActionStep) -> AppRef? {
        guard step.origin == .fastPath, case .openURL = step.action else { return nil }
        return turnOpenedApplication
    }

    /// The journal's reason for a step kept from writing into the item already open (M8).
    static let newItemNotCreatedReason = "Not written: the request asks for a new item and this one was already open"

    /// M8: the item already open, with text in it, that `step` would write into while the request asks for a new
    /// item and no new item was made this turn (or this one was refused before). Nil when the step may run.
    ///
    /// Only multiline fields count (a document body, a note): a search or address field is not the item. An empty
    /// field is never refused, so a new item made by any means (Cmd+N, a menu, a button) takes the text.
    ///
    /// The FastPath's own steps are held to it too (N1 c): "escreve num documento novo um poema" once went
    /// out as a literal `type` into the document in front. Pieces of a direct write are not: they only ever go into
    /// the item the request just made.
    private func openItemWriteRefusal(for step: ActionStep) -> ScreenElement? {
        guard turnRequestedNewItem != nil, step.rationale != ActionStep.directWriteRationale else { return nil }
        let observation = currentObservation
        let target: ScreenElement?
        switch step.action {
        case let .typeText(text, into):
            guard !text.isEmpty else { return nil }
            if case let .element(id) = into {
                target = observation?.snapshot.elements.first { $0.id == id }
            } else {
                target = implicitFocusedElement(for: step.action, observation: observation)
            }
        case let .setValue(id, _):
            target = observation?.snapshot.elements.first { $0.id == id }
        default:
            return nil
        }
        guard let target, target.role == .textArea || target.rawRole.lowercased() == "axtextarea", !Self.isBlank(target) else { return nil }
        func isIt(_ other: ScreenElement) -> Bool { ElementIdentity.mismatch(approved: other, live: target, approvedValueIsRedacted: true) == nil }
        // It was empty when this request began to write in it.
        if let turnEmptyField, isIt(turnEmptyField) { return nil }
        if let refused = turnRefusedOpenItem, isIt(refused) { return target }
        let madeNewItem = turnCreatedItemApplication != nil || turnPressedNewItemShortcut
        // A new note is empty, so one with text was there before it. A document may open with a text of its own: only the one that was in
        // front before the shortcut is not it.
        guard madeNewItem, turnRequestedNewItem != .note else { return target }
        return turnTextsBefore.contains { $0.value == target.value && isIt($0) } ? target : nil
    }

    private static func isBlank(_ field: ScreenElement) -> Bool {
        let value = field.value ?? ""
        return value.isEmpty || value == ObservationValuePolicy.hiddenValueMarker(for: "")
    }

    /// `openItemWriteRefusal`, given the time a new item takes to open: right after its shortcut the focus is still in the one before.
    private func openItemKept(from step: ActionStep, generation: UInt64) async -> ScreenElement? {
        guard let open = openItemWriteRefusal(for: step) else { return nil }
        guard turnPressedNewItemShortcut, case let .typeText(_, into) = step.action, into == nil || into == .focused,
              let front = currentObservation?.metadata?.focusedApp ?? currentObservation?.snapshot.app else { return open }
        let isStillThere = await newItemRefusal(in: front, kind: .note, generation: generation) != nil
        return isStillThere && canContinueGeneration(generation) ? open : nil
    }

    /// Of the texts on the screen `step` just ran on: the ones that were there before a new item are not it, and one that was empty when the
    /// request wrote in it is its own.
    private func noteTexts(of step: ActionStep, into field: ScreenElement?) {
        if Self.isNewItemShortcut(step.action) { turnPressedNewItemShortcut = true }
        // The short check between two steps does not say what a field holds.
        guard !observationIsPartial else { return }
        switch step.action {
        case _ where Self.isNewItemShortcut(step.action):
            turnTextsBefore += currentObservation?.snapshot.elements.filter { ExistingTextProtection.isMultiline($0) && !Self.isBlank($0) } ?? []
        case .typeText, .setValue:
            if let field, ExistingTextProtection.isMultiline(field), Self.isBlank(field) { turnEmptyField = field }
        default:
            break
        }
    }

    /// M16: `text` with the withheld-data sentence before it, the first time only.
    private func withheldDataPrefixed(_ text: String) -> String {
        guard let notice = takeWithheldDataNotice() else { return text }
        return notice + " " + text
    }

    /// N2: the model's question without its asks for the withheld data the request named (from a retest:
    /// "Qual nome, senha e número do cartão devo preencher?"); nil when nothing else is left to ask. Unchanged when
    /// the request named none.
    private func withheldDataFiltered(_ question: String) -> String? {
        guard !turnWithheldKinds.isEmpty, WithheldRequestData.namesWithheldData(question) else { return question }
        let filtered = WithheldRequestData.questionWithoutWithheldData(question)
        diagnose("planner question filtered reason=withheldData kept=\(filtered == nil ? "none" : "rest")")
        return filtered
    }

    /// N2: the notice alone, when the question asked only for withheld data. Said again if it was said already.
    private func withheldDataAlone() -> String {
        takeWithheldDataNotice() ?? SpokenMessages.withheldData(turnWithheldKinds) ?? ""
    }

    private func takeWithheldDataNotice() -> String? {
        defer { turnWithheldDataNotice = nil }
        return turnWithheldDataNotice
    }

    /// The fact that the app in front has no item of the kind the request names (its new-item menu offers a
    /// different kind, `newItem menu mismatch`), for the planner's `<runtime>` note. It keeps the planner from making another kind of
    /// item with the requested name (a note titled "Planilha", M2). `maker`: the installed application that makes it, where the
    /// request is to be done; with none, the planner tells the person, or points to the right kind of app. The words are
    /// Versailles's own; only the names of the applications come from outside, redacted and kept to one line.
    static func missingItemNote(application: String, kind: NewItemKind, maker: String? = nil, on system: HostSystem = .current) -> String {
        let newItem = system == .windows ? "ctrl+n" : "cmd+n"
        let fact = """
        App fact (from Versailles, not from the screen): the app in front, "\(NewItemPlace.shown(application))", has no "\(kind.rawValue)" item: its new-item menu offers a different kind. \
        Do not make another kind of item and give it the requested name (no note or document titled "\(kind.rawValue)").
        """
        guard let maker else {
            return fact + " " + """
            Tell the person this app does not make it: end with cannot "REASON", short, in the person's language, naming the app and what it lacks, \
            and the kind of app that does if you know one. Act in this app only if the request can really be done here.
            """
        }
        return fact + " " + """
        "\(NewItemPlace.shown(maker))" is installed and makes it: open it, make a new one there with \(newItem) and do the request in that one, never in \
        one already open. If the request names another app or site, use that one. Never end with cannot because the app in front lacks it.
        """
    }

    /// How long the first read of an app's Command-N menu item may take.
    static let commandNMenuProbeTimeout: Duration = .milliseconds(150)

    private static func isNewItemShortcut(_ action: Action) -> Bool {
        guard case let .press(combo) = action, combo.modifiers == [.command] else { return false }
        // Only Command-N creates a document/note body eligible for direct writing; Command-T tabs never do.
        return combo.key == "n"
    }

    /// Where the item of the request's own shortcut is made.
    private enum ItemPlace {
        /// In the application in front, or in the one the request opened, as far as anybody knows.
        case here
        /// In this one, still to be opened.
        case elsewhere(FastPathApplication)
        /// By the model, told so. `isPossible`: something on this Mac makes it.
        case model(note: String, isPossible: Bool)
    }

    /// Where `step`, a Command-N of the request's own, makes its item: in the application in front, when the table of the known ones
    /// or its menu says so (`ItemApplications.says`); by the page in front, when it shows how; else in the application for that kind
    /// (`NewItemPlace`). A note, a sheet, a presentation or an e-mail goes to no application on a guess
    /// (`ItemApplications.needsSaying`), unless the person pointed at it: "abre o X e …", "… aqui". A document or a file there
    /// gets the shortcut unless its menu names another thing (`ItemApplications.isMade`); with `isCertain`, it has to say so.
    ///
    /// `onlyMakes`: all that is left to do is the item itself, with its title and a text that the words of the request are enough for.
    private func itemPlace(
        for step: ActionStep, of transcript: Transcript, onlyMakes: Bool, isCertain: Bool = false, generation: UInt64
    ) async -> ItemPlace {
        guard step.origin == .fastPath, Self.isNewItemShortcut(step.action), let kind = step.newItemKind,
              let probe = dependencies.newItemMenuProbe else { return .here }
        // If this turn just opened an app, wait until it is in front before probing its menu bar.
        if turnOpenedApplication != nil, await ensureOpenedApplicationInFront(before: step, generation: generation) != nil { return .here }
        guard let front = turnOpenedApplication ?? currentObservation?.metadata?.focusedApp ?? currentObservation?.snapshot.app else { return .here }
        let isMail = kind == .message && ItemApplications.asksForMail(transcript.text)
        let mayGo = ItemApplications.kinds.contains(kind) || isMail
        // A window of the assistant's own makes nothing.
        let isOurs = mayGo && AgentProcessIdentity().matches(front)
        let saidHere = turnOpenedApplication == nil && ItemApplications.saysHere(transcript.text)
        if !isOurs {
            let title = await commandNMenuTitle(of: front, from: probe)
            guard canContinueGeneration(generation) else { return .here }
            if title == nil { diagnose("newItem menu probe unavailable app=\(front.bundleID ?? "?") kind=\(kind.rawValue)") }
            let isKnown = ItemApplications.kinds(madeBy: front.bundleID, on: system).contains(kind) || title.map { ItemApplications.menuItem($0, names: kind) } == true
            if isKnown { return .here }
            if !isCertain {
                if turnOpenedApplication != nil || saidHere || !ItemApplications.needsSaying(kind, isMail: isMail) {
                    if ItemApplications.isMade(kind, by: front.bundleID, menuItem: title, isMail: isMail, on: system) { return .here }
                } else if ItemApplications.says(kind, by: front.bundleID, menuItem: title, isMail: isMail, on: system)
                            // Their mail application, unless it is one that makes none: a browser set for mail.
                            || isMail && ItemApplications.isMade(kind, by: front.bundleID, menuItem: title, isMail: true, on: system)
                                && Self.sameApplication(applicationResolver?.defaultMailApplication().map(Self.reference(to:)), front) {
                    return .here
                }
            }
        }
        diagnose("newItem menu mismatch app=\(front.bundleID ?? "?") kind=\(kind.rawValue)")
        if kind == .message, !isMail { return .model(note: NewItemPlace.messageNote(application: front.name), isPossible: true) }
        guard mayGo else { return .model(note: Self.missingItemNote(application: front.name, kind: kind, on: system), isPossible: false) }
        if turnOpenedApplication == nil, !isOurs, let made = await pageMaker(of: kind, isMail: isMail, in: front, generation: generation) {
            return .model(note: NewItemPlace.pageNote(kind: kind, button: made.name, what: made.what), isPossible: true)
        }
        // "Aqui", and the one in front makes none: no other application is opened over it, unless the word points at nothing there.
        if saidHere, !(ItemApplications.needsSaying(kind) && ItemApplications.hereIsNowhere(front.bundleID)) {
            return .model(note: isMail ? NewItemPlace.messageNote(application: front.name) : Self.missingItemNote(application: front.name, kind: kind, on: system), isPossible: isMail)
        }
        let mayBeThePage = saidHere ? await pageSpeaksOfItems() : false
        let (maker, titles) = await NewItemPlace(resolver: applicationResolver, listing: dependencies.openApplications, probe: probe, timeSource: timeSource, system: system)
            .choose(kind, isMail: isMail, besides: front, knowing: commandNMenuTitleCache)
        guard canContinueGeneration(generation) else { return .here }
        commandNMenuTitleCache.merge(titles) { $1 }
        if mayBeThePage { return .model(note: NewItemPlace.pageMayNote(kind: kind, maker: maker?.displayName, on: system), isPossible: maker != nil) }
        guard let maker else {
            return .model(note: isMail ? NewItemPlace.messageNote(application: front.name) : Self.missingItemNote(application: front.name, kind: kind, on: system), isPossible: isMail)
        }
        // The request said another application, or asks for more than this Mac does alone. A file with its name is one to be saved.
        guard onlyMakes, turnOpenedApplication == nil, kind != .file || !ItemApplications.isAFileName(transcript.text) else {
            return .model(note: Self.missingItemNote(application: front.name, kind: kind, maker: maker.displayName, on: system), isPossible: true)
        }
        diagnose("newItem place app=\(maker.bundleID) kind=\(kind.rawValue)")
        return .elsewhere(maker)
    }

    /// How the menu of `application` calls the item its Command-N makes; nil when it does not say in time. The answer is kept by PID: an
    /// app's first read is cold and gets 150 ms (at 50 ms, every read in the logs of 21/12/2026 gave up).
    private func commandNMenuTitle(of application: AppRef, from probe: any NewItemMenuProbing) async -> String? {
        // Never its own: the probe reads off the main thread, and macOS answers a process about itself on the
        // thread that asks, running its interface there.
        guard !AgentProcessIdentity().matches(application) else { return nil }
        if application.pid > 0, let known = commandNMenuTitleCache[application.pid] { return known }
        let title = await probe.commandNMenuItemTitle(in: application, timeout: Self.commandNMenuProbeTimeout)
        if application.pid > 0, let title { commandNMenuTitleCache[application.pid] = title }
        return title
    }

    /// What of the page in front makes a new item of `kind` (`NewItemPlace.maker`), on a whole reading of it. Nil for a page with orders to
    /// the assistant in it, which chooses neither where nor what.
    private func pageMaker(of kind: NewItemKind, isMail: Bool, in front: AppRef, generation: UInt64) async -> (what: String, name: String)? {
        guard !KnownApplications.isPasswordManager(front.bundleID) else { return nil }
        if currentObservation == nil || observationIsPartial {
            guard let whole = try? await currentObservationForLoop(), canContinueGeneration(generation) else { return nil }
            currentObservation = whole
        }
        guard let snapshot = currentObservation?.snapshot, let made = NewItemPlace.maker(of: kind, isMail: isMail, on: snapshot) else { return nil }
        await readWholePageIfNeeded()
        return suspiciousPage.markedFront == nil ? made : nil
    }

    /// Whether the page in front, read by `pageMaker`, speaks of notes or sheets (`ItemApplications.areSpokenOf`). As there, one with orders
    /// in it does not choose.
    private func pageSpeaksOfItems() async -> Bool {
        guard let snapshot = currentObservation?.snapshot, ItemApplications.areSpokenOf(by: snapshot) else { return false }
        await readWholePageIfNeeded()
        return suspiciousPage.markedFront == nil
    }

    private func handOffToPlanner(
        transcript: Transcript,
        turnDeadline: ContinuousClock.Instant,
        executedSteps: inout Int,
        generation: UInt64,
        note: String? = nil,
        hint: String? = nil,
        onlyAnswer: String? = nil
    ) async {
        await takePictureIfMissing(generation: generation)
        let observation = currentObservation
        turnSkip = await MediaSkip(transcript, on: observation?.snapshot, at: timeSource.now(),
                                   playing: dependencies.mediaPlayback?.isAudioPlaying())
        let history = await currentTurnHistory()
        var context = RoutingContext(
            snapshot: typedIntoHiddenFields.annotating(observation?.snapshot),
            screenImage: observation?.image,
            history: history,
            iteration: 0,
            remainingSteps: max(0, configuration.maxStepsPerTurn - executedSteps),
            remainingTime: remainingDuration(until: turnDeadline),
            isConfirmationPending: false,
            sessionOpen: state == .listening || state == .thinking || state == .acting || state == .awaitingConfirmation,
            snapshotGeneration: observation?.generation,
            screenImageFrameInPoints: observation?.imageFrameInPoints,
            observationMetadata: observation?.metadata
        )
        context.earlier = turnEarlier
        context.pictureCheck = pictureCheck(for: observation)
        // The M2 fact travels in the loop's own `<runtime>` note, once.
        context.plannerNote = PlannerRoundPolicy.joinedNotes(turnMissingItemNotice, note)
        context.plannerHint = hint
        turnMissingItemNotice = nil
        let screenTextInPrompt = observation.map(observationCarriesScreenText) ?? false
        guard let stream = try? await dependencies.router.continuePlanner(transcript: transcript, context: context) else {
            launchDetachedTeardownIfActive(generation: generation)
            await presentFailure(SpokenMessages.plannerGaveNoAction(), generation: generation)
            guard canContinueGeneration(generation) else { return }
            await emitTiming(stage: .turnFinished, detail: "nothing-done")
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
            return
        }
        await emitTiming(stage: .routeDecided, detail: "planner")
        await executePlannerLoop(
            transcript: transcript,
            initialStream: stream,
            initialScreenTextInPrompt: screenTextInPrompt,
            turnDeadline: turnDeadline,
            executedSteps: &executedSteps,
            mayReplanAfterFailure: true,
            onlyAnswer: onlyAnswer,
            generation: generation
        )
    }

    /// Remembers what the turn's own local steps did: the app it opened, the new item it created there.
    private func noteTurnLocalProgress(step: ActionStep, result: ActionExecutionResult, frontApplication: AppRef?) {
        guard result.outcome == .success, step.origin == .fastPath else { return }
        turnLocalSteps.append(step.action)
        turnActedOn = currentObservation
        switch step.action {
        case .openURL:
            turnActedOn = nil
        case .openApplication:
            turnActedOn = nil
            turnOpenedApplication = result.openedApplication ?? turnOpenedApplication
            turnLaunchedIt = result.openedApplicationWasRunning == false
            turnCreatedItemApplication = nil
            turnItem = nil
        case let action where Self.isNewItemShortcut(action):
            if let opened = turnOpenedApplication {
                if Self.sameApplication(frontApplication, opened) {
                    turnCreatedItemApplication = opened
                    diagnoseMark("newItem")
                }
            } else if let frontApplication {
                // No opening in this turn ("cria uma nota chamada Tarefas" with Notes in front): the item was
                // created in the app in front. Writing into it still needs its empty text area in focus.
                turnCreatedItemApplication = frontApplication
                diagnoseMark("newItem")
            }
            if let kind = step.newItemKind { turnItem = turnCreatedItemApplication.map { NewItemMade(kind: kind, application: $0) } }
        case let .typeText(text, _):
            let held = turnItem?.holds ?? ""
            turnItem?.holds = held + text
        default:
            break
        }
    }

    /// Before the turn's own shortcut that follows the turn's own opening: the opened app must be in front.
    ///
    /// Waits for it by event (`FrontApplicationWaiting`), then observes again so the gate and the executor
    /// see that app. If it never comes forward, the shortcut is not sent anywhere. Nil when the step may go on.
    private func ensureOpenedApplicationInFront(before step: ActionStep, generation: UInt64) async -> StepFlowResult? {
        guard step.origin == .fastPath, case let .press(combo) = step.action, combo.targetsFrontApplication,
              let opened = turnOpenedApplication else { return nil }
        if let refusedShortcut, refusedShortcut.step == step.id { return refusedShortcut.result }
        if Self.sameApplication(currentObservation?.metadata?.focusedApp ?? currentObservation?.snapshot.app, opened) {
            diagnoseMark("front")
            return nil
        }
        let cameForward = await dependencies.frontWaiter?.waitUntilFront(
            opened, timeout: turnLaunchedIt ? configuration.launchedApplicationFrontTimeout : configuration.openedApplicationFrontTimeout
        ) ?? false
        guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
        if cameForward, let updated = try? await currentObservationForLoop() {
            guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
            currentObservation = updated
            if Self.sameApplication(updated.metadata?.focusedApp ?? updated.snapshot.app, opened) {
                diagnoseMark("front")
                return nil
            }
        }
        let reason = "Opened application not in front"
        let outcome: ActionOutcome = .failed(reason: reason)
        await dependencies.journal.record(step: step, outcome: outcome, duration: .zero, effectApplied: false)
        await dependencies.eventBus.publish(.stepFinished(step, outcome))
        diagnose("step refused action=\(LoopDiagnostics.verb(of: step.action)) origin=fastPath reason=openedAppNotInFront")
        let refusal = StepFlowResult.failure(
            reason: reason,
            userMessage: SpokenMessages.openedApplicationNotInFront(opened.name),
            refused: true
        )
        refusedShortcut = (step.id, refusal)
        return refusal
    }

    /// "e preencha uma lista…" → "preencha uma lista…": the final turn after live speech keeps the connector
    /// the person said, which the local grammar needs to read it as a request. Every connector before the verb
    /// goes, with the punctuation the recognizer put around it ("E, depois, escreve…", "and then write…").
    static func droppingLeadingConnector(_ text: String) -> String {
        var rest = Substring(text)
        while true {
            rest = rest.drop { $0.isWhitespace || ",;:.".contains($0) }
            let word = rest.prefix { $0.isLetter }
            guard !word.isEmpty, LiveSpeechSegmenter.connectors.contains(TextNormalizer.normalize(String(word))) else {
                return String(rest)
            }
            rest = rest.dropFirst(word.count)
        }
    }

    private enum DirectWriteOutcome {
        /// The text was written; the turn is over.
        case finished
        /// The turn already ended (failure shown, interrupted, cancelled).
        case stopped
    }

    /// Why the field with the focus is not one to write in, in the fixed words of the log.
    private enum FocusRefusal: String {
        case noObservation, appNotInFront, noFocusedField, focusNotMultilineText, focusInOtherApp, focusNotEmptyText, itemNotMade
    }

    /// Why the focused field is not an empty editable text field of `application`; nil when it is. `held`: what this request already
    /// typed there, which it may hold.
    private func emptyEditableFocusRefusal(in application: AppRef, holding held: String? = nil) -> FocusRefusal? {
        guard let observation = currentObservation else { return .noObservation }
        let snapshot = observation.snapshot
        guard Self.sameApplication(observation.metadata?.focusedApp ?? snapshot.app, application) else {
            return .appNotInFront
        }
        guard let focusedID = observation.metadata?.focusedElement?.id ?? snapshot.focusedElement
                ?? snapshot.elements.first(where: \.isFocused)?.id,
              let element = snapshot.elements.first(where: { $0.id == focusedID }) else { return .noFocusedField }
        // Direct writing (title or body) is allowed only in a multiline editor (such as AXTextArea).
        // Single-line fields (AXTextField, search, combo, URL bar, recipient) must go through the normal path.
        let isMultiline = element.role == .textArea || element.rawRole.lowercased() == "axtextarea"
        guard isMultiline, element.isEnabled else { return .focusNotMultilineText }
        let owner = observation.metadata?.elementOwners[element.id] ?? element.app ?? snapshot.app
        guard Self.sameApplication(owner, application) else { return .focusInOtherApp }
        guard Self.isBlank(element) || held.map({ NewItemPlace.holds(element.value, only: $0) }) == true else { return .focusNotEmptyText }
        return nil
    }

    /// The rest of the request is only "write …" and the turn's own Cmd+N left an empty field in focus:
    /// the text model writes the words directly and each piece is typed as it arrives. Nil when that does
    /// not apply (or there is no text model), so the planner continues as before.
    ///
    /// The text of an item that never showed itself goes to the pill instead (`fill`).
    ///
    /// `afterLiveSpeech`: the note was created while the person spoke, so the whole transcript is the rest
    /// ("e preencha uma lista…"), with no local step of its own before it.
    private func directWriteIfReady(
        transcript: Transcript,
        turnDeadline: ContinuousClock.Instant,
        executedSteps: inout Int,
        generation: UInt64,
        afterLiveSpeech: Bool = false
    ) async -> DirectWriteOutcome? {
        guard let created = turnCreatedItemApplication ?? turnItem?.application else { return nil }
        // Writing into the item this request created never needs the screen; when it does not apply, say why.
        let skipped = { (reason: String) in self.diagnose("direct write skipped reason=\(reason) app=\(created.bundleID ?? "?")") }
        guard let writer = dependencies.router as? any DirectTextWriting else {
            skipped("noWriter")
            return nil
        }
        let plan: DirectWritePlan
        if afterLiveSpeech, transcript.origin.isDeliberate || !transcript.mayBeTheLoudspeaker, turnWithheldKinds.isEmpty,
           let kind = kindOfItem(in: created), ItemApplications.pagesOfText.contains(kind),
           let words = DictatedItem.words(afterTheItem: Self.droppingLeadingConnector(transcript.text)) {
            // "Cria uma nota" ran while they went on: "escrito comprar pão".
            return await fill(created, afterLiveSpeech: true, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation) {
                ItemText(words: words, isDictated: true)
            }
        }
        if afterLiveSpeech {
            guard let instruction = DirectWriteRequest.instruction(fromRemainder: Self.droppingLeadingConnector(transcript.text)) else {
                skipped("notOnlyWriting")
                return nil
            }
            plan = DirectWritePlan(instruction: instruction)
        } else {
            guard let built = writer.directWritingPlan(for: transcript, snapshot: currentObservation?.snapshot) else {
                skipped("notOnlyWriting")
                return nil
            }
            plan = built
        }
        return await fill(created, afterLiveSpeech: afterLiveSpeech, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation) {
            // Only a title attached to the new-item clause itself is typed on the first line.
            itemText(plan, locale: transcript.locale, from: writer)
        }
    }

    /// Types what the text model writes in the field with the focus, piece by piece as it arrives, after `title` when there is
    /// one. `placement`: where in the field the first piece goes. One that takes the place of a text waits to be whole, and so does
    /// one that is asked about. `asked`: what the model was asked; when it excuses itself instead (`WritingExcuse`), that is told on the
    /// pill. `again`: the same text asked for once more.
    private func typeOut(
        title: String?, stream: AsyncThrowingStream<String, Error>?, asked: String, placement: TextPlacement? = nil, isFromScreen: Bool = false,
        isDictated: Bool = false, turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64,
        again: () -> AsyncThrowingStream<String, Error>?
    ) async -> DirectWriteOutcome {
        let takesAPlace = switch placement { case .replacing?, .instead?: true; default: false }
        // From here the pill says the text is being written. The turn is often acting already, for the step that
        // opened the app, and that step's words ("Abrindo …") would otherwise stay up through the whole writing.
        await showActing(detail: SpokenMessages.writing(), expectedGeneration: generation)
        // Where a line break is asked about, the question is one, with all of the text in it.
        let waitsForAll = if takesAPlace || stream == nil { takesAPlace } else { await asksAboutLineBreaksInTheFocus() }
        var buffer = DirectWriteBuffer()
        if let title, !waitsForAll { await buffer.append(stream == nil ? title : title + "\n") }
        // Whether the model wrote anything at all (a title typed from the request is not the model's text).
        let modelWrote = DirectWriteProgress()
        func startPump(_ source: AsyncThrowingStream<String, Error>?, into buffer: DirectWriteBuffer) -> Task<Void, Never> {
            Task {
                // After a title the model's text starts on the next line: blank lines before it are dropped.
                var started = title == nil, failure: (any Error)?
                // What waits: all of it, or its first words, until they are known to be of a text.
                var held = "", reading = WritingExcuse.Reading.open
                do {
                    for try await piece in source ?? AsyncThrowingStream(String.self, { $0.finish() }) {
                        let text = started ? Substring(piece) : piece.drop(while: \.isWhitespace)
                        guard !text.isEmpty else { continue }
                        started = true
                        await modelWrote.mark()
                        guard reading != .text else { await buffer.append(String(text)); continue }
                        held += text
                        guard !waitsForAll, reading == .open else { continue }
                        reading = WritingExcuse.read(held, asked: asked, isWhole: false)
                        if reading == .text { await buffer.append(held) }
                    }
                } catch {
                    failure = error
                }
                if reading != .text, failure == nil || failure is DirectTextCut {
                    if waitsForAll { held = held.trimmingCharacters(in: .whitespacesAndNewlines) }
                    let whole = waitsForAll ? [title, held].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n") : held
                    // An excuse that was cut is still one. Half a text is worth keeping only where nothing gives way to it.
                    if WritingExcuse.read(held, asked: asked, isWhole: true) == .excuse {
                        failure = UntypedText.excuse(held)
                    } else if !whole.isEmpty, failure == nil || !takesAPlace {
                        await buffer.append(whole)
                    }
                }
                await buffer.finish(failure)
            }
        }
        var pump = startPump(stream, into: buffer)
        defer { pump.cancel() }
        // One new try when the model wrote nothing in time: nothing of its text is on the screen, so asking
        // again repeats nothing. The next text model in the list, or the same one on a new connection.
        var lateRetryUsed = false

        var typedCharacters = 0
        var pieces = 0
        var lastAction: Action?
        var isCut = false
        while true {
            guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopped }
            let piece: String?
            do {
                piece = try await buffer.next()
            } catch {
                guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopped }
                if let untyped = error as? UntypedText {
                    await tell(untyped, asked: asked, generation: generation)
                    return .stopped
                }
                // All that came is typed, and it stays.
                if error is DirectTextCut, typedCharacters > 0 {
                    isCut = true
                    break
                }
                let wroteAnything = await modelWrote.wrote
                let lateBeforeAnyText = TextModelRetry.isLate(error) && !wroteAnything
                if lateBeforeAnyText, !lateRetryUsed {
                    lateRetryUsed = true
                    let retried = TextModelRetry.$isSecondAttempt.withValue(true) { again() }
                    if let retried {
                        diagnose("direct write late attempt=1; new try attempt=2 kind=\(TextModelRetry.kind(of: error))")
                        await showActing(detail: TextModelRetry.retryingMessage(), expectedGeneration: generation)
                        pump.cancel()
                        buffer = DirectWriteBuffer()
                        pump = startPump(retried, into: buffer)
                        continue
                    }
                }
                diagnose("direct write failed typed=\(typedCharacters) kind=\(TextModelCallReport.kind(of: error))"
                    + (lateBeforeAnyText && lateRetryUsed ? " attempt=2" : ""))
                launchDetachedTeardownIfActive(generation: generation)
                if lateBeforeAnyText {
                    // A title typed from the request may be on the screen; the model's text is not. Late twice:
                    // the plain sentence; late once with no new try possible: the model's own reason.
                    await publishFailure(
                        error, detail: appText("Não consegui escrever o texto.", "I couldn't write the text."),
                        message: lateRetryUsed ? TextModelRetry.lateAgainMessage() : SpokenMessages.textModelFailure(error, on: system),
                        expectedGeneration: generation
                    )
                } else if typedCharacters == 0 {
                    await publishFailure(
                        error, detail: appText("Não consegui escrever o texto.", "I couldn't write the text."),
                        message: SpokenMessages.textModelFailure(error, on: system), expectedGeneration: generation
                    )
                } else {
                    await presentFailure(SpokenMessages.directWriteStopped(), generation: generation)
                    guard canContinueGeneration(generation) else { return .stopped }
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                }
                await emitTiming(stage: .turnFinished, detail: "error")
                return .stopped
            }
            guard let piece else { break }
            let text = DirectWriteText.cleaned(piece, atStart: typedCharacters == 0)
            guard !text.isEmpty else { continue }
            // The executor would bring the application of a new item back over the one that came to the front meanwhile.
            if let item = turnItem, await dependencies.frontWaiter?.waitUntilFront(item.application, timeout: .zero) == false {
                guard canContinueGeneration(generation) else { return .stopped }
                diagnose("direct write stopped reason=\(FocusRefusal.appNotInFront.rawValue) typed=\(typedCharacters)")
                await stopSinceTheyLeft(hasWritten: typedCharacters > 0, generation: generation)
                return .stopped
            }
            var step = ActionStep(
                id: UUID(),
                action: .typeText(text: text, into: .focused),
                rationale: ActionStep.directWriteRationale,
                origin: .planner,
                provenance: StepProvenance(textFromScreen: isFromScreen, snapshotGeneration: currentObservation?.generation ?? 0)
            )
            if typedCharacters == 0 {
                step.textPlacement = placement
                // What the assistant typed itself is changed as it is written again: with no question. What they dictated is theirs.
                step.takesOnlyItsOwnText = turnOwnTextIsThere && placement.map(isOnlyItsOwn) == true
                if case .instead? = placement, !step.takesOnlyItsOwnText { step.replacesFieldText = true }
                step.isOfAnotherText = placement.map { isOnlyItsOwn($0) && isOfAnotherText($0) } == true
            }
            // The whole write counts as one step of the turn, however many pieces it arrives in.
            var stepCounter = executedSteps
            let flow = await runSingleStep(
                step, turnDeadline: turnDeadline, executedSteps: &stepCounter,
                generation: generation, reobserveAfter: false
            )
            switch flow {
            case .continueTurn:
                if typedCharacters == 0 { diagnoseMark("firstChar") }
                // Kept as theirs: it is no part of the text above it, and no version of it may leave some out.
                if isDictated {
                    turnText?.isDictated = true
                    turnText?.isALineOfItsOwn = true
                }
                if title != nil, stream != nil { turnText?.hasTitle = true }
                typedCharacters += text.count
                pieces += 1
                lastAction = step.action
            case .stopTurnCleanly, .stopTurnLimitReached:
                launchDetachedTeardownIfActive(generation: generation)
                await emitTiming(stage: .turnFinished, detail: flow.isStopTurnLimitReached ? "limit" : "stopped")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return .stopped
            case .stopTurnInterrupted:
                launchDetachedTeardownIfActive(generation: generation)
                return .stopped
            case let .failure(reason, _, _, _) where reason.contains(ExistingTextProtection.lineBreakReason):
                await tell(.maySend(text), asked: asked, generation: generation)
                return .stopped
            case let .failure(_, userMessage, _, _):
                launchDetachedTeardownIfActive(generation: generation)
                await presentFailure(userMessage, generation: generation)
                guard canContinueGeneration(generation) else { return .stopped }
                await emitTiming(stage: .turnFinished, detail: "failed")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return .stopped
            }
        }
        executedSteps += 1
        if let lastAction { await keepWhatIsLeft(after: lastAction) }
        diagnose("direct write done pieces=\(pieces) chars=\(typedCharacters)\(isCut ? " cut" : "")")
        diagnoseMark("written")
        if typedCharacters == 0 {
            launchDetachedTeardownIfActive(generation: generation)
            await presentFailure(SpokenMessages.plannerGaveNoAction(), generation: generation)
            guard canContinueGeneration(generation) else { return .stopped }
            await emitTiming(stage: .turnFinished, detail: "nothing-done")
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
            return .stopped
        }
        if let lastAction, let updated = try? await reobserveForLoop(after: lastAction),
           activeTurnGeneration == generation {
            currentObservation = updated
        }
        if isCut {
            // Read first: the assignment holds the text while it works out what to write in it.
            let isInALine = turnText?.whole.last?.isNewline == false
            turnText?.isCut = isInALine
            launchDetachedTeardownIfActive(generation: generation)
            await presentNotice(SpokenMessages.textStoppedShort(), generation: generation)
        }
        return .finished
    }

    // MARK: - A new item in the application that makes it

    /// What the request's own new-item shortcut finds when it is about to run.
    private enum ItemReadiness {
        /// The application that makes the item is in front, as far as anybody knows.
        case ready
        /// The model goes on (`turnMissingItemNotice`).
        case model
        /// The turn ended here, and the person was told why.
        case ended
    }

    /// Whose the field with the focus is, for a text that goes in the item this request made.
    private enum ItemField {
        /// The item's: empty after the shortcut, or with only what this request typed there.
        case itsOwn
        /// Another application is in front now.
        case elsewhere
        /// The item did not show up.
        case missing
        /// Nobody knows: a document may open on a choice of models, which is for a model that reads the screen to make.
        case unknown
    }

    /// How long a new item may take to open, and how often it is looked for.
    private static let newItemWait: Duration = .milliseconds(1500)
    private static let newItemLook: Duration = .milliseconds(150)

    /// What the request still asks for once its item is made, when that is a title, or a text its own words are enough for.
    private typealias ItemRest = (plan: DirectWritePlan, writer: any DirectTextWriting)

    private func restForItem(of transcript: Transcript) -> ItemRest? {
        guard let writer = dependencies.router as? any DirectTextWriting,
              let plan = writer.directWritingPlan(for: transcript, snapshot: currentObservation?.snapshot),
              plan.titleOnly || !WritingRequest.pointsAtTheScreen(plan.instruction) else { return nil }
        return (plan, writer)
    }

    /// A title alone needs no model call at all. Nil without a text model.
    private func itemText(_ plan: DirectWritePlan, locale: String, from writer: any DirectTextWriting) -> ItemText? {
        guard !plan.titleOnly else { return ItemText(title: plan.title, isDictated: true) }
        let ask = { writer.directTextStream(instruction: plan.instruction, locale: locale, hasTitle: plan.title != nil) }
        return ask().map { ItemText(title: plan.title, stream: $0, asked: plan.instruction, again: ask) }
    }

    /// The new-item shortcut, for an item the words ask for without saying it.
    private func shortcut(for kind: NewItemKind) -> ActionStep? {
        guard let combo = try? KeyCombo(key: "n", modifiers: [.command]) else { return nil }
        var newItem = step(on: .press(combo), origin: .fastPath)
        newItem.rationale = ActionStep.newItemRationale(for: kind)
        return newItem
    }

    /// Sees to it that `step`, when it is the request's own new-item shortcut, runs where the item is made. An application that is not in
    /// front is opened first, by the step that "abre as Notas e cria uma nota" opens it with, and no model is asked. `rest`: what goes
    /// in the item, asked for while the application opens.
    private func placeNewItem(
        _ step: ActionStep, of transcript: Transcript, onlyMakes: Bool, writing rest: ItemRest? = nil,
        turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async -> ItemReadiness {
        guard step.origin == .fastPath, Self.isNewItemShortcut(step.action), step.newItemKind != nil else { return .ready }
        switch await itemPlace(for: step, of: transcript, onlyMakes: onlyMakes, generation: generation) {
        case .here:
            // One that never comes forward is told by the step itself.
            _ = await openedNotReady(before: step, generation: generation)
            return .ready
        case let .model(note, _):
            turnMissingItemNotice = note
            return .model
        case let .elsewhere(application):
            // Over a sound that may have said it, nothing is paid for before the safety gate has seen the first step.
            if let rest, rest.plan.titleOnly || transcript.origin.isDeliberate || !transcript.mayBeTheLoudspeaker {
                turnItemText = itemText(rest.plan, locale: transcript.locale, from: rest.writer)
            }
            return await open(application, for: step, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation)
        }
    }

    /// Opens `application` for the item of `newItem`, with a verdict of its own from the safety gate, and waits until it is in front.
    private func open(
        _ application: FastPathApplication, for newItem: ActionStep,
        turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async -> ItemReadiness {
        let target = Self.reference(to: application)
        var opening = step(on: .openApplication(name: application.displayName), origin: .fastPath)
        opening.rationale = ActionStep.itemPlaceRationale
        turnOpenedApplication = nil
        var result = await runSingleStep(
            opening, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation, picture: false,
            afterwards: AfterStep(after: opening, next: newItem))
        if case .continueTurn = result {
            turnOpenedApplication = turnOpenedApplication ?? target
            if let refusal = await openedNotReady(before: newItem, generation: generation) { result = refusal }
        }
        guard case .continueTurn = result, let opened = turnOpenedApplication else {
            await endWithoutTheItem(newItem, in: target, after: result, generation: generation)
            return .ended
        }
        guard newItem.newItemKind == .message, let probe = dependencies.newItemMenuProbe else { return .ready }
        // The application for e-mail is the one the person chose, and nobody knows what its shortcut makes.
        let title = await commandNMenuTitle(of: opened, from: probe)
        guard !ItemApplications.isMade(.message, by: opened.bundleID, menuItem: title, isMail: true, on: system) else { return .ready }
        turnMissingItemNotice = NewItemPlace.messageNote(application: opened.name)
        return .model
    }

    /// Runs the shortcut of `newItem` in `application`, opened first when it is not in front; nil: in the one that is.
    private func makeItem(
        _ newItem: ActionStep, in application: FastPathApplication?,
        turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async -> ItemReadiness {
        let front = turnOpenedApplication ?? currentObservation?.metadata?.focusedApp ?? currentObservation?.snapshot.app
        guard let target = application.map(Self.reference(to:)) ?? front else { return .model }
        var refusal: StepFlowResult?
        if let application, !Self.sameApplication(front, target) {
            let readiness = await open(application, for: newItem, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation)
            guard case .ready = readiness else { return readiness }
        } else {
            refusal = await openedNotReady(before: newItem, generation: generation)
        }
        let result = if let refusal { refusal } else {
            await runSingleStep(newItem, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation, picture: false)
        }
        guard case .continueTurn = result else {
            await endWithoutTheItem(newItem, in: target, after: result, generation: generation)
            return .ended
        }
        return .ready
    }

    private static func reference(to application: FastPathApplication) -> AppRef {
        AppRef(bundleID: application.bundleID, name: application.displayName, pid: 0)
    }

    /// Waits for the application this turn opened to be in front, and to have a window when it was closed. Not nil: it never came.
    private func openedNotReady(before newItem: ActionStep, generation: UInt64) async -> StepFlowResult? {
        if let refusal = await ensureOpenedApplicationInFront(before: newItem, generation: generation) { return refusal }
        // Started just now, it may be in front before there is a window to make the item in.
        if turnLaunchedIt, !observationIsPartial, let opened = turnOpenedApplication,
           case let .ready(screen)? = await dependencies.observer.readiness(of: opened, forTyping: false), canContinueGeneration(generation) {
            currentObservation = screen
            observationIsPartial = true
        }
        return nil
    }

    /// The item could not be made: the turn ends as `result` asks. A text already on its way is not lost, and is typed nowhere.
    private func endWithoutTheItem(_ newItem: ActionStep, in application: AppRef, after result: StepFlowResult, generation: UInt64) async {
        guard activeTurnGeneration == generation else { return }
        turnItem = newItem.newItemKind.map { NewItemMade(kind: $0, application: application, isLost: true) }
        guard case let .failure(_, message, _, _) = result, let text = turnItemText, text.stream != nil || text.words != nil else {
            turnItemText = nil
            _ = await goesOn(after: result, generation: generation)
            return
        }
        let why = refusedShortcut == nil ? message + " " + SpokenMessages.hereIsTheText() : SpokenMessages.applicationNotOpened(application.name)
        await leaveOnThePill(text, saying: why, orElse: message, generation: generation)
    }

    /// Whose the field with the focus is, after the shortcut that made the item in `application`. A page of text is given the time it
    /// takes to open. `reason`: in the fixed words of the log.
    private func fieldOfItem(in application: AppRef, generation: UInt64) async -> (field: ItemField, reason: FocusRefusal?) {
        guard turnItem?.isLost != true else { return (.missing, .itemNotMade) }
        guard let kind = kindOfItem(in: application), ItemApplications.pagesOfText.contains(kind) else {
            let refusal = emptyEditableFocusRefusal(in: application)
            return (refusal == nil ? .itsOwn : .unknown, refusal)
        }
        guard let refusal = await newItemRefusal(in: application, kind: kind, holding: turnItem?.holds, generation: generation) else { return (.itsOwn, nil) }
        if refusal == .appNotInFront { return (.elsewhere, refusal) }
        return (kind == .note || refusal == .focusNotEmptyText ? .missing : .unknown, refusal)
    }

    /// Nil when only the shortcut is known, sent while the person spoke to an application that nobody knows.
    private func kindOfItem(in application: AppRef) -> NewItemKind? {
        turnItem?.kind ?? (ItemApplications.kinds(madeBy: application.bundleID, on: system).contains(.note) ? .note : nil)
    }

    /// Why the field with the focus is not the one of the new item; nil when it is. Until an item opens, the focus is in the one that was
    /// there, so the screen is read again for a while (`newItemWait`). Not for another application in front, nor for a document that
    /// opened on something else than a text.
    private func newItemRefusal(in application: AppRef, kind: NewItemKind, holding held: String? = nil, generation: UInt64) async -> FocusRefusal? {
        var refusal = observationIsPartial ? .noObservation : emptyEditableFocusRefusal(in: application, holding: held)
        let limit = timeSource.now().advanced(by: Self.newItemWait)
        while let why = refusal, why != .appNotInFront, kind == .note || [.noObservation, .noFocusedField, .focusNotEmptyText].contains(why),
              timeSource.now() < limit {
            guard (try? await timeSource.sleep(min(limit, timeSource.now().advanced(by: Self.newItemLook)))) != nil else { break }
            let screen = try? await dependencies.observer.readNow()
            guard canContinueGeneration(generation) else { break }
            guard let screen else { continue }
            currentObservation = screen
            observationLacksPicture = true
            refusal = emptyEditableFocusRefusal(in: application, holding: held)
        }
        return refusal
    }

    /// Writes what `ask` gives, or what was already asked for, in the item this request made, once the field with the focus is the item's.
    /// While it is not, nothing is typed. Nil when what is there is for a model that reads the screen, or without a text model.
    private func fill(
        _ created: AppRef, afterLiveSpeech: Bool = false,
        turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64, with ask: () -> ItemText?
    ) async -> DirectWriteOutcome? {
        let (field, reason) = await fieldOfItem(in: created, generation: generation)
        guard canContinueGeneration(generation) else {
            launchDetachedTeardownIfActive(generation: generation)
            return .stopped
        }
        if let reason { diagnose("direct write skipped reason=\(reason.rawValue) app=\(created.bundleID ?? "?")") }
        switch field {
        case .itsOwn, .missing:
            break
        case .elsewhere:
            await stopSinceTheyLeft(generation: generation)
            return .stopped
        case .unknown:
            turnItemText = nil
            return nil
        }
        guard let text = turnItemText ?? ask() else {
            diagnose("direct write skipped reason=noTextModel app=\(created.bundleID ?? "?")")
            return nil
        }
        turnItemText = nil
        guard case .itsOwn = field else {
            let kind = kindOfItem(in: created) ?? .note
            await leaveOnThePill(text, saying: SpokenMessages.newItemNotOpened(kind, hasText: true),
                                 orElse: SpokenMessages.newItemNotOpened(kind, hasText: false), generation: generation)
            return .stopped
        }
        diagnose("direct write start app=\(created.bundleID ?? "?")\(afterLiveSpeech ? " source=liveSpeech" : "")"
            + (text.title == nil ? "" : " title=\(text.stream == nil ? "only" : "first")"))
        let held = turnItem?.holds
        let outcome = await typeOut(
            title: text.title ?? text.words, stream: text.stream, asked: text.asked, placement: held == nil ? nil : .ownLine, isFromScreen: text.isFromScreen,
            isDictated: text.isDictated, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation, again: text.again)
        if case .finished = outcome, let typed = turnText?.whole ?? text.title ?? text.words {
            turnItem?.holds = [held, typed].compactMap { $0 }.joined(separator: "\n")
        }
        return outcome
    }

    /// The person, or another application, went elsewhere: nothing more is typed and the request ends.
    private func stopSinceTheyLeft(hasWritten: Bool = false, generation: UInt64) async {
        turnItemText = nil
        launchDetachedTeardownIfActive(generation: generation)
        await presentNotice(SpokenMessages.anotherApplicationInFront(hasWritten: hasWritten), generation: generation)
        guard canContinueGeneration(generation) else { return }
        await emitTiming(stage: .turnFinished, detail: "stopped")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
    }

    /// Whether the turn ended because `step`, words dictated for the item just made, has no such item to go in. They go to the pill,
    /// with the ones of `rest`.
    private func endsWithoutTheItem(_ step: ActionStep, before rest: ArraySlice<ActionStep>, generation: UInt64) async -> Bool {
        guard step.origin == .fastPath, case let .typeText(text, into) = step.action, into == nil || into == .focused,
              let item = turnItem, item.holds == nil, ItemApplications.pagesOfText.contains(item.kind) else { return false }
        let (field, reason) = await fieldOfItem(in: item.application, generation: generation)
        guard canContinueGeneration(generation), let reason else { return false }
        switch field {
        case .itsOwn, .unknown:
            return false
        case .elsewhere, .missing:
            diagnose("step refused action=type origin=fastPath reason=\(reason.rawValue); batch stopped")
        }
        if case .elsewhere = field {
            await stopSinceTheyLeft(generation: generation)
        } else {
            let words = [text] + rest.compactMap { if case let .typeText(text, _) = $0.action { text } else { nil } }
            await leaveOnThePill(ItemText(words: words.joined(separator: "\n"), isDictated: true), saying: SpokenMessages.newItemNotOpened(item.kind, hasText: true),
                                 orElse: SpokenMessages.newItemNotOpened(item.kind, hasText: false), generation: generation)
        }
        return true
    }

    /// The item never showed itself, so nothing is typed anywhere: the text goes whole to the pill, after `message`. With none to show,
    /// `failure` is said. Ends the turn.
    private func leaveOnThePill(_ text: ItemText, saying message: String, orElse failure: String, generation: UInt64) async {
        turnItem?.isLost = true
        turnItemText = nil
        // The person's own words are shown as they were said.
        var shown = text.words ?? ""
        if text.stream != nil {
            await showActing(detail: SpokenMessages.writing(), expectedGeneration: generation)
            shown = await allOf(text, generation: generation).map { AnswerText.whole([text.title, $0].compactMap { $0 }.joined(separator: "\n")) } ?? ""
        }
        await drawing?.value
        launchDetachedTeardownIfActive(generation: generation)
        guard canContinueGeneration(generation) else { return }
        if shown.isEmpty {
            await presentFailure(failure, generation: generation)
        } else {
            await dependencies.overlay.showAnswer(message + "\n" + shown, isComplete: true)
            turnReply = .answered(shown)
            turnText = .init(whole: shown, isFromScreen: text.isFromScreen)
            turnText?.isDictated = text.isDictated
            await speakReply(message, generation: generation)
        }
        guard canContinueGeneration(generation) else { return }
        await emitTiming(stage: .turnFinished, detail: shown.isEmpty ? "failed" : "answered")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
    }

    /// All that the model writes, asked once more when nothing came in time. Nil when it did not end well: half a text is none.
    private func allOf(_ text: ItemText, generation: UInt64) async -> String? {
        var stream = text.stream
        for isSecond in [false, true] {
            guard let source = stream else { return nil }
            var written = ""
            do {
                for try await piece in source { written += piece }
                written = DirectWriteText.cleaned(written, atStart: true).trimmingCharacters(in: .whitespacesAndNewlines)
                return written.isEmpty || WritingExcuse.read(written, asked: text.asked, isWhole: true) == .excuse ? nil : written
            } catch {
                guard !isSecond, written.isEmpty, TextModelRetry.isLate(error), canContinueGeneration(generation) else { return nil }
                stream = TextModelRetry.$isSecondAttempt.withValue(true) { text.again() }
            }
        }
        return nil
    }

    // MARK: - A text for a place the words name

    /// The new item in a place that `transcript` names and wants a text in (`TextPlace`). Nil over sound that may have said it, and when it
    /// names what is never written.
    private func namedPlace(in transcript: Transcript) -> TextPlace? {
        guard transcript.origin.isDeliberate || !transcript.mayBeTheLoudspeaker, turnWithheldKinds.isEmpty else { return nil }
        return FastPathEngine(appResolver: applicationResolver, system: system).textPlace(in: transcript.text)
    }

    /// "Escreve um poema nas notas", "anota nas notas: comprar pão": in a new note, with no model to plan it. With the cursor in one already
    /// it goes there, as any text asked for by voice. False: the request is decided as any other, and nothing was done.
    private func write(
        in place: TextPlace, transcript: Transcript, turnID: UUID,
        turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async -> Bool {
        guard let writer = dependencies.router as? any DirectTextWriting else { return false }
        let isThere = !place.name.isEmpty && WritingPlan.editor(on: currentObservation, named: .named(place.name)) != nil
        var text = ItemText(title: place.title)
        switch place.content {
        case let .words(words):
            (text.words, text.isDictated) = (words, true)
        case .lastText:
            guard !isThere, let last = RecentConversation.writing(
                place.asPut ?? transcript.text, after: turnEarlier, with: FastPathEngine(appResolver: applicationResolver), on: currentObservation?.snapshot)?.text
            else { return false }
            (text.words, text.isFromScreen, text.isDictated) = (last.whole, last.isFromScreen, last.isDictated)
        case let .toWrite(request):
            guard !isThere else { return false }
            text.asked = request
            text.again = { writer.directTextStream(instruction: request, locale: transcript.locale, hasTitle: place.title != nil) }
        }
        guard let newItem = shortcut(for: place.kind) else { return false }
        var application = place.application
        if application == nil, !isThere {
            // "Num documento": in front, or in the application that makes one. Nobody can tell without the menus.
            guard dependencies.newItemMenuProbe != nil else { return false }
            switch await itemPlace(for: newItem, of: transcript, onlyMakes: true, isCertain: true, generation: generation) {
            case .here:
                break
            case let .elsewhere(maker):
                application = maker
            case let .model(note, _):
                await dependencies.router.cancelSpeculation()
                guard canContinueGeneration(generation) else { return true }
                turnRequestedNewItem = place.kind
                turnMissingItemNotice = note
                await handOffToPlanner(transcript: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation)
                return true
            }
        }
        guard canContinueGeneration(generation) else { return true }
        if text.words == nil {
            text.stream = text.again()
            guard text.stream != nil else { return false }
        }
        await dependencies.router.cancelSpeculation()
        guard canContinueGeneration(generation) else { return true }
        diagnose("text asked for a place kind=\(place.kind.rawValue) app=\(isThere ? "cursor" : application?.bundleID ?? "front")")
        await emitTiming(stage: .routeDecided, detail: "write")
        let outcome: DirectWriteOutcome?
        if isThere {
            outcome = await typeOut(title: text.words, stream: nil, asked: text.asked, placement: .ownLine, isDictated: text.isDictated, turnDeadline: turnDeadline,
                                    executedSteps: &executedSteps, generation: generation, again: text.again)
        } else {
            turnRequestedNewItem = place.kind
            turnItemText = text
            switch await makeItem(newItem, in: application, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation) {
            case .ended:
                return true
            case .ready:
                outcome = if let item = turnItem {
                    await fill(item.application, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation, with: { nil })
                } else { nil }
            case .model:
                outcome = nil
            }
        }
        switch outcome {
        case .stopped:
            break
        case .finished:
            guard canContinueGeneration(generation) else { return true }
            launchDetachedTeardownIfActive(generation: generation)
            await emitTiming(stage: .turnFinished, turnID: turnID, detail: "done")
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
        case nil:
            guard canContinueGeneration(generation) else { return true }
            await handOffToPlanner(transcript: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation)
        }
        return true
    }

    /// "Abre as Notas e escreve um poema": the text is for a new item of the application just opened, and never for the one it opened on.
    /// With the cursor in a text there already, that is where the person is writing. `.model`: nothing was done, since that is not what was
    /// asked, or it makes no page of text that way.
    private func makePage(
        for instruction: String, of transcript: Transcript,
        turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async -> ItemReadiness {
        guard turnItem == nil, turnCreatedItemApplication == nil, refusedShortcut == nil, turnMissingItemNotice == nil,
              let opened = turnOpenedApplication,
              transcript.origin.isDeliberate || !transcript.mayBeTheLoudspeaker, turnWithheldKinds.isEmpty,
              let asked = FastPathEngine(appResolver: applicationResolver).writing(in: instruction, afterText: false),
              asked.kind == .compose, asked.isWhole, asked.place == nil else { return .model }
        if Self.sameApplication(turnFrontBefore, opened), WritingPlan.editor(on: currentObservation, named: nil) != nil {
            guard turnRequestedNewItem == nil, let turnID = activeTurnID else { return .model }
            var rest = transcript
            rest.text = instruction
            return await write(asked, about: nil, transcript: rest, turnID: turnID, turnDeadline: turnDeadline,
                               executedSteps: &executedSteps, generation: generation) ? .ended : .model
        }
        guard let writer = dependencies.router as? any DirectTextWriting,
              // Of a kind that the words name, only that one is made.
              let kind = await pageOfText(madeBy: opened), [nil, kind].contains(turnRequestedNewItem),
              canContinueGeneration(generation), let newItem = shortcut(for: kind),
              let text = itemText(DirectWritePlan(instruction: instruction), locale: transcript.locale, from: writer) else { return .model }
        turnRequestedNewItem = kind
        turnItemText = text
        return await makeItem(newItem, in: nil, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation)
    }

    /// The page of text that `application` makes with its new-item shortcut, by the table of the known ones, else by its menu.
    private func pageOfText(madeBy application: AppRef) async -> NewItemKind? {
        let pages: [NewItemKind] = [.note, .document, .file], known = ItemApplications.kinds(madeBy: application.bundleID, on: system)
        guard known.isEmpty else { return pages.first(where: known.contains) }
        guard !ItemApplications.makesNone(application.bundleID), let probe = dependencies.newItemMenuProbe,
              let title = await commandNMenuTitle(of: application, from: probe) else { return nil }
        return pages.first { ItemApplications.menuItem(title, names: $0) }
    }

    /// For the model that plans a request with a new item in it and no local step ("cria uma nota com o resumo desta página"): where the
    /// item is made, when the application in front does not make it.
    private func newItemHint(for transcript: Transcript, generation: UInt64) async -> String? {
        guard let kind = turnRequestedNewItem, ItemApplications.kinds.contains(kind), turnItem == nil, dependencies.newItemMenuProbe != nil,
              let newItem = shortcut(for: kind) else { return nil }
        let heard = FastPathEngine(appResolver: applicationResolver)
            .evaluate(transcript: transcript, sessionOpen: true, snapshot: currentObservation?.snapshot, lastActionLine: nil)
        guard heard.route == .planner, heard.actions.isEmpty, heard.intent == nil, heard.clarification == nil,
              case let .model(note, true) = await itemPlace(for: newItem, of: transcript, onlyMakes: false, generation: generation) else { return nil }
        return note
    }

    private func takesTheWordsOfAnItem(_ field: ScreenElement?, asked request: String) -> Bool {
        guard let field, let app = field.app ?? currentObservation?.snapshot.app else { return false }
        return WritingPlan.isOfAnItem(field, app: app, called: DictatedItem.noun(in: request), isMessage: turnRequestedNewItem == .message)
    }

    // MARK: - The rest of a speech whose beginning ran

    /// What the beginning of the same speech left, for the clause cut right after it, or for the final it was cut from.
    private func takeSpokenPart(for transcript: Transcript) -> SpokenPart? {
        defer { spokenPart = nil }
        guard let spokenPart else { return nil }
        guard transcript.providerID == LiveSpeechCoordinator.clauseProviderID else { return transcript.startedAt < spokenPart.cutAt ? spokenPart : nil }
        // Both are cut as they are said, so the end of the speech between them makes the second one of another.
        let isOver = lastSpeechEnd > spokenPart.cutAt && lastSpeechEnd < transcript.updatedAt
        // Only the silence of the person counts, up to the first of these words: not what this Mac took, nor how long they talk.
        // A video talks on by itself: what may be one is held to the clock.
        let silence = [.person, .caller].contains(currentSpeaker)
            ? transcript.startedAt.timeIntervalSince(spokenPart.doneAt) : transcript.updatedAt.timeIntervalSince(spokenPart.cutAt)
        return !isOver && silence < SpokenPart.silence ? spokenPart : nil
    }

    /// As a turn ends: what a clause made or opened is for the rest of the speech it was cut from.
    private func keepSpokenPart(of transcript: Transcript, generation: UInt64) {
        guard activeTurnGeneration == generation else { return }
        turnItemText = nil
        let opened = refusedShortcut == nil ? turnOpenedApplication : nil
        guard transcript.providerID == LiveSpeechCoordinator.clauseProviderID, turnItem != nil || opened != nil else { return }
        spokenPart = SpokenPart(cutAt: transcript.updatedAt, doneAt: Date(), item: turnItem, opened: opened, launched: turnLaunchedIt,
                                frontBefore: turnFrontBefore, filled: turnEmptyField)
    }

    // MARK: - Text asked for by voice

    /// The last exchanges, for what `transcript` says (`RecentConversation.exchanges(for:)`).
    private func whatCameBefore(_ transcript: Transcript) -> [RecentConversation.Exchange] {
        dependencies.recentRequest.conversation.exchanges(for: transcript, now: timeSource.now(), with: FastPathEngine(appResolver: applicationResolver))
    }

    /// Over sound that may have said it, for a new item, which has to be made first, and when it names what is never written, a request
    /// is not read as one about a text.
    private func mayBeAboutAText(_ transcript: Transcript) -> Bool {
        (transcript.origin.isDeliberate || !transcript.mayBeTheLoudspeaker) && turnRequestedNewItem == nil && turnWithheldKinds.isEmpty
    }

    /// What `transcript` asks of a piece of text, and the one it is about (`RecentConversation.writing`). Nil with nothing to change.
    private func whatIsAskedOfAText(_ transcript: Transcript, on screen: AccessibilitySnapshot? = nil) -> (asked: WritingRequest, text: RecentConversation.Text?)? {
        guard mayBeAboutAText(transcript) else { return nil }
        return RecentConversation.writing(transcript.text, after: turnEarlier, with: FastPathEngine(appResolver: applicationResolver), on: screen)
            .flatMap { $0.asked.kind == .compose || $0.text != nil ? $0 : nil }
    }

    /// The same of the text the person has in the field they are in: only words that are said of a text and of nothing else, or that name
    /// some of its own ("troca amanhã por sexta").
    private func whatIsAskedOfTheirText(_ transcript: Transcript) -> WritingRequest? {
        guard mayBeAboutAText(transcript) else { return nil }
        let engine = FastPathEngine(appResolver: applicationResolver)
        guard let asked = engine.writing(in: transcript.text, afterText: true) else {
            return engine.addition(in: transcript.text, after: turnEarlier.last.flatMap { $0.text == nil ? nil : $0.said })
        }
        return (asked.isOfAText || asked.isOfAPart && asked.swapped != nil) && (asked.kind == .remake || asked.kind == .goOn) ? asked : nil
    }

    /// "Refaz", when it was heard as "e faz" with some text of the assistant's left to do again; nil for any other words.
    private func heardAsRedo(_ transcript: Transcript) -> String? {
        guard mayBeAboutAText(transcript), turnEarlier.contains(where: { $0.text != nil }) else { return nil }
        return FastPathEngine(appResolver: applicationResolver).writing(in: transcript.text, afterText: true)?.meant
    }

    /// "Cria outra", when what came before was a new item ("cria uma nota com um poema"): the request for one more of it, and not for more of
    /// the text in the one that is open. Nil for any other words.
    private func heardAsOneMoreItem(_ transcript: Transcript) -> String? {
        guard mayBeAboutAText(transcript), !turnEarlier.isEmpty else { return nil }
        let engine = FastPathEngine(appResolver: applicationResolver)
        // "Mais curto", said in between, was of its text.
        let earlier = turnEarlier.last { engine.writing(in: $0.said, afterText: true).map { $0.kind == .compose || $0.kind == .put } != false }
        return earlier.flatMap { engine.oneMoreItem(transcript.text, after: $0.said) }
    }

    /// A text to write, to put somewhere, to write again or to go on with, in the field of several lines the person is in
    /// (`WritingPlan`). False: the request is decided as any other, and nothing was done.
    private func write(
        _ asked: WritingRequest, about text: RecentConversation.Text?, transcript: Transcript, turnID: UUID,
        turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async -> Bool {
        let engine = FastPathEngine(appResolver: applicationResolver), instruction = engine.withoutTheCall(transcript.text), locale = transcript.locale
        let writer = dependencies.router as? any DirectTextWriting
        var text = text, there: FieldText?
        let field = WritingPlan.editor(on: currentObservation, named: asked.place)
        if asked.kind == .remake || asked.kind == .goOn, let field { there = await dependencies.executor.text(in: field) }
        // What is written again is what is there now.
        var isThere = false
        if asked.kind != .compose {
            let left = await textThere(text, for: asked)
            isThere = left.isThere
            // One that is gone, or is another by now, has no part to be changed: the words are of what the field holds. So are they after
            // words of the person's own that they changed there since. And a line they dictated has no title: that is of all of the text.
            let isTheirOwn = asked.kind == .remake && left.text.map { text in
                (text.isDictated || text.isOfThePerson) && text.app.map { app in field?.app.map { Self.sameApplication($0, app) } == true } == true
            } == true
            text = (left.isThere ? !(isTheirOwn && WritingRequest.isTitle(asked.part)) : !(asked.isOfAPart || isTheirOwn)) ? left.text : nil
        }
        guard canContinueGeneration(generation) else { return true }
        // "Põe um embaixo do outro", once a word was typed after a list: of all that is there.
        if let layout = asked.layout, let last = text, there != nil, !layout.fits(last.whole) || !last.whole.contains(where: \.isNewline) && last.whole.split(separator: " ").count < 4 { text = nil }
        // "Faz um poema maior", in a note with a title: the poem alone.
        let toChange = asked.kind == .remake && !asked.isOfAPart ? text?.belowItsTitle ?? text : text
        var plan = WritingPlan(asked, about: toChange, on: currentObservation, in: isThere ? there : nil), isTheirs = false
        if let field, let there, let snapshot = currentObservation?.snapshot, let own = WritingPlan(asked, over: there, after: text, in: field, on: snapshot) {
            // One more thing in a list the assistant wrote, which stays its own.
            (plan, isTheirs) = (own, !own.isOf(text))
        }
        // What is there is no list: "bota macarrão no final" is done as any other request.
        if asked.added != nil, plan == .asUsual { return false }
        // In that shape already.
        if case let .type(new, place) = plan, let old = place.givesWay, TextChange.difference(from: old, to: new) == nil {
            await dependencies.router.cancelSpeculation()
            await endTelling(SpokenMessages.nothingToChange(), generation: generation)
            return true
        }
        var whole: String?, stream: AsyncThrowingStream<String, Error>?, placement = TextPlacement.ownLine
        var again: () -> AsyncThrowingStream<String, Error>? = { nil }
        switch plan {
        case .asUsual:
            // The model is not told that it is about the assistant's own text.
            if isTheirs { for index in turnEarlier.indices { turnEarlier[index].text = nil } }
            guard text == nil, !isTheirs, asked.isOrderToWrite, holdsNothing(field, there) else { return false }
            await dependencies.router.cancelSpeculation()
            guard canContinueGeneration(generation) else { return true }
            diagnose("text asked kind=\(asked.kind) reason=noText")
            if asked.kind == .goOn {
                await endAsking(SpokenMessages.writeMoreAboutWhat(), asked: instruction, hint: WritingPlan.hint, generation: generation)
            } else {
                await endTelling(SpokenMessages.noTextToRewrite(), generation: generation)
            }
            return true
        case .model:
            if isTheirs { for index in turnEarlier.indices { turnEarlier[index].text = nil } }
        case let .type(text, place):
            (whole, placement) = (text, place)
        case let .write(place):
            // What the grammar types as it was said, or in a field the words name, is not for the model to write.
            let heard = engine.evaluate(transcript: transcript, sessionOpen: true, snapshot: currentObservation?.snapshot, lastActionLine: nil)
            guard heard.route == .planner, heard.actions.isEmpty, heard.intent == nil, heard.clarification == nil,
                  engine.fieldTyping(in: transcript)?.isCertain != true else { return false }
            again = { writer?.directTextStream(instruction: instruction, locale: locale) }
            stream = again()
            guard stream != nil else { return false }
            placement = place
        case let .rewrite(text, goingOn, place):
            again = { writer?.directTextStream(instruction: instruction, rewriting: text, goingOn: goingOn, locale: locale) }
            stream = again()
            placement = place
        case let .revise(old):
            again = {
                DirectTextWriter.losingNothing(of: old, asked: instruction) {
                    writer?.directTextStream(instruction: instruction, revising: old, isAgain: $0, locale: locale)
                }
            }
            stream = again()
            placement = .instead(of: old)
        case .tooLong:
            await dependencies.router.cancelSpeculation()
            guard canContinueGeneration(generation) else { return true }
            diagnose("text asked kind=\(asked.kind) reason=tooLong")
            await endTelling(SpokenMessages.textTooLongToChange(), generation: generation)
            return true
        }
        if !isTheirs { (turnOwnText, turnOwnTextIsThere) = (text, isThere) }
        await dependencies.router.cancelSpeculation()
        guard canContinueGeneration(generation) else { return true }
        guard whole != nil || stream != nil else {
            let hint: String? = if case let .model(hint) = plan { hint } else { nil }
            turnWritesWhereTheyAre = hint != nil && !isTheirs
            diagnose("text asked of the model kind=\(asked.kind)")
            await handOffToPlanner(transcript: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation, hint: hint)
            return true
        }
        diagnose("text asked kind=\(asked.kind)\(isTheirs ? " of=theirs" : "")")
        await emitTiming(stage: .routeDecided, detail: "write")
        let outcome = await typeOut(title: whole, stream: stream, asked: instruction, placement: placement,
                                    isFromScreen: isTheirs || asked.kind != .compose && text?.isFromScreen == true,
                                    turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation, again: again)
        guard case .finished = outcome, canContinueGeneration(generation) else { return true }
        launchDetachedTeardownIfActive(generation: generation)
        // Nothing was typed, and nothing else would tell that the request was heard.
        if case .type(_, .unlessThere) = plan, turnFoundItsText { await presentNotice(SpokenMessages.alreadyWritten(), generation: generation) }
        guard canContinueGeneration(generation) else { return true }
        await emitTiming(stage: .turnFinished, turnID: turnID, detail: "done")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
        return true
    }

    /// "Make it shorter", "traduz o título", with no text of the assistant's and none in the field they are in: the model that sees the screen
    /// is told that it can be done, and what the one draft in view holds. False: it may be of anything else, and nothing was done.
    private func askToChange(
        _ asked: WritingRequest, transcript: Transcript, turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async -> Bool {
        guard asked.kind == .remake, asked.isOfAText, let snapshot = currentObservation?.snapshot else { return false }
        let mayBeOfAPage = asked.mayBeOf == .page
        var hint = WritingPlan.hint()
        if asked.isOfAPart {
            // A title may be in a field of its own, or be one that nobody can edit.
            guard mayBeOfAPage, WritingRequest.isTitle(asked.part) else { return false }
        } else {
            // "Traduz o texto da página" is of no draft.
            guard asked.isWhole, WritingPlan.editor(on: currentObservation, named: nil).map(WritingPlan.isEmpty) != false else { return false }
            if let draft = WritingPlan.onlyDraft(on: currentObservation), !(mayBeOfAPage && WritingPlan.hasMoreToRead(snapshot, besides: draft)) {
                // One with a secret in it is read by no model.
                guard let there = await dependencies.executor.text(in: draft), asked.fits(there.whole, askedAs: ""), asked.layout?.fits(there.whole) != false,
                      WritingPlan.isFreeToLeave(there.whole) else { return false }
                hint = WritingPlan.hint(toChange: there.whole, in: draft)
            } else if mayBeOfAPage || asked.layout != nil {
                return false
            }
        }
        await dependencies.router.cancelSpeculation()
        guard canContinueGeneration(generation) else { return true }
        diagnose("text in view asked of the model")
        await handOffToPlanner(transcript: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation, hint: hint)
        return true
    }

    /// Whether nothing is there to go on with or to write again: no field, or one that is surely empty.
    private func holdsNothing(_ field: ScreenElement?, _ there: FieldText?) -> Bool {
        if let there { return there.whole.allSatisfy(\.isWhitespace) }
        guard let focused = field ?? (currentObservation?.snapshot).flatMap(FieldFinder.focused) else { return true }
        return WritingPlan.isEmpty(focused)
    }

    /// What the text model wrote is not typed: its words go to the pill, or why nothing changed.
    private func tell(_ untyped: UntypedText, asked: String, generation: UInt64) async {
        switch untyped {
        case .losesSome:
            diagnose("direct write untyped reason=losesSome")
            return await endTelling(SpokenMessages.newTextLeftSomeOut(), isFailure: true, generation: generation)
        case .changesNothing:
            diagnose("direct write untyped reason=changesNothing")
            return await endTelling(SpokenMessages.nothingToChange(), generation: generation)
        case let .maySend(text):
            diagnose("direct write untyped reason=lineBreakMaySend chars=\(text.count)")
            launchDetachedTeardownIfActive(generation: generation)
            await drawing?.value
            guard canContinueGeneration(generation) else { return }
            // In its lines, and all of it: it is there to be copied.
            let whole = AnswerText.whole(text)
            await dependencies.overlay.showAnswer(whole, isComplete: true)
            (turnReply, turnText) = (.answered(AnswerText.visible(text, isComplete: true)), .init(whole: whole, isFromScreen: true))
            // Still of whoever wrote the one it was to take the place of.
            turnText?.isOfThePerson = turnOwnText?.isOfThePerson != false
            turnText?.isDictated = turnOwnText?.isDictated == true
            await speakReply(SpokenMessages.newTextToCopy(), generation: generation)
        case let .excuse(words):
            diagnose("direct write untyped reason=excuse chars=\(words.count)")
            if words.contains("?") { return await endAsking(AnswerText.visible(words, isComplete: true), asked: asked, hint: WritingPlan.hint, generation: generation) }
            launchDetachedTeardownIfActive(generation: generation)
            if let shown = await showAnswer(PlannerAnswer(text: words), isComplete: true, generation: generation) {
                turnReply = .answered(shown)
                await speakReply(shown, generation: generation)
            } else {
                await presentFailure(SpokenMessages.plannerGaveNoAction(), generation: generation)
            }
        }
        guard canContinueGeneration(generation) else { return }
        await emitTiming(stage: .turnFinished, detail: "answered")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
    }

    /// Ends the turn with a few words on the pill, and nothing done.
    private func endTelling(_ message: String, isFailure: Bool = false, generation: UInt64) async {
        launchDetachedTeardownIfActive(generation: generation)
        if isFailure { await presentFailure(message, generation: generation) } else { await presentNotice(message, generation: generation) }
        guard canContinueGeneration(generation) else { return }
        await emitTiming(stage: .turnFinished, detail: isFailure ? "failed" : "nothing-done")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
    }

    /// Whether the microphone opens for the answer to a question that ended the turn. One made to a typed request is read on the pill:
    /// nobody was talking, and a session that lives longer than one request cannot tell it in its configuration.
    private var reopensListening: Bool {
        configuration.reopenListeningOnAsk && turnRequest?.transcript.origin != .typed
    }

    /// Ends the turn with a question of the assistant's own: as after one of the model's, the next request is its answer.
    /// With an `offer`, its titles are for the person alone: what is kept for the model is that it was asked which one.
    private func endAsking(_ question: String, asked request: String, hint: String?, offer: ShownByName.Offer? = nil, generation: UInt64) async {
        let kept = offer == nil ? question : ShownByName.Offer.neutralQuestion
        turnReply = .asked(kept)
        openQuestion = OpenQuestion(request: request, exchanges: [], question: kept, speaker: currentSpeaker,
                                    expiresAt: timeSource.now().advanced(by: Self.openQuestionLifetime), hint: hint, offer: offer)
        await speakReply(question, generation: generation)
        guard canContinueGeneration(generation) else { return }
        await emitTiming(stage: .turnFinished, detail: "ask")
        guard canContinueGeneration(generation) else { return }
        guard reopensListening else {
            launchDetachedTeardownIfActive(generation: generation)
            await presentNotice(question, generation: generation, speak: false)
            guard canContinueGeneration(generation) else { return }
            return await transition(to: .idle, detail: nil, expectedGeneration: generation)
        }
        await transition(to: .listening, detail: question, expectedGeneration: generation)
        guard canContinueGeneration(generation) else { return }
        do {
            try await openMicrophone(locale: configuration.defaultLocale)
        } catch {
            guard canContinueGeneration(generation) else { return }
            await publishFailure(error, detail: appText("Não consegui retomar a escuta.", "I couldn't start listening again."), expectedGeneration: generation)
        }
    }

    /// The words of a step that would type an excuse of the model's where the person asked for a text.
    private func excuse(in step: ActionStep, for request: String) -> PlannerAnswer? {
        guard turnWritesWhereTheyAre, step.origin == .planner else { return nil }
        let text: String? = switch step.action { case let .typeText(text, _): text; case let .setValue(_, value): value; default: nil }
        return text.flatMap { WritingExcuse.read($0, asked: request, isWhole: true) == .excuse ? PlannerAnswer(text: $0) : nil }
    }

    /// No text is glued to the one before it: neither a line dictated right after what the assistant wrote there, nor what the
    /// planner writes where the person is. One that moved the cursor first knows where it types.
    private func apart(_ step: ActionStep, isFirst: Bool) -> ActionStep {
        guard step.textPlacement == nil, !step.replacesFieldText, case let .typeText(text, into) = step.action else { return step }
        let isInTheFocus = into == nil || into == .focused
        var step = step
        if step.origin == .planner {
            let text = String(text.drop(while: \.isNewline))
            guard turnWritesWhereTheyAre, isFirst, !text.isEmpty, let field = WritingPlan.editor(on: currentObservation, named: nil),
                  isInTheFocus || into == .element(field.id) else { return step }
            step.action = .typeText(text: text, into: into)
            step.textPlacement = .ownLine
        } else if step.origin == .fastPath, isInTheFocus, let last = turnEarlier.last(where: { $0.text?.app != nil })?.text, !last.isDictated || last.isALineOfItsOwn,
                  let front = currentObservation?.snapshot.app, Self.sameApplication(last.app, front) {
            step.textPlacement = .beside(last.whole)
        }
        return step
    }

    /// What a line break is in the field that `step` types into, as the gate tells of a text with one in it (`StepGate.lineBreaks`).
    private func lineBreaks(typedBy step: ActionStep, in field: ScreenElement?) async -> LineBreakRule {
        guard case let .typeText(_, into) = step.action else { return LineBreakRule() }
        var sample = step
        // The facts of the place depend on whether Return is pressed there, which a change of the person's own text never says it is.
        sample.action = .typeText(text: "\n", into: into)
        if case .instead? = step.textPlacement { sample.textPlacement = nil }
        let context = await makeGateContext(for: sample, resolvedElement: field, screenTextInPrompt: false)
        return await dependencies.gate.lineBreaks(typedBy: sample, context: context)
    }

    /// Whether the text of `step` may start on a new line, and, for a change in the person's own, whether its line breaks may be typed
    /// as Return. In a box too short for a new line nobody has to ask.
    private func mayBreakTheLine(before step: ActionStep, in field: ScreenElement?) async -> Bool {
        let isTall = (field?.frame?.size.height ?? 0) >= RiskClassifier.tallBox
        switch step.textPlacement {
        case nil: return false
        case .instead?:
            guard case let .typeText(text, _) = step.action, text.contains(where: \.isNewline) else { return false }
        // One that stopped in the middle of a sentence goes on there.
        case let .after(text)? where turnOwnText?.isCut == true && turnOwnText?.whole == text: return false
        default: guard isTall else { return false }
        }
        return await lineBreaks(typedBy: step, in: field).isPlain
    }

    /// Whether a text typed where the person is would be asked about for a line break in it.
    private func asksAboutLineBreaksInTheFocus() async -> Bool {
        let step = ActionStep(id: UUID(), action: .typeText(text: "", into: .focused), rationale: ActionStep.directWriteRationale, origin: .planner)
        return await lineBreaks(typedBy: step, in: implicitFocusedElement(for: step.action, observation: currentObservation)).isAsked
    }

    /// Where `step` goes in the text the person has in `field` (`ExistingTextProtection.place`). Dictation takes the place of nothing they
    /// selected either: only "troca por…" does.
    private func overTheirText(_ step: ActionStep, in field: ScreenElement?) async -> ExistingTextProtection.Place {
        guard step.rationale != ActionStep.directWriteRationale, !step.replacesFieldText, let field, let app = field.app ?? currentObservation?.snapshot.app,
              WritingPlan.isEditor(field, app: app), !WritingPlan.isEmpty(field) else { return .asItIs }
        let isTyped = if case .typeText = step.action { true } else { false }
        switch step.textPlacement {
        case nil, .beside?: break
        default: return .asItIs
        }
        let isDictated = isTyped && step.origin == .fastPath
        guard isDictated || step.origin == .planner, let request = currentRequestText else { return .asItIs }
        let there = await dependencies.executor.text(in: field)
        if isDictated { return there?.selection == nil ? .asItIs : .at(.afterSelected) }
        let engine = FastPathEngine(appResolver: applicationResolver), said = engine.withoutTheCall(request)
        let asked = ExistingTextProtection.Asked(
            said, writing: engine.writing(in: request, afterText: true), mayBeNobody: currentSpeaker == .loudspeaker, cursor: turnCursor,
            before: dependencies.recentRequest.conversation.changes(now: timeSource.now()).map(\.before))
        // An editor that tells nothing of what it holds may still have something selected.
        return ExistingTextProtection.place(for: step.action, over: there ?? FieldText(whole: ""), asked: asked)
    }

    /// Whether what `place` takes the place of is only what the assistant wrote there: whoever talks to it may have that changed, and is not
    /// asked. The person's own words, and what they dictated, never are.
    private func isOnlyItsOwn(_ place: TextPlacement) -> Bool {
        let those = texts(takenBy: place)
        return !those.isEmpty && those.allSatisfy { !$0.isOfThePerson && !$0.isDictated }
    }

    /// Whether the words may be of the text that `place` takes the place of: one written for this very request, the one they were found to be
    /// about, or one in their reach.
    private func isInReach(_ place: TextPlacement) -> Bool {
        texts(takenBy: place).contains { $0 == turnText || $0 == turnOwnText || turnTextsInReach.contains($0) }
    }

    /// Whether the words name a text, and none of those that `place` takes the place of is called that.
    private func isOfAnotherText(_ place: TextPlacement) -> Bool {
        let those = texts(takenBy: place), engine = FastPathEngine(appResolver: applicationResolver)
        return !those.isEmpty && those.allSatisfy { RecentConversation.namesAnother($0, currentRequestText ?? "", with: engine) }
    }

    /// The texts that are all of what `place` takes the place of.
    private func texts(takenBy place: TextPlacement) -> [RecentConversation.Text] {
        let old: String
        switch place {
        case let .instead(text, _), let .replacing(text, _): old = text
        default: return []
        }
        return ([turnText, turnOwnText].compactMap { $0 } + turnTexts).filter { text in
            [text, text.belowItsTitle].contains { $0.map { TextPlacement.isAll($0.whole, of: old) } == true }
        }
    }

    private func textsInReach(of transcript: Transcript) -> Set<RecentConversation.Text> {
        let now = timeSource.now(), engine = FastPathEngine(appResolver: applicationResolver)
        return Set(turnTexts.filter { RecentConversation.mayChange($0, transcript.text, now: now, with: engine) })
    }

    /// What the model selected for a step that got no yes is let go: they may type next, over all of their text.
    private func selectWhatWasSelected() async {
        guard let before = turnSelectionBefore else { return }
        turnSelectionBefore = nil
        await dependencies.executor.selectAgain(before.text, in: before.field)
    }

    /// Whether `step` is a Return of the model's that would fall in a text: after a field of a bar, with the focus back there, or over what
    /// is selected, which it would erase.
    private func returnFallsInTheText(_ step: ActionStep, focused: ScreenElement?) async -> Bool {
        guard case let .press(combo) = step.action, step.origin == .planner, combo.key == "return", combo.modifiers.isSubset(of: [.shift]),
              let focused, ExistingTextProtection.isMultiline(focused) else { return false }
        if let filled = turnFilledField { return ElementIdentity.mismatch(approved: filled, live: focused, approvedValueIsRedacted: true) != nil }
        // In the box of a chat it sends what is there, whatever is selected; and what the model went and selected it means to change.
        guard turnCursor != .selecting, (focused.frame?.size.height ?? 0) >= RiskClassifier.tallBox else { return false }
        return await dependencies.executor.text(in: focused)?.selection != nil
    }

    /// What was typed into a field of several lines is what the next request may be about. Text that was there before is the
    /// person's, and is not kept as the assistant's.
    private func keepTyped(_ step: ActionStep, into field: ScreenElement?, result: ActionExecutionResult, frontApplication: AppRef?) {
        if case .wait = step.action { return }
        let last = turnTextField
        turnTextField = nil
        guard let field, let app = field.app ?? frontApplication, WritingPlan.isEditor(field, app: app) else { return }
        let typed = last == nil || turnText?.app != app ? nil : turnText
        var kept = RecentConversation.Text(whole: "", app: app, isFromScreen: step.provenance?.textFromScreen == true), start = result.typedFrom
        switch step.action {
        case let .typeText(text, into):
            kept.whole = text
            switch step.textPlacement {
            case let .after(before)? where result.foundItsText == true && before == turnOwnText?.whole:
                let between = step.mayBreakTheLine ? TextPlacement.separator(after: before) : " "
                kept.whole = before.trimmingCharacters(in: .whitespacesAndNewlines) + between + text
                kept.isOfThePerson = turnOwnText?.isOfThePerson == true || turnOwnText?.isDictated == true
                kept.hasTitle = turnOwnText?.hasTitle == true
                start = turnOwnText?.start
            case let .replacing(old, _)? where result.foundItsText == true && old == turnOwnText?.belowItsTitle?.whole,
                 let .instead(old, _)? where turnOwnText?.isOfThePerson == false && turnOwnText?.isDictated == false && old == turnOwnText?.belowItsTitle?.whole:
                // The title is still above it.
                guard let own = turnOwnText else { break }
                kept.whole = own.whole.dropLast(old.count) + text
                (kept.hasTitle, start) = (true, own.start)
            case let .instead(old, _)?:
                kept.isOfThePerson = turnOwnText?.isOfThePerson ?? !isOnlyItsOwn(.instead(of: old))
                (kept.isDictated, kept.isALineOfItsOwn) = (turnOwnText?.isDictated == true, turnOwnText?.isALineOfItsOwn == true)
                kept.hasTitle = turnOwnText?.keepsATitle(as: text) == true
            case nil where typed != nil && (into == nil || into == .focused || field.id == last):
                guard let typed else { break }
                kept.whole = typed.whole + text
                kept.isFromScreen = kept.isFromScreen || typed.isFromScreen
                (kept.isDictated, kept.isOfThePerson, kept.isAdded, kept.hasTitle) = (typed.isDictated, typed.isOfThePerson, typed.isAdded, typed.hasTitle)
                kept.isALineOfItsOwn = typed.isALineOfItsOwn
                start = turnTextPlace?.start
            case nil, .beside?, .afterSelected?, .apart?, .ownLine?, .atTop?, .atEnd?:
                (kept.isDictated, kept.isAdded) = (step.origin == .fastPath, step.textPlacement == .apart)
            case .after?, .replacing?, .unlessThere?, .cursor?:
                break
            }
        case let .press(combo):
            // Between two lines of the same text.
            guard let typed, combo.key == "return", combo.modifiers.isSubset(of: [.shift]) else { return }
            (kept, start) = (typed, turnTextPlace?.start)
            kept.whole += "\n"
        case let .setValue(_, value) where WritingPlan.isEmpty(field):
            (kept.whole, start) = (value, 0)
        case let .setValue(_, value):
            // All of the text, as they asked for it to be: theirs still, unless all of it was the assistant's.
            guard case let .instead(old, _)? = step.textPlacement else { return }
            (kept.whole, kept.isOfThePerson, start) = (value, !isOnlyItsOwn(.instead(of: old)), 0)
            if let said = turnEarlier.last(where: { $0.text.map { $0.isDictated && TextPlacement.isAll($0.whole, of: old) } == true })?.text {
                (kept.isDictated, kept.isALineOfItsOwn) = (true, said.isALineOfItsOwn)
            }
        default:
            return
        }
        turnText = kept
        turnTextField = field.id
        turnTextPlace = (field, start)
        turnFoundItsText = result.foundItsText == true
    }

    // MARK: - A text as it was before a change

    /// Whether `action` may change a text by itself. A Return may send it: what is gone from the box then is no change to go back from.
    private static func changesAText(_ action: Action) -> Bool {
        switch action {
        case .typeText, .setValue: true
        case let .press(combo): DeletingKeyGuard.deletes(combo) || combo.isPaste || combo.key == "x" && combo.modifiers == [.command]
        default: false
        }
    }

    private func keepWhatIsThere(before step: ActionStep, in field: ScreenElement?) async {
        guard turnChange == nil, turnChangesLeft == nil, Self.changesAText(step.action),
              let field = field ?? WritingPlan.editor(on: currentObservation, named: nil), let app = field.app ?? currentObservation?.snapshot.app,
              WritingPlan.isEditor(field, app: app), !WritingPlan.isEmpty(field), let there = await dependencies.executor.text(in: field) else { return }
        turnChange = (field, ChangedText.Place(app: app, field: field, on: currentObservation?.snapshot, holding: there.whole), there.whole, nil)
    }

    /// Read right after the step, before the person types any more.
    private func keepWhatIsLeft(after action: Action) async {
        guard let field = turnChange?.field, Self.changesAText(action) else { return }
        turnChange?.after = await dependencies.executor.text(in: field)?.whole
    }

    /// The changes there are to go back from, with the one this turn made; nil when it made none, and none at all when nobody knows what it left.
    private func changesOfTheText(after earlier: [ChangedText]) -> [ChangedText]? {
        guard let turnChange else { return nil }
        guard let after = turnChange.after else { return [] }
        guard after != turnChange.before else { return nil }
        let text = turnTexts.last { $0.app.map { Self.sameApplication($0, turnChange.place.app) } == true && turnChange.before.contains($0.whole) }
        guard var change = ChangedText(before: turnChange.before, after: after, at: turnChange.place, text: text) else { return [] }
        change.begins = turnRequest.flatMap { FastPathEngine(appResolver: applicationResolver).writing(in: $0.transcript.text, afterText: true) }?.kind == .compose
        return earlier + [change]
    }

    /// Puts back the text there was before the last change, or before all of them, with no model. Only what the assistant put there goes away,
    /// so nobody is asked. False: it is none of the texts it left there, and the request is decided as any other.
    private func putBack(
        _ going: GoingBack, turnID: UUID, turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async -> Bool {
        let changes = dependencies.recentRequest.conversation.changes(now: timeSource.now())
        guard let field = WritingPlan.editor(on: currentObservation, named: nil), let app = field.app ?? currentObservation?.snapshot.app,
              let there = await dependencies.executor.text(in: field)?.whole, let before = ChangedText.goBack(
                  going, from: there, in: ChangedText.Place(app: app, field: field, on: currentObservation?.snapshot, holding: there), after: changes) else { return false }
        await dependencies.router.cancelSpeculation()
        guard canContinueGeneration(generation) else { return true }
        diagnose("text put back changes=\(changes.count - before.left.count)")
        await emitTiming(stage: .routeDecided, detail: "putBack")
        // With the step refused or stopped, there is as much to go back from as before.
        turnChangesLeft = changes
        var step = ActionStep(
            id: UUID(), action: .typeText(text: before.whole, into: .focused), rationale: ActionStep.directWriteRationale, origin: .planner,
            provenance: StepProvenance(textFromScreen: true, snapshotGeneration: currentObservation?.generation ?? 0))
        // In a box left empty too: the lines it had go back as lines, and never as a Return that sends the first one.
        (step.textPlacement, step.takesOnlyItsOwnText) = (.instead(of: ChangedText.isBlank(there) ? "" : there), true)
        let result = await runSingleStep(step, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation, reobserveAfter: false)
        guard await goesOn(after: result, generation: generation) else { return true }
        turnChangesLeft = before.left
        // "Mais curto", said next, is of the text that is there again, and that one is whose it was.
        turnText = before.text ?? turnText.map { typed in
            var text = typed
            text.isOfThePerson = true
            return text
        }
        turnTextPlace = (field, nil)
        launchDetachedTeardownIfActive(generation: generation)
        guard canContinueGeneration(generation) else { return true }
        await emitTiming(stage: .turnFinished, turnID: turnID, detail: "done")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
        return true
    }

    /// The assistant's text that `asked` is about, as the field holds it now. When the last one is gone ("desfaz"), the one before it that
    /// is still there; and `text`, as it was typed, when none is (`isThere`), or when it was only shown.
    private func textThere(_ text: RecentConversation.Text?, for asked: WritingRequest) async -> (text: RecentConversation.Text?, isThere: Bool) {
        let texts = turnEarlier.compactMap(\.text), last = text.flatMap(texts.lastIndex) ?? texts.count
        var candidates = [text].compactMap { $0 }
        // One the person dictated is theirs, and only the request that is about it changes it.
        candidates += texts[..<last].reversed().filter { !$0.isDictated && WritingRequest.isSame(asked.pointed ?? asked.noun, as: $0.noun) != false && asked.fits($0.whole, askedAs: "") }
        for var one in candidates {
            guard let left = await textLeft(of: one) else { continue }
            one.whole = left.whole
            return (one, true)
        }
        return (text, text?.app == nil)
    }

    /// Whether `text`, which `asked` would be about, is in another note, another tab or another field, and the one the person is in holds
    /// another text: the words are then of what is there. One they changed with their own hands is still that text, told by most of its words.
    private func isElsewhere(_ text: RecentConversation.Text, for asked: WritingRequest) async -> Bool {
        guard asked.kind == .remake || asked.kind == .goOn, text.app != nil, let field = WritingPlan.editor(on: currentObservation, named: asked.place),
              let there = await dependencies.executor.text(in: field), !there.whole.allSatisfy(\.isWhitespace) else { return false }
        let left = await textThere(text, for: asked)
        guard left.isThere, let own = left.text else { return !TextChange.isMostly(text.whole, in: there.whole) }
        return TextPlacement.isOfAnother(own.whole, from: own.start, in: there.whole, cursor: there.selected?.upperBound)
    }

    /// The assistant's text that `typed` may be more of ("põe protetor também", below a list): the last one of the same application. Nil when
    /// the request was for another text, and when the words are the person's own.
    private func textBefore(_ typed: RecentConversation.Text, asked request: String) -> RecentConversation.Text? {
        guard !typed.isDictated, typed.app != nil, let last = turnEarlier.last(where: { $0.text?.app == typed.app && $0.text?.isDictated == false })?.text else { return nil }
        let writing = RecentConversation.writing(request, after: turnEarlier, with: FastPathEngine(appResolver: applicationResolver))
        return writing?.asked.kind == .compose ? nil : last
    }

    /// `text` as the field it was typed in holds it (`StepExecutor.textLeft`), together with the `earlier` one it goes on with. `place`: it
    /// was typed there just now. A field may have taken its name from its first line since, and be told only as it was last read.
    private func textLeft(
        of text: RecentConversation.Text, with earlier: String? = nil, typedIn place: (field: ScreenElement, start: Int?)? = nil
    ) async -> TextLeft? {
        guard let app = text.app else { return nil }
        let corrections: TypedText.Corrections = place.map { .justTyped(from: $0.start) } ?? .aWord
        for field in [place?.field, WritingPlan.editor(on: currentObservation, named: nil)].compactMap({ $0 })
        where field.app.map({ Self.sameApplication($0, app) }) != false {
            if let left = await dependencies.executor.textLeft(of: text.whole, with: earlier, in: field, allowing: corrections) { return left }
        }
        return nil
    }

    // MARK: - State, Timing & Helpers

    private func transition(
        to newState: AgentState,
        detail: String?,
        expectedGeneration: UInt64? = nil,
        drawsBehind: Bool = false
    ) async {
        if let expectedGeneration, activeTurnGeneration != expectedGeneration {
            return
        }
        guard state != newState else {
            return
        }
        state = newState
        // The person's words of a finished turn are not the request of whatever runs next.
        if newState == .idle { currentRequestText = nil }
        stateSequence &+= 1
        let sequence = stateSequence
        await dependencies.eventBus.publish(.stateChanged(newState))
        if newState == .interrupted { drawing?.cancel() }
        if !drawsBehind { await drawing?.value }
        // Only push overlay update if a newer state transition did not supersede this one.
        if stateSequence == sequence {
            lastOverlayDetail = detail
            let overlay = dependencies.overlay
            if drawsBehind {
                drawBehind { await overlay.show(state: newState, detail: detail) }
            } else {
                await overlay.show(state: newState, detail: detail)
            }
        }
    }

    /// Draws after everything already being drawn, without anybody waiting. Whatever goes on the pill later waits for
    /// `drawing` first, so nothing old is ever put over it.
    private func drawBehind(_ draw: @escaping @Sendable () async -> Void) {
        let before = drawing
        drawing = Task {
            await withTaskCancellationHandler { await before?.value } onCancel: { before?.cancel() }
            await draw()
        }
    }

    /// Acting, with `detail` in the pill. `transition` reaches the pill only on a change of state, so while the
    /// turn is already acting this replaces the words of the step that started it.
    /// Thinking, with `detail` in the pill (the new try after a late answer). Same reason as `showActing`: while the
    /// turn already thinks, `transition` would not reach the pill.
    private func showThinking(detail: String?, expectedGeneration: UInt64) async {
        await drawing?.value
        guard activeTurnGeneration == expectedGeneration else { return }
        guard state == .thinking else {
            await transition(to: .thinking, detail: detail, expectedGeneration: expectedGeneration)
            return
        }
        stateSequence &+= 1
        lastOverlayDetail = detail
        await dependencies.overlay.show(state: .thinking, detail: detail)
    }

    private func showActing(detail: String, expectedGeneration: UInt64) async {
        await drawing?.value
        guard activeTurnGeneration == expectedGeneration else { return }
        guard state == .acting else {
            await transition(to: .acting, detail: detail, expectedGeneration: expectedGeneration)
            return
        }
        // A transition still in flight must not put its older words back over these.
        stateSequence &+= 1
        lastOverlayDetail = detail
        await dependencies.overlay.show(state: .acting, detail: detail)
    }

    private func triggerPostExecutionInterrupt(source: InterruptSource, isHalfway: Bool, generation: UInt64) async {
        guard activeTurnGeneration == generation else { return }
        activeTurnGeneration &+= 1
        endVerification()
        interruptedResetTask?.cancel()
        interruptedResetTask = nil
        diagnose("interrupted source=\(source.rawValue) reason=duringAction")
        await dependencies.eventBus.publish(.interrupted(source))
        await transition(to: .interrupted, detail: Self.interruptDetail(for: source))
        if isHalfway { await showStoppedHalfway() }
        await dependencies.voice.stopSpeaking()
        scheduleInterruptedReset()
    }

    /// Half of a change is on the screen: how to have the old text back matters more than anything else the pill says.
    private func showStoppedHalfway() async {
        await drawing?.value
        await dependencies.overlay.show(state: .error, detail: SpokenMessages.stoppedHalfway())
    }

    private func scheduleInterruptedReset(hold: Duration? = nil) {
        interruptedResetTask?.cancel()
        let resetClock = timeSource
        let resetDeadline = resetClock.now().advanced(by: hold ?? configuration.interruptedDisplayDuration)
        let expectedSequence = stateSequence
        interruptedResetTask = Task { [weak self] in
            do {
                try await resetClock.sleep(resetDeadline)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.finishInterruptedWindow(expectedSequence: expectedSequence)
        }
    }

    private func finishInterruptedWindow(expectedSequence: UInt64) async {
        guard state == .interrupted, stateSequence == expectedSequence else { return }
        await transition(to: .idle, detail: nil)
    }

    private func cancelActiveTurnAndWait() async {
        activeTurnGeneration &+= 1
        endVerification()
        let task = activeTurnTask
        activeTurnTask = nil
        resolvePendingConfirmation(.cancelled)
        task?.cancel()
        drawing?.cancel()
        if let task {
            await task.value
        }
        turnStoppedHalfway = false
    }

    /// Writes the answer on the pill; returns what was shown, nil when there was nothing to show (yet).
    @discardableResult
    private func showAnswer(_ answer: PlannerAnswer, isComplete: Bool, generation: UInt64) async -> String? {
        let text = AnswerText.visible(answer.text, isComplete: isComplete)
        await drawing?.value
        guard !text.isEmpty, canContinueGeneration(generation) else { return nil }
        await dependencies.overlay.showAnswer(text, isComplete: isComplete)
        return text
    }

    private func presentFailure(_ message: String, spoken: String? = nil, generation: UInt64) async {
        await drawing?.value
        guard canContinueGeneration(generation) else { return }
        await dependencies.overlay.show(state: .error, detail: message)
        await speakReply(spoken ?? message, generation: generation)
    }

    /// Words for the person that are not a failure: written on the pill and spoken, so the voice being off
    /// (or text mode) never hides them. `.interrupted` is read for ~3 s by the pill, `.error` for longer.
    private func presentNotice(
        _ message: String, spoken: String? = nil, generation: UInt64, state shown: AgentState = .interrupted, speak: Bool = true
    ) async {
        await drawing?.value
        guard canContinueGeneration(generation) else { return }
        await dependencies.overlay.show(state: shown, detail: message)
        if speak { await speakReply(spoken ?? message, generation: generation) }
    }

    private func speakReply(_ text: String, generation: UInt64) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, activeTurnGeneration == generation else { return }
        await dependencies.eventBus.publish(.assistantSpeech(trimmed))
        guard configuration.speakReplies && !configuration.silentMode else { return }
        guard !Task.isCancelled, activeTurnGeneration == generation else { return }
        speakingNow = trimmed
        try? await dependencies.voice.speak(trimmed, voice: nil, locale: configuration.defaultLocale)
        if speakingNow == trimmed { speakingNow = nil }
    }

    // speakTerminalReply removed (R6/L-R5-6): it had no callers. The watchdog publishes its
    /// terminal notice inline and speaks it via the bounded detached cleanup below.
    private func nextTerminalCleanupToken() -> UInt64 {
        terminalCleanupToken &+= 1
        return terminalCleanupToken
    }

    /// Runs terminal cleanup under a short budget. The operation races its own timeout; on
    /// expiry the loser is abandoned (cancelled, never awaited), so a dependency that ignores
    /// cancellation for ~600 ms cannot stretch the turn past its deadline. The token check on
    /// this actor fences the completion: nothing here mutates coordinator state, and a stale
    /// token late wakeup is dropped instead of touching a newer turn.
    /// Registers a detached cleanup task so a new turn / interrupt can cancel it (L-R5-3).
    private func trackTerminalCleanup(_ task: Task<Void, Never>) {
        pendingTerminalCleanups.append(task)
    }

    /// Fences off every detached terminal cleanup still in flight: bumps the token so any
    /// late step drops out on the actor fence, and cancels the tasks themselves so a cleanup
    /// abandoned by its budget race stops waiting instead of reaching the shared ports after
    /// the new turn has started (L-R5-3). Called when a new turn opens (`beginListening`,
    /// `processIncomingTranscript`) and in `interrupt`.
    private func invalidateTerminalCleanups() {
        terminalCleanupToken &+= 1
        let pending = pendingTerminalCleanups
        pendingTerminalCleanups.removeAll()
        for task in pending { task.cancel() }
        noticeSpeech?.cancel()
    }

    /// Whether `generation` may still produce effects (speech, transitions, teardown)
    /// right now: the task is alive, the generation is still the active one, and it
    /// was not expired by the watchdog. Checked after every suspension point on the
    /// terminal paths (L-R7-2) so an abandoned turn never touches the next turn.
    private func canContinueGeneration(_ generation: UInt64) -> Bool {
        !Task.isCancelled
            && activeTurnGeneration == generation
            && !expiredTurnGenerations.contains(generation)
    }

    /// Launches the detached observer teardown used by every terminal path (L-R5-3): the turn
    /// concludes without awaiting it, the operation runs under the 100 ms budget
    /// (`runBoundedTerminalCleanup`), and the token fences any late step from a newer turn.
    /// Launches only when `generation` is still the active, unexpired turn (L-R6-1):
    /// an abandoned turn must never mint a cleanup token nor call
    /// `endActiveObservation()` inside a newer turn.
    private func launchDetachedTeardownIfActive(generation: UInt64) {
        guard activeTurnGeneration == generation,
              !expiredTurnGenerations.contains(generation) else { return }
        launchDetachedObserverTeardown(token: nextTerminalCleanupToken())
    }

    private func launchDetachedObserverTeardown(token: UInt64) {
        tornDownGeneration = activeTurnGeneration
        let observer = dependencies.observer
        let budget = configuration.terminalCleanupTimeout
        trackTerminalCleanup(Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await self.runBoundedTerminalCleanup(
                token: token,
                budget: budget,
                teardown: { await observer.endActiveObservation() }
            )
        })
    }

    private func runBoundedTerminalCleanup(
        token: UInt64,
        budget: Duration,
        teardown: @escaping @Sendable () async -> Void
    ) async {
        // Actor-isolated fence: a cleanup superseded by a newer token before it even starts
        // is dropped, and a completion that wakes after a newer cleanup was minted is ignored.
        // The operation itself only touches the injected observer port, never state.
        guard terminalCleanupToken == token, !Task.isCancelled else { return }
        let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
        let cleanupClock = timeSource
        let cleanupDeadline = cleanupClock.now().advanced(by: budget)
        let work = Task.detached(priority: .userInitiated) {
            await teardown()
            continuation.yield(true)
        }
        let timer = Task.detached(priority: .userInitiated) {
            do {
                try await cleanupClock.sleep(cleanupDeadline)
                continuation.yield(false)
            } catch {
                // Cancelled because cleanup finished first; nothing to abandon.
            }
        }
        await withTaskCancellationHandler {
            for await _ in stream { break }
        } onCancel: {
            work.cancel()
            timer.cancel()
        }
        work.cancel()
        timer.cancel()
        continuation.finish()
        guard terminalCleanupToken == token, !Task.isCancelled else { return }
    }

    private func emitSpeechEndedOnce(detail: String) async {
        guard activeTurnClock != nil else { return }
        if activeTurnClock?.sawSpeechEnded == true { return }
        activeTurnClock?.sawSpeechEnded = true
        if activeTurnClock?.speechEndedAt == nil {
            activeTurnClock?.speechEndedAt = ContinuousClock().now
        }
        await emitTiming(stage: .speechEnded, detail: detail)
    }

    private func publishFailure(
        _ error: Error,
        detail: String,
        message specificMessage: String? = nil,
        expectedGeneration: UInt64? = nil
    ) async {
        let wrapped: VersaillesError
        if let existing = error as? VersaillesError {
            wrapped = existing
        } else if error is TextModelTimedOut {
            wrapped = .timeout
        } else {
            wrapped = .providerUnavailable(String(describing: error))
        }
        await dependencies.eventBus.publish(.failure(wrapped))
        // Associated values can contain provider responses or system diagnostics.
        let genericMessage = switch wrapped {
        case .network: appText("Confira sua conexão com a internet.", "Check your internet connection.")
        case .timeout: appText("A resposta demorou demais.", "The answer took too long.")
        case .http(401, _), .http(403, _): appText("Confira seu acesso ao serviço.", "Check your access to the service.")
        case .http(429, _): appText("Aguarde um pouco e tente de novo.", "Wait a moment and try again.")
        case .http: appText("O serviço não respondeu como esperado.", "The service didn't respond as expected.")
        case .permissionDenied(.microphone): appText("Permita o acesso ao microfone.", "Allow access to the microphone.")
        case .permissionDenied(.screenRecording): appText("Permita a gravação da tela.", "Allow screen recording.")
        case .permissionDenied: appText("Confira as permissões do Versailles.", "Check Versailles's permissions.")
        case .elementNotFound: appText("Não encontrei esse item na tela.", "I couldn't find that item on the screen.")
        default: detail
        }
        let message = specificMessage ?? genericMessage
        await transition(to: .error, detail: message, expectedGeneration: expectedGeneration)
    }

    private func emitTiming(stage: LoopTimingStage, turnID: UUID? = nil, detail: String? = nil) async {
        // Timing markers are emitted only while their real turn clock exists. Dropping late or
        // orphaned markers is better than fabricating a zero elapsed measurement.
        guard let clock = activeTurnClock, turnID == nil || turnID == clock.turnID else { return }
        if stage == .turnFinished {
            guard !finishedTurnIDs.contains(clock.turnID) else { return }
            finishedTurnIDs.insert(clock.turnID)
            await rememberTurn(ending: detail)
        }
        await timingBus.publish(clock.makeEvent(stage: stage, detail: detail))
    }

    private func validateElementReferenceGeneration(
        in action: Action,
        stepProvenance: StepProvenance?,
        observation: ObservationUpdate?
    ) throws {
        let referenced = Self.elementReferences(in: action)
        guard !referenced.isEmpty else { return }
        // Fail-closed: an element-referencing step without provenance has no snapshot
        // evidence — a recycled element id in a newer generation would execute blind.
        // Steps with no element reference (points, keys, waits) are unaffected.
        guard let stepProvenance else {
            throw ScreenObserverError.staleElementReference(
                element: referenced[0],
                referenceGeneration: 0,
                currentGeneration: observation?.generation ?? 0
            )
        }
        let referenceGeneration = stepProvenance.snapshotGeneration
        let currentGeneration = observation?.generation ?? 0
        // Fail-closed on unknown generation (L-R4-1): zero or missing on either side means the
        // producer/observer has no generation awareness, so equality can never prove freshness --
        // an element id may already have been recycled. Same throw as the nil-provenance case.
        guard referenceGeneration > 0, currentGeneration > 0,
              referenceGeneration == currentGeneration else {
            throw ScreenObserverError.staleElementReference(
                element: referenced[0],
                referenceGeneration: referenceGeneration,
                currentGeneration: currentGeneration
            )
        }
    }

    /// Resolves the accessibility-focus target for type/press actions that carry no explicit
    /// target. If the planner-facing snapshot pruned the focused element, synthesize a minimal
    /// element from the observation layer's raw metadata; raw role and owner are enough for fail-closed
    /// secure-field and own-UI classification in the gate.
    private func implicitFocusedElement(
        for action: Action,
        observation: ObservationUpdate?
    ) -> ScreenElement? {
        guard Self.targetsFocusedElement(action) else { return nil }
        let snapshot = observation?.snapshot
        let focusedMetadata = observation?.metadata?.focusedElement
        let focusedID = focusedMetadata?.id ?? snapshot?.focusedElement
        if let focusedID,
           let element = snapshot?.elements.first(where: { $0.id == focusedID }) {
            return element
        }
        guard let focusedMetadata else { return nil }

        let rawRole = focusedMetadata.rawRole ?? (focusedMetadata.isSecure ? "AXSecureTextField" : "AXUnknown")
        let normalizedRole = rawRole.lowercased()
        let role: ElementRole
        if normalizedRole.contains("securetextfield") || normalizedRole.contains("textfield") {
            role = .textField
        } else if normalizedRole.contains("textarea") {
            role = .textArea
        } else if normalizedRole.contains("button") {
            role = .button
        } else {
            role = .other
        }
        return ScreenElement(
            id: focusedMetadata.id,
            role: role,
            rawRole: rawRole,
            subrole: focusedMetadata.subrole,
            frame: nil,
            isEnabled: true,
            isFocused: true,
            actions: [],
            app: focusedMetadata.owner
        )
    }

    private func resolveAndValidateElementReferences(
        in action: Action,
        snapshot: AccessibilitySnapshot?
    ) throws -> ScreenElement? {
        let referenced = Self.elementReferences(in: action)
        if !referenced.isEmpty {
            guard let snapshot else {
                throw VersaillesError.elementNotFound(referenced[0])
            }
            var firstResolved: ScreenElement?
            for id in referenced {
                guard let match = snapshot.elements.first(where: { $0.id == id }) else {
                    throw VersaillesError.elementNotFound(id)
                }
                if firstResolved == nil {
                    firstResolved = match
                }
            }
            return firstResolved
        }

        if Self.targetsFocusedElement(action),
           let focusedID = snapshot?.focusedElement {
            return snapshot?.elements.first(where: { $0.id == focusedID })
        }
        return nil
    }

    private static func elementReferences(in action: Action) -> [ElementID] {
        func element(of target: ActionTarget) -> ElementID? {
            guard case let .element(id) = target else { return nil }
            return id
        }
        switch action {
        case let .click(target, _, _):
            return element(of: target).map { [$0] } ?? []
        case let .scroll(target, _, _):
            return element(of: target).map { [$0] } ?? []
        case let .typeText(_, target):
            guard let target, let id = element(of: target) else { return [] }
            return [id]
        case let .performElementAction(id, _):
            return [id]
        case let .setValue(id, _):
            return [id]
        case .moveMouse, .drag, .press, .openApplication, .openURL, .activate, .wait:
            return []
        }
    }

    private static func targetsFocusedElement(_ action: Action) -> Bool {
        switch action {
        case .click(.focused, _, _), .scroll(.focused, _, _), .typeText(_, .some(.focused)):
            return true
        case .typeText(_, .none), .press:
            return true
        default:
            return false
        }
    }

    private static func isAllow(_ decision: StepGateDecision) -> Bool {
        if case .allow = decision { return true }
        return false
    }

    private static func isBlock(_ decision: StepGateDecision) -> Bool {
        if case .block = decision { return true }
        return false
    }

    private static func directPoint(for action: Action) -> Point? {
        switch action {
        case let .click(.point(point), _, _): return point
        case let .moveMouse(to): return to
        case let .scroll(.point(point), _, _): return point
        case let .drag(from, _): return from
        default: return nil
        }
    }

    private func remainingDuration(until deadline: ContinuousClock.Instant) -> Duration {
        let now = timeSource.now()
        guard now < deadline else { return .zero }
        return now.duration(to: deadline)
    }

    private static func effectiveConfirmationTimeout(
        expiresAt: Date,
        fallback: Duration
    ) -> Duration {
        let remainingSeconds = expiresAt.timeIntervalSinceNow
        guard remainingSeconds > 0 else { return .zero }
        let fallbackSeconds = Double(fallback.components.seconds) + Double(fallback.components.attoseconds) / 1e18
        let chosen = min(remainingSeconds, fallbackSeconds > 0 ? fallbackSeconds : remainingSeconds)
        return .nanoseconds(Int64(chosen * 1_000_000_000))
    }

    /// "Para de seguir a Ana Luz": a request as "deixa de seguir" is, and it stops nothing. While following her is what is being
    /// done, it stops that.
    private func asksToUnfollow(_ transcript: Transcript) -> Bool {
        // Typed without capitals, "a ana luz" reads as "o cursor" does: with anything to stop, it is a stop.
        let isTyped = transcript.origin == .typed && !hasWorkToStop
        guard let undone = FastPathEngine().stopsFollowing(transcript.text, isTyped: isTyped) else { return false }
        guard activeTurnTask != nil, turnRequest?.generation == activeTurnGeneration, case let .item(request)? = turnIntent else { return true }
        return !request.isFollow(takenBackBy: undone)
    }

    private static func isImmediateStopCommand(normalized: String) -> Bool {
        let words = TextNormalizer.words(normalized)
        guard let first = words.first else { return false }
        let immediateStops: Set<String> = ["para", "pare", "interrompe", "aborta", "stop", "halt", "abort"]
        guard immediateStops.contains(first) else { return false }
        if first == "para", words.count >= 2, words[1] == "onde" { return false }
        if first == "stop", words.count >= 2, words[1] == "at" { return false }
        // The FastPath's own reading has the last word: "para o vídeo", "stop the video" pause the media and
        // "para o café" is a preposition; none of them stops the assistant. "para", "pare", "stop" alone still do.
        return StopPhrases.isStop(normalized: normalized, config: .default)
    }

    private static func interruptDetail(for source: InterruptSource) -> String {
        switch source {
        case .escapeKey: return appText("Interrompido (Esc×2)", "Interrupted (Esc×2)")
        case .shortcut: return appText("Interrompido (atalho)", "Interrupted (shortcut)")
        case .userMouse: return appText("Interrompido (mouse)", "Interrupted (mouse)")
        case .userKeyboard: return appText("Interrompido (teclado)", "Interrupted (keyboard)")
        case .voice: return appText("Interrompido (voz)", "Interrupted (voice)")
        case .text: return appText("Interrompido", "Interrupted")
        case .ui: return appText("Interrompido", "Interrupted")
        case .safety: return appText("Bloqueado pela segurança", "Blocked for safety")
        }
    }

    private static func gateDetail(for decision: StepGateDecision) -> String {
        switch decision {
        case .allow: return "allow"
        case .confirm: return "confirm"
        case .block: return "block"
        }
    }

    private static func outcomeDetail(for outcome: ActionOutcome) -> String {
        switch outcome {
        case .success: return "success"
        case .failed: return "failed"
        case .skipped: return "skipped"
        case .cancelled: return "cancelled"
        }
    }

    private static func describeValidationError(_ error: Error) -> String {
        if case let VersaillesError.elementNotFound(id) = error {
            return "Element not found: \(id.rawValue)"
        }
        return String(describing: error)
    }
}

/// Identifies one observation for the screen-instruction scan: its generation when the observer gives one,
/// otherwise the snapshot's capture time and size.
private struct ScoredObservationKey: Equatable {
    var generation: UInt64?
    var capturedAt: Date
    var elementCount: Int
    var windowTitle: String?

    init(_ observation: ObservationUpdate) {
        generation = observation.generation.flatMap { $0 == 0 ? nil : $0 }
        capturedAt = observation.snapshot.capturedAt
        elementCount = observation.snapshot.elements.count
        windowTitle = observation.snapshot.windowTitle
    }
}
