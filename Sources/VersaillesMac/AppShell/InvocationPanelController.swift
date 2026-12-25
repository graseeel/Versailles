import AppKit
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

@MainActor
public final class InvocationPanelController {
    private let model: InvocationPanelModel
    private let voice: any InvocationVoiceControlling
    private let coordinator: any InvocationTurnCoordinating
    private let idleTimeout: Duration
    private let typingTimeout: Duration
    private let failureHold: Duration
    private let failureSleep: @Sendable (Duration) async throws -> Void
    private let present: () -> Void
    private let dismiss: () -> Void
    private let announce: (String) -> Void
    private let onFailure: (String) -> Void
    /// Runs before a submitted request starts its turn: the panel gives the screen back to the app that was in
    /// front, so the session never sees (or acts on) Versailles' own window.
    private let releaseFocus: @MainActor () async -> Void
    /// Shows the pill for a held shortcut without taking the keyboard from the app in front: the person is talking.
    private let presentForVoice: (() -> Void)?
    /// The pill became the typing field: it takes the keyboard, with the caret in the field.
    private let focusForTyping: () -> Void
    /// Whether the pill's window has the keyboard now. Read when a session starts and at each `keyboardMoved()`.
    private let hasKeyboardFocus: () -> Bool
    /// The session's own pill steps aside when the typing field takes its words over (a question asked back).
    private let sessionPillYields: () -> Void
    /// Takes the listening pill off the screen, without closing it, while an answer has its place.
    private let hideForAnswer: () -> Void
    /// The answer to a question of this conversation is on screen, where the listening pill was.
    private var answerHasThePlace = false
    /// This opening will not use the voice after all (a tap that types, or a microphone that is not there): the
    /// recognizer the press started loading gives back what it loaded. Called at most once per opening.
    private let voiceNotNeeded: (String) -> Void
    /// The pill became the typing field, where nothing runs and no microphone is open (true), or what was typed is on its way.
    private let typingChanged: (Bool) -> Void

    private var session: InvocationSession?
    private var idleTimer: Task<Void, Never>?
    private var voiceTask: Task<Void, Never>?
    private var levelTask: Task<Void, Never>?
    private var errorTask: Task<Void, Never>?
    private var submissionTask: Task<Void, Never>?
    private var microphoneTask: Task<Void, Never>?
    /// The limit for the microphone to open. Its own task, since `startListening` cannot be cancelled: whoever gives the
    /// opening up ends the limit too.
    private var microphoneWatchdog: Task<Void, Never>?
    /// Counts the openings of the microphone: one that returns late must not close the one after it.
    private var microphoneOpening = 0
    private var finalVoiceTranscript: Transcript?
    private var isOpen = false
    /// Showing an error before closing. Only Escape, the shortcut or the hold's end act now.
    private var failureTask: Task<Void, Never>?
    /// Speech started but no endpoint (and so no transcript) came back in time.
    private var voiceWatchdog: Task<Void, Never>?
    private let voiceLimit: Duration
    /// Opening the microphone (permission, voice processing, engine) must return within this.
    private let microphoneLimit: Duration
    /// With the microphone open, the first audio level must arrive within this.
    private let audioLimit: Duration
    /// How the two microphone watchdogs wait. Real time in the app; a test passes its own gate so the outcome
    /// never depends on how loaded the machine is.
    private let watchdogSleep: @Sendable (Duration) async throws -> Void
    /// How long the words being said have stayed the same. Tests move it themselves.
    private let speechTime: SpeechTime
    /// What is said before its end, the orders cut from it and their queue.
    private let live: InvocationLiveSpeech
    private var heardAudio = false
    private var audioWatchdog: Task<Void, Never>?
    private var lastLoggedState: InvocationState?
    /// Held to talk: the shortcut's keys are still down. Typing is ignored and a pause does not end the speech.
    private var holding = false
    /// The hold ended as talk; the speech is being finished and sent.
    private var holdReleased = false
    private var awaitsWords = false {
        didSet { if !awaitsWords { model.stillTranscribing(false) } }
    }
    /// The release came before the microphone was open: finish as soon as it is.
    private var finishWhenListening = false
    private var microphoneListening = false
    var transcripts: TranscriptDebugLog {
        get { live.transcripts }
        set { live.transcripts = newValue }
    }
    /// Open conversation ("Ativar escuta"): how long it lasts after the last accepted request, and whether words
    /// heard in it are a request at all, given whether this Mac was playing sound. Nil: one request per opening.
    private var conversation: Conversation?
    private struct Conversation {
        let window: Duration
        let soundPlaying: () -> Bool?
        let isRequest: (_ words: String, _ soundPlaying: Bool) -> Bool
        let hintOverSound: (_ words: String) -> String?
        let saidByName: (_ words: String) -> String?
        let passesWhenNobodyCanTell: (_ words: String) -> Bool
        let measure: (Transcript) async -> MeasuredVoice?
        let measureBySound: (Transcript) -> MeasuredVoice?
        let isItsTargetHere: (_ words: String, MeasuredVoice?) async -> Bool
    }
    /// The last final was of this Mac: the end of it is still to come.
    private var hasSetAside = false
    /// The words of a final are being compared with what this Mac played: the window does not close on them.
    private var isMeasuring = false
    private var windowEndedMeanwhile = false
    /// Nobody could measure the last final, and what it opens would come in front of whoever is writing.
    private var comesOverTheWriting = false
    /// The pill said, in this conversation, how to be heard over sound. Once is enough: a video keeps talking.
    private var gaveSoundHint = false
    private var soundHint: Task<Void, Never>?
    /// The line shown for a moment, and the pill's own, which comes back after it.
    private var passingLine: (shown: String, before: String?)?
    nonisolated static let soundHintDuration: Duration = .seconds(2)
    /// Another process was playing at some moment of the utterance being said. It holds until the utterance ends: a
    /// video that stops right after its sentence was still what the microphone heard.
    private var utteranceHeardSound = false
    /// The utterance being said has words already.
    private var utteranceHasWords = false
    /// This opening is a conversation: a final ends an utterance, not the pill.
    private var conversing = false
    private var conversationHadRequest = false
    /// An early request of a conversation is running under the pill: the session's own pill stays away.
    private var conversationPillShowsTurn = false
    /// The shortcut is held over a question: the microphone is the answer's, and this panel leaves it alone.
    private var answering = false
    /// The pill took the keyboard and has not given it back: no action may run under it.
    private var pillHasKeyboard = false
    /// The app in front when the screen was last read for the words being said.
    private var screenReadApp: String?

    /// A conversation is open: the pill is not key, Escape closes it and a click elsewhere does not.
    public var isConversing: Bool { isOpen && conversing }
    /// The last closing ended a conversation: the person, or the silence, ended the listening.
    public private(set) var closedConversation = false
    /// The session was told this opening is for speech (`beginSpeech`), and not yet that the speech was given up.
    private var speechBegan: Task<Void, Never>?
    /// The last speech given up, on its way to the session: the next opening waits for it, or it would end that one.
    private var speechGivenUp: Task<Void, Never>?
    /// Words said over a question, on their way to the session. The next ones wait for them; a stop does not, and it is for them too.
    private var liveSpeechDelivery: (handed: Task<Task<Void, Never>?, Never>, end: Task<Void, Never>)?
    /// What the session told the person of the request that is ending in this conversation (why it did nothing, what it
    /// did not find). The listening pill comes back over the session's own at once, and says it until new words come.
    private var conversationTold: String?
    /// Why the listening ended was written for this opening.
    private var listeningEndLogged = false
    /// The session behind the pill stopped while an error showed: the shortcut then only closes the error.
    private var sessionStoppedBehindFailure = false
    /// The assistant's question written over the typing field, waiting for the answer: no idle timeout meanwhile.
    private var pendingQuestion: String?
    /// The last words the session wrote on its pill as a notice while a typed request ran. A question asked back
    /// comes that way (`.interrupted` with the question), and the end of the turn says whether it was one.
    private var submissionMessage: String?
    /// `voiceNotNeeded` already ran for this opening.
    private var voiceReleased = false
    /// The app in front right now (bundle identifier).
    private let frontmostApplication: @MainActor () -> String?
    /// Read only after the microphone failed to open, to say why when the Mac can tell (a closed lid). The
    /// default reads nothing, so a test never depends on the machine it runs on; the app passes the real one.
    private let microphoneCircumstances: @Sendable () -> MicrophoneCircumstances

