import Foundation
import Observation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// What Ajustes and the wake listening tell each other.
@MainActor @Observable
public final class WakeStatusModel {
    /// Why the listening is on and cannot run, or nil.
    public internal(set) var unavailability: WakeUnavailability?
    /// The Apple speech model is being downloaded: how much of it, 0...1. Nil when it is not.
    public internal(set) var downloadProgress: Double?
    /// Why the last download did not finish; nil once another one starts, or none is needed.
    public internal(set) var downloadProblem: WakeDownloadProblem?
    /// What the microphone hears, while the window is open or ``isTesting``. ``WakeHearing/quiet`` otherwise.
    public internal(set) var hearing = WakeHearing.quiet
    /// The level a voice must pass to be heard, on the scale of ``WakeHearing/voice(level:)``. Nil while ``hearing`` is not said.
    public internal(set) var minimumLevel: Float?
    /// The test of Ajustes is on screen: it listens and says what it hears, and nothing is done with it.
    public var isTesting = false {
        didSet {
            guard isTesting != oldValue else { return }
            shortcutPresses = 0
            testingChanged(isTesting)
        }
    }
    /// Times the shortcut was pressed during this test: it opens nothing, and the test says it is not needed.
    public private(set) var shortcutPresses = 0
    /// Whether the press belongs to the test, which says so.
    public func takesTheShortcut() -> Bool {
        if isTesting { shortcutPresses += 1 }
        return isTesting
    }
    /// The person changed something in Ajustes, already saved.
    @ObservationIgnored var settingsChanged: (WakeSettings) -> Void = { _ in }
    /// Ajustes opened: what kept the listening from running may be solved.
    @ObservationIgnored var refresh: () -> Void = {}
    /// The person chose another speech language, already saved.
    @ObservationIgnored var speechLanguageChanged: () -> Void = {}
    @ObservationIgnored var testingChanged: (Bool) -> Void = { _ in }
    @ObservationIgnored var tryingAgain: () -> Void = {}

    public init() {}

    /// The person clicked "Tentar de novo".
    public func tryAgain() { tryingAgain() }
}

/// Runs the wake listening for the app: when it exists, when its microphone gives way, and when it comes back.
///
/// - **Off means nothing.** With the setting off there is no listener, no observer, no timer and no task
///   (``isIdle``). They are made when it is turned on and released when it is turned off.
/// - **Only with the person there.** Locked, asleep or with another user on screen, the listener is released and the
///   microphone closed (``SessionPresence``).
/// - **One microphone at a time, the request's first.** A request stops the listening at once and closes its
///   microphone after the request's own delivered its first audio.
/// - **No hole between them.** With a ``MicrophoneTail`` the listening starts from what the other microphone just heard,
///   both ways, and comes back without waiting when the assistant said nothing.
/// - **It never hears itself.** After a request the listening comes back once the assistant's voice ended.
///
/// Every state change is one short line in the log (category `wake`), never with the words heard.
@MainActor
public final class WakeController {
    /// What the controller needs from the Mac, replaceable in tests.
    public struct Environment: Sendable {
        public var makeAudio: @Sendable () -> any WakeAudioSource
        public var makeRecognizer: @Sendable () -> any WakeRecognizer
        public var unavailability: @Sendable (_ locale: String) async -> WakeUnavailability?
        /// Returns once the request's own microphone delivered audio. Cancelled when that is no longer awaited.
        public var requestMicrophoneOpened: @Sendable () async -> Void
        public var assistantIsSpeaking: @Sendable () async -> Bool
        /// Whether another process of this Mac is playing sound, calls and games included; nil when it cannot tell. Read
        /// only when a request without the name arrives.
        public var soundPlaying: @Sendable () async -> Bool?
        /// Whether words said after the name are an order that was only written wrong (`WakePhraseDetector`).
        public var isOrder: (@Sendable (String) -> Bool)?
        /// Whether the grammar does words after the name now; and what knows the name by its sound (`NameInTheSound`). Without
        /// either, a call is what is written.
        public var actsAtOnce: (@Sendable (String) -> Bool)?
        public var nameSound: (any NameSoundScoring)?
        /// What may run before the silence that ends a sentence. Nil: nothing does.
        public var requestAtAPause: (@Sendable () -> RequestAtAPause?)?
        public var clock: any WakeClock
        /// The wake microphone waits at most this for the request's.
        public var handoverLimit: Duration
        /// After the reply's last buffer, the loudspeaker (or a Bluetooth headset) still plays for a moment.
        public var afterSpeech: Duration
        /// How long before trying again a microphone that did not open.
        public var retry: Duration
        /// Closes the wake microphone at the press, without waiting for the request's, to compare both on a real Mac.
        public var closesMicrophoneFirst: Bool
        /// What the microphones heard last; nil leaves each on its own.
        public var tail: MicrophoneTail?
        /// A call that already said its request opens the microphone of "pare" 0.25 s later, or is over before: the wake one
        /// waits at most this for either.
        public var bridgeLimit: Duration
        /// Downloads the speech model of a language, telling how much of it came.
        public var download: @Sendable (_ locale: String, _ progress: @escaping @Sendable (Double) -> Void) async throws -> Void
        /// How loud the person's voice is known to arrive at the microphone in use (`MicrophoneVoiceMemory`).
        public var knownVoiceLevel: @Sendable () -> Float?
        /// The waits before trying again a recognizer that fails; the last one repeats.
        public var recognizerRetries: [Duration]

