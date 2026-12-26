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
    /// After the name, or in the open window, the text stopped growing for this long: the utterance is over, whatever the
    /// sound around does. Apple's recognizer writes in blocks of about a second (measured: 0.91 to 1.01 s between two
    /// while somebody speaks without a stop), so less than this would cut a sentence in the middle.
    public var stillText: Duration
    /// The words so far visibly go on ("vai pro"): whoever stopped to think gets this much more before the utterance is over.
    public var midSentence: Duration
    /// Somebody started to speak while the recognizer was already on: it goes on at least this long from then.
    public var riseWindow: Duration
    /// How far back new speech is still read again, when what came before it was something else.
    public var lookBack: Duration
    /// While a sound goes on, checks that find no name come at most once in this long, after `spareChecks` in a row.
    public var checkInterval: Duration
    public var spareChecks: Int

    public init(
        verifyWindow: Duration = .seconds(3),
        captureLimit: Duration = .seconds(15),
        finalDrain: Duration = .milliseconds(800),
        stillText: Duration = .milliseconds(1_300),
        midSentence: Duration = .milliseconds(1_200),
        riseWindow: Duration = .milliseconds(2_500),
        lookBack: Duration = .milliseconds(3_500),
        checkInterval: Duration = .seconds(10),
        spareChecks: Int = 2
    ) {
        self.verifyWindow = verifyWindow
        self.captureLimit = captureLimit
        self.finalDrain = finalDrain
        self.stillText = stillText
        self.midSentence = midSentence
        self.riseWindow = riseWindow
        self.lookBack = lookBack
        self.checkInterval = checkInterval
        self.spareChecks = spareChecks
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
    /// When the words were said, as `Transcript.wordTimes`; nil when the recognizer did not say.
    public var wordTimes: [UInt64]?
    /// As `Transcript.measured`.
    public var measured: MeasuredVoice?
    /// As `Transcript.goesOn`: `perhaps` when the words were judged to be for nobody here and may still go on with the last exchange.
    public var goesOn: GoingOn?
    /// The app showed this utterance as a call and took it back when the name was rewritten.
    public var wasTakenBack = false
    /// The person went on talking after the name and none of it was written: the request's microphone hears it again.
    public var isUnfinished = false
    /// When the voice that said it began.
    public var voiceSince: ContinuousClock.Instant?
    /// How loud it was, on the scale of ``WakeAudioFrame/level``; nil when too little was heard to tell.
    public var voiceLevel: Float?
    /// All that was written, and the sound it was written from, while another recognizer may hear it again (`SecondHearing`).
    public var written = ""
    public var sound: [AudioChunk]?
    /// Written as talk about the name: a call only if the second hearing says so. `request` is what came after the name.
    public var isMention = false
    /// No name was written, and it may have been said (`UnwrittenName`): `request` is all that was written.
    public var mayHoldTheName = false
    /// The name was heard in the sound and written as something else (`NameInTheSound`). With ``mayHoldTheName`` nothing is asked
    /// in what was written; else `request` is what follows the name, nil when nothing does.
    public var isByTheSound = false
    /// How much its sound is that of the name.
    public var nameScore: Float = 0
    /// Somebody called, and no recognizer wrote what they asked (`SecondHearing.isACallMisheard`): the pill that was showing asks
    /// for it once more.
    public var isNotUnderstood = false
    /// When the voice of ``isByTheSound`` began, on the clock of `AudioChunk.hostTimeNanos`, as ``wordTimes``.
    public var voiceBegan: UInt64?
    /// The request that ran at a pause (`RequestAtAPause`), when the person went on after it: ``request`` is the whole sentence.
    public var goesOnWith: String?
    /// As `Transcript.continuesLastAction`.
    public var continuesLastAction = false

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
    /// The voice gate heard somebody start to speak inside a sound that goes on.
    case voiceRose(WakeRise)
    /// The voice gate heard a pause, and something after it (`WakeGateEvent`).
    case voicePaused, voiceWentOn
    /// Text from the short recognizer session.
    case transcript(String, isFinal: Bool)
    /// How much the start of the utterance sounds like the name, 0...1 (`NameSoundScoring`).
    case nameScored(Float)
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
    /// The app's typing field is open, and its microphone is not coming: the name calls meanwhile, and nothing else. The
    /// field ends as any request: sent (``requestStarted``) or closed.
    case requestIsTyped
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
    /// The same, fed with the audio since this moment: the start of new speech, without what was heard before it.
    case startRecognizerFrom(ContinuousClock.Instant)
    /// Mark the end of the utterance, so the recognizer sends its final text.
    case finishRecognizer
    /// Stop and release the recognizer session.
    case cancelRecognizer
    /// The phrase was heard on partial text: show that it was, with the request so far. Sent again when the request
    /// grows. Only to be seen: the final text alone decides and runs.
    case prepareVoiceMode(WakeActivation)
    /// The utterance opens with the name, did for a moment, or may do so unwritten, and was set aside as no call: somebody else may hear a request in it.
    case hearAgain(WakeActivation)
    /// What was shown goes away: the phrase turned out to be a mention, or nothing more came.
    case dismissPreparedVoiceMode
    /// Open the app in speech mode.
    case openVoiceMode(WakeActivation)
    /// The open window started (show the microphone indicator) and ends at the deadline.
    case followUpOpened(until: ContinuousClock.Instant)
    case followUpClosed
}

