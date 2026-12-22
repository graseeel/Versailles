import Foundation
import VersaillesCore

/// Monotonic time for the wake machine, injectable for tests.
public protocol WakeClock: Sendable {
    var now: ContinuousClock.Instant { get }
    func sleep(for duration: Duration) async throws
}

public struct ContinuousWakeClock: WakeClock {
    private let clock = ContinuousClock()
    public init() {}
    public var now: ContinuousClock.Instant { clock.now }
    public func sleep(for duration: Duration) async throws {
        try await clock.sleep(for: duration)
    }
}

/// Time limits of the wake listening.
public struct WakeTimings: Hashable, Sendable {
    /// How long the recognizer may run on one utterance without finding the phrase (or a start
    /// that could still become it) before it is stopped.
    public var verifyWindow: Duration
    /// The longest request captured after the phrase before it is sent as is.
    public var captureLimit: Duration
    /// After the end of speech, how long to wait for the recognizer's final text before using
    /// the last partial.
    public var finalDrain: Duration

    public init(
        verifyWindow: Duration = .seconds(3),
        captureLimit: Duration = .seconds(15),
        finalDrain: Duration = .milliseconds(800)
    ) {
        self.verifyWindow = verifyWindow
        self.captureLimit = captureLimit
        self.finalDrain = finalDrain
    }
}

/// How the app was called.
public enum WakeActivationSource: String, Hashable, Sendable {
    /// The person said a wake phrase.
    case wakePhrase
    /// The person spoke during the open window after a request, without the name.
    case followUp
}

/// The call handed to the app: open in speech mode, with the request when one was heard.
public struct WakeActivation: Hashable, Sendable {
    public var source: WakeActivationSource
    /// The wake phrase heard, as written in the settings; `nil` in the open window when the
    /// person did not say it.
    public var phrase: String?
    /// What came after the phrase ("abre o YouTube"); `nil` when the person only called.
    public var request: String?
    /// Whether this Mac played sound at some moment of the utterance, or just before it; nil when nobody watched.
    public var soundWhileSaid: Bool?
    /// The words had no name and were judged to be for the assistant.
    public var isJudgedRequest = false

    public init(source: WakeActivationSource, phrase: String?, request: String?, soundWhileSaid: Bool? = nil) {
        self.source = source
        self.phrase = phrase
        self.request = request
        self.soundWhileSaid = soundWhileSaid
    }

    /// How the router should take the words: a call by name is a request; words heard in the open window
    /// without the name still go through the side-conversation filter.
    public var origin: RequestOrigin { phrase == nil ? .openMicrophone : .wakePhrase }
}

/// Inputs to ``WakeListeningMachine``.
public enum WakeEvent: Hashable, Sendable {
    case settingsChanged(WakeSettings)
    /// The voice gate heard voice start.
    case voiceStarted
    /// The voice gate heard voice end.
    case voiceEnded
    /// Text from the short recognizer session.
    case transcript(String, isFinal: Bool)
    /// The recognizer could not start or stopped with an error.
    case recognizerFailed
    /// The app started handling a request (by shortcut or by voice): its own voice pipeline owns
    /// the microphone now.
    case requestStarted
    /// The app finished the request; the open window starts, if it is on.
    case requestFinished
    /// The app closed without a request (a tap that typed nothing, words that were not for the assistant).
    /// No new window opens; one that was open keeps its own deadline.
    case requestDismissed
    /// The person closed the open window (clicked the microphone indicator).
    case endFollowUp
    /// Time passed; checks the limits.
    case tick
}

/// Side effects for the driver (``WakeListener``) to carry out.
public enum WakeEffect: Hashable, Sendable {
    /// Open the low-power microphone stream and run the voice gate.
    case startListening
    case stopListening
    /// Start a short on-device recognizer session, fed with the pre-roll audio.
    case startRecognizer
    /// Mark the end of the utterance, so the recognizer sends its final text.
    case finishRecognizer
    /// Stop and release the recognizer session.
    case cancelRecognizer
    /// The phrase was heard on partial text: get speech mode ready (no visible change yet).
    case prepareVoiceMode
    /// What was prepared is not needed: the phrase turned out to be a mention.
    case dismissPreparedVoiceMode
    /// Open the app in speech mode.
    case openVoiceMode(WakeActivation)
    /// The open window started (show the microphone indicator) and ends at the deadline.
    case followUpOpened(until: ContinuousClock.Instant)
    case followUpClosed
}