        public init(
            makeAudio: @escaping @Sendable () -> any WakeAudioSource = {
                #if os(Windows)
                WindowsWakeAudioSource()
                #else
                WakeEngineAudioSource()
                #endif
            },
            makeRecognizer: @escaping @Sendable () -> any WakeRecognizer = {
                #if os(Windows)
                WindowsWakeRecognizer.live() ?? WindowsWakeRecognizer(provider: MissingOnDeviceSpeech())
                #else
                AppleWakeRecognizer()
                #endif
            },
            unavailability: @escaping @Sendable (String) async -> WakeUnavailability? = {
                #if os(Windows)
                await WindowsWakeRecognizer.unavailability(locale: $0)
                #else
                await AppleWakeRecognizer.unavailability(locale: $0)
                #endif
            },
            requestMicrophoneOpened: @escaping @Sendable () async -> Void,
            assistantIsSpeaking: @escaping @Sendable () async -> Bool,
            soundPlaying: @escaping @Sendable () async -> Bool?,
            isOrder: (@Sendable (String) -> Bool)? = nil,
            actsAtOnce: (@Sendable (String) -> Bool)? = nil,
            nameSound: (any NameSoundScoring)? = nil,
            requestAtAPause: (@Sendable () -> RequestAtAPause?)? = nil,
            clock: any WakeClock = ContinuousWakeClock(),
            handoverLimit: Duration = .seconds(3),
            afterSpeech: Duration = .milliseconds(400),
            retry: Duration = .seconds(30),
            closesMicrophoneFirst: Bool = false,
            tail: MicrophoneTail? = nil,
            bridgeLimit: Duration = .milliseconds(700),
            download: @escaping @Sendable (String, @escaping @Sendable (Double) -> Void) async throws -> Void = {
                #if os(Windows)
                try await WindowsWakeRecognizer.download(locale: $0, progress: $1)
                #else
                try await AppleWakeRecognizer.download(locale: $0, progress: $1)
                #endif
            },
            knownVoiceLevel: @escaping @Sendable () -> Float? = { nil },
            recognizerRetries: [Duration] = [.seconds(5), .seconds(30), .seconds(120)]
        ) {
            self.download = download
            self.knownVoiceLevel = knownVoiceLevel
            self.recognizerRetries = recognizerRetries
            self.tail = tail
            self.bridgeLimit = bridgeLimit
            self.makeAudio = makeAudio
            self.makeRecognizer = makeRecognizer
            self.unavailability = unavailability
            self.requestMicrophoneOpened = requestMicrophoneOpened
            self.assistantIsSpeaking = assistantIsSpeaking
            self.soundPlaying = soundPlaying
            self.isOrder = isOrder
            self.actsAtOnce = actsAtOnce
            self.nameSound = nameSound
            self.requestAtAPause = requestAtAPause
            self.clock = clock
            self.handoverLimit = handoverLimit
            self.afterSpeech = afterSpeech
            self.retry = retry
            self.closesMicrophoneFirst = closesMicrophoneFirst
        }
    }

    /// `defaults write dev.versailles.app Versailles.wake.closeMicrophoneFirst -bool true`: for measuring only.
    public static let closesMicrophoneFirstKey = "Versailles.wake.closeMicrophoneFirst"

    /// Opens the app for a call; false when it cannot open now (another request is running, onboarding). Over the empty typing
    /// field it is true at once, and the request starts when the field is gone, or ``callGivenUp()`` says that it does not.
    /// For words in doubt (`WakeActivation.goesOn`) nothing opens yet: true when the model is asked, and
    /// ``wordsInDoubtTaken()`` follows if it takes them.
    public var open: (WakeActivation) -> Bool = { _ in false }
    /// The open window after a request started (until when) or ended (nil).
    public var windowChanged: (ContinuousClock.Instant?) -> Void = { _ in }
    /// The words set aside, written only when the owner of this Mac asked for it (`TranscriptDebugLog`).
    public var transcripts = ShortcutTrace.transcripts
    /// The name was heard and the person still speaks: shows it, with the request so far. Only to be seen; ``open`` or
    /// ``callEnded`` follows.
    public var callHeard: (_ request: String?) -> Void = { _ in }
    /// Runs once for each call shown, before the first ``callHeard``: time to get ready what the request will need.
    public var callBegan: () -> Void = {}
    public var callLevel: (Float) -> Void = { _ in }
    /// What ``callHeard`` showed is no call.
    public var callEnded: () -> Void = {}
    /// What ``callEnded`` just took away may still ask for the request again: it waits, and ``open`` or ``callEnded`` follows.
    public var callHeld: () -> Void = {}
    /// The listening is where a request left it: nothing on its way to the app, nor back from it.
    public var rested: () -> Void = {}
    /// The person is no longer at the Mac.
    public var personLeft: () -> Void = {}
    /// Whether words heard in the open window, without the name, are for the assistant, given whether this Mac plays
    /// sound (nil: unknown).
    public var isForTheAssistant: (_ request: String, _ soundPlaying: Bool?) -> Bool = { _, _ in true }
    /// Whether words refused by ``isForTheAssistant`` and by ``isNamedInFront`` may still go on with what was just done
    /// (`RecentConversation.mayGoOn`): the model then says whom they are for. Asked as ``isNamedInFront`` is.
    public var mayGoOn: (_ request: String) -> Bool = { _ in false }
    /// Somebody said only that it is to be left ("deixa pra lá"). True when words in doubt were being judged, and are left with it.
    public var takenBack: () -> Bool = { false }
    /// What the microphone says of the words of a call heard while this Mac plays. Measured, they are judged as in silence,
    /// here and by the safety gate (`Transcript.measured`).
    public var measure: (WakeActivation) async -> MeasuredVoice? = { _ in nil }
    /// The same at once, by the sound alone, for what is only shown.
    public var measureBySound: (WakeActivation) -> MeasuredVoice? = { _ in nil }
    /// What also passes when nobody can tell who spoke over the sound.
    public var passesWhenNobodyCanTell: (_ request: String) -> Bool = { _ in false }

    /// Whether words ``isForTheAssistant`` refused name something to click in the window in front (`NamedInFront`). Asked only
    /// of what was said in the open window, in silence or by somebody measured in the room.
    public var isNamedInFront: (@Sendable (_ request: String) async -> Bool)?
    /// Past this the rule of the words stands: the person is waiting for the pill, or for nothing at all.
    static let limitForTheScreen: Duration = .milliseconds(250)

    /// Whether what an order is about is here now (`TargetHere`): the tab it names is open, the app is running. Asked only of words
    /// that would pass in silence, said over sound, when the microphone proved neither the person nor the loudspeaker. With nothing
    /// measured, of what only ``passesWhenNobodyCanTell`` lets through: whether it leaves alone whoever is writing.
    public var isItsTargetHere: (@Sendable (_ request: String, _ measured: MeasuredVoice?) async -> Bool)?

    /// Whether who writes the request hears the call again when the listening for the name wrote only the name. If not, the
    /// pill waits for the person to speak.
    public var hearsCallsAgain: () -> Bool = { false }
    /// Hears again, with ``hearsCallsAgain``, a sentence that is nothing to do at once.
    public var secondReader: SecondReader?