/// Why the listening went from one state to another, for the log.
public enum WakeChangeReason: String, Hashable, Sendable {
    /// The gate heard voice, or somebody speaking over a sound that goes on.
    case voice, rise
    /// What ended an utterance: the gate, the text that stopped growing, the recognizer, the longest request, a whole request
    /// before a short pause.
    case silence, text, final, limit, pause
    /// The words heard are no call; no name came in time; the recognizer failed.
    case words, noName, failure
    /// Voice, and too many checks for nothing lately.
    case tooManyChecks
    /// The open window ended by its deadline, or by the person.
    case deadline, person
    case request, requestOver, settings
}

/// Words the wake listening heard and refused. They go nowhere but the opt-in transcript log.
public struct WakeRefusal: Hashable, Sendable {
    public var text: String
    public var reason: WakeChangeReason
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
    /// This utterance is not a call: the recognizer is off until the voice ends, or somebody speaks over the sound.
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
/// - **Never deaf, never busy.** With a sound that goes on, the text ends the utterance too, and new speech inside the
///   sound is checked again. Sounds with nobody speaking are checked at most once in ``WakeTimings/checkInterval``.
/// - **The name opens what was said.** When the words heard are no call and new speech began meanwhile (after a short
///   pause, or louder than the sound around), the audio is read again from there. The name in the middle of a sentence
///   stays a mention.
/// - **Direct call.** See ``WakePhraseDetector``.
/// - **The name in the sound.** Written as something else, it still calls when a request follows it. See ``NameInTheSound``.
/// - **A whole request does not wait.** At a short pause the words so far are read; a request that may run then
///   (`RequestAtAPause`) does, and what the person still says is heard as the rest of the same sentence. Any other waits for the
///   end, and is read again from its first word if the person goes on.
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
        /// No name so far, and the words may still be of a call (`UnwrittenName`): what they were when that began. The rest is
        /// heard only for the name, and goes to no log.
        var heldSince: String?
        /// What the sound of its start says.
        var sound = Sound.notAsked
        /// What was written of the sentence before new speech began inside it, which is heard by itself: a call from its first
        /// word, or else the rest of that sentence.
        var before: String?
        /// The call as last shown, and whether it was taken back: an utterance shows it once.
        var shown: WakeActivation?
        var tookBack = false
        var prepared: Bool { shown != nil }
        var drainingSince: ContinuousClock.Instant?
        /// Heard a second time, because what was written stopped in the middle of a sentence: those words, and since when
        /// the rest of them is waited for. Nil again once the person goes on.
        var unfinished: String?
        var pausedSince: ContinuousClock.Instant?
        /// The words before a pause that may be the end are being read, or were.
        var pause: Pause?
        var pausesRead = 0
        /// The person went on after a pause, and the recognizer that reads the sentence again has not said more than was known.
        var isBehind = false
        /// The call that ran at a pause of the sentence this one goes on with.
        var restOf: WakeActivation?
        /// When the text last changed.
        var textSince: ContinuousClock.Instant
        /// New speech that began while this one was heard, oldest first.
        var rises: [WakeRise] = []
        var endedBy = WakeChangeReason.final
        /// Started over a sound that goes on.
        var wasRise: Bool

        enum Sound: Hashable, Sendable {
            case notAsked, awaited, scored(Float)
        }

        enum Pause: Hashable, Sendable {
            case reading, read
        }

        init(startedAt: ContinuousClock.Instant, inFollowUp: Bool, wasRise: Bool, asksTheSound: Bool) {
            self.wasRise = wasRise
            // The open window needs no name.
            sound = asksTheSound && !inFollowUp ? .awaited : .notAsked
            self.startedAt = startedAt
            self.inFollowUp = inFollowUp
            textSince = startedAt
        }