    public var isActive: Bool { isOpen }
    /// The shortcut came up and what was said with it is not text yet. Another press then is no order to cancel it.
    public var isWaitingForWords: Bool { isOpen && awaitsWords && failureTask == nil && session?.state == .voice }
    /// Open in hold mode with the keys still down.
    public var isHolding: Bool { isOpen && holding }
    /// The pill shows an error and closes by itself shortly.
    public var isShowingFailure: Bool { failureTask != nil }
    var hasIdleTimer: Bool { idleTimer != nil }
    /// What the idle timer still waits for (read by tests).
    var remainingTimeoutForTesting: Duration? { session?.remainingTimeout }
    /// The first audio level reached the panel (read by tests to know the level stream was consumed).
    var heardAudioForTesting: Bool { heardAudio }
    /// `startListening` returned and the audio watchdog is armed (read by tests).
    var microphoneListeningForTesting: Bool { microphoneListening }
    /// The task that releases the focus and runs the turn of the last submission.
    var submissionTaskForTesting: Task<Void, Never>? { submissionTask }
    /// Commands of a pause that wait behind the request running (read by tests).
    var waitingClausesForTesting: Int { live.queue.count(where: InvocationLiveSpeech.isEarlyClause) }
    /// Everything that waits there (read by tests).
    var waitingRequestsForTesting: Int { live.queue.count }
    /// Whether one runs or waits (read by tests).
    var hasRequestRunningForTesting: Bool { live.hasRequestRunning }
    /// The question waiting in the typing field for its answer (read by tests).
    var pendingQuestionForTesting: String? { pendingQuestion }

    public init(
        model: InvocationPanelModel,
        voice: any InvocationVoiceControlling,
        coordinator: any InvocationTurnCoordinating,
        idleTimeout: Duration = InvocationConfiguration.defaultIdleTimeout,
        typingTimeout: Duration = InvocationConfiguration.defaultTypingTimeout,
        failureHold: Duration = .seconds(3),
        failureSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        voiceLimit: Duration = .seconds(45),
        microphoneLimit: Duration = .seconds(6),
        audioLimit: Duration = .seconds(3),
        watchdogSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        speechTime: SpeechTime = SpeechTime(),
        present: @escaping () -> Void,
        dismiss: @escaping () -> Void,
        announce: @escaping (String) -> Void,
        onFailure: @escaping (String) -> Void = { _ in },
        releaseFocus: @escaping @MainActor () async -> Void = {},
        presentForVoice: (() -> Void)? = nil,
        focusForTyping: @escaping () -> Void = {},
        hasKeyboardFocus: @escaping () -> Bool = { false },
        sessionPillYields: @escaping () -> Void = {},
        hideForAnswer: @escaping () -> Void = {},
        voiceNotNeeded: @escaping (String) -> Void = { _ in },
        typingChanged: @escaping (_ isTyping: Bool) -> Void = { _ in },
        frontmostApplication: @escaping @MainActor () -> String? = {
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        },
        frontmostLimit: Duration = .seconds(2),
        microphoneCircumstances: @escaping @Sendable () -> MicrophoneCircumstances = { .unread }
    ) {
        self.model = model
        self.voice = voice
        self.coordinator = coordinator
        self.idleTimeout = idleTimeout
        self.typingTimeout = typingTimeout
        self.failureHold = failureHold
        self.failureSleep = failureSleep
        self.voiceLimit = voiceLimit
        self.microphoneLimit = microphoneLimit
        self.audioLimit = audioLimit
        self.watchdogSleep = watchdogSleep
        self.speechTime = speechTime
        self.present = present
        self.dismiss = dismiss
        self.announce = announce
        self.onFailure = onFailure
        self.releaseFocus = releaseFocus
        self.presentForVoice = presentForVoice
        self.focusForTyping = focusForTyping
        self.hasKeyboardFocus = hasKeyboardFocus
        self.sessionPillYields = sessionPillYields
        self.hideForAnswer = hideForAnswer
        self.voiceNotNeeded = voiceNotNeeded
        self.typingChanged = typingChanged
        self.frontmostApplication = frontmostApplication
        self.microphoneCircumstances = microphoneCircumstances
        live = InvocationLiveSpeech(coordinator: coordinator, speechTime: speechTime, frontmostLimit: frontmostLimit,
                                    frontmostApplication: { frontmostApplication() })
        live.host = self
        model.configure(
            draftChanged: { [weak self] in self?.textChanged($0) },
            submit: { [weak self] in self?.handle(.submitPressed) },
            cancel: { [weak self] in self?.cancel() })
    }

    /// Supplies the same local grammar and installed-app catalog used by the session router.
    /// `applicationNames` (local only, never logged) lets "abre as notas" run as soon as the name is stable.
    /// `recentLine`: what the request before left to go on with (`RecentRequest`).
    public func configureLiveSpeech(
        fastPath: FastPathEngine, applicationNames: (@Sendable () -> [String])? = nil, recentLine: (@Sendable () -> String?)? = nil
    ) {
        live.configure((fastPath, applicationNames, recentLine))
    }

    /// Hears a held request with the same grammar and does nothing before the shortcut comes up: the whole sentence is
    /// judged once (`SpokenTest`). What is heard is never written, whatever this Mac's debug setting says.
    public func configureListeningOnly(fastPath: FastPathEngine) {
        live.grammar = (fastPath, nil, nil)
        live.speech = nil
        transcripts = .disabled
    }

    /// Makes an opening for speech without the key held a conversation: after each request the pill listens for
    /// the next one, until the shortcut, Escape, "pare de ouvir" or `window` without a request.
    /// `soundPlaying`: whether another process of this Mac is playing sound, nil when it cannot tell, which is read as
    /// playing. Read while words are being said, so it must return at once.
    /// `isRequest` is the rule of the open window after a call by name. Needs `configureLiveSpeech`.
    /// `hintOverSound`: the line the pill shows for a moment when words were ignored only because something plays; nil for
    /// words that ask for nothing. `saidByName`: what follows the assistant's name, nil when the words do not open with it;
    /// an answer said so counts over sound too. `measure`: what the microphone says of the words of a final
    /// said over sound (`Transcript.measured`). Of somebody near, they need no name; of the loudspeaker, they ask for nothing.
    /// `measureBySound`: the same at once, for words that ask for nothing anyway. `passesWhenNobodyCanTell`: what is obeyed
    /// besides `isRequest` when it says nothing. `isItsTargetHere`: whether what an order is about is here, when it proves neither way;
    /// when it says nothing, whether what `passesWhenNobodyCanTell` lets through leaves alone whoever is writing.
    public func configureConversation(
        window: Duration, soundPlaying: @escaping () -> Bool?,
        isRequest: @escaping (_ words: String, _ soundPlaying: Bool) -> Bool,
        hintOverSound: @escaping (_ words: String) -> String? = { _ in nil },
        saidByName: @escaping (_ words: String) -> String? = { _ in nil },
        passesWhenNobodyCanTell: @escaping (_ words: String) -> Bool = { _ in false },
        measure: @escaping (Transcript) async -> MeasuredVoice? = { _ in nil },
        measureBySound: @escaping (Transcript) -> MeasuredVoice? = { _ in nil },
        isItsTargetHere: @escaping (_ words: String, MeasuredVoice?) async -> Bool = { _, measured in measured == nil }
    ) {
        conversation = Conversation(window: window, soundPlaying: soundPlaying, isRequest: isRequest, hintOverSound: hintOverSound,
                                    saidByName: saidByName, passesWhenNobodyCanTell: passesWhenNobodyCanTell,
                                    measure: measure, measureBySound: measureBySound, isItsTargetHere: isItsTargetHere)
    }

    /// `hold`: opened by pressing the shortcut, which is still down. The microphone opens now and listens until
    /// `endHold`; nothing typed counts meanwhile (a dictation app pasting into the field must not stop the
    /// microphone, as Sotto did on 20/12/2026).
    /// `words`: already on the pill this opening goes on from (``EarlyCallPill``); they stay on it.
    public func open(
        mode: InvocationMode = .unified,
        voiceSkippedInOnboarding: Bool = false,
        hold: Bool = false,
        words: String? = nil
    ) {
        guard !isOpen else { return }
        isOpen = true
        holding = hold && !voiceSkippedInOnboarding && mode != .textOnly
        holdReleased = false
        awaitsWords = false
        finishWhenListening = false
        microphoneListening = false
        finalVoiceTranscript = nil
        live.startOver()
        conversing = conversation != nil && live.grammar != nil && !holding
            && !voiceSkippedInOnboarding && mode != .textOnly
        conversationHadRequest = false
        conversationTold = nil
        utteranceHeardSound = false
        utteranceHasWords = false
        gaveSoundHint = false
        closedConversation = false
        sessionStoppedBehindFailure = false
        listeningEndLogged = false
        voiceReleased = false
        model.resetComposer()
        let mode = holding ? InvocationMode.voiceOnly : mode
        model.listening = holding ? .held : conversing || (mode == .voiceOnly && !voiceSkippedInOnboarding) ? .open : nil
        model.update(phase: .ready, mode: mode, announcement: nil, audioLevel: 0)
        var invocation = InvocationSession(configuration: .init(
            mode: mode, voiceSkippedInOnboarding: voiceSkippedInOnboarding,
            idleTimeout: idleTimeout, typingTimeout: typingTimeout))
        let effects = invocation.start()
        _ = invocation.handle(.keyboardFocusChanged(hasKeyboardFocus()))
        // Keys down means talking: listening from the first instant, with no idle timeout while held.
        if holding { _ = invocation.handle(.userSpeechStarted) }
        execute(effects, synchronizeState: false)
        session = invocation
        ShortcutTrace.log("panel opened voice=\(!voiceSkippedInOnboarding && mode != .textOnly) hold=\(holding)")
        // Asked for before the pill shows, never waited for: the microphone is already opening.
        if !voiceSkippedInOnboarding, mode != .textOnly {
            beginSpeech(handsOverPartials: (holding || conversing) && live.speech != nil)
        }
        pillHasKeyboard = !(holding && presentForVoice != nil)
        if holding, let presentForVoice { presentForVoice() } else { present() }
        subscribeToVoice()
        synchronize()
        if let words { model.hear(words) }
        if conversing { armConversationWindow() }
    }