/// Where the wake listening is.
public enum WakeListeningState: Hashable, Sendable {
    /// Off in the settings: no microphone, no recognizer.
    case disabled
    /// Waiting for voice; only the gate runs.
    case dormant
    /// The open window after a request: speech counts as a request without the name.
    case followUp(until: ContinuousClock.Instant)
    /// The recognizer is on for one utterance.
    case recognizing
    /// This utterance is not a call: the recognizer is off until the voice ends.
    case ignoring
    /// The app is handling a request; the wake microphone is off.
    case busy
}

/// The wake listening logic, pure and synchronous: events in, effects out, time from an
/// injected clock. Rules:
///
/// - **Settings off, nothing on.** While ``WakeSettings/isActive`` is false no effect opens the
///   microphone or the recognizer.
/// - **Cheap rest.** At rest only the voice gate runs. The recognizer starts on voice, lives at
///   most ``WakeTimings/verifyWindow`` unless the phrase (or the start of it) is heard, and
///   stops as soon as the text shows the utterance is not a call.
/// - **Direct call.** See ``WakePhraseDetector``.
/// - **Open window.** After a request, with the window on, the next utterance is a request
///   even without the name, until the deadline. The window is counted from the end of the
///   request and never cuts an utterance in progress.
public struct WakeListeningMachine: Sendable {
    private enum Rest: Hashable, Sendable {
        case dormant
        case followUp(until: ContinuousClock.Instant)
    }

    private struct Recognition: Sendable {
        var startedAt: ContinuousClock.Instant
        var inFollowUp: Bool
        var lastText = ""
        var heardPhrase = false
        var prepared = false
        var drainingSince: ContinuousClock.Instant?
    }

    private enum Phase: Sendable {
        case disabled
        case resting
        case recognizing(Recognition)
        case ignoring
        case busy
    }

    public let timings: WakeTimings
    public private(set) var settings: WakeSettings
    public private(set) var detector: WakePhraseDetector
    private let clock: any WakeClock
    private let lexicon: WakeLexicon
    private var phase: Phase = .disabled
    private var rest: Rest = .dormant
    /// The open window the app's opening interrupted, for ``WakeEvent/requestDismissed``.
    private var interruptedWindow: ContinuousClock.Instant?
    private var voiceActive = false
    private var appBusy = false

    public init(
        settings: WakeSettings,
        timings: WakeTimings = WakeTimings(),
        lexicon: WakeLexicon = .standard,
        clock: any WakeClock = ContinuousWakeClock()
    ) {
        self.settings = settings
        self.timings = timings
        self.lexicon = lexicon
        self.clock = clock
        self.detector = WakePhraseDetector(settings: settings, lexicon: lexicon)
    }

    public var state: WakeListeningState {
        switch phase {
        case .disabled: return .disabled
        case .busy: return .busy
        case .ignoring: return .ignoring
        case .recognizing: return .recognizing
        case .resting:
            switch rest {
            case .dormant: return .dormant
            case .followUp(let until): return .followUp(until: until)
            }
        }
    }

    /// Whether the microphone stream should be open now.
    public var isListening: Bool {
        switch phase {
        case .disabled, .busy: return false
        case .resting, .recognizing, .ignoring: return true
        }
    }

    /// Whether ``WakeEvent/tick`` has anything to check. At dormant rest it does not, so the
    /// driver needs no timer then.
    public var needsTicks: Bool {
        switch phase {
        case .recognizing: return true
        case .resting: if case .followUp = rest { return true } else { return false }
        case .disabled, .ignoring, .busy: return false
        }
    }

    /// Starts from the current settings. Call once.
    public mutating func start() -> [WakeEffect] {
        guard case .disabled = phase, settings.isActive else { return [] }
        if appBusy {
            phase = .busy
            return []
        }
        phase = .resting
        rest = .dormant
        return [.startListening]
    }

    public mutating func handle(_ event: WakeEvent) -> [WakeEffect] {
        switch event {
        case .settingsChanged(let newSettings):
            return apply(newSettings)
        case .voiceStarted:
            voiceActive = true
            return voiceStarted()
        case .voiceEnded:
            voiceActive = false
            return voiceEnded()
        case .transcript(let text, let isFinal):
            return transcript(text, isFinal: isFinal)
        case .recognizerFailed:
            return recognizerFailed()
        case .requestStarted:
            return requestStarted()
        case .requestFinished:
            return requestFinished()
        case .requestDismissed:
            return requestDismissed()
        case .endFollowUp:
            return endFollowUp()
        case .tick:
            return tick()
        }
    }