        var hasWords: Bool { !lastText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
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
    /// As in `WakePhraseDetector`.
    private let isOrder: (@Sendable (String) -> Bool)?
    /// What opens with the name, or did before it was rewritten ("Versalhes", then "Versil fecha"), is heard to its end even
    /// when it reads as no call, and handed over (``WakeEffect/hearAgain(_:)``).
    var hearsMentionsAgain = false
    /// Whoever gives the text also says how much each utterance sounds like the name (``WakeEvent/nameScored(_:)``).
    var asksTheSound = false
    /// When each word of the last text began, and the voice, for where a name that only the sound had ends in it.
    var wordTimes: [UInt64]?
    var voiceBegan: UInt64?
    /// Whether the grammar does these words now, for what follows a name that only the sound had.
    private let actsAtOnce: @Sendable (String) -> Bool
    /// Whether a request may run at a short pause. Nil: none does, and no pause is read.
    private let mayRunAtAPause: (@Sendable (String) -> Bool)?
    /// Whether this computer is known to have been quiet since the voice began.
    var isKnownToBeQuiet = false
    /// The call that ran at the last pause and all that was written of it, while the person may still go on with its sentence.
    private var ranAtAPause: (call: WakeActivation, text: String)?
    private let clock: any WakeClock
    private let lexicon: WakeLexicon
    private var phase: Phase = .disabled
    private var rest: Rest = .dormant
    /// The open window the app's opening interrupted, for ``WakeEvent/requestDismissed``.
    private var interruptedWindow: ContinuousClock.Instant?
    /// The listening is back while the person types: the window waits for the field to close.
    private var isTyped = false
    private var voiceActive = false
    private var appBusy = false
    /// Why the state last changed.
    public private(set) var changedBy = WakeChangeReason.settings
    /// Checks for nothing still allowed now, and since when they are being given back.
    private var checksLeft: Int
    private var checksSince: ContinuousClock.Instant?
    /// The last check heard somebody speaking.
    private var heardWords = true
    private var voiceEndedAt: ContinuousClock.Instant?
    private var voiceStartedAt: ContinuousClock.Instant?
    /// Texts refused since the last ``takeRefusals()``. For the opt-in transcript log only.
    private var refusals: [WakeRefusal] = []

    public init(
        settings: WakeSettings,
        timings: WakeTimings = WakeTimings(),
        lexicon: WakeLexicon = .standard,
        clock: any WakeClock = ContinuousWakeClock(),
        isOrder: (@Sendable (String) -> Bool)? = nil,
        actsAtOnce: (@Sendable (String) -> Bool)? = nil,
        mayRunAtAPause: (@Sendable (String) -> Bool)? = nil
    ) {
        self.mayRunAtAPause = mayRunAtAPause
        self.isOrder = isOrder
        self.actsAtOnce = actsAtOnce ?? { _ in false }
        self.settings = settings
        self.timings = timings
        self.lexicon = lexicon
        self.clock = clock
        self.checksLeft = timings.spareChecks
        self.detector = WakePhraseDetector(settings: settings, lexicon: lexicon, isOrder: isOrder)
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
        case .resting, .ignoring: if case .followUp = rest { return true } else { return false }
        case .disabled, .busy: return false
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
            voiceStartedAt = clock.now
            return voiceStarted()
        case .voiceEnded:
            voiceActive = false
            voiceEndedAt = clock.now
            return voiceEnded()
        case .voiceRose(let rise):
            return voiceWentOn() + voiceRose(rise)
        case .voicePaused:
            return voicePaused()
        case .voiceWentOn:
            return voiceWentOn()
        case .transcript(let text, let isFinal):
            return transcript(text, isFinal: isFinal)
        case .nameScored(let score):
            return nameScored(score)
        case .recognizerFailed:
            return recognizerFailed()
        case .requestStarted:
            return requestStarted()
        case .requestFinished:
            return requestFinished()
        case .requestDismissed:
            return requestDismissed()
        case .requestIsTyped:
            return requestIsTyped()
        case .endFollowUp:
            return endFollowUp()
        case .tick:
            return tick()
        }
    }

    // MARK: Settings

    private mutating func apply(_ newSettings: WakeSettings) -> [WakeEffect] {
        changedBy = .settings
        settings = newSettings
        detector = WakePhraseDetector(settings: newSettings, lexicon: lexicon, isOrder: isOrder)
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
        isTyped = false
        voiceActive = false
        return effects
    }

    // MARK: Voice and text

    /// Whether the request heard so far stops in the middle of a sentence. The name alone is a whole call.
    private func goesOn(_ recognition: Recognition) -> Bool {
        if hasTheNameInTheSound(recognition) {
            return WakeText.tokens(in: recognition.lastText).count > 1 && SpokenSentence.stopsInTheMiddle(recognition.lastText)
        }
        let request: String? = if recognition.inFollowUp {
            detector.removingLeadingPhrase(from: recognition.lastText)
        } else if case .match(_, let request) = detector.evaluate(recognition.lastText, isFinal: false) {
            request
        } else {
            nil
        }
        guard let request, request.contains(where: \.isLetter) else { return false }
        return SpokenSentence.stopsInTheMiddle(request)
    }

    /// The person fell silent. Only the recognizer's last word tells what they said: what it writes on its own is up to a second late.
    private mutating func voicePaused() -> [WakeEffect] {
        guard mayRunAtAPause != nil, isKnownToBeQuiet, case .recognizing(var recognition) = phase, mayRead(recognition) else { return [] }
        recognition.pause = .reading
        recognition.pausesRead += 1
        phase = .recognizing(recognition)
        return [.finishRecognizer]
    }

    /// Not over a sound that goes on, nor what is held for its name, nor the rest of a sentence. And only while the whole sentence
    /// can still be read again from its first word, should the person go on.
    private func mayRead(_ recognition: Recognition) -> Bool {
        guard recognition.drainingSince == nil, recognition.pause == nil, recognition.unfinished == nil, recognition.restOf == nil,
              recognition.heldSince == nil, !recognition.wasRise, recognition.pausesRead < 3 else { return false }
        let elapsed = clock.now - recognition.startedAt
        // The name alone is shorter, and most people pause after it.
        return (recognition.inFollowUp || elapsed >= .seconds(1)) && elapsed <= timings.lookBack - .seconds(1)
    }

    /// It was a pause: the sentence is read again from its first word, with what comes now.
    private mutating func voiceWentOn() -> [WakeEffect] {
        guard case .recognizing(var recognition) = phase, recognition.pause != nil else { return [] }
        (recognition.pause, recognition.isBehind) = (nil, true)
        recognition.textSince = clock.now
        phase = .recognizing(recognition)
        return [.cancelRecognizer, .startRecognizerFrom(recognition.startedAt - Self.beforeTheVoice)]
    }