    private func beginSpeech(handsOverPartials: Bool, after prepare: (@MainActor () async -> Void)? = nil) {
        screenReadApp = frontmostApplication()
        speechBegan = Task { [coordinator, speechGivenUp] in
            await speechGivenUp?.value
            await prepare?()
            await coordinator.beginSpeech(handsOverPartials: handsOverPartials)
        }
    }

    /// Speech began in a conversation, or another app came to the front while it goes on: the screen is read now,
    /// beside the words, so the request finds it ready, as with the shortcut held. A pill with the keyboard gives it
    /// back first: words are being said, and what is in front is what they are about.
    private func readScreenForSpeech() {
        guard conversing, isOpen, failureTask == nil, live.queueTask == nil else { return }
        let returnsKeyboard = pillHasKeyboard
        giveUpSpeech()
        guard returnsKeyboard else { return beginSpeech(handsOverPartials: true) }
        beginSpeech(handsOverPartials: true) { [weak self] in
            guard let self, isOpen, conversing else { return }
            await releaseFocus()
            guard isOpen, conversing else { return }
            pillHasKeyboard = false
            presentForVoice?()
            screenReadApp = frontmostApplication()
        }
    }

    /// The held shortcut came up. A tap turns the pill into the typing field and throws the audio away; a
    /// longer hold ends the speech and sends it.
    public func endHold(_ release: ShortcutHold.Release) {
        guard isOpen, holding, failureTask == nil else { return }
        holding = false
        switch release {
        case .tap:
            model.listening = nil
            logListeningEnd("tap")
            ShortcutTrace.log("hold ended as a tap: typing, audio discarded")
            // The speech is thrown away for typing: a clause of it still running stops too, as on Escape.
            live.interruptRunning(source: .shortcut, reason: "tap")
            giveUpSpeech()
            finalVoiceTranscript = nil
            resetLiveSpeech()
            stopMicrophone()
            releaseVoice("tap")
            execute(startTypingSession())
            // 20/12/2026: the field showed but the keys went elsewhere (a beep) until a click.
            focusForTyping()
        case .talk:
            logListeningEnd("release")
            holdReleased = true
            awaitsWords = true
            live.released()
            synchronize()
            if microphoneListening {
                ShortcutTrace.log("hold ended as talk: finishing the speech")
                Task { [voice] in await voice.finishUtterance() }
            } else {
                // Released while the microphone was still opening (voice processing takes about a second).
                ShortcutTrace.log("hold ended as talk before the microphone opened; finishing once it does")
                finishWhenListening = true
            }
        }
    }

    /// The shortcut went down before the last words became text. The press opens nothing (`ShortcutHold`), and the pill
    /// says why: the first Parakeet load alone takes some 20 s.
    public func pressedWhileWaiting() {
        guard isWaitingForWords else { return }
        ShortcutTrace.log("hold pressed: still transcribing the words before")
        model.stillTranscribing(true)
    }

    /// A press of the shortcut while open. On a shown error it opens the typing field at once (decided on 21/12/2026:
    /// with the lid closed the pill says "Toque no atalho para digitar"), unless the session behind it stopped.
    public func shortcutPressed() {
        guard isOpen else { return }
        if failureTask != nil {
            if sessionStoppedBehindFailure { close() } else { typeAfterFailure() }
            return
        }
        logListeningEnd("shortcut")
        handle(.shortcutPressed)
    }

    /// The app stopped the session while the pill shows an error (it keeps the error on screen until it closes):
    /// nothing typed could be sent, so the shortcut closes the error instead of opening the typing field.
    public func sessionStopped() {
        guard isOpen else { return }
        sessionStoppedBehindFailure = true
    }

    /// From a shown error to the typing field, as a tap does while held (`endHold(.tap)`). The microphone stays
    /// closed; the error leaves the pill and does not close it later.
    private func typeAfterFailure() {
        failureTask?.cancel()
        failureTask = nil
        holding = false
        holdReleased = false
        finishWhenListening = false
        ShortcutTrace.log("shortcut on a shown error: typing")
        model.update(phase: model.phase, mode: model.mode, announcement: nil, audioLevel: 0)
        execute(startTypingSession())
        focusForTyping()
    }

    /// The session of a pill that became the typing field, whichever way it did.
    private func startTypingSession() -> [InvocationEffect] {
        var typing = InvocationSession(configuration: .init(
            mode: .textOnly, idleTimeout: idleTimeout, typingTimeout: typingTimeout))
        let effects = typing.start()
        _ = typing.handle(.keyboardFocusChanged(hasKeyboardFocus()))
        session = typing
        return effects
    }

    /// The pill's window got the keyboard or lost it: the empty typing field waits longer while it has it.
    public func keyboardMoved() {
        guard isOpen, failureTask == nil, var invocation = session else { return }
        _ = invocation.handle(.keyboardFocusChanged(hasKeyboardFocus()))
        session = invocation
        if invocation.state == .text { rescheduleTimer() }
    }

    public func prepareVoice() async {
        if let concrete = coordinator as? InvocationCoordinatorAdapter {
            await concrete.session.start(monitorVoice: false)
        }
    }

    public func keyPressed() {
        handle(.keyPressed)
    }

    public func cancel() {
        if failureTask != nil { close(); return }
        logListeningEnd("cancelled")
        handle(.escapePressed)
    }

    /// Handles the Escape key: dismisses an open `@` app list without closing the panel;
    /// otherwise closes the panel as usual.
    public func escapePressed() {
        if failureTask != nil { close(); return }
        if model.handleEscape() {
            handle(.keyPressed)
            return
        }
        logListeningEnd("escape")
        handle(.escapePressed)
    }

    public func shutdown() async {
        guard isOpen else { return }
        close()
        microphoneTask?.cancel()
        await voice.stopListening()
        live.queueTask?.cancel()
        await live.queueTask?.value
        await submissionTask?.value
    }

    /// What stopped the request when the panel closed during it: the shortcut pressed again closes it as
    /// `interrupted`; Escape and the close button stay Escape, as before (Field report, 21/12/2026: a tap on the
    /// shortcut was logged as `source=escapeKey`).
    /// Where the time between the Enter and the turn goes, before the coordinator's own `turn mark=thinking`:
    /// the submission task's start (the main thread) and the screen given back (`releaseFocus`, at most 600 ms).
    /// Field test 1.6, 21/12/2026: 3.0 s from the Enter to "thinking" once, 11 to 49 ms in 32 other sends.
    nonisolated static func submitTimingLine(
        entered: ContinuousClock.Instant, started: ContinuousClock.Instant, released: ContinuousClock.Instant,
        front: String?
    ) -> String {
        func milliseconds(_ from: ContinuousClock.Instant, _ to: ContinuousClock.Instant) -> Int64 {
            let parts = from.duration(to: to).components
            return parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000
        }
        return "submit: screen given back after=\(milliseconds(entered, released)) ms "
            + "(task start \(milliseconds(entered, started)) ms, release \(milliseconds(started, released)) ms) "
            + "front=\(front ?? "?")"
    }

    nonisolated static func interruptSource(closing state: InvocationState?) -> InterruptSource {
        if case .closed(.interrupted) = state { return .shortcut }
        return .escapeKey
    }

    private func textChanged(_ text: String) {
        handle(.textChanged(text))
    }

    private func handle(_ event: InvocationEvent) {
        guard failureTask == nil, var invocation = session else { return }
        let effects = invocation.handle(event)
        session = invocation
        execute(effects)
    }

