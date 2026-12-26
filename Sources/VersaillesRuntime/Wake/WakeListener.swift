import Foundation
import VersaillesCore
import VersaillesProviders

/// Settings of ``WakeListener`` that are not the person's choices.
public struct WakeListenerConfiguration: Sendable {
    public var gate: WakeVoiceGateConfiguration
    public var timings: WakeTimings
    public var lexicon: WakeLexicon
    /// Audio kept from before the gate fires, replayed to the recognizer.
    public var preRoll: Duration
    /// How often time limits are checked while something is timed (a recognizer session, the
    /// open window). `nil` turns the timer off; tests then call ``WakeListener/tick()``.
    /// At dormant rest there is no timer at all.
    public var tickInterval: Duration?
    /// The format assumed for the recognizer when no audio arrived yet.
    public var fallbackFormat: AudioFormat

    public init(
        gate: WakeVoiceGateConfiguration = WakeVoiceGateConfiguration(),
        timings: WakeTimings = WakeTimings(),
        lexicon: WakeLexicon = .standard,
        preRoll: Duration = .milliseconds(1_000),
        tickInterval: Duration? = .milliseconds(200),
        fallbackFormat: AudioFormat = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
    ) {
        self.gate = gate
        self.timings = timings
        self.lexicon = lexicon
        self.preRoll = preRoll
        self.tickInterval = tickInterval
        self.fallbackFormat = fallbackFormat
    }
}