    /// The words before the pause. A whole request runs; anything else waits for the end, which then has nothing left to wait for.
    private mutating func readAtThePause(_ recognition: Recognition) -> [WakeEffect] {
        var recognition = recognition
        var request = recognition.inFollowUp ? recognition.lastText : nil
        if case .match(_, let asked) = detector.evaluate(recognition.lastText, isFinal: true) {
            request = asked
            // Known from here on, however long it takes to be written again.
            if !recognition.inFollowUp { recognition.heardPhrase = true }
        }
        // A sound may have begun since.
        if let request, isKnownToBeQuiet, mayRunAtAPause?(request) == true {
            recognition.endedBy = .pause
            let effects = conclude(recognition)
            for case .openVoiceMode(let call) in effects { ranAtAPause = (call, recognition.lastText) }
            return effects
        }
        recognition.pause = .read
        phase = .recognizing(recognition)
        return []
    }

    /// The voice about to start is the rest of the sentence whose start ran at a pause.
    mutating func voiceGoesOnWithTheSentence(_ goesOn: Bool) {
        if !goesOn { ranAtAPause = nil }
    }

    var isReadingAPause: Bool {
        if case .recognizing(let recognition) = phase { recognition.pause == .reading } else { false }
    }

    /// What is heard now goes on with a sentence whose start ran, and is read with it.
    var isTheRest: Bool {
        if case .recognizing(let recognition) = phase { recognition.restOf != nil } else { false }
    }

    /// Of the utterance before its voice was told, when it is read again.
    private static let beforeTheVoice: Duration = .milliseconds(500)

    private mutating func voiceStarted() -> [WakeEffect] {
        if case .recognizing(var recognition) = phase, recognition.pausedSince != nil {
            // The person goes on with the sentence, in the same recognizer.
            recognition.pausedSince = nil
            recognition.textSince = clock.now
            phase = .recognizing(recognition)
            return []
        }
        if case .recognizing(let recognition) = phase, recognition.heldSince != nil, !recognition.heardPhrase, recognition.drainingSince != nil,
           // Called already: what is said now is for who listens next.
           !hasTheNameInTheSound(recognition),
           recognition.hasWords || hasChecksLeft() {
            // Held only for the name, and somebody speaks again before its final text: that is heard now.
            let written = UnwrittenName.joined(recognition.before, recognition.lastText)
            var again = Recognition(startedAt: clock.now, inFollowUp: false, wasRise: false, asksTheSound: asksTheSound)
            (again.heldSince, again.before) = (recognition.heldSince, written)
            changedBy = .voice
            phase = .recognizing(again)
            guard recognition.hasWords else {
                // A sound that comes and goes after it: counted as any other, and what was said before is not read twice.
                checksLeft -= 1
                return [.cancelRecognizer, .startRecognizer]
            }
            return [.cancelRecognizer, .startRecognizer] + unnamed(written, in: recognition)
        }
        guard case .resting = phase else { return [] }
        // A sound that comes and goes, with nobody speaking: after a moment of quiet, any voice is checked.
        if case .dormant = rest, let voiceEndedAt, clock.now - voiceEndedAt < .seconds(1), !hasChecksLeft() {
            changedBy = .tooManyChecks
            phase = .ignoring
            return []
        }
        changedBy = .voice
        return startChecking()
    }

    private mutating func startChecking(from rise: WakeRise? = nil) -> [WakeEffect] {
        var inFollowUp = ranAtAPause != nil
        if case .followUp = rest { inFollowUp = true }
        var recognition = Recognition(startedAt: clock.now, inFollowUp: inFollowUp, wasRise: rise != nil, asksTheSound: asksTheSound)
        if let ran = ranAtAPause { (recognition.restOf, recognition.lastText, recognition.isBehind) = (ran.call, ran.text, true) }
        ranAtAPause = nil
        phase = .recognizing(recognition)
        return [rise.map { .startRecognizerFrom($0.since) } ?? .startRecognizer]
    }

    private mutating func voiceRose(_ rise: WakeRise) -> [WakeEffect] {
        switch phase {
        case .ignoring:
            let closed = closeExpiredWindow()
            guard mayCheck(rise) else { return closed }
            changedBy = .rise
            return closed + startChecking(from: rise)
        case .recognizing(var recognition):
            if recognition.rises.count == 4 { recognition.rises.removeFirst() }
            recognition.rises.append(rise)
            phase = .recognizing(recognition)
            let isWholeSentence = recognition.heardPhrase || recognition.sound == .awaited || hasTheNameInTheSound(recognition)
            return recognition.heldSince == nil || isWholeSentence ? [] : hearNewSpeech(in: recognition)
        case .disabled, .resting, .busy:
            return []
        }
    }

    /// Whether this start is worth a check. Somebody louder than all the rest always is, and so is speech after a pause
    /// while there are pauses; a song that goes on for minutes is counted.
    private mutating func mayCheck(_ rise: WakeRise) -> Bool {
        switch rise.kind {
        case .loudest: return true
        case .afterPause where heardWords && clock.now - (voiceStartedAt ?? clock.now) < .seconds(120): return true
        case .afterPause, .louder:
            guard hasChecksLeft() else { return false }
            checksLeft -= 1
            return true
        }
    }

    /// One check is given back every ``WakeTimings/checkInterval``.
    private mutating func hasChecksLeft() -> Bool {
        let now = clock.now
        while checksLeft < timings.spareChecks, let since = checksSince, now - since >= timings.checkInterval {
            checksLeft += 1
            checksSince = since + timings.checkInterval
        }
        if checksLeft >= timings.spareChecks { checksSince = now }
        return checksLeft > 0
    }