    private func execute(_ effects: [InvocationEffect], synchronizeState: Bool = true) {
        for effect in effects {
            switch effect {
            case .openMicrophone:
                startMicrophone()
            case .closeMicrophone:
                stopMicrophone(afterARequestByName: effects.contains(.submitVoice) && finalVoiceTranscript?.origin == .wakePhrase)
            case .discardAudio:
                giveUpSpeech()
                finalVoiceTranscript = nil
            case let .submitText(text):
                submit(
                    makeTranscript(
                        text,
                        providerID: "keyboard",
                        mentionedApplications: model.mentionedApplications
                    ),
                    kind: .text
                )
            case .submitVoice:
                if live.finalHandled {
                    if model.phase == .listening || model.phase == .submitting, live.hadEarlyAction { finishLiveSpeech() }
                } else if let finalVoiceTranscript {
                    submit(finalVoiceTranscript, kind: .voice)
                } else {
                    // The recognizer closed the utterance without text: say so instead of vanishing.
                    ShortcutTrace.log("voice endpoint without a final transcript")
                    fail(Self.notUnderstood)
                }
            case .cancelSubmission:
                submissionTask?.cancel()
                let source = Self.interruptSource(closing: session?.state)
                Task { [coordinator] in await coordinator.interrupt(source: source) }
            case let .announce(text):
                model.update(phase: model.phase, mode: model.mode, announcement: text, audioLevel: 0)
                announce(text)
            case .closePanel:
                close()
            }
        }
        if synchronizeState { synchronize() }
    }