/// Runs the wake listening: microphone → voice gate → short recognizer → wake phrase check →
/// "open in speech mode". Carries out the effects of ``WakeListeningMachine`` on the ports
/// the Mac side provides.
///
/// Privacy: audio goes only to the gate, the pre-roll buffer (memory, four seconds) and a
/// recognizer that says it runs on this device; a recognizer that does not is never started.
/// Nothing is stored and nothing leaves the device before the phrase; after it, the request
/// text goes to the app like a typed command.
public actor WakeListener {
    private enum RecognitionStage {
        case starting(pending: [AudioChunk], finishRequested: Bool)
        case running(any SpeechToTextSession)
        /// Its input is closed and its final text is on the way: the microphone goes on, and none of it is for this one.
        case finishing(any SpeechToTextSession)
    }

    private struct Recognition {
        var generation: Int
        var stage: RecognitionStage
        var transcriptTask: Task<Void, Never>?
        /// Of the last text it wrote.
        var wordTimes: [UInt64]?
        /// The end of the audio its text is of, on the clock of `AudioChunk.hostTimeNanos`.
        var heardUntil: UInt64 = 0
        var lastText = ""
        /// The start of the audio it was given, and the last seconds of it once its input closed.
        var heardFrom: UInt64 = 0
        var heard: [AudioChunk]?
        /// All of the audio it was given.
        var sound = SoundOfASentence()
        /// The same sentence before new speech began in it, and its words' times (`WakeListeningMachine.wordsBefore`).
        var before: (sound: [AudioChunk], wordTimes: [UInt64], voiceSince: ContinuousClock.Instant?)?
        /// When the voice it was opened for began, and how loud all it was given is. A noise after the sentence, before its
        /// last words are written, is no other sentence.
        var voiceSince: ContinuousClock.Instant?
        var voiceHeard: HeldVoiceLevel
        /// The start of the sentence, until the model of the name heard it.
        var nameWindow: NameWindow?
        /// The last partial, or what an earlier reading of the same sentence ended with.
        var last: (transcript: Transcript, words: [String])?

        /// The recognizer sometimes drops the end of what it had written: a final that is only the beginning of the last
        /// partial is that partial. What it took back in a later partial stays out, and so does an end that nobody may do
        /// without being sure of it (`ConsequentialWords`). `isCatchingUp`: the sentence is read again, and is not back where it was.
        mutating func whole(_ transcript: Transcript, isCatchingUp: Bool) -> Transcript {
            let words = WakeText.tokens(in: transcript.text).map(\.normalized)
            guard transcript.isFinal else {
                if !isCatchingUp { last = (transcript, words) }
                return transcript
            }
            guard let last, !words.isEmpty, last.words.count > words.count, last.words.starts(with: words),
                  !ConsequentialWords.are(in: last.transcript.text, beyond: transcript.text) else {
                last = (transcript, words)
                return transcript
            }
            var whole = last.transcript
            whole.isFinal = true
            return whole
        }
    }

    private let audio: any WakeAudioSource
    private let recognizer: any WakeRecognizer
    private let handler: any WakeActivationHandler
    private let clock: any WakeClock
    private let configuration: WakeListenerConfiguration
    private let locale: String
    private let onReport: @Sendable (WakeListenerReport) -> Void
    private let soundPlaying: (@Sendable () async -> Bool?)?
    private let onRefusal: (@Sendable (WakeRefusal) -> Void)?
    /// Where what is said between this microphone and the one of a request waits for the next one.
    private let tail: MicrophoneTail?
    /// Whether another recognizer may hear a sentence again; asked as each one starts.
    private let hearsAgain: (@Sendable () async -> Bool)?
    private let handingOver: (@Sendable (WakeActivation) -> (@Sendable () async -> Void)?)?
    /// Hears the name in the sound; its weights are in memory only while the listening is on.
    private let nameSound: (any NameSoundScoring)?
    private var hasNameSound = false
    /// When the voice of the sentence it is asked about began, on the clock of the audio.
    private var voiceBegan: UInt64?

    private var machine: WakeListeningMachine
    private var gate: WakeVoiceGate
    private var preRoll: WakePreRollBuffer
    private var lastFormat: AudioFormat?

    private var listeningGeneration = 0
    private var audioOperations: Task<Void, Never>?
    private var consumeTask: Task<Void, Never>?
    private var recognitionGeneration = 0
    private var recognition: Recognition?
    /// `heardFrom`, `heardUntil` and `last` of the recognizer before this one.
    private var heardBefore: (from: UInt64, until: UInt64, last: (transcript: Transcript, words: [String])?) = (0, 0, nil)
    private var tickTask: Task<Void, Never>?
    private var started = false
    private var reportedState = WakeListeningState.disabled
    private var reportedSince: ContinuousClock.Instant?
    /// The last moment this Mac was known to play sound, or could not tell.
    private var lastSound: ContinuousClock.Instant?
    private var lastSoundReading: ContinuousClock.Instant?
    /// When the last reading that came back was asked for.
    private var soundKnownAt: ContinuousClock.Instant?
    private var soundReading: Task<Void, Never>?
    private var voiceSince: ContinuousClock.Instant?
    /// How loud that voice is.
    private var voiceHeard = HeldVoiceLevel()
    /// The app shows a call whose words are still being said.
    private var showsCall = false
    /// Returns when the request's microphone is open; the wake microphone closes only then.
    private var handover: (@Sendable () async -> Void)?
    /// When the frame being read was heard, which is not now for what was said before this microphone opened.
    private var frameHeardAt: ContinuousClock.Instant?
    private var lastFrameEnd: UInt64 = 0
    /// The voice being heard began in such a frame, at this moment of the audio.
    private var voiceBeganBefore: UInt64?
    /// Skips the end of a sentence whose start nobody heard: how long it has been quiet, nil once there is nothing to skip.
    private var quietSoFar: Duration?
    private var isFirstFrame = true
    /// Where the last call ended: over, nobody hears it again.
    private var callEnd: UInt64?
    /// The sound of a sentence whose start ran at a pause, for the recognizer to read the rest with it.
    private var ranAtAPause: [AudioChunk] = []
    private let knownVoiceLevel: (@Sendable () -> Float?)?
    /// ``WakeListenerReport/recognizerWorks`` was said, and no failure came since.
    private var saidItWorks = false
    // What the screen is told, while it looks.
    private var isTesting = false
    private var isWindowOpen = false
    private var hearing = WakeHearing.quiet
    private var toldMinimum: Float?
    private var toldAt: ContinuousClock.Instant?
    /// How long a sound under the minimum has gone on, and the gap in it: one key is no low voice.
    private var faint = (sound: Duration.zero, gap: Duration.zero)
    /// The loudest voice heard since this listener was made, for a report.
    private var loudestVoice: Float = 0

    /// `nameSound` and `actsAtOnce`: see ``NameInTheSound``. `knownVoiceLevel`: read each time the microphone opens (``WakeVoiceGate/knownVoiceLevel``).
    public init(
        settings: WakeSettings,
        audio: any WakeAudioSource,
        recognizer: any WakeRecognizer,
        handler: any WakeActivationHandler,
        locale: String = WakeSettings.recognizerLocale(),
        configuration: WakeListenerConfiguration = WakeListenerConfiguration(),
        clock: any WakeClock = ContinuousWakeClock(),
        soundPlaying: (@Sendable () async -> Bool?)? = nil,
        onRefusal: (@Sendable (WakeRefusal) -> Void)? = nil,
        isOrder: (@Sendable (String) -> Bool)? = nil,
        tail: MicrophoneTail? = nil,
        hearsAgain: (@Sendable () async -> Bool)? = nil,
        handingOver: (@Sendable (WakeActivation) -> (@Sendable () async -> Void)?)? = nil,
        knownVoiceLevel: (@Sendable () -> Float?)? = nil,
        nameSound: (any NameSoundScoring)? = nil,
        actsAtOnce: (@Sendable (String) -> Bool)? = nil,
        mayRunAtAPause: (@Sendable (String) -> Bool)? = nil,
        onReport: @escaping @Sendable (WakeListenerReport) -> Void = { _ in }
    ) {
        self.tail = tail
        self.hearsAgain = hearsAgain
        self.handingOver = handingOver
        self.knownVoiceLevel = knownVoiceLevel
        self.nameSound = nameSound
        self.soundPlaying = soundPlaying
        self.onReport = onReport
        self.onRefusal = onRefusal
        self.audio = audio
        self.recognizer = recognizer
        self.handler = handler
        self.locale = locale
        self.configuration = configuration
        self.clock = clock
        self.machine = WakeListeningMachine(
            settings: settings, timings: configuration.timings, lexicon: configuration.lexicon, clock: clock, isOrder: isOrder,
            actsAtOnce: actsAtOnce, mayRunAtAPause: mayRunAtAPause
        )
        self.gate = WakeVoiceGate(configuration: configuration.gate)
        self.preRoll = WakePreRollBuffer(capacity: max(configuration.preRoll, configuration.timings.lookBack + .milliseconds(500)))
    }

    // MARK: Public API

    public var state: WakeListeningState { machine.state }
    public var settings: WakeSettings { machine.settings }
    /// The gate's current noise floor, for diagnostics.
    public var noiseFloor: Float { gate.noiseFloor }
    /// What the gate decides by, and the loudest voice it let through, for a report.
    public var levels: (gate: WakeGateLevels, loudestVoice: Float) { (gate.levels, loudestVoice) }

    /// The test of Ajustes is on screen: what is heard is told, whether or not the window is open.
    public func setTesting(_ testing: Bool) async {
        isTesting = testing
        // Whoever looked before may have stopped, and whoever looks now sees the minimum at once.
        if testing || !isWatched { await tell(.quiet) }
    }

    /// Starts listening if the settings ask for it. Does nothing when they are off.
    public func start() async {
        guard !started else { return }
        started = true
        keepTheSoundOfTheName()
        await perform(machine.start())
    }

    /// Applies new settings: turning off closes the microphone and any recognizer at once.
    public func update(settings: WakeSettings) async {
        await send(.settingsChanged(settings))
        keepTheSoundOfTheName()
    }

    /// The app started a request (by shortcut, by typing, or after ``WakeActivationHandler/openVoiceMode(_:)``).
    ///
    /// `opened`: the listening stops now, but its microphone stays open (its audio is dropped) until this returns,
    /// so closing it never delays the request's own microphone. It must return within a bounded time.
    public func requestStarted(closingAfter opened: (@Sendable () async -> Void)? = nil) async {
        handover = opened
        await send(.requestStarted)
        handover = nil
    }
    /// The app finished the request; the open window starts if it is on.
    public func requestFinished() async {
        forgetTheCall()
        await send(.requestFinished)
    }
    /// The app closed without a request: back to rest, or to what was left of an open window.
    public func requestDismissed() async {
        forgetTheCall()
        (gate.goesOnUntil, ranAtAPause) = (nil, [])
        await send(.requestDismissed)
    }
    /// The app's typing field is open: listens for the name alone until it is sent or closed.
    public func requestIsTyped() async {
        forgetTheCall()
        await send(.requestIsTyped)
    }
    /// The person closed the open window.
    public func endFollowUp() async { await send(.endFollowUp) }
    /// Checks time limits now (the internal timer does this when ``WakeListenerConfiguration/tickInterval`` is set).
    public func tick() async { await send(.tick) }

    /// The model of the name is in memory while the listening is on and may ask it, and no longer.
    private func keepTheSoundOfTheName() {
        let isAsked = machine.settings.isActive && NameInTheSound.limit(for: machine.settings) != nil
        guard let nameSound, isAsked != hasNameSound else { return }
        if isAsked { hasNameSound = nameSound.load() } else {
            nameSound.unload()
            hasNameSound = false
        }
        machine.asksTheSound = hasNameSound
    }

    /// Stops everything, whatever the settings say.
    public func shutdown() async {
        var off = machine.settings
        off.isEnabled = false
        await send(.settingsChanged(off))
        keepTheSoundOfTheName()
        tickTask?.cancel()
        tickTask = nil
        await audioOperations?.value
    }

    /// Waits until queued microphone starts and stops finished (for tests and shutdown).
    public func settle() async {
        await audioOperations?.value
    }

    // MARK: Events

    private func send(_ event: WakeEvent) async {
        await perform(machine.handle(event))
    }

    private func perform(_ effects: [WakeEffect]) async {
        let wasChecking = reportedState == .recognizing
        if machine.state != reportedState {
            let now = clock.now
            onReport(.left(reportedState, by: machine.changedBy, after: now - (reportedSince ?? now), levels: gate.levels))
            reportedState = machine.state
            reportedSince = now
            onReport(.state(reportedState))
        }
        let refusals = machine.takeRefusals()
        if let onRefusal { refusals.forEach(onRefusal) }
        // The recognizer goes away before the app opens with what it heard.
        let wordTimes = recognition?.wordTimes, written = recognition?.lastText ?? "", sound = recognition?.sound.whole
        let voiceSince = recognition?.voiceSince ?? self.voiceSince, voiceHeard = recognition?.voiceHeard ?? self.voiceHeard
        // Of the sentence that was heard: the next recognizer may start before it is handed over.
        let voiceBegan = self.voiceBegan
        let before = recognition?.before
        let pausedSince = gate.pausedSince
        func goOn() {
            guard let words = machine.wordsBefore, let sound else { return }
            recognition?.before = (Self.together(before?.sound, sound), Self.times(of: words, before: before?.wordTimes ?? [], endingIn: written, wordTimes) ?? [],
                                   before?.voiceSince ?? voiceSince)
        }
        // A call: what comes after its words belongs to who listens next, and the words to nobody else.
        var isUnfinished = false
        for case .openVoiceMode(let activation) in effects {
            gate.goesOnUntil = machine.changedBy == .pause ? pausedSince.map { $0 + configuration.gate.hangover } : nil
            ranAtAPause = []
            if let recognition {
                if gate.goesOnUntil != nil {
                    ranAtAPause = preRoll.since(recognition.heardFrom).filter { $0.hostTimeNanos <= recognition.heardUntil }
                }
                isUnfinished = tail?.begin(at: recognition.heardUntil, offering: unwrittenCall(activation, recognition)) == true
                callEnd = recognition.heardUntil
            }
            handover = handingOver?(activation)
        }
        for effect in effects {
            switch effect {
            case .startListening:
                startListening()
            case .stopListening:
                stopListening()
            case .startRecognizer:
                let now = frameHeardAt ?? clock.now, ago = now - (gate.voiceBegan ?? now)
                let heard = machine.isTheRest ? Self.together(ranAtAPause, preRoll.all) : preRoll.last(quietBeforeVoice())
                await startRecognizer(with: heard, voiceAgo: ago)
                goOn()
            case .startRecognizerFrom(let moment):
                // The last one took a moment to go, and the app may have taken the microphone meanwhile.
                guard machine.state == .recognizing, recognition == nil else { break }
                // Inside a sentence held for the name: the voice from here on may be somebody else's.
                if machine.wordsBefore != nil {
                    self.voiceSince = moment
                    self.voiceHeard = HeldVoiceLevel()
                }
                let ago = (frameHeardAt ?? clock.now) - moment, isTheSame = machine.saysNothingNew("")
                // From another start, the recognizer may write other words for the same sentence.
                let heard = machine.isTheRest ? Self.together(ranAtAPause, preRoll.all)
                    : isTheSame ? preRoll.since(heardBefore.from) : preRoll.last(ago + Self.beforeRise)
                await startRecognizer(with: heard, voiceAgo: ago)
                // What was read before is heard, even if nothing more is written.
                if recognition?.heardUntil == 0 { recognition?.heardUntil = heardBefore.until }
                if isTheSame {
                    recognition?.lastText = written
                    recognition?.last = heardBefore.last
                }
                goOn()
            case .finishRecognizer:
                finishRecognizer()
            case .cancelRecognizer:
                await cancelRecognizer()
            case .prepareVoiceMode(var call):
                call.soundWhileSaid = soundSoFar()
                call.wordTimes = wordTimes
                call.voiceSince = voiceSince
                showsCall = true
                await handler.prepareVoiceMode(call)
            case .dismissPreparedVoiceMode:
                showsCall = false
                await handler.dismissPreparedVoiceMode()
            case .openVoiceMode(var activation):
                showsCall = false
                activation.soundWhileSaid = await heardSound()
                activation.wordTimes = wordTimes
                activation.isUnfinished = isUnfinished
                activation.voiceSince = voiceSince
                activation.voiceLevel = voiceHeard.level
                if activation.isByTheSound { activation.voiceBegan = voiceBegan }
                // Somebody still speaking is heard to the end by the request's microphone.
                if let sound, !isUnfinished || machine.changedBy == .silence { (activation.written, activation.sound) = (written, sound) }
                // The final text comes in the recognizer's own task, cancelled by now, where whatever the app waits for would end
                // at once.
                await Task { [handler, activation] in await handler.openVoiceMode(activation) }.value
            case .hearAgain(var mention):
                guard let sound else { break }
                mention.soundWhileSaid = await heardSound()
                mention.wordTimes = wordTimes
                mention.voiceSince = voiceSince
                mention.voiceLevel = voiceHeard.level
                if mention.isByTheSound { mention.voiceBegan = voiceBegan }
                mention.written = written
                mention.sound = sound
                // The name is in the sound of this part, and nothing before it is asked.
                if mention.mayHoldTheName, !mention.isByTheSound, let before, let whole = mention.request {
                    mention.written = whole
                    mention.soundWhileSaid = await heardSound(since: before.voiceSince)
                    mention.voiceSince = before.voiceSince
                    mention.sound = SoundOfASentence(Self.together(before.sound, sound)).whole
                    mention.wordTimes = Self.times(of: whole, before: before.wordTimes, endingIn: written, wordTimes)
                }
                await handler.hearAgain(mention)
            case .followUpOpened(let until):
                isWindowOpen = true
                await handler.followUpWindowChanged(isOpen: true, until: until)
            case .followUpClosed:
                isWindowOpen = false
                await handler.followUpWindowChanged(isOpen: false, until: nil)
                if !isWatched { await tell(.quiet) }
            }
        }
        if isWatched, wasChecking, machine.isListening, machine.state != .recognizing {
            if case .voice = hearing {
                await tell(.setAside("", .noWords))
            } else if isTesting, let refused = refusals.last {
                // Only the test says that words were no call: the window has its own rule, and says why itself.
                await tell(.setAside(refused.text, .nameNotRecognized))
            }
        }
        updateTimer()
    }

    /// The sound of a sentence heard in two parts, the second one from a moment before the first ended.
    private static func together(_ first: [AudioChunk]?, _ second: [AudioChunk]) -> [AudioChunk] {
        guard let first, let end = first.last?.hostTimeNanos else { return second }
        return first + second.filter { $0.hostTimeNanos > end }
    }

    /// The times of `whole`, which ends in `text`: as in `Transcript.wordTimes`, one more than its words. Nil when they do not
    /// add up.
    private static func times(of whole: String, before: [UInt64], endingIn text: String, _ times: [UInt64]?) -> [UInt64]? {
        func count(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }
        let first = count(whole) - count(text), times = times ?? []
        if count(text) == 0 { return before.count == first + 1 ? before : nil }
        guard first >= 0, before.count >= first, times.count == count(text) + 1 else { return nil }
        // The first recognizer may have written a word of the second part too.
        return before.prefix(first).map { min($0, times[0]) } + times
    }

    /// Where a call starts whose name is all that was written, when the voice went on after it.
    private func unwrittenCall(_ call: WakeActivation, _ recognition: Recognition) -> UInt64? {
        guard call.request == nil, call.phrase != nil || call.isByTheSound else { return nil }
        let heard = (recognition.heard ?? preRoll.all).filter { $0.hostTimeNanos > recognition.heardFrom }
        guard let began = VoiceAfterTheName.startOfTheCall(in: heard, after: recognition.lastText, voiceAbove: gate.holdLevel)
        else { return nil }
        return max(recognition.heardFrom, began - min(began, Self.beforeTheName))
    }

    private func forgetTheCall() {
        if let callEnd { tail?.begin(at: callEnd) }
        callEnd = nil
    }

    /// Of the silence before it, for the recognizer to hear the name start.
    private static let beforeTheName: UInt64 = 300_000_000

    // MARK: Microphone

    /// Starts and stops run one after another, in the order asked, so the audio source never
    /// sees them overlap.
    private func enqueueAudio(_ operation: @escaping @Sendable () async -> Void) {
        let previous = audioOperations
        audioOperations = Task {
            await previous?.value
            await operation()
        }
    }

    private func startListening() {
        listeningGeneration += 1
        let generation = listeningGeneration
        let audio = self.audio
        enqueueAudio { [weak self] in
            guard let self, await self.isCurrentListening(generation) else { return }
            do {
                let stream = try await audio.startWakeListening()
                await self.consume(stream, generation: generation)
            } catch {
                await self.microphoneFailed(generation: generation)
            }
        }
    }

    private func stopListening() {
        listeningGeneration += 1
        consumeTask?.cancel()
        consumeTask = nil
        gate.reset()
        preRoll.removeAll()
        let audio = self.audio
        let opened = handover
        handover = nil
        if opened != nil { audio.yieldWakeMicrophone() }
        let generation = listeningGeneration
        enqueueAudio { [weak self] in
            await opened?()
            // Over before the other microphone came: this one goes on (``WakeAudioSource/startWakeListening()`` is next).
            if opened != nil, let self, await self.goesOn(after: generation) { return }
            await audio.stopWakeListening()
        }
    }

    /// Whether the listening came back since the stop of `generation`, with a tail to join both.
    private func goesOn(after generation: Int) -> Bool {
        tail != nil && generation != listeningGeneration && machine.isListening
    }

    private func isCurrentListening(_ generation: Int) -> Bool {
        generation == listeningGeneration
    }

    private func consume(_ stream: AsyncStream<WakeAudioFrame>, generation: Int) {
        guard generation == listeningGeneration else { return }
        onReport(.microphoneOpened)
        if let knownVoiceLevel { gate.knownVoiceLevel = knownVoiceLevel() }
        isFirstFrame = true
        consumeTask = Task { [weak self] in
            for await frame in stream {
                guard let self, !Task.isCancelled else { return }
                await self.receive(frame, generation: generation)
            }
            guard !Task.isCancelled else { return }
            await self?.microphoneFailed(generation: generation)
        }
    }

    private func microphoneFailed(generation: Int) async {
        // The microphone could not open, or its stream ended: nothing to listen to. Whoever owns the
        // listener decides when to try again.
        guard generation == listeningGeneration else { return }
        gate.reset()
        onReport(.microphoneFailed)
    }

    private func receive(_ frame: WakeAudioFrame, generation: Int) async {
        // Called, the app listens: what this microphone still hears before it closes is not for this listener.
        guard generation == listeningGeneration, machine.state != .busy, !isEndOfASentence(frame) else { return }
        let heardAt = clock.now - frame.age
        frameHeardAt = heardAt
        defer { frameHeardAt = nil }
        lastFormat = frame.chunk.format
        lastFrameEnd = frame.chunk.hostTimeNanos
        preRoll.append(frame.chunk)
        if showsCall { handler.voiceLevelChanged(frame.level) }
        if case .finishing = recognition?.stage {} else { recognition?.sound.append(frame.chunk) }

        if var current = recognition {
            switch current.stage {
            case .starting(var pending, let finishRequested):
                pending.append(frame.chunk)
                current.stage = .starting(pending: pending, finishRequested: finishRequested)
                recognition = current
            case .running(let session):
                do {
                    try await session.append(frame.chunk)
                } catch {
                    await recognitionFailed(error, generation: current.generation)
                }
            case .finishing:
                break
            }
        }

        recognition?.nameWindow?.append(frame.chunk)
        await hearTheName()
        let change = gate.process(level: frame.level, at: heardAt)
        if change == .voiceStarted {
            voiceSince = heardAt
            voiceHeard = HeldVoiceLevel()
            voiceBeganBefore = frame.age > .zero ? frame.chunk.hostTimeNanos : nil
        }
        if gate.isVoiceActive {
            loudestVoice = max(loudestVoice, frame.level)
            let duration = Duration.seconds(WakePreRollBuffer.seconds(of: frame.chunk))
            voiceHeard.hear(frame.level, for: duration)
            if case .finishing = recognition?.stage {} else { recognition?.voiceHeard.hear(frame.level, for: duration) }
        }
        noticeSound(speaking: change == .voiceStarted || recognition != nil)
        switch change {
        case .voiceStarted:
            // What was said before this is over, name and all.
            await hearTheName(isOver: true)
            machine.voiceGoesOnWithTheSentence(gate.voiceBegan.map(isTheSameSentence) == true)
            gate.goesOnUntil = nil
            await send(.voiceStarted)
        case .voiceEnded: await send(.voiceEnded)
        case .voicePaused:
            machine.isKnownToBeQuiet = isKnownToBeQuiet
            await send(.voicePaused)
        case .voiceWentOn: await send(.voiceWentOn)
        case .voiceRose(let rise):
            if machine.state == .ignoring {
                voiceSince = rise.since
                voiceHeard = HeldVoiceLevel()
            }
            await send(.voiceRose(rise))
        case nil: break
        }
        // Last, because the screen may take its time: a person who went on is known before the words from before that come.
        if isWatched { await tellLevel(frame.level, for: .seconds(WakePreRollBuffer.seconds(of: frame.chunk))) }
        // Nobody went on: that sentence is over, and its sound is not kept.
        if let until = gate.goesOnUntil, heardAt > until { gate.goesOnUntil = nil }
        if gate.goesOnUntil == nil, !machine.isTheRest { ranAtAPause = [] }
    }

    /// Scores the start of the sentence, once: as soon as enough of it was heard, or with what there is when it `isOver`.
    private func hearTheName(isOver: Bool = false) async {
        guard let window = recognition?.nameWindow else { return }
        var score: Float = 0
        switch window.reading(isOver: isOver) {
        case .waits: return
        case .none: break
        case .windows(let windows): score = windows.compactMap { nameSound?.score($0) }.max() ?? 0
        }
        recognition?.nameWindow = nil
        onReport(.nameScored(score, isOver: isOver))
        await send(.nameScored(score))
    }

    /// What the microphone before this one heard starts with a voice: the sentence began before anybody listened, and half a
    /// request is another request. It is left out up to the first pause; from the moment this one opened, all is heard.
    /// The same when it goes back as far as the tail does: that one may be cut between two words.
    private func isEndOfASentence(_ frame: WakeAudioFrame) -> Bool {
        if isFirstFrame {
            isFirstFrame = false
            // Its start was heard, and ran.
            if isTheSameSentence(clock.now - frame.age) {
                quietSoFar = nil
                return false
            }
            let isCut = frame.age >= .seconds(MicrophoneTail.seconds - 0.2)
            quietSoFar = frame.age > .zero && (isCut || frame.level >= gate.holdLevel) ? .zero : nil
        }
        guard let quiet = quietSoFar, frame.age > .zero else {
            quietSoFar = nil
            return false
        }
        let duration = Duration.seconds(WakePreRollBuffer.seconds(of: frame.chunk))
        let longer = frame.level < gate.holdLevel ? quiet + duration : .zero
        quietSoFar = longer >= configuration.gate.shortPause ? nil : longer
        return true
    }

    /// Whether a sound at `moment` still belongs to the sentence whose start ran at a pause.
    private func isTheSameSentence(_ moment: ContinuousClock.Instant) -> Bool {
        gate.goesOnUntil.map { moment < $0 } == true
    }

    /// The soft first consonant, before the level rose.
    private static let beforeRise: Duration = .milliseconds(100)

    /// The pre-roll never reaches back into what was said before the silence.
    private func quietBeforeVoice() -> Duration {
        guard let quietSince = gate.quietSince else { return configuration.preRoll }
        return min(configuration.preRoll, (frameHeardAt ?? clock.now) - quietSince)
    }

    // MARK: What the screen is told

    private var isWatched: Bool { isTesting || isWindowOpen }

    /// The level of a voice with no words yet. The words, and why they were set aside, stay until the next voice.
    private func tellLevel(_ level: Float, for duration: Duration) async {
        if level > gate.noiseFloor * 1.5 {
            faint = (faint.sound + duration, .zero)
        } else {
            faint.gap += duration
            if faint.gap > .milliseconds(100) { faint.sound = .zero }
        }
        if recognition?.lastText.isEmpty == false { return }
        switch hearing {
        case .quiet, .voice: break
        case .words, .setAside:
            // The end of the same voice says nothing new.
            if machine.state == .ignoring { return }
            if !gate.isVoiceActive, let toldAt, clock.now - toldAt < .seconds(2) { return }
        }
        // The test also shows the voice that does not reach the minimum.
        if gate.isVoiceActive || (isTesting && recognition == nil && faint.gap == .zero && faint.sound >= .milliseconds(150)) {
            // Two decimals are more than a drawing shows.
            await tell(.voice(level: (level * 100).rounded() / 100))
        } else if case .voice = hearing {
            // With the recognizer still at it, what comes of the voice is about to be known.
            if recognition == nil { await tell(.quiet) }
        } else if isTesting {
            // The minimum follows the noise of the room.
            await tell(hearing)
        }
    }

    private func tell(_ now: WakeHearing) async {
        var minimum = isWatched ? gate.onsetLevel : nil
        // The noise of the room moves it a little all the time.
        if let told = toldMinimum, let new = minimum, abs(new - told) < told * 0.15 { minimum = told }
        guard now != hearing || minimum != toldMinimum else { return }
        if now != hearing { toldAt = clock.now }
        hearing = now
        toldMinimum = minimum
        await handler.hearingChanged(now, minimumLevel: minimum)
    }

    // MARK: Sound of this Mac

    /// How long before the voice a sound still counts: the name may come right after what a loudspeaker said.
    static let soundBeforeVoice: Duration = .seconds(2)
    /// Between two readings while somebody speaks, and at rest, where one within `soundBeforeVoice` is enough.
    private static let soundReadingInterval = (speaking: Duration.milliseconds(100), resting: Duration.seconds(1))

    /// Reads, beside the audio and never holding it up, whether this Mac plays sound now.
    private func noticeSound(speaking: Bool) {
        guard let soundPlaying, soundReading == nil else { return }
        let now = clock.now
        let interval = speaking ? Self.soundReadingInterval.speaking : Self.soundReadingInterval.resting
        if let lastSoundReading, now - lastSoundReading < interval { return }
        lastSoundReading = now
        soundReading = Task { [weak self] in
            let playing = await soundPlaying()
            await self?.soundRead(playing, at: now)
        }
    }

    private func soundRead(_ playing: Bool?, at moment: ContinuousClock.Instant) {
        soundReading = nil
        soundKnownAt = moment
        if playing != false { lastSound = moment }
    }

    /// Over a sound of this Mac nobody knows yet who spoke. And what began before this microphone opened cannot be read again from
    /// its start.
    private var isKnownToBeQuiet: Bool { voiceBeganBefore == nil && soundSoFar() == false }

    /// ``heardSound()`` with what is known now, without waiting; nil when nothing was read since the voice began.
    private func soundSoFar() -> Bool? {
        guard soundPlaying != nil, let voiceSince else { return nil }
        if let lastSound, lastSound >= voiceSince - Self.soundBeforeVoice { return true }
        guard let soundKnownAt, soundKnownAt >= voiceSince else { return nil }
        return false
    }

    /// Whether sound was playing at some moment since just before the voice of this utterance.
    private func heardSound(since began: ContinuousClock.Instant? = nil) async -> Bool? {
        guard soundPlaying != nil else { return nil }
        let since = began ?? voiceSince ?? clock.now
        await soundReading?.value
        // Said while a request ran: whether this Mac played then was read beside that microphone.
        if let began = voiceBeganBefore, let tail {
            let before = UInt64(Self.soundBeforeVoice / .nanoseconds(1))
            if tail.mayHaveSounded(since: began - min(began, before)) { return true }
        }
        guard let lastSound else { return false }
        return lastSound >= since - Self.soundBeforeVoice
    }

    // MARK: Recognizer

    /// `voiceAgo`: how long before the end of `pending` the voice began.
    private func startRecognizer(with pending: [AudioChunk], voiceAgo: Duration) async {
        recognitionGeneration += 1
        let generation = recognitionGeneration
        guard recognizer.isOnDevice else {
            // Privacy rule: never send pre-wake audio to a recognizer off this device.
            await send(.recognizerFailed)
            return
        }
        recognition = Recognition(generation: generation, stage: .starting(pending: pending, finishRequested: false),
                                  voiceSince: voiceSince, voiceHeard: voiceHeard)
        recognition?.heardFrom = pending.first.map { $0.hostTimeNanos - min($0.hostTimeNanos, UInt64(WakePreRollBuffer.seconds(of: $0) * 1e9)) }
            ?? lastFrameEnd
        recognition?.sound = hearsAgain == nil ? .notKept : SoundOfASentence(pending)
        // One heard again from its start keeps what the sound said of it.
        if machine.awaitsTheSound {
            recognition?.nameWindow = NameWindow(pending, voiceAgo: voiceAgo)
            voiceBegan = lastFrameEnd - min(lastFrameEnd, UInt64(max(0, voiceAgo / .nanoseconds(1))))
        }
        let format = pending.first?.format ?? lastFormat ?? configuration.fallbackFormat
        let recognizer = self.recognizer
        let locale = self.locale
        let phrases = machine.settings.phrases
        Task { [weak self, hearsAgain] in
            do {
                let isHeardAgain = await hearsAgain?() ?? false
                let session = try await recognizer.makeWakeSession(locale: locale, format: format, contextualPhrases: phrases)
                await self?.sessionReady(session, generation: generation, isHeardAgain: isHeardAgain)
            } catch {
                await self?.recognitionFailed(error, generation: generation)
            }
        }
    }

    private func sessionReady(_ session: any SpeechToTextSession, generation: Int, isHeardAgain: Bool) async {
        guard var current = recognition, current.generation == generation else {
            await session.cancel()
            return
        }
        machine.hearsMentionsAgain = isHeardAgain
        if !isHeardAgain { current.sound = .notKept }
        current.transcriptTask = Task { [weak self] in
            do {
                for try await transcript in session.transcripts {
                    await self?.transcriptArrived(transcript, generation: generation)
                }
            } catch {
                await self?.recognitionFailed(error, generation: generation)
            }
        }
        recognition = current

        // Feed what was heard so far, oldest first; frames arriving meanwhile join the queue.
        while let latest = recognition, latest.generation == generation,
              case .starting(var pending, let finishRequested) = latest.stage {
            if pending.isEmpty {
                var running = latest
                running.stage = .running(session)
                recognition = running
                if finishRequested { finish(session, generation: generation) }
                return
            }
            let chunk = pending.removeFirst()
            var updated = latest
            updated.stage = .starting(pending: pending, finishRequested: finishRequested)
            recognition = updated
            do {
                try await session.append(chunk)
            } catch {
                await recognitionFailed(error, generation: generation)
                break
            }
        }
        // Given up while it was still being fed: nobody else knows this session.
        await session.cancel()
    }

    private func transcriptArrived(_ transcript: Transcript, generation: Int) async {
        let isCatchingUp = machine.saysNothingNew(transcript.text)
        guard recognition?.generation == generation, let transcript = recognition?.whole(transcript, isCatchingUp: isCatchingUp) else { return }
        recognition?.wordTimes = transcript.wordTimes
        if let current = recognition, current.lastText != transcript.text {
            recognition?.lastText = transcript.text
            // Once its input is closed, all it writes is of the audio before that.
            if case .finishing = current.stage {} else { recognition?.heardUntil = lastFrameEnd }
        }
        if !saidItWorks, !transcript.text.isEmpty {
            saidItWorks = true
            onReport(.recognizerWorks)
        }
        if isWatched, !transcript.text.isEmpty, !machine.saysNothingNew(transcript.text) { await tell(.words(transcript.text)) }
        if transcript.isFinal { await hearTheName(isOver: true) }
        if transcript.isFinal, machine.isReadingAPause {
            await soundReading?.value
            machine.isKnownToBeQuiet = isKnownToBeQuiet
        }
        // The person went on meanwhile, and these are only the first words.
        guard recognition?.generation == generation else { return }
        (machine.wordTimes, machine.voiceBegan) = (transcript.wordTimes, voiceBegan)
        await send(.transcript(transcript.text, isFinal: transcript.isFinal))
    }

    private func recognitionFailed(_ error: any Error, generation: Int) async {
        guard recognition?.generation == generation else { return }
        saidItWorks = false
        onReport(.recognizerFailed(WakeRecognizerError(error)))
        await send(.recognizerFailed)
    }

    private func finishRecognizer() {
        guard var current = recognition else { return }
        switch current.stage {
        case .starting(let pending, _):
            current.stage = .starting(pending: pending, finishRequested: true)
            recognition = current
        case .running(let session):
            finish(session, generation: current.generation)
        case .finishing:
            break
        }
    }

    private func finish(_ session: any SpeechToTextSession, generation: Int) {
        guard recognition?.generation == generation else { return }
        recognition?.stage = .finishing(session)
        recognition?.heardUntil = lastFrameEnd
        // Its final may take a moment, and what it leaves out goes to who listens next.
        recognition?.heard = preRoll.all
        if let from = recognition?.heardFrom { tail?.hold(since: from) }
        // The last words take a moment, and after a pause the person may go on: the microphone is heard meanwhile.
        Task { [weak self] in
            do {
                try await session.finishInput()
            } catch {
                await self?.recognitionFailed(error, generation: generation)
            }
        }
    }

    private func cancelRecognizer() async {
        guard let current = recognition else { return }
        recognition = nil
        heardBefore = (current.heardFrom, current.heardUntil, current.last)
        recognitionGeneration += 1
        if machine.state != .busy { tail?.letGo() }
        current.transcriptTask?.cancel()
        switch current.stage {
        case .running(let session), .finishing(let session): await session.cancel()
        case .starting: break
        }
    }

    // MARK: Timer

    /// A timer runs only while the machine has a time limit to check.
    private func updateTimer() {
        guard let interval = configuration.tickInterval else { return }
        if machine.needsTicks {
            guard tickTask == nil else { return }
            let clock = self.clock
            tickTask = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await clock.sleep(for: interval) } catch { return }
                    guard let self, await self.timerFired() else { return }
                }
            }
        } else {
            tickTask?.cancel()
            tickTask = nil
        }
    }

    /// Returns whether the timer should keep going.
    private func timerFired() async -> Bool {
        await send(.tick)
        return machine.needsTicks
    }
}