    private mutating func voiceEnded() -> [WakeEffect] {
        switch phase {
        case .ignoring:
            changedBy = .silence
            phase = .resting
            return closeExpiredWindow()
        case .recognizing(var recognition):
            guard recognition.drainingSince == nil else { return [] }
            guard let pause = recognition.pause else { return finish(recognition, by: .silence) }
            recognition.pause = nil
            recognition.endedBy = .silence
            if pause == .read { return conclude(recognition) }
            recognition.drainingSince = clock.now
            phase = .recognizing(recognition)
            return []
        default:
            return []
        }
    }

    /// The utterance is over; its final text comes next.
    private mutating func finish(_ recognition: Recognition, by reason: WakeChangeReason) -> [WakeEffect] {
        var recognition = recognition
        recognition.drainingSince = clock.now
        recognition.endedBy = reason
        phase = .recognizing(recognition)
        return [.finishRecognizer]
    }

    /// Read again after a pause, a sentence says nothing new until it is back where it was, or past what ran.
    func saysNothingNew(_ text: String) -> Bool {
        guard case .recognizing(let recognition) = phase, recognition.isBehind else { return false }
        let count = WakeText.tokens(in: text).count, known = WakeText.tokens(in: recognition.lastText).count
        return recognition.restOf == nil ? count < known : count <= known
    }

    private mutating func transcript(_ text: String, isFinal: Bool) -> [WakeEffect] {
        guard case .recognizing(var recognition) = phase else { return [] }
        if !isFinal, saysNothingNew(text) {
            recognition.textSince = clock.now
            phase = .recognizing(recognition)
            return []
        }
        // The same words again are not yet what the person went on to say.
        if isFinal || WakeText.tokens(in: text).count > WakeText.tokens(in: recognition.lastText).count { recognition.isBehind = false }
        if text != recognition.lastText { recognition.textSince = clock.now }
        recognition.lastText = text
        // More words than were known: the person went on, whatever the level of the sound says.
        if recognition.pausedSince != nil, let known = recognition.unfinished,
           WakeText.tokens(in: text).count > WakeText.tokens(in: known).count { recognition.pausedSince = nil }
        if isFinal {
            phase = .recognizing(recognition)
            return recognition.pause == nil ? conclude(recognition) : readAtThePause(recognition)
        }

        if recognition.inFollowUp {
            var effects: [WakeEffect] = []
            switch detector.evaluate(text, isFinal: false) {
            case .match(let phrase, let request):
                effects = show(WakeActivation(source: .followUp, phrase: phrase, request: request), in: &recognition)
            case .noMatch where recognition.prepared:
                // Words without the name are still a request here, so the recognizer goes on.
                recognition.shown = nil
                recognition.tookBack = true
                effects = [.dismissPreparedVoiceMode]
            case .noMatch, .pending: break
            }
            phase = .recognizing(recognition)
            return effects
        }

        switch detector.evaluate(text, isFinal: false) {
        case .match(let phrase, let request):
            recognition.heardPhrase = true
            let effects = show(WakeActivation(source: .wakePhrase, phrase: phrase, request: request), in: &recognition)
            phase = .recognizing(recognition)
            return effects
        case .pending:
            phase = .recognizing(recognition)
            return []
        case .noMatch:
            // The only word so far may be the first half of the name, written before the rest was heard.
            if !recognition.heardPhrase, WakeText.tokens(in: text).count < 2 {
                phase = .recognizing(recognition)
                return []
            }
            let goesByTheSound = recognition.sound == .awaited && !hasTheNameWritten(recognition) || hasTheNameInTheSound(recognition)
            if hearsMentionsAgain, !goesByTheSound, recognition.heardPhrase || detector.onlyMentionsTheName(text) {
                let effects: [WakeEffect] = recognition.prepared ? [.dismissPreparedVoiceMode] : []
                if recognition.prepared { recognition.tookBack = true }
                recognition.shown = nil
                recognition.heardPhrase = true
                phase = .recognizing(recognition)
                return effects
            }
            // The sound tells by itself, once enough of it was heard; with the name in it, the sentence is heard to its end.
            if goesByTheSound {
                if isCalledFurtherOn(in: recognition), let effects = readNewSpeech(of: recognition, by: .words, goesOn: false) { return effects }
                recognition.heldSince = recognition.heldSince ?? text
                let effects = showTheOrder(in: &recognition)
                phase = .recognizing(recognition)
                return effects
            }
            if mayHoldTheName(recognition, partial: UnwrittenName.joined(recognition.before, text)) {
                recognition.heldSince = recognition.heldSince ?? text
                phase = .recognizing(recognition)
                return hearNewSpeech(in: recognition)
            }
            // Not a call (or a call that turned into a mention): stop listening to this one.
            return refuse(recognition, by: .words)
        }
    }

    // MARK: The name in the sound

    /// Enough of the utterance was heard to tell. Its words, which waited for this, are read now.
    private mutating func nameScored(_ score: Float) -> [WakeEffect] {
        guard case .recognizing(var recognition) = phase, recognition.sound == .awaited else { return [] }
        recognition.sound = .scored(score)
        phase = .recognizing(recognition)
        guard recognition.drainingSince == nil, recognition.hasWords, !hasTheNameWritten(recognition) else { return [] }
        return transcript(recognition.lastText, isFinal: false)
    }

    /// Whether the start of the utterance is still to be scored.
    var awaitsTheSound: Bool {
        if case .recognizing(let recognition) = phase { recognition.sound == .awaited } else { false }
    }