    private func startMicrophone() {
        heardAudio = false
        microphoneListening = false
        let began = ContinuousClock.now
        let manualEndpointing = holding
        ShortcutTrace.log("microphone starting")
        microphoneOpening += 1
        let opening = microphoneOpening
        // `startListening` runs the audio engine setup on a background queue and cannot be cancelled.
        // If it never returns, the pill says so instead of waiting in "Pronto" with no microphone.
        microphoneWatchdog?.cancel()
        let watchdog = Task { [weak self, microphoneLimit, watchdogSleep] in
            do { try await watchdogSleep(microphoneLimit) } catch { return }
            guard !Task.isCancelled else { return }
            ShortcutTrace.log("microphone start did not return within \(microphoneLimit)", level: .error)
            self?.failWithoutMicrophone(appText("O microfone não respondeu. Tente de novo.", "The microphone didn't respond. Try again."))
        }
        microphoneWatchdog = watchdog
        microphoneTask = Task { [weak self, voice, audioLimit, watchdogSleep, microphoneCircumstances] in
            defer { watchdog.cancel() }
            await voice.setManualEndpointing(manualEndpointing)
            do {
                try await voice.startListening(
                    locale: SpeechLanguage.currentLocale(),
                    format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))
            } catch is CancellationError {
                return
            } catch where Task.isCancelled {
                // Stopped while opening (a tap on the shortcut): not a failure to show.
                return
            } catch {
                ShortcutTrace.log("microphone start failed: \(ShortcutTrace.describe(error))", level: .error)
                // Only here, after the failure: whether the Mac can say why, off the main thread.
                let circumstances = await Task.detached { microphoneCircumstances() }.value
                ShortcutTrace.log(circumstances.logLine, level: .warning)
                // A tap during the reading turned the pill into the typing field: leave it.
                guard !Task.isCancelled else { return }
                self?.failWithoutMicrophone(circumstances.message())
                return
            }
            guard let self, !Task.isCancelled, isOpen, failureTask == nil else {
                // Given up while it opened. With another opening after it, the microphone is that one's.
                if self?.microphoneOpening ?? opening == opening { await voice.stopListening() }
                return
            }
            let elapsed = ContinuousClock.now - began
            let listens = await voice.isListeningNow
            // Given up during the question (a tap): it was told to stop, which is no failure.
            guard !Task.isCancelled else { return }
            guard listens else {
                ShortcutTrace.log("microphone start returned without listening", level: .error)
                failWithoutMicrophone(appText("O microfone não abriu. Tente de novo.", "The microphone didn't open. Try again."))
                return
            }
            ShortcutTrace.log("microphone started in \(elapsed)")
            microphoneListening = true
            if finishWhenListening {
                finishWhenListening = false
                ShortcutTrace.log("finishing the speech released while the microphone opened")
                await voice.finishUtterance()
                return
            }
            audioWatchdog?.cancel()
            audioWatchdog = Task { [weak self] in
                do { try await watchdogSleep(audioLimit) } catch { return }
                guard let self, isOpen, !heardAudio, !holdReleased, microphoneTask != nil else { return }
                ShortcutTrace.log("no audio level within \(audioLimit) of the microphone opening", level: .error)
                failWithoutMicrophone(appText("O microfone não está mandando som. Confira a entrada de áudio.", "No sound is coming from the microphone. Check the audio input."))
            }
        }
    }

    private func stopMicrophone(afterARequestByName: Bool = false) {
        microphoneTask?.cancel()
        microphoneTask = nil
        microphoneWatchdog?.cancel()
        microphoneWatchdog = nil
        microphoneListening = false
        finishWhenListening = false
        audioWatchdog?.cancel()
        audioWatchdog = nil
        voiceTask?.cancel()
        levelTask?.cancel()
        errorTask?.cancel()
        voiceTask = nil
        levelTask = nil
        errorTask = nil
        model.update(phase: model.phase, mode: model.mode, announcement: model.announcement, audioLevel: 0)
        Task { [voice] in
            if afterARequestByName { await voice.stopListeningAfterTheRequest() } else { await voice.stopListening() }
        }
    }

    private func subscribeToVoice() {
        voiceTask = Task { [weak self, voice] in
            for await event in voice.events {
                guard !Task.isCancelled else { break }
                if let delivery = self?.liveSpeechDelivery {
                    if case let .transcript(said) = event, said.isFinal, self?.isOnlyAStop(said) == true { self?.live.stop() }
                    await delivery.end.value
                    guard !Task.isCancelled else { break }
                }
                // A "sim" for the running turn cannot wait behind that very turn in the queue.
                if case let .transcript(transcript) = event, transcript.isFinal, self?.conversing == true,
                   let running = self?.live.running?.id,
                   let adapter = self?.coordinator as? InvocationCoordinatorAdapter,
                   let question = await adapter.session.pendingQuestion, self?.comesWithAStop(transcript) == false,
                   // Once the queue went on, the question is over: words that do not answer it are like any other.
                   self?.live.running?.id == running || ConfirmationMatcher.isAnswer(transcript.text) {
                    if self?.say(transcript, over: question, in: adapter.session) == false { await adapter.session.endUtterance() }
                    continue
                }
                if self?.setsAside(event) == true { continue }
                if case let .transcript(said) = event, said.isFinal, self?.mayBeForWhatWasAskedElsewhere(said) == true,
                   let coordinator = self?.coordinator, await coordinator.stopWhatWasAskedElsewhere() {
                    await coordinator.dropWhichOne()
                    self?.startNextUtterance()
                    await (coordinator as? InvocationCoordinatorAdapter)?.session.endUtterance()
                    continue
                }
                // Nothing else of this microphone is read meanwhile, so no utterance passes the one before it.
                let event = await self?.measured(event) ?? event
                guard !Task.isCancelled else { break }
                self?.handleVoiceEvent(event)
                self?.closeIfTheWindowEnded()
                if let concrete = self?.coordinator as? InvocationCoordinatorAdapter {
                    if case let .transcript(transcript) = event, transcript.isFinal {
                        await concrete.session.endUtterance()
                        continue
                    }
                    await concrete.session.handleVoiceEvent(event)
                }
            }
        }
        levelTask = Task { [weak self, voice] in
            for await level in voice.level {
                guard !Task.isCancelled else { break }
                if let self, !heardAudio {
                    heardAudio = true
                    ShortcutTrace.log("first audio level received")
                }
                guard let self, case .listening = model.phase else { continue }
                model.update(phase: model.phase, mode: model.mode,
                             announcement: model.announcement,
                             audioLevel: min(max(Double(level), 0), 1))
            }
        }
        errorTask = Task { [weak self, voice] in
            for await error in voice.errors {
                guard !Task.isCancelled else { break }
                ShortcutTrace.log("listening error: \(ShortcutTrace.describe(error))", level: .error)
                guard self?.isTyping != true else { continue }
                self?.fail(appText("A escuta foi interrompida por um erro.", "An error interrupted listening."))
            }
        }
    }

    /// Called by name, the first to speak was this Mac: its sentence and the end of it are nobody's, and the pill goes on
    /// listening for what was left of its time.
    private func setsAside(_ event: VoiceEvent) -> Bool {
        switch event {
        case let .transcript(transcript) where transcript.isFinal && transcript.measured == .loudspeaker && !conversing && !holding:
            hasSetAside = true
            model.forgetHeard()
            handle(.speechSetAside)
            return true
        case .endpointReached where hasSetAside:
            hasSetAside = false
            return true
        case .userSpeechStarted, .transcript:
            // Another sentence before the end of that one: the pill hears again.
            if hasSetAside { handle(.userSpeechStarted) }
            hasSetAside = false
            return false
        default: return false
        }
    }

    private func handleVoiceEvent(_ event: VoiceEvent) {
        guard isOpen else { return }
        switch event {
        case let .transcript(heard):
            if heard.isFinal { awaitsWords = false }
            let transcript = conversing ? markedAsConversation(heard) : heard
            // An empty final (released without speaking) is no request: "Não entendi" instead of an empty turn.
            if transcript.isFinal, !transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                finalVoiceTranscript = transcript
            }
            // Only with `Versailles.debug.logTranscripts` on: the final words of the utterance, in the local log.
            if transcript.isFinal { transcripts.record(.final, transcript.text) }
            if transcript.isFinal, isInAnotherLanguage(transcript) {
                setAsideOtherLanguage(transcript)
                return
            }
            if transcript.isFinal, holdReleased, finalVoiceTranscript != nil { model.talkedWithTheShortcut() }
            handleLiveTranscript(transcript)
        case .userSpeechStarted:
            handle(.userSpeechStarted)
            if conversing {
                // A noise with no words after it is no utterance: what played then says nothing about the next one.
                if !utteranceHasWords { utteranceHeardSound = false }
                noticeSound()
            }
            // With the keyboard, the pill waits for words: a noise must not take the keys away from a typist.
            if !pillHasKeyboard { readScreenForSpeech() }
        case .endpointReached:
            awaitsWords = false
            // Held to talk, only the release ends the speech; in a conversation each final ends its own.
            guard !holding, !conversing else { return }
            if live.hadEarlyAction, live.queueTask != nil {
                // The final arrived, but earlier queued turns still own the session. Finish after them.
                live.endpointPending = true
                return
            }
            if live.hadEarlyAction || live.finalHandled || live.queueTask != nil { return }
            logListeningEnd("endpoint")
            handle(.endpointReached)
        case .bargeInDetected, .speechStarted, .speechFinished:
            break
        }
    }

    private func handleLiveTranscript(_ transcript: Transcript) {
        model.hear(transcript.text)
        // The next request is being said: its words take the place of the last answer.
        if answerHasThePlace { sessionPillYields(); answerLeft() }
        if conversing {
            live.beginUtteranceIfNeeded()
            if !transcript.isFinal, pillHasKeyboard || frontmostApplication() != screenReadApp { readScreenForSpeech() }
            if transcript.isFinal {
                handleConversationFinal(transcript)
                return
            }
        }
        live.hear(transcript)
    }

    // MARK: Words in a language the person does not use

    /// The recognizer wrote another language, and nothing of it is a command here or already ran on its partial.
    private func isInAnotherLanguage(_ transcript: Transcript) -> Bool {
        guard (live.speech?.actedCount ?? 0) == 0, HeardLanguage.isForeign(transcript.text) else { return false }
        let local = live.grammar?.fastPath.evaluate(
            transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: live.grammar?.recentLine?())
        return local?.route != .local
    }

    /// Nobody said these words: they reach no model, and the pill says it did not understand. A conversation goes on; any
    /// other opening ends as one with no words does (`submitVoice` without a final).
    private func setAsideOtherLanguage(_ transcript: Transcript) {
        ShortcutTrace.log("speech in another language, set aside chars=\(transcript.text.count)")
        transcripts.record(.discarded, transcript.text)
        finalVoiceTranscript = nil
        guard conversing else { return }
        model.forgetHeard()
        // What a loudspeaker says in its own language is not for the pill to answer.
        if transcript.conversation != .playing { showForAMoment(Self.notUnderstood) }
        startNextUtterance()
    }

    nonisolated static let notUnderstood = appText("Não entendi o pedido. Tente de novo.", "I didn't understand the request. Try again.")

    // MARK: Open conversation

    /// Only the pill's line of text changes, and it changes back: no request, no turn, and the window goes on running out.
    private func showSoundHint(for words: String) {
        // With a request running, the line says what is being done.
        guard !gaveSoundHint, canShowForAMoment, let hint = conversation?.hintOverSound(words) else { return }
        gaveSoundHint = true
        showForAMoment(hint)
    }

    private var canShowForAMoment: Bool {
        (model.phase == .listening || model.phase == .ready) && live.queueTask == nil
    }

    private func showForAMoment(_ hint: String) {
        guard canShowForAMoment, model.announcement != hint else { return }
        soundHint?.cancel()
        var before = model.announcement
        if let passingLine, passingLine.shown == before { before = passingLine.before }
        passingLine = (hint, before)
        model.update(phase: model.phase, mode: model.mode, announcement: hint, audioLevel: model.audioLevel)
        soundHint = Task { [weak self, watchdogSleep] in
            try? await watchdogSleep(Self.soundHintDuration)
            guard !Task.isCancelled, let self else { return }
            passingLine = nil
            guard isOpen, model.announcement == hint else { return }
            model.update(phase: model.phase, mode: model.mode, announcement: before, audioLevel: model.audioLevel)
        }
    }

    /// Whether what another recognizer wrote of the utterance that just ended may stand for the chosen one's words. Not when
    /// part of it already ran, nor over a question, nor, with the microphone open, over sound: who spoke is then told by
    /// comparing with what the chosen recognizer makes of the sound, and other words pass for somebody's.
    func takesAnotherHearing() async -> Bool {
        // In a conversation that mark is of the sentence before: whether part of this one ran is told by its own count.
        guard isOpen, failureTask == nil, pendingQuestion == nil, conversing || !live.hadEarlyAction,
              (live.speech?.actedCount ?? 0) == 0 || live.utteranceEnded,
              live.queueTask == nil, live.stopTask == nil else { return false }
        if conversing, utteranceHeardSound || conversation?.soundPlaying() != false { return false }
        return await !coordinator.isAsking
    }

    private func noticeSound() {
        if !utteranceHeardSound { utteranceHeardSound = conversation?.soundPlaying() != false }
    }

    /// No key was held for these words: the microphone was open, and the gate is told what else could be heard.
    private func markedAsConversation(_ heard: Transcript) -> Transcript {
        noticeSound()
        if !heard.text.isEmpty { utteranceHasWords = true }
        var transcript = heard
        transcript.origin = .openMicrophone
        transcript.conversation = utteranceHeardSound ? .playing : .silence
        return transcript
    }

    /// The answer to the question on the screen, or what sounds like a stop, says what it was heard over and what the microphone measured, as a request
    /// does, and whether it had the name.
    func markedAsAnswer(_ heard: Transcript) async -> Transcript {
        var answer = markedAsConversation(heard)
        utteranceHeardSound = false
        utteranceHasWords = false
        if let words = conversation?.saidByName(heard.text) {
            answer.text = words
            answer.origin = .wakePhrase
        }
        let isAnAnswer = await (coordinator as? InvocationCoordinatorAdapter)?.session.isAnswer(answer.text) ?? ConfirmationMatcher.isAnswer(answer.text)
        // Not the rest: whoever is in the room, talk over sound takes no question's place.
        if answer.conversation == .playing, !StopPhrases.stopsTheAssistant(answer.text), isAnAnswer
            || StopPhrases.isStop(normalized: TextNormalizer.normalize(answer.text), config: .default, isAtWork: true) {
            answer.measured = await conversation?.measure(heard)
        }
        return answer
    }

    /// A final of a conversation said over sound, with what the microphone says of its words. Stopping waits for nothing.
    private func measured(_ event: VoiceEvent) async -> VoiceEvent {
        guard case let .transcript(heard) = event, heard.isFinal, conversing, isOpen, let conversation,
              !StopPhrases.stopsTheAssistant(heard.text), !Self.endsTheConversation(heard.text) else { return event }
        var transcript = markedAsConversation(heard)
        guard transcript.conversation == .playing else { return event }
        // "Espera que eu vou te mostrar" asks for nothing in silence, and reads as a stop over sound.
        guard conversation.isRequest(heard.text, false) || conversation.isRequest(heard.text, true)
            || conversation.passesWhenNobodyCanTell(heard.text) || stopsWhatRuns(heard.text) else {
            transcript.measured = conversation.measureBySound(transcript)
            return .transcript(transcript)
        }
        isMeasuring = true
        transcript.measured = await conversation.measure(transcript)
        if transcript.measured?.isInDoubt != false, !conversation.isRequest(heard.text, true) {
            let isHere = await conversation.isItsTargetHere(heard.text, transcript.measured)
            if transcript.measured == nil { comesOverTheWriting = !isHere } else { transcript.isJudgedRequest = isHere }
        }
        isMeasuring = false
        return .transcript(transcript)
    }

    /// The window ended while the last words were being measured, and they asked for nothing.
    private func closeIfTheWindowEnded() {
        guard windowEndedMeanwhile else { return }
        windowEndedMeanwhile = false
        guard conversing, isOpen, live.queueTask == nil else { return }
        logListeningEnd("timeout")
        close()
    }

    private static func endsTheConversation(_ text: String) -> Bool {
        endOfConversationPhrases.contains(TextNormalizer.words(TextNormalizer.normalize(text)).joined(separator: " "))
    }

    /// "Pode cancelar", "chega, já entendi": about the request running, when there is one. With none, they are read as any
    /// other words of the room.
    private func stopsWhatRuns(_ text: String) -> Bool {
        live.hasRequestRunning && StopPhrases.isAboutWhatRuns(normalized: TextNormalizer.normalize(text))
    }

    /// By what the microphone said of the words: as in silence, never, or only what does no harm.
    func isRequestOverSound(_ transcript: Transcript) -> Bool {
        if stopsWhatRuns(transcript.text) { return transcript.measured != .loudspeaker }
        guard let conversation else { return false }
        switch transcript.measured {
        case .room, .silence: return conversation.isRequest(transcript.text, false)
        case .loudspeaker: return false
        case .partly, .mixed: return transcript.isJudgedRequest || conversation.isRequest(transcript.text, true)
        case nil: return conversation.isRequest(transcript.text, true) || !comesOverTheWriting && conversation.passesWhenNobodyCanTell(transcript.text)
        }
    }

    nonisolated static let endOfConversationPhrases: Set<String> = [
        "pare de ouvir", "para de ouvir", "parar de ouvir", "pode parar de ouvir", "stop listening",
    ]

    private func handleConversationFinal(_ heard: Transcript) {
        var transcript = heard
        let normalized = TextNormalizer.normalize(transcript.text)
        let words = TextNormalizer.words(normalized).joined(separator: " ")
        guard !words.isEmpty else { return }
        if Self.endOfConversationPhrases.contains(words) {
            logListeningEnd("asked")
            close()
            return
        }
        // An output left open that plays nothing, as a paused video's, is silence.
        if transcript.measured == .silence { transcript.conversation = .silence }
        let overSound = transcript.conversation == .playing
        // "para": stops what runs; with nothing running it does nothing, and the pill goes on listening. "Pare já entendi" and "cancela isso"
        // are the same stop, and the rest of it no request. Over sound it may be a video's.
        if StopPhrases.stopsTheAssistant(transcript.text)
            || !overSound && live.hasRequestRunning && StopPhrases.onlyStopsTheWork(transcript.text) {
            if live.hasRequestRunning { live.stop() }
            Task { [coordinator] in await coordinator.dropWhichOne() }
            startNextUtterance()
            return
        }
        // In silence, the first words are what the person opened the pill for; later ones pass the rule of the open
        // window. Over sound, so do the first ones.
        let acted = (live.speech?.actedCount ?? 0) > 0
        // Somebody in the room said them: they are judged as in silence, here and by the safety gate.
        let isVoiceInTheRoom = overSound && transcript.measured == .room
        let isRequest = overSound ? isRequestOverSound(transcript)
            : stopsWhatRuns(transcript.text) || live.hasRequestRunning && opensWithAStop(transcript)
                || conversation?.isRequest(transcript.text, false) != false
        // After the ones the pill was opened for, so are the words of a silent room (`RecentConversation.exchanges(for:)`).
        if isRequest, isVoiceInTheRoom || !overSound && conversationHadRequest { transcript.isJudgedRequest = true }
        if !acted, conversationHadRequest || overSound, !isRequest {
            ShortcutTrace.log("conversation: not a request, ignored chars=\(transcript.text.count) sound=\(overSound)")
            transcripts.record(.discarded, transcript.text)
            model.forgetHeard()
            if overSound, !isVoiceInTheRoom, transcript.measured != .loudspeaker { showSoundHint(for: transcript.text) }
            startNextUtterance()
            return
        }
        conversationHadRequest = true
        var requests = live.requests(ofTheFinal: transcript, isRequest: isRequest)
        // What comes after a stop is judged by itself.
        if case .stop? = requests.first?.kind, !overSound {
            requests.removeAll { if case let .finalTurn(rest) = $0.kind { conversation?.isRequest(rest.text, false) == false } else { false } }
        }
        // Part of it already ran on its partial: over sound, the rest is judged by itself.
        if acted, overSound, !isRequest { requests = requests.filter(live.passesOverSound) }
        live.logFinal(requests, finalCharacters: transcript.text.count)
        // Before the queue runs: what is said during this request is already the next one.
        startNextUtterance()
        live.enqueue(requests)
    }

    /// A final said over the question of the request running goes past the queue, straight to the session, which may make a request
    /// of it. It is one speech with the commands its pause handed over, and which of them were used is told by that, never by when
    /// each got here: one still in the queue leaves it, or it would run again after the question. The queue knows of it before this
    /// returns: the request that asked may end at any moment. False when the final says nothing new, and nothing of it is handed over.
    private func say(_ final: Transcript, over question: UUID, in session: SessionCoordinator) -> Bool {
        guard isOpen else { return true }
        live.beginUtteranceIfNeeded()
        live.stopWaitingForStability()
        let asking = live.running.map { LiveSpeechRequest(kind: .immediate($0), detail: "") }
        let isItsOwnQuestion = asking.map { live.speech?.handedOver($0) == true } ?? false
        let cut = live.speech?.ingest(final).first?.kind
        if isItsOwnQuestion, cut == .finalHandled {
            // What asks is this same speech, and the final says nothing else.
            ShortcutTrace.log("live: final of the question's own request; nothing new")
            startNextUtterance()
            return false
        }
        let waiting = live.takeBackWhatWaits()
        // The words of what was not done go with the final, and what was done before that is left out of it.
        var words = final
        if let undone = isItsOwnQuestion ? asking : waiting.first, case let .finalTurn(rest)? = live.speech?.revoke(undone)?.first?.kind {
            words = rest
        }
        if !waiting.isEmpty { ShortcutTrace.log("live: final over a question; taken from the queue=\(waiting.count)") }
        let marked = Task { await markedAsAnswer(words) }
        let handed = Task { () -> Task<Void, Never>? in
            let answer = await marked.value
            return isOpen && !Task.isCancelled ? await session.handleAnswer(answer, to: question) : nil
        }
        live.takeover = (words, handed)
        let end = Task {
            let answer = await marked.value
            _ = await handed.value
            guard !Task.isCancelled else { return }
            startNextUtterance()
            // Left alone, as words that a video may have said are: what was asked at the pause still waits its turn.
            if !waiting.isEmpty, await session.pendingQuestion == question, await !session.isAnswer(answer.text), !handed.isCancelled, isOpen,
               !Task.isCancelled { live.enqueue(waiting) }
            if !Task.isCancelled { liveSpeechDelivery = nil }
        }
        liveSpeechDelivery = (handed, end)
        return true
    }

    /// "Pare", "pare, rola para baixo", and what is said with a stop still on its way: no answer to the question. The stop ends it, and
    /// what was said after the stop has its turn behind it.
    private func comesWithAStop(_ final: Transcript) -> Bool {
        if live.stopTask != nil || StopPhrases.stopsTheAssistant(final.text) { return true }
        // Over sound, a longer one may be a video's.
        return isInSilence && opensWithAStop(final)
    }

    /// "Pare", and in silence "pare já entendi" and "cancela isso". It never waits behind what it stops.
    private func isOnlyAStop(_ final: Transcript) -> Bool {
        StopPhrases.stopsTheAssistant(final.text) || isInSilence && StopPhrases.onlyStopsTheWork(final.text)
    }

    /// With nothing asked in the conversation, "pare" and "pode cancelar" may be about a typed request, which the queue knows nothing of.
    private func mayBeForWhatWasAskedElsewhere(_ final: Transcript) -> Bool {
        conversing && isOpen && !live.hasRequestRunning
            && (isOnlyAStop(final) || isInSilence && StopPhrases.isAboutWhatRuns(normalized: TextNormalizer.normalize(final.text)))
    }

    private var isInSilence: Bool { !utteranceHeardSound && conversation?.soundPlaying() == false }

    /// "Pare, rola para baixo", "cancela isso e abre o Notas": something is asked for after the stop.
    private func opensWithAStop(_ final: Transcript) -> Bool {
        guard let grammar = live.grammar else { return false }
        var alone = LiveSpeechCoordinator(fastPath: grammar.fastPath, now: speechTime.now)
        alone.hasRequestRunning = true
        guard case let .stop(stop)? = alone.ingest(final).first?.kind else { return false }
        return StopPhrases.onlyStopsTheWork(stop.text)
    }

    private func startNextUtterance() {
        live.endUtterance()
        utteranceHeardSound = false
        utteranceHasWords = false
        finalVoiceTranscript = nil
    }

    /// The queue is empty: the pill is back, the next request reads the screen anew, the window starts over, and a
    /// microphone the request closed (a continuous scroll) opens again.
    private func conversationRequestEnded() async {
        let ignored = live.ignoredClause
        let told = conversationTold
        conversationTold = nil
        live.ignoredClause = false
        live.finalHandled = false
        live.endpointPending = false
        // A partial may have created a note the rest of the same utterance writes into.
        if live.utteranceEnded { live.createdItem = nil }
        giveUpSpeech()
        beginSpeech(handsOverPartials: true)
        armConversationWindow()
        model.forgetHeard()
        // An answer keeps the place until it was read; the pill comes back after it (`answerLeft`).
        if !answerHasThePlace {
            sessionPillYields()
            presentForVoice?()
        }
        model.update(phase: model.phase, mode: model.mode,
                     announcement: ignored ? InvocationLiveSpeech.ignoredClauseDetail : told ?? HeldAnswer.speakNow, audioLevel: model.audioLevel)
        if let words = live.setAsideOverSound {
            live.setAsideOverSound = nil
            showSoundHint(for: words)
        }
        let listens = await voice.isListeningNow
        if !listens, conversing, isOpen, !answering, failureTask == nil { startMicrophone() }
    }

    // MARK: The answer to a question, with the shortcut held

    /// The answer takes the microphone. Nothing of the request stops.
    public func answerBegan() {
        answering = true
        audioWatchdog?.cancel()
        audioWatchdog = nil
    }

    /// The answer's microphone is closed. A conversation listens again.
    public func answerEnded() {
        answering = false
        guard isOpen, conversing, failureTask == nil else { return }
        Task { [weak self, voice] in
            let listens = await voice.isListeningNow
            guard let self, !listens, isOpen, conversing, !answering, failureTask == nil else { return }
            startMicrophone()
        }
    }

    /// Words said over the question that do not answer it: a request in the place of the one that asked. False when this
    /// panel is over and somebody else has to run them.
    public func takeOver(with transcript: Transcript) -> Bool {
        guard isOpen, failureTask == nil else { return false }
        ShortcutTrace.log("answer: not an answer, running it as a request")
        if conversing {
            // As one said in the conversation: a stop reaches it, and the next one waits for it.
            guard live.isTurnRunning, live.stopTask == nil else {
                live.enqueue([LiveSpeechRequest(kind: .finalTurn(transcript), detail: "")])
                return true
            }
            let turn = Task { [coordinator] in await coordinator.runTurn(transcript: transcript) }
            live.takeover = (transcript, Task { turn })
            return true
        }
        submissionTask?.cancel()
        resetLiveSpeech()
        submissionTask = Task { [weak self, coordinator] in
            await coordinator.runTurn(transcript: transcript)
            guard !Task.isCancelled else { return }
            self?.close()
        }
        return true
    }

    /// The same timer as the idle timeout, with the open window's time.
    private func armConversationWindow() {
        idleTimer?.cancel()
        windowEndedMeanwhile = false
        guard let window = conversation?.window else { return }
        idleTimer = Task { [weak self, watchdogSleep] in
            do { try await watchdogSleep(window) } catch { return }
            // A request still running restarts the window when it ends.
            guard !Task.isCancelled, let self, conversing, isOpen, live.queueTask == nil else { return }
            guard !isMeasuring else {
                windowEndedMeanwhile = true
                return
            }
            logListeningEnd("timeout")
            close()
        }
    }

    /// Escape, another key, a tap that types, an error, or the panel closing: what the session started for the words
    /// being said ends now. After a turn there is nothing left of it, and this does nothing. In the order asked: never
    /// before `beginSpeech` arrived.
    private func giveUpSpeech() {
        guard let began = speechBegan else { return }
        speechBegan = nil
        live.stopSpeculation()
        speechGivenUp = Task { [coordinator] in
            await began.value
            await coordinator.cancelSpeech()
        }
    }

    private func resetLiveSpeech() {
        soundHint?.cancel()
        soundHint = nil
        passingLine = nil
        live.reset()
        liveSpeechDelivery?.handed.cancel()
        liveSpeechDelivery?.end.cancel()
        liveSpeechDelivery = nil
    }

    private func makeTranscript(
        _ text: String,
        providerID: String,
        mentionedApplications: [MentionedApplication] = []
    ) -> Transcript {
        let now = Date()
        return Transcript(
            id: UUID(),
            text: text,
            isFinal: true,
            locale: SpeechLanguage.currentLocale(),
            startedAt: now,
            updatedAt: now,
            providerID: providerID,
            mentionedApplications: mentionedApplications
        )
    }

    private func submit(_ transcript: Transcript, kind: InvocationInputKind) {
        finalVoiceTranscript = nil
        resetLiveSpeech()
        stopMicrophone(afterARequestByName: kind == .voice && transcript.origin == .wakePhrase)
        submissionMessage = nil
        if pendingQuestion != nil {
            pendingQuestion = nil
            model.showQuestion(nil)
        }
        let entered = ContinuousClock.now
        submissionTask = Task { [weak self, coordinator, releaseFocus] in
            let started = ContinuousClock.now
            await releaseFocus()
            ShortcutTrace.log(Self.submitTimingLine(
                entered: entered, started: started, released: .now,
                front: NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            ))
            guard !Task.isCancelled else { return }
            let ending = await coordinator.runSubmittedTurn(transcript: transcript)
            guard !Task.isCancelled else { return }
            self?.submissionFinished(ending, kind: kind)
        }
        model.update(phase: .submitting, mode: model.mode,
                     announcement: model.announcement, audioLevel: 0)
    }

    /// A typed request that ended asking the person something keeps the question on screen until the answer;
    /// any other end closes the panel, as before.
    private func submissionFinished(_ ending: InvocationTurnEnding, kind: InvocationInputKind) {
        let message = submissionMessage
        submissionMessage = nil
        guard ending == .asked, kind == .text, let question = message, isOpen, failureTask == nil,
              case .submitting = session?.state else {
            handle(.submissionFinished)
            return
        }
        waitForAnswer(question)
    }

    /// The typing field opens again under the question, with no idle timeout: the answer goes to the same session
    /// as a new request, and Escape or the close button end the invocation (field test M5, 21/12/2026: the question
    /// went away with the pill about 6 s later, before anyone could answer it).
    private func waitForAnswer(_ question: String) {
        ShortcutTrace.log("turn ended asking: the question waits in the typing field")
        pendingQuestion = question
        sessionPillYields()
        model.listening = nil
        model.resetComposer()
        model.showQuestion(question)
        _ = startTypingSession()
        present()
        synchronize()
        focusForTyping()
    }

    private func synchronize() {
        guard failureTask == nil, let invocation = session else { return }
        // Typing ends the conversation: the field has its own timeout.
        if invocation.state == .text { conversing = false }
        if invocation.state != lastLoggedState {
            lastLoggedState = invocation.state
            ShortcutTrace.log("panel state=\(String(describing: invocation.state))")
            switch invocation.state {
            case .text: typingChanged(true)
            case .submitting(.text): typingChanged(false)
            default: break
            }
        }
        // While held, the person decides how long to talk; the limit counts from the release.
        armVoiceWatchdog(invocation.state == .voice && !holding && !conversing)
        if case .closed = invocation.state { return }
        let phase: InvocationPanelModel.Phase = switch invocation.state {
        case .idle, .ready: .ready
        // Let go, it already thinks, even with the last syllable still being heard.
        case .voice: holdReleased && !conversing ? .submitting : .listening
        case .text: .typing
        case .submitting: .submitting
        case .closed: .hidden
        }
        model.update(phase: phase, mode: invocation.configuration.mode,
                     announcement: model.announcement, audioLevel: model.audioLevel)
        rescheduleTimer()
    }

    /// Parakeet transcribes the whole utterance when it ends, loading the model first when it was unloaded
    /// (cold: up to ~18 s). Past `voiceLimit` the pill says so instead of listening forever.
    private func armVoiceWatchdog(_ listening: Bool) {
        guard listening else {
            voiceWatchdog?.cancel()
            voiceWatchdog = nil
            return
        }
        guard voiceWatchdog == nil else { return }
        voiceWatchdog = Task { [weak self, voiceLimit] in
            do { try await Task.sleep(for: voiceLimit) } catch { return }
            ShortcutTrace.log("voice watchdog: no end of speech or transcript in time", level: .error)
            self?.fail(appText("A transcrição não respondeu. Tente de novo.", "Transcription didn't respond. Try again."))
        }
    }

    private func rescheduleTimer() {
        // The conversation window is this timer, armed once per request and not by every change of state.
        if conversing, isOpen { return }
        idleTimer?.cancel()
        idleTimer = nil
        guard isOpen, pendingQuestion == nil, let remaining = session?.remainingTimeout else { return }
        idleTimer = Task { [weak self] in
            do { try await Task.sleep(for: remaining) } catch { return }
            guard let self, var invocation = session else { return }
            let wasListening = invocation.state == .ready && invocation.configuration.mode != .textOnly
                && !invocation.configuration.voiceSkippedInOnboarding
            let effects = invocation.checkTimeout()
            session = invocation
            guard wasListening, invocation.state == .closed(.timedOut) else {
                execute(effects)
                return
            }
            // Nothing was heard: say so in the pill instead of vanishing.
            logListeningEnd("timeout")
            ShortcutTrace.log("panel timed out without speech")
            // `fail` stops the microphone and closes after showing the message.
            execute(effects.filter { $0 != .closePanel && $0 != .closeMicrophone }, synchronizeState: false)
            fail(appText("Não ouvi nenhum pedido. Segure o atalho e fale de novo.", "I didn't hear a request. Hold the shortcut and speak again."))
        }
    }

    private func close() {
        guard isOpen else { return }
        logListeningEnd("closed")
        // Escape (or the shortcut) while a clause said while holding runs: the panel goes, and so does the turn.
        live.interruptRunning(source: Self.interruptSource(closing: session?.state), reason: "closed")
        giveUpSpeech()
        isOpen = false
        holding = false
        holdReleased = false
        closedConversation = conversing
        conversing = false
        live.utteranceEnded = false
        conversationPillShowsTurn = false
        finishWhenListening = false
        failureTask?.cancel()
        failureTask = nil
        voiceWatchdog?.cancel()
        voiceWatchdog = nil
        lastLoggedState = nil
        ShortcutTrace.log("panel closed state=\(session.map { String(describing: $0.state) } ?? "none")")
        idleTimer?.cancel()
        idleTimer = nil
        voiceTask?.cancel()
        levelTask?.cancel()
        errorTask?.cancel()
        voiceTask = nil
        levelTask = nil
        errorTask = nil
        finalVoiceTranscript = nil
        pendingQuestion = nil
        submissionMessage = nil
        resetLiveSpeech()
        answerHasThePlace = false
        model.resetComposer()
        model.showQuestion(nil)
        model.update(phase: .hidden, mode: model.mode, announcement: nil, audioLevel: 0)
        dismiss()
    }

    /// The session's own states while the person still holds the shortcut (`HeldSpeechOverlay`). True when the panel
    /// takes the state: the listening pill stays the only pill, without "Agindo" or "Pronto" next to it. An error or an
    /// interruption is written in it as information; the hold goes on, and only the release ends it. A confirmation
    /// is never taken: it must be seen.
    public func absorbSessionState(_ state: AgentState, detail: String?) -> Bool {
        if isOpen, case .submitting(.text) = session?.state, state == .error || state == .interrupted,
           let detail, !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            submissionMessage = detail
        }
        if isOpen, conversing {
            switch state {
            case .error, .interrupted:
                conversationTold = detail.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            case .thinking, .acting, .awaitingConfirmation: conversationTold = nil
            case .idle, .listening: break
            }
        }
        guard isOpen, holding || conversationPillShowsTurn, failureTask == nil else { return false }
        switch state {
        case .awaitingConfirmation:
            return false
        case .error, .interrupted:
            live.actionFailed = true
            if let detail, !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                model.update(phase: model.phase, mode: model.mode, announcement: detail, audioLevel: model.audioLevel)
            }
            ShortcutTrace.log("live: session state=\(state.rawValue) shown in the held pill")
            return true
        case .idle, .listening, .thinking, .acting:
            return true
        }
    }

    /// An answer begins. In an open conversation the listening pill gives it the place and goes on listening unseen;
    /// true then, and whenever this panel is not in the way.
    public func answerTakesThePlace() -> Bool {
        guard isOpen, !holding, conversing, failureTask == nil else { return false }
        if !answerHasThePlace {
            answerHasThePlace = true
            hideForAnswer()
        }
        return true
    }

    /// The answer left the screen: read, sent away, or followed by new words.
    public func answerLeft() {
        guard answerHasThePlace else { return }
        answerHasThePlace = false
        if isOpen, conversing, failureTask == nil { presentForVoice?() }
    }

    /// Why this opening's listening ended, once. Fixed words only, never what was said.
    private func logListeningEnd(_ reason: String) {
        guard isOpen, !listeningEndLogged, let session, session.configuration.mode != .textOnly else { return }
        listeningEndLogged = true
        ShortcutTrace.log("listening ended reason=\(reason)")
    }

    /// The microphone is not there for this opening (it did not open, answer or send sound; a closed lid): the
    /// error is written as any other, and the recognizer the press started loading gives back what it loaded.
    private func failWithoutMicrophone(_ message: String) {
        guard isOpen, failureTask == nil else { return }
        // Whoever is typing needs no microphone: the field, and what is in it, stay.
        guard !isTyping else {
            ShortcutTrace.log("microphone warning kept from the typing field", level: .warning)
            return
        }
        releaseVoice("microphone")
        fail(message)
    }

    /// The pill is the typing field, or a typed request is on its way.
    private var isTyping: Bool {
        guard let session else { return false }
        if session.configuration.mode == .textOnly { return true }
        switch session.state {
        case .text, .submitting(.text): return true
        default: return false
        }
    }

    /// Once per opening: this opening will not use the voice, so the press's recognizer load is not kept for it.
    private func releaseVoice(_ reason: String) {
        guard !voiceReleased else { return }
        voiceReleased = true
        voiceNotNeeded(reason)
    }

    /// Writes the error in the pill for `failureHold`, then closes. The panel never vanishes without saying why.
    private func fail(_ message: String) {
        guard isOpen, failureTask == nil else { return }
        logListeningEnd("failure")
        ShortcutTrace.log("panel failed; showing the error")
        giveUpSpeech()
        resetLiveSpeech()
        stopMicrophone()
        submissionTask?.cancel()
        idleTimer?.cancel()
        idleTimer = nil
        voiceWatchdog?.cancel()
        voiceWatchdog = nil
        model.update(phase: .failed, mode: model.mode, announcement: message, audioLevel: 0)
        announce(message)
        onFailure(message)
        failureTask = Task { [weak self, failureHold, failureSleep] in
            try? await failureSleep(failureHold)
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }
}