    private let status: WakeStatusModel
    private let environment: Environment
    private let presence: SessionPresence
    private var settings = WakeSettings(isEnabled: false)
    private var listener: WakeListener?
    private var listenerLocale: String?
    /// Tells a report of the current listener from one of a listener already released.
    private var listenerID = 0
    public private(set) var requestRunning = false
    /// Whether the last request opened an app, for what is said right after "abre o Notas" ran.
    public var lastRequestOpened = true
    /// The typing field is open. Nothing runs meanwhile, and the name calls.
    private var isTyped = false
    /// Counts the requests started, to tell one that began while a call was being judged.
    private var requestsStarted = 0
    private let handovers = WakeHandovers()
    /// ``callHeard`` ran for the call being said.
    private var showsCall = false
    /// Counted for the pill that waits (`holdsThePill`): it is no longer its own once another call shows.
    private var callsShown = 0
    /// How many sentences are being read again beside the listening (``mentioned(_:)``): each may still be a call.
    private var readingAgain = 0
    /// Waits for the assistant's voice to end after a request.
    private var ending: Task<Void, Never>?
    private var retrying: Task<Void, Never>?
    /// Commands to the listener run one after another, in the order given.
    private var commands: Task<Void, Never>?
    private var pendingCommands = 0
    private var downloading: Task<Void, Never>?
    private var downloadLocale: String?
    /// The person asked for the model and it was not tried since: one try for each time they ask.
    private var mayDownload = false
    /// Failures of the recognizer since it last wrote something, and the waits they already cost.
    private(set) var recognizerFailures = 0
    private var recognizerWaits = 0
    /// Until then a recognizer that fails is left alone, whatever happens meanwhile.
    private var recognizerRestsUntil: ContinuousClock.Instant?
    /// The end of the last test. A voice that began before it is of the test, however late its words come.
    private var testEnded: ContinuousClock.Instant?

    public init(status: WakeStatusModel, environment: Environment, presence: SessionPresence? = nil) {
        self.status = status
        self.environment = environment
        self.presence = presence ?? SessionPresence()
        status.settingsChanged = { [weak self] in self?.apply($0) }
        status.refresh = { [weak self] in self?.askAgain() }
        status.tryingAgain = { [weak self] in self?.askAgain() }
        status.testingChanged = { [weak self] testing in
            guard let self else { return }
            if !testing { testEnded = self.environment.clock.now }
            guard let listener else { return }
            enqueue { await listener.setTesting(testing) }
        }
        status.speechLanguageChanged = { [weak self] in
            guard let self, self.settings.isActive else { return }
            self.mayDownload = true
            self.recognizerRestsUntil = nil
            self.reconcile()
        }
    }

    /// Nothing alive: no listener (so no microphone), no observer, no timer, no task.
    public var isIdle: Bool {
        listener == nil && !presence.isObserving && ending == nil && retrying == nil && commands == nil && downloading == nil
    }

    /// A request is being asked, runs, or ended and the listening is not back yet. The window closes a moment before the app
    /// hears of the request that closed it: only the listener knows then.
    public var isBusy: Bool {
        get async {
            if requestRunning { return true }
            return await listener?.state == .busy
        }
    }

    // MARK: - Settings

    /// Applies the settings now: at launch, and at every change in Ajustes.
    public func apply(_ settings: WakeSettings) {
        // Turned on, or on already when the app opened.
        if settings.isActive, !self.settings.isActive { mayDownload = true }
        self.settings = settings
        // Off and nothing to undo: not even a task.
        guard settings.isActive || !isIdle else {
            status.unavailability = nil
            return
        }
        reconcile()
    }

    /// The person opened Ajustes, or clicked "Tentar de novo": what failed is tried once more, now.
    private func askAgain() {
        mayDownload = true
        guard settings.isActive, status.unavailability == .recognizerFailed else { return refresh() }
        recognizerWaits = 0
        recognizerRestsUntil = nil
        enqueue { [weak self] in
            await self?.release()
            await self?.reconcileNow()
        }
    }

    /// Something outside may have changed (a permission given, a model installed): looks again if it is on.
    public func refresh() {
        guard settings.isActive, status.unavailability != nil else { return }
        reconcile()
    }

    /// The app is quitting.
    public func shutdown() {
        settings.isEnabled = false
        reconcile()
    }

    private func reconcile() {
        // Off closes the microphone even while a handover waits.
        if !settings.isActive || (presence.isObserving && !presence.isPresent) { handovers.release() }
        enqueue { [weak self] in await self?.reconcileNow() }
    }

    private func reconcileNow() async {
        retrying?.cancel()
        retrying = nil
        guard settings.isActive else {
            presence.stop()
            ending?.cancel()
            if ending != nil { requestRunning = false }
            ending = nil
            status.unavailability = nil
            stopDownload()
            status.downloadProblem = nil
            (recognizerFailures, recognizerWaits) = (0, 0)
            recognizerRestsUntil = nil
            await release()
            return
        }
        presence.start { [weak self] present in
            if !present { self?.personLeft() }
            self?.reconcile()
        }
        guard presence.isPresent else {
            await release()
            return
        }
        let locale = WakeSettings.recognizerLocale()
        let reason = await environment.unavailability(locale)
        // Turned off, or the screen locked, while asking: the command those queued comes next.
        guard settings.isActive, presence.isPresent else { return }
        if downloadLocale != locale || reason != .speechModelNotInstalled { stopDownload() }
        // The microphone that did not open is asked again, by a new listener.
        if reason == nil, status.unavailability == .microphoneUnavailable { await release() }
        // Still failing until it writes something.
        status.unavailability = reason ?? (isRecognizerFailing ? .recognizerFailed : nil)
        if let reason {
            ShortcutTrace.log("cannot listen reason=\(reason.rawValue)", level: .warning, category: "wake")
            await release()
            if reason == .speechModelNotInstalled { startDownload(locale: locale) }
            return
        }
        status.downloadProblem = nil
        // Without a listener no voice reaches the recognizer, and the microphone is closed.
        if let until = recognizerRestsUntil, case let now = environment.clock.now, now < until {
            await release()
            startAgain(after: until - now)
            return
        }
        recognizerRestsUntil = nil
        if let listener, listenerLocale == locale {
            await listener.update(settings: settings)
            return
        }
        await release()
        let listener = makeListener(locale: locale)
        self.listener = listener
        listenerLocale = locale
        environment.tail?.keep(true)
        if status.isTesting { await listener.setTesting(true) }
        if requestRunning { await listener.requestStarted() }
        await listener.start()
    }