    /// Once written, the name goes by the rules of the words, which also tell a mention. Only as the text is now: with the whole
    /// sentence, a recognizer writes "Vê Sales, tira o som" where it had "Versalhes".
    private func hasTheNameWritten(_ recognition: Recognition) -> Bool {
        let text = recognition.lastText
        if case .match = detector.evaluate(text, isFinal: true) { return true }
        return detector.onlyMentionsTheName(text) || detector.wordsAfterTheName(in: text) != nil
    }

    private func hasTheNameInTheSound(_ recognition: Recognition) -> Bool {
        guard case .scored(let score) = recognition.sound, let limit = NameInTheSound.limit(for: settings), score >= limit else { return false }
        return !hasTheNameWritten(recognition)
    }

    /// The pill comes before the end only for the name and an order, never for the sound alone.
    private func showTheOrder(in recognition: inout Recognition) -> [WakeEffect] {
        guard case .scored(let score) = recognition.sound, hasTheNameInTheSound(recognition),
              let order = whatIsAsked(in: recognition.lastText, score: score, isWhole: false) else { return [] }
        return show(callByTheSound(order, score: score), in: &recognition)
    }

    /// "Versão nova do app saiu ontem. Versailles, abre o Safari": the start only sounded like the name, asks nothing, and the
    /// name is written after it. That call is heard by itself at once, from where the new speech began, as without the sound.
    private func isCalledFurtherOn(in recognition: Recognition) -> Bool {
        guard case .scored(let score) = recognition.sound, !recognition.rises.isEmpty else { return false }
        let text = recognition.lastText
        return WakeText.tokens(in: text).dropFirst().contains { detector.wordsAfterTheName(in: String(text[$0.range.lowerBound...])) != nil }
            && whatIsAsked(in: text, score: score, isWhole: false) == nil
    }

    private func whatIsAsked(in text: String, score: Float, isWhole: Bool) -> String? {
        NameInTheSound.request(in: text, score: score, wordTimes: wordTimes, voiceBegan: voiceBegan, isWhole: isWhole, actsAtOnce: actsAtOnce)
    }

    private func callByTheSound(_ request: String?, score: Float) -> WakeActivation {
        var call = WakeActivation(source: .wakePhrase, phrase: nil, request: request)
        call.isByTheSound = true
        call.nameScore = score
        return call
    }

    /// The call in the whole text of an utterance with the name in its sound: what it asks, or the name alone.
    private func calledByTheSound(_ text: String, _ recognition: Recognition) -> WakeActivation? {
        guard case .scored(let score) = recognition.sound, hasTheNameInTheSound(recognition) else { return nil }
        if let request = whatIsAsked(in: text, score: score, isWhole: true) { return callByTheSound(request, score: score) }
        guard NameInTheSound.mayBeTheNameAlone(text), score >= NameInTheSound.limitForTheNameAlone else { return nil }
        return callByTheSound(nil, score: score)
    }

    private func show(_ call: WakeActivation, in recognition: inout Recognition) -> [WakeEffect] {
        guard !recognition.tookBack, recognition.shown != call else { return [] }
        recognition.shown = call
        return [.prepareVoiceMode(call)]
    }

    /// The utterance is over (final text or drain timeout): call the app or go back to rest.
    private mutating func conclude(_ recognition: Recognition) -> [WakeEffect] {
        if let again = waitForTheRest(of: recognition) { return again }
        // Heard again, a sentence never comes out shorter than it was known.
        let known = recognition.unfinished ?? ""
        let text = WakeText.tokens(in: recognition.lastText).count < WakeText.tokens(in: known).count ? known : recognition.lastText
        if recognition.inFollowUp {
            var request = detector.removingLeadingPhrase(from: text), phrase: String?
            if case .match(let heard, _) = detector.evaluate(text, isFinal: true) { phrase = heard }
            // The name was a call already, whatever the whole sentence looks like.
            let isMention = phrase == nil && detector.onlyMentionsTheName(text)
            if isMention, recognition.restOf != nil { request = detector.wordsAfterTheName(in: text) ?? request }
            if recognition.restOf == nil ? phrase == nil && request.isEmpty || isMention : request.isEmpty {
                return abandon(recognition, by: recognition.endedBy) + mention(text, in: recognition, source: .followUp)
            }
            changedBy = recognition.endedBy
            var call = WakeActivation(source: .followUp, phrase: phrase, request: request.isEmpty ? nil : request)
            if let first = recognition.restOf {
                (call.source, call.phrase, call.goesOnWith) = (first.source, first.phrase, first.request)
            }
            call.wasTakenBack = recognition.tookBack
            return openApp(call)
        }

        guard case .match(let phrase, let request) = detector.evaluate(text, isFinal: true) else {
            if var call = calledByTheSound(text, recognition) {
                changedBy = recognition.endedBy
                call.wasTakenBack = recognition.tookBack
                return openApp(call)
            }
            // Heard again once, by what says that the name is there: the sound, or a name that was written.
            let unnamed = unnamed(UnwrittenName.joined(recognition.before, text), in: recognition)
            return refuse(recognition, by: recognition.endedBy) + (unnamed.isEmpty ? mention(text, in: recognition, source: .wakePhrase) : unnamed)
        }
        changedBy = recognition.endedBy
        var call = WakeActivation(source: .wakePhrase, phrase: phrase, request: request)
        call.wasTakenBack = recognition.tookBack
        return openApp(call)
    }