// MARK: Speech that runs before its end

extension InvocationPanelController: InvocationLiveSpeechHost {
    var actsOnPartials: Bool { holding || conversing }
    var finalCharacters: Int { finalVoiceTranscript?.text.count ?? 0 }

    func show(_ detail: String) {
        model.update(phase: model.phase, mode: model.mode, announcement: detail, audioLevel: model.audioLevel)
    }

    /// Held, the pill only shows: it never took the keyboard, so it stays, listening, while the early
    /// clause runs (field feedback, 20/12/2026: it vanished at every action). The final turn, after the
    /// release, gives the screen back as before.
    func makeWay(early: Bool) async {
        let keepsThePill = early && (holding || (conversing && !pillHasKeyboard))
        conversationPillShowsTurn = keepsThePill && conversing
        if !keepsThePill {
            await releaseFocus()
            pillHasKeyboard = false
        }
    }

    func turnEnded() { conversationPillShowsTurn = false }

    /// A line in the listening pill of a shortcut still held.
    private func showWhileHeld(_ detail: String) {
        if holding, isOpen, failureTask == nil { show(detail) }
    }

    func clauseIgnored() { showWhileHeld(InvocationLiveSpeech.ignoredClauseDetail) }

    /// What was done, as a short line in the listening pill. Never "Pronto": the person still talks.
    func clauseEnded(_ request: LiveSpeechRequest) {
        if !live.actionFailed { showWhileHeld(InvocationLiveSpeech.doneDetail(for: request)) }
    }