    private func makeListener(locale: String) -> WakeListener {
        listenerID += 1
        let id = listenerID
        var mayRunAtAPause: (@Sendable (String) -> Bool)?
        if let rules = environment.requestAtAPause { mayRunAtAPause = { rules()?.mayRun($0) == true } }
        return WakeListener(
            settings: settings, audio: environment.makeAudio(), recognizer: environment.makeRecognizer(),
            handler: Handler(controller: self), locale: locale, clock: environment.clock,
            soundPlaying: environment.soundPlaying,
            onRefusal: { [transcripts] in transcripts.record(.wake, $0.text, reason: $0.reason.rawValue) },
            isOrder: environment.isOrder, tail: environment.tail,
            hearsAgain: { [weak self] in await self?.hearsSentencesAgain == true }, handingOver: { [environment, handovers] call in
                guard environment.tail != nil, !environment.closesMicrophoneFirst else { return nil }
                return Self.wait(for: handovers.begin(for: call), in: environment,
                                 limit: call.request == nil ? environment.handoverLimit : environment.bridgeLimit)
            },
            knownVoiceLevel: environment.knownVoiceLevel,
            nameSound: environment.nameSound, actsAtOnce: environment.actsAtOnce,
            mayRunAtAPause: mayRunAtAPause,
            onReport: { [weak self] report in
                switch report {
                case .left(let state, let reason, let time, let levels):
                    ShortcutTrace.log(Self.line(leaving: state, by: reason, after: time, levels: levels), category: "wake")
                case .state(let state):
                    ShortcutTrace.log("state=\(Self.name(of: state))", category: "wake")
                case .microphoneOpened:
                    Task { @MainActor in self?.microphoneChanged(failed: false, listener: id) }
                case .microphoneFailed:
                    Task { @MainActor in self?.microphoneChanged(failed: true, listener: id) }
                case .nameScored(let score, let isOver):
                    ShortcutTrace.log("name in the sound score=\(Self.shown(score, digits: 2)) wholeStart=\(!isOver)", category: "wake")
                case .recognizerFailed(let error):
                    ShortcutTrace.log("recognizer failed \(error)", level: .warning, category: "wake")
                    Task { @MainActor in self?.recognizerFailed(listener: id) }
                case .recognizerWorks:
                    Task { @MainActor in self?.recognizerWorks(listener: id) }
                }
            })
    }

    /// How the listening is, for a report of the person's. Reads only.
    public func report() async -> FailureReportVoice {
        let levels = await listener?.levels
        #if canImport(CoreAudio)
        let microphone = MicrophoneInUse.current()
        var model = FailureReportVoice.AppleModel.unsupported
        if #available(macOS 26, *) { model = await AppleSpeechInventory.system.reported(ofBCP47: WakeSettings.recognizerLocale()) }
        return FailureReportVoice(
            appleModel: model, recognizerFailures: recognizerFailures, noise: levels?.gate.floor, minimum: levels?.gate.onset,
            loudestVoice: levels?.loudestVoice, microphone: microphone?.kind, sampleRate: microphone?.sampleRate,
            channels: microphone?.channels)
        #else
        return FailureReportVoice(
            appleModel: nil, recognizerFailures: recognizerFailures, noise: levels?.gate.floor, minimum: levels?.gate.onset,
            loudestVoice: levels?.loudestVoice)
        #endif
    }

    // MARK: - The speech model

    private func startDownload(locale: String) {
        guard mayDownload, downloading == nil else { return }
        mayDownload = false
        downloadLocale = locale
        status.downloadProblem = nil
        status.downloadProgress = 0
        ShortcutTrace.log("downloading the speech model", category: "wake")
        downloading = Task { [weak self, environment] in
            var problem: WakeDownloadProblem?
            do {
                try await environment.download(locale) { part in
                    Task { @MainActor in self?.downloaded(part, locale: locale) }
                }
            } catch {
                problem = Self.problem(of: error)
                if !Task.isCancelled {
                    ShortcutTrace.log("speech model not downloaded \(WakeRecognizerError(error))", level: .warning, category: "wake")
                }
            }
            guard let self, !Task.isCancelled else { return }
            downloading = nil
            stopDownload()
            status.downloadProblem = problem
            if problem == nil { reconcile() }
        }
    }

    private func downloaded(_ part: Double, locale: String) {
        guard downloading != nil, downloadLocale == locale, part.isFinite else { return }
        // Whole hundredths, and never back: the screen draws each change.
        let part = (min(1, max(0, part)) * 100).rounded() / 100
        if part > status.downloadProgress ?? 0 { status.downloadProgress = part }
    }

    private func stopDownload() {
        downloading?.cancel()
        downloading = nil
        downloadLocale = nil
        if status.downloadProgress != nil { status.downloadProgress = nil }
    }