    private func mention(_ text: String, in recognition: Recognition, source: WakeActivationSource) -> [WakeEffect] {
        guard hearsMentionsAgain, recognition.heardPhrase || detector.onlyMentionsTheName(text) else { return [] }
        var call = WakeActivation(source: source, phrase: settings.phrases.first, request: detector.wordsAfterTheName(in: text) ?? text)
        call.wasTakenBack = recognition.tookBack || recognition.prepared
        if case .scored(let score) = recognition.sound { call.nameScore = score }
        call.isMention = true
        return [.hearAgain(call)]
    }

    private func mayHoldTheName(_ recognition: Recognition, partial text: String) -> Bool {
        hearsMentionsAgain && !recognition.heardPhrase && !detector.onlyMentionsTheName(text)
            && UnwrittenName.mayBeIn(partial: text, names: detector)
    }

    private func unnamed(_ text: String, in recognition: Recognition) -> [WakeEffect] {
        // Nothing is asked in what was written, and the other recognizer may write it. With somebody else's name written, only
        // the name written by it calls, as when the sound has none.
        if hearsMentionsAgain, recognition.hasWords, !NameInTheSound.isForSomebodyElse(recognition.lastText), case .scored(let score) = recognition.sound, hasTheNameInTheSound(recognition) {
            var call = callByTheSound(recognition.lastText, score: score)
            call.wasTakenBack = recognition.tookBack || recognition.prepared
            call.mayHoldTheName = true
            return [.hearAgain(call)]
        }
        guard mayHoldTheName(recognition, partial: text) else { return [] }
        var call = WakeActivation(source: .wakePhrase, phrase: nil, request: text)
        call.mayHoldTheName = true
        return [.hearAgain(call)]
    }