    // MARK: Settings

    private mutating func apply(_ newSettings: WakeSettings) -> [WakeEffect] {
        settings = newSettings
        detector = WakePhraseDetector(settings: newSettings, lexicon: lexicon)
        if !newSettings.isActive {
            return turnOff()
        }
        switch phase {
        case .disabled:
            if appBusy {
                phase = .busy
                return []
            }
            phase = .resting
            rest = .dormant
            voiceActive = false
            return [.startListening]
        case .resting:
            // The window was turned off while open.
            if case .followUp = rest, newSettings.followUpDuration == nil {
                rest = .dormant
                return [.followUpClosed]
            }
            return []
        case .recognizing, .ignoring, .busy:
            return []
        }
    }

    private mutating func turnOff() -> [WakeEffect] {
        var effects: [WakeEffect] = []
        switch phase {
        case .disabled:
            return []
        case .recognizing(let recognition):
            effects.append(.cancelRecognizer)
            if recognition.prepared { effects.append(.dismissPreparedVoiceMode) }
            if recognition.inFollowUp { effects.append(.followUpClosed) }
            effects.append(.stopListening)
        case .resting:
            if case .followUp = rest { effects.append(.followUpClosed) }
            effects.append(.stopListening)
        case .ignoring:
            if case .followUp = rest { effects.append(.followUpClosed) }
            effects.append(.stopListening)
        case .busy:
            break
        }
        phase = .disabled
        rest = .dormant
        interruptedWindow = nil
        voiceActive = false
        return effects
    }

    // MARK: Voice and text

    private mutating func voiceStarted() -> [WakeEffect] {
        guard case .resting = phase else { return [] }
        let inFollowUp: Bool
        if case .followUp = rest { inFollowUp = true } else { inFollowUp = false }
        phase = .recognizing(Recognition(startedAt: clock.now, inFollowUp: inFollowUp))
        return [.startRecognizer]
    }

    private mutating func voiceEnded() -> [WakeEffect] {
        switch phase {
        case .ignoring:
            phase = .resting
            return closeExpiredWindow()
        case .recognizing(var recognition):
            guard recognition.drainingSince == nil else { return [] }
            recognition.drainingSince = clock.now
            phase = .recognizing(recognition)
            return [.finishRecognizer]
        default:
            return []
        }
    }

    private mutating func transcript(_ text: String, isFinal: Bool) -> [WakeEffect] {
        guard case .recognizing(var recognition) = phase else { return [] }
        recognition.lastText = text
        if isFinal {
            phase = .recognizing(recognition)
            return conclude(recognition)
        }

        if recognition.inFollowUp {
            var effects: [WakeEffect] = []
            if !recognition.prepared, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                recognition.prepared = true
                effects.append(.prepareVoiceMode)
            }
            phase = .recognizing(recognition)
            return effects
        }