    func stopSaid() {
        showWhileHeld(InvocationLiveSpeech.stoppedDetail)
        liveSpeechDelivery?.handed.cancel()
    }

    func nothingLeftToRun() { if isOpen, !conversing { finishLiveSpeech() } }

    func corrected(_ detail: String) {
        finalVoiceTranscript = nil
        fail(detail)
    }

    func queueEnded() async {
        if conversing, !Task.isCancelled, isOpen, failureTask == nil {
            await conversationRequestEnded()
            return
        }
        // Opened without the key held, there is no release to wait for: the final that ran ends the request.
        guard !Task.isCancelled, isOpen, !holding, holdReleased || live.finalHandled else { return }
        if live.finalHandled {
            if model.phase == .listening || model.phase == .submitting { finishLiveSpeech() }
            return
        }
        if live.endpointPending {
            live.endpointPending = false
            handle(.endpointReached)
        } else if live.needsFinalTurn, finalVoiceTranscript != nil {
            live.needsFinalTurn = false
            handle(.endpointReached)
        }
    }

    /// The request said while holding ended with nothing left to run: the panel closes, unless the session ignored
    /// a clause, which is then said.
    private func finishLiveSpeech() {
        guard live.ignoredClause else {
            close()
            return
        }
        live.ignoredClause = false
        fail(InvocationLiveSpeech.ignoredClauseFinal)
    }
}