    nonisolated static func problem(of error: any Error) -> WakeDownloadProblem {
        var next: NSError? = error as NSError
        while let error = next {
            switch (error.domain, error.code) {
            case (NSURLErrorDomain, _): return .offline
            case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError), (NSPOSIXErrorDomain, Int(ENOSPC)): return .noSpace
            default: next = error.userInfo[NSUnderlyingErrorKey] as? NSError
            }
        }
        return .failed
    }

    // MARK: - A recognizer that fails

    /// Once may be chance.
    private var isRecognizerFailing: Bool { recognizerFailures >= 2 }

    private func recognizerFailed(listener id: Int) {
        guard id == listenerID, listener != nil else { return }
        recognizerFailures += 1
        guard isRecognizerFailing else { return }
        status.unavailability = .recognizerFailed
        let waits = environment.recognizerRetries
        guard recognizerRestsUntil == nil, !waits.isEmpty else { return }
        let wait = waits[min(recognizerWaits, waits.count - 1)]
        recognizerWaits += 1
        ShortcutTrace.log("recognizer failed \(recognizerFailures) times; trying again in \(wait)", level: .warning, category: "wake")
        recognizerRestsUntil = environment.clock.now + wait
        reconcile()
    }

    private func recognizerWorks(listener id: Int) {
        guard id == listenerID, listener != nil else { return }
        (recognizerFailures, recognizerWaits) = (0, 0)
        if status.unavailability == .recognizerFailed { status.unavailability = nil }
    }

    private func release() async {
        guard let listener else { return }
        self.listener = nil
        listenerID += 1
        handovers.release()
        await listener.shutdown()
        environment.tail?.keep(false)
    }

    private func microphoneChanged(failed: Bool, listener id: Int) {
        guard id == listenerID, listener != nil else { return }
        guard failed else {
            status.unavailability = isRecognizerFailing ? .recognizerFailed : nil
            return
        }
        status.unavailability = .microphoneUnavailable
        ShortcutTrace.log("microphone unavailable; trying again in \(environment.retry)", level: .warning, category: "wake")
        startAgain(after: environment.retry)
    }

    /// A new listener after a wait, which also looks at the permission and at the model again.
    private func startAgain(after wait: Duration) {
        retrying?.cancel()
        retrying = Task { [weak self, environment] in
            do { try await environment.clock.sleep(for: wait) } catch { return }
            guard let self, !Task.isCancelled else { return }
            retrying = nil
            enqueue { [weak self] in
                await self?.release()
                await self?.reconcileNow()
            }
        }
    }

    /// Why a state ended, with the levels the gate decided by: "checking ended by=text after=1240 ms floor=0.0110
    /// start=0.0220 hold=0.0176". Never what was heard.
    nonisolated static func line(leaving state: WakeListeningState, by reason: WakeChangeReason, after: Duration,
                                 levels: WakeGateLevels) -> String {
        func shown(_ level: Float) -> String { Self.shown(level, digits: 4) }
        return "\(name(of: state)) ended by=\(reason.rawValue) after=\(Int(after / .milliseconds(1))) ms "
            + "floor=\(shown(levels.floor)) start=\(shown(levels.onset)) hold=\(shown(levels.hold))"
    }

    nonisolated private static func shown(_ value: Float, digits: Int) -> String {
        String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    nonisolated static func name(of state: WakeListeningState) -> String {
        switch state {
        case .disabled: "off"
        case .dormant: "resting"
        case .followUp: "window"
        case .recognizing: "checking"
        case .ignoring: "ignoring"
        case .busy: "busy"
        }
    }

    // MARK: - Requests

    /// A request is starting, however it was asked for. Called on the shortcut's way: it only hands a command over.
    public func requestStarted(opensMicrophone: Bool) {
        let wasTyped = isTyped
        (requestRunning, isTyped) = (true, false)
        requestsStarted += 1
        showsCall = false
        ending?.cancel()
        ending = nil
        // A call by voice: the listener said where its words end, and its microphone waits already.
        let call = handovers.takeCall()
        // Sent from the typing field there is no press to speak with, and what the room said before it is nobody's.
        if wasTyped, !opensMicrophone { environment.tail?.begin() } else if call == nil { environment.tail?.beginAtThePress() }
        // Only the name, and the person types: no microphone comes.
        if let call, call.request == nil, !opensMicrophone { handovers.release() }
        guard let listener else { return }
        var opened: (@Sendable () async -> Void)?
        if opensMicrophone, !environment.closesMicrophoneFirst, call == nil {
            opened = Self.wait(for: handovers.begin(), in: environment, limit: environment.handoverLimit)
        }
        enqueue { await listener.requestStarted(closingAfter: opened) }
    }

    /// How long words in doubt wait for what a voice is saying: by then a call has its name written, or nothing at all.
    static let limitForACall: Duration = .seconds(1)

    /// Whether nobody calls right now, for the words in doubt that the model takes: whoever calls goes first. In silence it is
    /// known at once.
    public func nobodyCalls() async -> Bool {
        let limit = environment.clock.now + Self.limitForACall
        while true {
            let state = await listener?.state
            guard settings.isActive, !showsCall else { return false }
            if !requestRunning, readingAgain == 0, state != .recognizing, state != .busy { return true }
            guard environment.clock.now < limit, (try? await environment.clock.sleep(for: .milliseconds(50))) != nil else {
                // A voice with nothing written yet may be saying the name, and one that takes it all back is not talk.
                guard !requestRunning, readingAgain == 0, state == .recognizing, case let .words(said) = status.hearing else { return false }
                return !RequestRefusal.isRefusal(said)
            }
        }
    }

    /// The words in doubt are a request after all, and it runs already. As after any call that said what it wants, the listening
    /// gives way to the microphone of "pare", and what was heard since those words is still somebody's.
    public func wordsInDoubtTaken() {
        requestRunning = true
        requestsStarted += 1
        ending?.cancel()
        ending = nil
        guard let listener else { return }
        let opened = environment.tail == nil || environment.closesMicrophoneFirst ? nil
            : Self.wait(for: handovers.begin(), in: environment, limit: environment.bridgeLimit)
        enqueue { await listener.requestStarted(closingAfter: opened) }
    }

    /// Returns once the request's microphone is open and follows this one, or is not coming.
    nonisolated private static func wait(for handover: WakeHandover, in environment: Environment, limit: Duration)
        -> @Sendable () async -> Void {
        {
            let waited = await handover.wait(for: {
                await environment.requestMicrophoneOpened()
                await environment.tail?.joined()
            }, limit: limit, clock: environment.clock)
            ShortcutTrace.log("handover end=\(waited.end.rawValue) after=\(Int(waited.after / .milliseconds(1))) ms",
                              category: "wake")
        }
    }

    /// The request will not use the microphone after all (a tap that types).
    public func requestMicrophoneNotNeeded() {
        handovers.release()
    }

    /// The request is the typing field, which may stay open for minutes with nothing running: the name calls again, as with
    /// nothing open. Then ``requestStarted(opensMicrophone:)`` when it is sent, or ``requestEnded(madeRequest:)``.
    public func requestIsTyped() {
        guard requestRunning else { return }
        isTyped = true
        listenAgain(madeRequest: false)
    }

    /// The call that ``open`` took over the typing field opens nothing after all: something was written there meanwhile.
    public func callGivenUp() {
        guard requestRunning else { return }
        environment.tail?.begin()
        finishRequest(madeRequest: false)
    }

    /// The request is over. The listening comes back once the assistant's voice ended; the open window starts only
    /// when there was a request (`madeRequest`), not when the panel just opened and closed.
    public func requestEnded(madeRequest: Bool) {
        let wasTyped = isTyped
        isTyped = false
        // The typing field closed for a call by name, or while one was being heard: that one goes on, and has its own end.
        if wasTyped, requestRunning, ending == nil { return }
        guard requestRunning || wasTyped else { return }
        listenAgain(madeRequest: madeRequest)
    }

    private func listenAgain(madeRequest: Bool) {
        let tail = environment.tail
        // Said without a request coming of it (a tap, a hold given up): not one for the window either. Over the typing field
        // the listening is back already, and what it hears is its own.
        if !madeRequest, requestRunning { tail?.begin() }
        // Over before its microphone came, and in silence: the wake one goes on, and is let go once it does.
        if tail == nil || tail?.isHearingTheAssistant == true || !settings.isActive { handovers.release() }
        ending?.cancel()
        guard settings.isActive else {
            ending = nil
            requestRunning = false
            return
        }
        ending = Task { [weak self, environment, handovers] in
            do {
                while await environment.assistantIsSpeaking() {
                    handovers.release()
                    try await environment.clock.sleep(for: .milliseconds(100))
                }
                if tail?.isHearingTheAssistant != false {
                    try await environment.clock.sleep(for: environment.afterSpeech)
                }
            } catch { return }
            guard let self, !Task.isCancelled else { return }
            ending = nil
            finishRequest(madeRequest: madeRequest)
        }
    }

    private func finishRequest(madeRequest: Bool) {
        requestRunning = false
        guard let listener else {
            handovers.release()
            // Nothing to come back to, and whoever waits for a free moment has it.
            rested()
            return
        }
        enqueue { [handovers, isTyped] in
            // With the typing field open only the name is listened to.
            if isTyped {
                await listener.requestIsTyped()
            } else if madeRequest { await listener.requestFinished() } else { await listener.requestDismissed() }
            handovers.release()
        }
    }

    /// The person clicked the open-microphone indicator.
    public func endWindow() {
        guard let listener else { return }
        enqueue { await listener.endFollowUp() }
    }

    /// The name in the text so far. Over this Mac's sound a video may have said it, so it is shown only when the microphone
    /// measured somebody in the room; if not, the final text opens the pill as always.
    func calling(_ call: WakeActivation) {
        guard settings.isActive, !requestRunning, !isOfTheTest(call) else { return }
        if !showsCall {
            guard call.soundWhileSaid == false || measureBySound(call) != nil else { return }
            showsCall = true
            callsShown += 1
            ShortcutTrace.log("name heard: showing the pill", category: "wake")
            callBegan()
            if hearsSentencesAgain { secondReader?.nameHeard() }
        }
        callHeard(call.request)
    }

    func callingLevel(_ level: Float) {
        if showsCall { callLevel(level) }
    }

    /// What the listener hears, for the pill of the window and for the test.
    func hears(_ hearing: WakeHearing, minimumLevel: Float?) {
        if status.hearing != hearing { status.hearing = hearing }
        if status.minimumLevel != minimumLevel { status.minimumLevel = minimumLevel }
    }

    /// The pill that just went away waits for the other recognizer, instead of going and coming back, while what was written may
    /// be a request misheard. False when it does not wait.
    private func holdsThePill(for sentence: WakeActivation, names: WakePhraseDetector) -> Bool {
        guard sentence.wasTakenBack, sentence.soundWhileSaid != nil,
              SecondHearing.mayBeACallMisheard(sentence.written, score: sentence.nameScore, names: names) else { return false }
        callHeld()
        return true
    }

    func notCalling() {
        guard showsCall else { return }
        showsCall = false
        ShortcutTrace.log("not a call: the pill goes away", category: "wake")
        callEnded()
    }

    private var hearsSentencesAgain: Bool { secondReader != nil && !status.isTesting && hearsCallsAgain() }

    /// Set aside as talk about the name, or with no name written: heard again beside the listening, which goes on.
    func mentioned(_ mention: WakeActivation) {
        guard settings.isActive, !requestRunning, !isOfTheTest(mention), hearsSentencesAgain, let secondReader else { return }
        let started = requestsStarted, closed = environment.clock.now
        let names = WakePhraseDetector(settings: settings, isOrder: environment.isOrder)
        // The sound already says that the name is there: no brake, and no words needed for it.
        if mention.mayHoldTheName, !mention.isByTheSound, !secondReader.mayHoldTheName(mention, names: names, at: closed) { return }
        let holds = holdsThePill(for: mention, names: names), shown = callsShown
        readingAgain += 1
        Task {
            defer { readingAgain -= 1 }
            var mention = mention, opened = false
            // A call that came meanwhile has the pill now.
            defer { if holds, !opened, shown == callsShown { callEnded() } }
            if mention.isByTheSound {
                guard let call = await provenByTheSound(mention, reader: secondReader, wasShown: mention.wasTakenBack, names: names, closed: closed),
                      started == requestsStarted, !requestRunning, settings.isActive, !call.isNotUnderstood || shown == callsShown,
                      presence.confirmPresent() else { return }
                opened = takesPlace(call)
                return
            }
            let isOverSound = mention.soundWhileSaid == true
            // With no name, what this Mac said is not read at all.
            let begun = isOverSound && !mention.mayHoldTheName ? secondReader.begin(mention) : nil
            if isOverSound {
                mention.measured = await measure(mention)
                guard mention.measured != .loudspeaker else { return }
            }
            let call = mention.mayHoldTheName
                ? await secondReader.hearTheName(in: mention, isOverSound: isOverSound, names: names, closed: closed, clock: environment.clock)
                : await secondReader.hear(mention, begun: begun, isOverSound: isOverSound, names: names, closed: closed,
                                          clock: environment.clock, asks: { _, _ in true })
            guard let call, !call.isMention, started == requestsStarted, !requestRunning, settings.isActive,
                  !call.isNotUnderstood || shown == callsShown, presence.confirmPresent() else { return }
            opened = takesPlace(call)
        }
    }

    /// Opens for a call heard beside the listening. Over the typing field, the app is busy with it before the field is gone.
    private func takesPlace(_ call: WakeActivation) -> Bool {
        guard open(call) else {
            ShortcutTrace.log("call refused: the app is busy", level: .warning, category: "wake")
            return false
        }
        if isTyped { requestRunning = true }
        return true
    }

    func called(_ activation: WakeActivation) async {
        if await !opens(activation) { notCalling() }
        showsCall = false
    }

    /// Whether it was said to the test of Ajustes, which may be over before the last words are written.
    private func isOfTheTest(_ call: WakeActivation) -> Bool {
        if status.isTesting { return true }
        guard let testEnded, let voiceSince = call.voiceSince else { return false }
        return voiceSince <= testEnded
    }

    /// A call that only the sound of the name made, with the words that stand; nil when nobody knows that a person said it.
    ///
    /// It has the authority of words without the name (`RequestSpeaker.anyone`): judged here to be a request, and asked about
    /// by the safety gate as any of the open window.
    private func provenByTheSound(_ call: WakeActivation, reader: SecondReader?, wasShown: Bool, names: WakePhraseDetector,
                                  closed: ContinuousClock.Instant) async -> WakeActivation? {
        var call = call
        let isOverSound = call.soundWhileSaid != false
        // The name alone has no words to measure: over sound it may be anybody's.
        if isOverSound {
            guard call.request != nil else { return nil }
            call.measured = await measure(call)
            guard isKnownToBeSaidHere(call) else { return nil }
        }
        if let reader {
            guard let heard = await reader.hearByTheSound(call, isOverSound: isOverSound, wasShown: wasShown, names: names, closed: closed,
                                                          clock: environment.clock) else { return nil }
            call = heard
            guard !isOverSound || isKnownToBeSaidHere(call) else { return nil }
        }
        call.isJudgedRequest = call.isByTheSound && (!isOverSound || call.measured?.isSomebodyNear == true)
        return call
    }

    /// Not measured, or the loudspeaker's, nothing passes. Part of it only as in the open window: what moves the screen.
    private func isKnownToBeSaidHere(_ call: WakeActivation) -> Bool {
        switch call.measured {
        case nil, .loudspeaker: false
        case .room, .silence: true
        case .partly, .mixed: !call.isByTheSound || call.request.map { isForTheAssistant($0, true) } == true
        }
    }

    /// Whether the app opened for the call.
    private func opens(_ activation: WakeActivation) async -> Bool {
        var activation = activation
        // Turned off while the call was on its way. The listener is being released; one that stays (off and on again)
        // goes back to waiting.
        guard settings.isActive else {
            ShortcutTrace.log("call refused: turned off", category: "wake")
            if let listener, !requestRunning {
                enqueue { [handovers] in
                    await listener.requestDismissed()
                    handovers.release()
                }
            }
            return false
        }
        // Only a test: the words are on the screen already, and nothing is done with them.
        if isOfTheTest(activation) {
            if status.isTesting, activation.phrase == nil, !activation.isByTheSound, let request = activation.request { status.hearing = .setAside(request, .nameNotRecognized) }
            ShortcutTrace.log("called in the test byName=\(activation.phrase != nil)", category: "wake")
            requestRunning = true
            finishRequest(madeRequest: false)
            return false
        }
        if let done = activation.goesOnWith, let said = activation.request {
            guard case let .request(rest, continues)? = environment.requestAtAPause?()?.rest(of: done, in: said, opened: lastRequestOpened) else {
                ShortcutTrace.log("the rest of the sentence asks for nothing more", category: "wake")
                requestRunning = true
                finishRequest(madeRequest: false)
                return false
            }
            // Once this Mac plays something, the name said before it no longer tells who speaks now.
            if activation.soundWhileSaid != false { (activation.source, activation.phrase) = (.followUp, nil) }
            // The sound has what ran too.
            if rest != said { (activation.wordTimes, activation.sound) = (nil, nil) }
            (activation.request, activation.continuesLastAction) = (rest, continues)
        }
        let words = activation.request?.split(separator: " ").count ?? 0
        ShortcutTrace.log("called source=\(activation.source.rawValue) byName=\(activation.phrase != nil) words=\(words)",
                          category: "wake")
        // Words in doubt became a request with this call on its way: that one has its own end.
        let anotherRuns = requestRunning && ending == nil
        requestRunning = true
        // Of the typing field, which closed as the name was said.
        ending?.cancel()
        ending = nil
        let closed = environment.clock.now, reader = activation.sound == nil || !hearsSentencesAgain ? nil : secondReader
        let names = WakePhraseDetector(settings: settings, isOrder: environment.isOrder)
        if activation.isByTheSound {
            let started = requestsStarted
            let call = await provenByTheSound(activation, reader: reader, wasShown: showsCall || activation.wasTakenBack, names: names, closed: closed)
            // The shortcut was pressed meanwhile: its request goes first, and ends as its own.
            guard started == requestsStarted else { return false }
            guard let call, settings.isActive else {
                ShortcutTrace.log("call refused: only the sound had the name", category: "wake")
                transcripts.record(.discarded, activation.written.isEmpty ? activation.request ?? "" : activation.written)
                finishRequest(madeRequest: false)
                return false
            }
            activation = call
        } else if activation.origin == .openMicrophone, let request = activation.request {
            let started = requestsStarted
            let playing = activation.soundWhileSaid == true ? true : await environment.soundPlaying()
            // The shortcut was pressed meanwhile: its request goes first, and ends as its own.
            guard started == requestsStarted else { return false }
            guard settings.isActive else {
                requestRunning = false
                return false
            }
            // Stopping waits for no proof.
            let stops = StopPhrases.stopsTheAssistant(request)
            // A video may talk for the whole window: only what could be a request is worth a second transcription.
            func mayAsk(_ words: String) -> Bool { playing == false || isForTheAssistant(words, false) || isForTheAssistant(words, playing) }
            let firstMayAsk = stops || mayAsk(request)
            let begun = playing != false && !stops ? reader?.begin(activation) : nil
            if playing != false, !stops, reader != nil || firstMayAsk || mayGoOn(request) {
                activation.measured = await measure(activation)
                guard started == requestsStarted else { return false }
                guard settings.isActive else {
                    requestRunning = false
                    return false
                }
            }
            func isAsInSilence(_ measured: MeasuredVoice?) -> Bool { playing == false || measured?.isSomebodyNear == true }
            func asks(_ words: String, _ measured: MeasuredVoice?) -> Bool {
                switch measured {
                case _ where !(words == request ? firstMayAsk : mayAsk(words)): false
                case .loudspeaker: false
                case .none where !isAsInSilence(measured) && !stops: isForTheAssistant(words, playing) || passesWhenNobodyCanTell(words)
                default: isForTheAssistant(words, isAsInSilence(measured) ? false : playing)
                }
            }
            /// An order nobody knows who gave: what it is about may tell.
            func isInDoubt(_ words: String, _ measured: MeasuredVoice?) -> Bool {
                isItsTargetHere != nil && measured?.isInDoubt == true && isForTheAssistant(words, false)
            }
            let first = activation.measured
            if let reader, !stops, activation.measured != .loudspeaker {
                // The name of what is asked for may be right only in the second words. They take the place of none that pass by themselves.
                activation = await reader.hear(activation, begun: begun, isOverSound: playing != false, names: names, closed: closed,
                                               clock: environment.clock, asks: { asks($0, $1) || first?.isInDoubt == true && $0 != request && isInDoubt($0, $1) })
                guard started == requestsStarted else { return false }
                guard settings.isActive else {
                    requestRunning = false
                    return false
                }
            }
            var isRequest = asks(activation.request ?? request, activation.measured), hasItsTarget = false
            // Only the name of what they open or close lets them through.
            if isRequest, !stops, activation.measured == nil, playing != false, let isItsTargetHere, !isForTheAssistant(activation.request ?? request, playing) {
                isRequest = await isItsTargetHere(activation.request ?? request, nil)
                guard started == requestsStarted else { return false }
                guard settings.isActive else {
                    requestRunning = false
                    return false
                }
            }
            if !isRequest {
                var heard = [(words: activation.request ?? request, measured: activation.measured)]
                if heard[0].words != request { heard.append((request, .counting(first, with: activation.measured))) }
                for (words, measured) in heard where !hasItsTarget && isInDoubt(words, measured) {
                    guard let measured, await isItsTargetHere?(words, measured) == true else { continue }
                    (activation.request, activation.measured, hasItsTarget, isRequest) = (words, measured, true, true)
                }
                guard started == requestsStarted else { return false }
                guard settings.isActive else {
                    requestRunning = false
                    return false
                }
            }
            if !isRequest, activation.measured != .loudspeaker, isAsInSilence(activation.measured) {
                isRequest = await namesSomethingInFront(activation.request ?? request)
                guard started == requestsStarted else { return false }
                guard settings.isActive else {
                    requestRunning = false
                    return false
                }
                if !isRequest, RequestRefusal.isRefusal(activation.request ?? request), takenBack() {
                    ShortcutTrace.log("taken back: the words in doubt are left", category: "wake")
                } else if !isRequest, mayGoOn(activation.request ?? request) {
                    ShortcutTrace.log("may go on with the last request; the model tells", category: "wake")
                    activation.goesOn = .perhaps
                    isRequest = true
                }
            }
            guard isRequest else {
                ShortcutTrace.log("not for the assistant; the window goes on", category: "wake")
                transcripts.record(.discarded, request)
                status.hearing = .setAside(request, isAsInSilence(activation.measured) ? .notARequest : .soundPlaying)
                finishRequest(madeRequest: false)
                return false
            }
            activation.isJudgedRequest = (isAsInSilence(activation.measured) || hasItsTarget) && activation.goesOn == nil
        } else if activation.request.map(StopPhrases.stopsTheAssistant) != true {
            let started = requestsStarted, isOverSound = activation.soundWhileSaid == true
            let begun = isOverSound ? reader?.begin(activation) : nil
            if isOverSound, activation.request != nil || reader != nil {
                activation.measured = await measure(activation)
                guard started == requestsStarted else { return false }
            }
            if activation.measured == .loudspeaker, activation.request == nil {
                activation.measured = nil
            } else if activation.measured != .loudspeaker, let reader {
                activation = await reader.hear(activation, begun: begun, isOverSound: isOverSound, names: names, closed: closed,
                                               clock: environment.clock, asks: { _, _ in true })
                guard started == requestsStarted else { return false }
            }
            // The name too was said by what this Mac plays.
            if activation.measured == .loudspeaker {
                ShortcutTrace.log("call refused: this Mac said it", category: "wake")
                transcripts.record(.discarded, activation.request ?? activation.written)
                finishRequest(madeRequest: false)
                return false
            }
            guard settings.isActive else {
                finishRequest(madeRequest: false)
                return false
            }
        }
        activation.sound = nil
        guard presence.confirmPresent() else {
            ShortcutTrace.log("call refused: nobody at the Mac", level: .warning, category: "wake")
            finishRequest(madeRequest: false)
            return false
        }
        if activation.isUnfinished { activation.isUnfinished = hearsCallsAgain() && environment.tail?.offersACall == true }
        guard open(activation) else {
            ShortcutTrace.log("call refused: the app is busy", level: .warning, category: "wake")
            if !anotherRuns { finishRequest(madeRequest: false) }
            return false
        }
        // Nobody's request yet: the listening goes on with what was left of the window, and hears whoever calls meanwhile.
        if activation.goesOn == .perhaps {
            finishRequest(madeRequest: false)
            return true
        }
        // Only now: a shortcut pressed meanwhile keeps the app, and hears nothing of the call.
        if activation.isUnfinished { environment.tail?.hearTheCallAgain() }
        return true
    }

    private func namesSomethingInFront(_ request: String) async -> Bool {
        guard let isNamedInFront else { return false }
        let began = environment.clock.now
        let (answers, answer) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let reading = Task(priority: .userInitiated) {
            answer.yield(await isNamedInFront(request))
            answer.finish()
        }
        let waiting = Task { [clock = environment.clock] in
            try? await clock.sleep(for: Self.limitForTheScreen)
            answer.finish()
        }
        defer {
            waiting.cancel()
            reading.cancel()
        }
        var found: Bool?
        for await isNamed in answers {
            found = isNamed
            break
        }
        ShortcutTrace.log("read in front: \(found.map { $0 ? "named" : "not named" } ?? "too late") "
            + "after=\(Int((environment.clock.now - began) / .milliseconds(1))) ms", category: "wake")
        return found == true
    }

    fileprivate func window(until: ContinuousClock.Instant?) {
        secondReader?.windowChanged(until: hearsSentencesAgain ? until : nil, clock: environment.clock)
        windowChanged(until)
    }

    private func enqueue(_ command: @escaping @MainActor () async -> Void) {
        let previous = commands
        pendingCommands += 1
        commands = Task { [weak self] in
            await previous?.value
            await command()
            guard let self else { return }
            pendingCommands -= 1
            guard pendingCommands == 0 else { return }
            commands = nil
            if !requestRunning { rested() }
        }
    }

    #if os(Windows)
    /// Everything asked so far is done: a listener that was on its way is there, or is not coming.
    func settled() async { await commands?.value }
    #endif

    /// Waits for the commands given so far (tests).
    func settleForTesting() async {
        while let commands { await commands.value }
        await listener?.settle()
    }
    var listenerForTesting: WakeListener? { listener }

    /// The listener's side of the app, without keeping the controller alive. On the main actor, so that what the listener
    /// says arrives in the order it was said.
    @MainActor private struct Handler: WakeActivationHandler {
        weak var controller: WakeController?

        /// Only shows the call: the name alone does not say whether a request follows it.
        func prepareVoiceMode(_ call: WakeActivation) async { controller?.calling(call) }
        func dismissPreparedVoiceMode() async { controller?.notCalling() }
        func hearAgain(_ mention: WakeActivation) async { controller?.mentioned(mention) }
        nonisolated func voiceLevelChanged(_ level: Float) {
            Task { @MainActor in controller?.callingLevel(level) }
        }

        func openVoiceMode(_ activation: WakeActivation) async {
            await controller?.called(activation)
        }

        func followUpWindowChanged(isOpen: Bool, until: ContinuousClock.Instant?) async {
            controller?.window(until: isOpen ? until : nil)
        }

        func hearingChanged(_ hearing: WakeHearing, minimumLevel: Float?) async {
            controller?.hears(hearing, minimumLevel: minimumLevel)
        }
    }
}