        switch detector.evaluate(text, isFinal: false) {
        case .match:
            recognition.heardPhrase = true
            let firstTime = !recognition.prepared
            recognition.prepared = true
            phase = .recognizing(recognition)
            return firstTime ? [.prepareVoiceMode] : []
        case .pending:
            phase = .recognizing(recognition)
            return []
        case .noMatch:
            // Not a call (or a call that turned into a mention): stop listening to this one.
            return abandon(recognition)
        }
    }

    /// The utterance is over (final text or drain timeout): call the app or go back to rest.
    private mutating func conclude(_ recognition: Recognition) -> [WakeEffect] {
        let text = recognition.lastText
        if recognition.inFollowUp {
            let request = detector.removingLeadingPhrase(from: text)
            var phrase: String?
            if case .match(let heard, _) = detector.evaluate(text, isFinal: true) { phrase = heard }
            if phrase == nil, request.isEmpty || detector.onlyMentionsTheName(text) {
                return abandon(recognition)
            }
            return openApp(WakeActivation(source: .followUp, phrase: phrase, request: request.isEmpty ? nil : request))
        }

        guard case .match(let phrase, let request) = detector.evaluate(text, isFinal: true) else {
            return abandon(recognition)
        }
        return openApp(WakeActivation(source: .wakePhrase, phrase: phrase, request: request))
    }

    private mutating func openApp(_ activation: WakeActivation) -> [WakeEffect] {
        // The wake microphone closes first, so the voice pipeline finds it free.
        var effects: [WakeEffect] = [.cancelRecognizer]
        rememberWindow()
        if case .followUp = rest { effects.append(.followUpClosed) }
        effects += [.stopListening, .openVoiceMode(activation)]
        phase = .busy
        appBusy = true
        rest = .dormant
        voiceActive = false
        return effects
    }

    /// Stops the recognizer for an utterance that is not a call while the voice goes on.
    private mutating func abandon(_ recognition: Recognition) -> [WakeEffect] {
        var effects: [WakeEffect] = [.cancelRecognizer]
        if recognition.prepared { effects.append(.dismissPreparedVoiceMode) }
        if voiceActive {
            phase = .ignoring
        } else {
            phase = .resting
            effects += closeExpiredWindow()
        }
        return effects
    }

    private mutating func recognizerFailed() -> [WakeEffect] {
        guard case .recognizing(let recognition) = phase else { return [] }
        return abandon(recognition)
    }

    // MARK: Requests and the open window

    private mutating func requestStarted() -> [WakeEffect] {
        appBusy = true
        switch phase {
        case .disabled, .busy:
            return []
        case .recognizing(let recognition):
            rememberWindow()
            var effects: [WakeEffect] = [.cancelRecognizer]
            if recognition.prepared { effects.append(.dismissPreparedVoiceMode) }
            if case .followUp = rest { effects.append(.followUpClosed) }
            effects.append(.stopListening)
            phase = .busy
            rest = .dormant
            voiceActive = false
            return effects
        case .resting, .ignoring:
            rememberWindow()
            var effects: [WakeEffect] = []
            if case .followUp = rest { effects.append(.followUpClosed) }
            effects.append(.stopListening)
            phase = .busy
            rest = .dormant
            voiceActive = false
            return effects
        }
    }

    private mutating func requestFinished() -> [WakeEffect] {
        appBusy = false
        guard case .busy = phase else { return [] }
        guard settings.isActive else {
            phase = .disabled
            return []
        }
        phase = .resting
        interruptedWindow = nil
        var effects: [WakeEffect] = [.startListening]
        if let window = settings.followUpDuration {
            let until = clock.now + window
            rest = .followUp(until: until)
            effects.append(.followUpOpened(until: until))
        } else {
            rest = .dormant
        }
        return effects
    }

    private mutating func rememberWindow() {
        if case .followUp(let until) = rest { interruptedWindow = until } else { interruptedWindow = nil }
    }

    private mutating func requestDismissed() -> [WakeEffect] {
        appBusy = false
        let window = interruptedWindow
        interruptedWindow = nil
        guard case .busy = phase else { return [] }
        guard settings.isActive else {
            phase = .disabled
            return []
        }
        phase = .resting
        rest = .dormant
        guard let window, settings.followUpDuration != nil, clock.now < window else { return [.startListening] }
        rest = .followUp(until: window)
        return [.startListening, .followUpOpened(until: window)]
    }

    private mutating func endFollowUp() -> [WakeEffect] {
        switch phase {
        case .resting, .ignoring:
            guard case .followUp = rest else { return [] }
            rest = .dormant
            return [.followUpClosed]
        case .recognizing(let recognition):
            guard recognition.inFollowUp else { return [] }
            rest = .dormant
            var effects: [WakeEffect] = [.cancelRecognizer]
            if recognition.prepared { effects.append(.dismissPreparedVoiceMode) }
            effects.append(.followUpClosed)
            phase = voiceActive ? .ignoring : .resting
            return effects
        case .disabled, .busy:
            return []
        }
    }

    private mutating func tick() -> [WakeEffect] {
        let now = clock.now
        switch phase {
        case .recognizing(var recognition):
            if let since = recognition.drainingSince {
                if now - since >= timings.finalDrain { return conclude(recognition) }
                return []
            }
            if !recognition.inFollowUp, !recognition.heardPhrase, now - recognition.startedAt >= timings.verifyWindow {
                return abandon(recognition)
            }
            if now - recognition.startedAt >= timings.captureLimit {
                recognition.drainingSince = now
                phase = .recognizing(recognition)
                return [.finishRecognizer]
            }
            return []
        case .resting:
            return closeExpiredWindow()
        case .disabled, .ignoring, .busy:
            return []
        }
    }

    /// At rest, closes the open window once its deadline passed.
    private mutating func closeExpiredWindow() -> [WakeEffect] {
        guard case .resting = phase, case .followUp(let until) = rest, clock.now >= until else { return [] }
        rest = .dormant
        return [.followUpClosed]
    }
}