    /// "Vai pro", and the person stopped to think: the recognizer starts again from the first word, and what is said until
    /// `midSentence` after the pause goes on with the sentence. Only a text that visibly goes on gets here, so nobody who
    /// finished waits; and once for each utterance, while its start can still be read again.
    private mutating func waitForTheRest(of recognition: Recognition) -> [WakeEffect]? {
        let now = clock.now
        let start = recognition.startedAt - Self.beforeTheVoice
        guard recognition.unfinished == nil, recognition.endedBy == .silence, goesOn(recognition),
              now - start <= timings.lookBack else { return nil }
        var again = recognition
        again.unfinished = recognition.lastText
        again.drainingSince = nil
        again.textSince = now
        again.rises = []
        again.pausedSince = voiceActive ? nil : voiceEndedAt ?? now
        phase = .recognizing(again)
        return [.cancelRecognizer, .startRecognizerFrom(start)]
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

    /// New speech inside a sentence held for the name is heard at once, as in any other, and the sentence is not forgotten.
    private mutating func hearNewSpeech(in recognition: Recognition) -> [WakeEffect] {
        guard recognition.drainingSince == nil else { return [] }
        var held = recognition
        held.rises.removeAll { UnwrittenName.isTheSameVoice($0, since: recognition.startedAt) }
        return readNewSpeech(of: held, by: .words, goesOn: true) ?? []
    }

    /// What was heard is no call. When new speech began meanwhile, it is read by itself before giving up.
    private mutating func refuse(_ recognition: Recognition, by reason: WakeChangeReason) -> [WakeEffect] {
        readNewSpeech(of: recognition, by: reason, goesOn: false) ?? abandon(recognition, by: reason)
    }

    /// `goesOn`: it may be the rest of the same sentence. Nil when no new speech is to be read.
    private mutating func readNewSpeech(of recognition: Recognition, by reason: WakeChangeReason, goesOn: Bool) -> [WakeEffect]? {
        let now = clock.now
        // Somebody louder than all the rest is the one to hear: weaker starts before that are the sound around.
        var rises = recognition.rises[...]
        if let loudest = rises.firstIndex(where: { $0.kind == .loudest }) {
            rises = rises[..<loudest].filter { $0.kind == .afterPause } + rises[loudest...]
        }
        while let rise = rises.popFirst() {
            guard now - rise.since <= timings.lookBack, mayCheck(rise) else { continue }
            if !goesOn { note(recognition, by: reason) }
            heardWords = recognition.hasWords
            var again = Recognition(startedAt: now, inFollowUp: false, wasRise: true, asksTheSound: asksTheSound)
            again.rises = Array(rises)
            if goesOn { (again.heldSince, again.before) = (recognition.heldSince, UnwrittenName.joined(recognition.before, recognition.lastText)) }
            var effects: [WakeEffect] = [.cancelRecognizer]
            if recognition.prepared { effects.append(.dismissPreparedVoiceMode) }
            effects.append(.startRecognizerFrom(rise.since))
            if !voiceActive {
                // All of it was said already. A new session takes a moment to start and read it.
                again.drainingSince = now + .milliseconds(700)
                again.endedBy = .silence
                effects.append(.finishRecognizer)
            }
            phase = .recognizing(again)
            return effects
        }
        return nil
    }

    /// The words of a sentence whose rest may be what is heard now.
    var wordsBefore: String? {
        if case .recognizing(let recognition) = phase { recognition.before } else { nil }
    }

    private mutating func note(_ recognition: Recognition, by reason: WakeChangeReason) {
        guard recognition.hasWords else { return }
        if refusals.count == 8 { refusals.removeFirst() }
        let text = recognition.heardPhrase ? recognition.lastText : recognition.heldSince ?? recognition.lastText
        refusals.append(WakeRefusal(text: text, reason: reason))
    }

    /// The texts refused since the last call, and why.
    public mutating func takeRefusals() -> [WakeRefusal] {
        defer { refusals = [] }
        return refusals
    }

    /// Stops the recognizer for an utterance that is not a call while the voice goes on.
    private mutating func abandon(_ recognition: Recognition, by reason: WakeChangeReason) -> [WakeEffect] {
        changedBy = reason
        note(recognition, by: reason)
        heardWords = recognition.hasWords
        // Nobody spoke: a sound that is not a voice. One that rose was counted when it started.
        if !recognition.hasWords, !recognition.wasRise, hasChecksLeft() { checksLeft -= 1 }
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
        if recognition.unfinished != nil { return conclude(recognition) }
        return abandon(recognition, by: .failure)
    }

    // MARK: Requests and the open window

    private mutating func requestStarted() -> [WakeEffect] {
        appBusy = true
        switch phase {
        case .disabled, .busy:
            return []
        case .recognizing(let recognition):
            changedBy = .request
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
            changedBy = .request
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
        interruptedWindow = nil
        guard var effects = listensAgain() else { return [] }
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
        // The typing field interrupted it before.
        guard !isTyped else { return }
        if case .followUp(let until) = rest { interruptedWindow = until } else { interruptedWindow = nil }
    }

    private mutating func requestDismissed() -> [WakeEffect] {
        let window = interruptedWindow
        interruptedWindow = nil
        guard let effects = listensAgain() else { return [] }
        rest = .dormant
        guard let window, settings.followUpDuration != nil, clock.now < window else { return effects }
        rest = .followUp(until: window)
        return effects + [.followUpOpened(until: window)]
    }

    private mutating func requestIsTyped() -> [WakeEffect] {
        let effects = listensAgain() ?? []
        isTyped = true
        return effects
    }

    /// What brings the listening back after a request: nothing, if it was typed and the listening is back already. Nil when
    /// there is none to give a window to.
    private mutating func listensAgain() -> [WakeEffect]? {
        let wasTyped = isTyped
        (appBusy, isTyped) = (false, false)
        switch phase {
        case .busy:
            changedBy = .requestOver
            guard settings.isActive else {
                phase = .disabled
                return nil
            }
            phase = .resting
            return [.startListening]
        // What is being said now goes on, and it began with no window.
        case .resting, .ignoring: return wasTyped ? [] : nil
        case .recognizing, .disabled: return nil
        }
    }

    private mutating func endFollowUp() -> [WakeEffect] {
        switch phase {
        case .resting, .ignoring:
            guard case .followUp = rest else { return [] }
            changedBy = .person
            rest = .dormant
            return [.followUpClosed]
        case .recognizing(let recognition):
            guard recognition.inFollowUp else { return [] }
            changedBy = .person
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
        case .recognizing(let recognition):
            if let since = recognition.drainingSince {
                // Of a sentence that went on only the start is known, and half a request is another request.
                if recognition.isBehind { return now - since >= timings.finalDrain * 2 ? abandon(recognition, by: .failure) : [] }
                return now - since >= timings.finalDrain ? conclude(recognition) : []
            }
            // The gate tells in a moment whether it was the end.
            if recognition.pause != nil { return [] }
            if let since = recognition.pausedSince {
                return now - since >= timings.midSentence ? conclude(recognition) : []
            }
            let hasTheName = hasTheNameInTheSound(recognition)
            if recognition.inFollowUp ? recognition.hasWords : recognition.heardPhrase
                || (recognition.heldSince != nil || hasTheName) && recognition.hasWords {
                let still = now - recognition.textSince
                // One that reads the sentence again has more to do before it writes a new word.
                let mayGoOn = recognition.isBehind || goesOn(recognition)
                if still >= timings.stillText + (mayGoOn ? timings.midSentence : .zero) {
                    return finish(recognition, by: .text)
                }
            } else if now >= deadline(of: recognition) {
                // Somebody spoke and nothing is written yet: over music the recognizer writes only when asked to finish.
                let someoneSpoke = recognition.wasRise || !recognition.rises.isEmpty || hasTheName
                return someoneSpoke ? finish(recognition, by: .noName) : abandon(recognition, by: .noName)
            }
            return now - recognition.startedAt >= timings.captureLimit ? finish(recognition, by: .limit) : []
        case .resting, .ignoring:
            return closeExpiredWindow()
        case .disabled, .busy:
            return []
        }
    }

    /// Until when the recognizer waits for the name, or for any word in the open window.
    private func deadline(of recognition: Recognition) -> ContinuousClock.Instant {
        let deadline = recognition.startedAt + timings.verifyWindow
        guard let rise = recognition.rises.last else { return deadline }
        return min(max(deadline, rise.since + timings.riseWindow), deadline + timings.verifyWindow)
    }

    /// With no utterance being heard, closes the open window once its deadline passed.
    private mutating func closeExpiredWindow() -> [WakeEffect] {
        switch phase {
        case .resting, .ignoring: break
        case .disabled, .recognizing, .busy: return []
        }
        guard case .followUp(let until) = rest, clock.now >= until else { return [] }
        if case .resting = phase { changedBy = .deadline }
        rest = .dormant
        return [.followUpClosed]
    }
}