/// The handover under way, if any. A newer one takes its place, and lets it go.
final class WakeHandovers: @unchecked Sendable {
    private let lock = NSLock()
    private var current: (handover: WakeHandover, call: WakeActivation?)?

    /// `call`: begun by the listener, for a call by voice.
    func begin(for call: WakeActivation? = nil) -> WakeHandover {
        let handover = WakeHandover()
        let before = lock.withLock { () -> WakeHandover? in
            defer { current = (handover, call) }
            return current?.handover
        }
        before?.release()
        return handover
    }

    /// The call that began it, said once: the request after that one is not its.
    func takeCall() -> WakeActivation? {
        lock.withLock {
            defer { current?.call = nil }
            return current?.call
        }
    }

    func release() {
        lock.withLock { () -> WakeHandover? in
            defer { current = nil }
            return current?.handover
        }?.release()
    }
}

/// The moment between the request's microphone opening and the wake microphone closing.
final class WakeHandover: Sendable {
    enum End: String, Sendable { case opened, released, timedOut }

    private let released: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    init() { (released, continuation) = AsyncStream.makeStream() }

    /// Stops waiting: the other microphone is not coming.
    func release() { continuation.finish() }

    func wait(for opened: @escaping @Sendable () async -> Void, limit: Duration, clock: any WakeClock) async
        -> (end: End, after: Duration) {
        let began = clock.now
        let end = await withTaskGroup(of: End.self) { group in
            group.addTask { await opened(); return .opened }
            group.addTask { [released] in for await _ in released {}; return .released }
            group.addTask { try? await clock.sleep(for: limit); return .timedOut }
            let first = await group.next() ?? .timedOut
            group.cancelAll()
            return first
        }
        return (end, clock.now - began)
    }
}
