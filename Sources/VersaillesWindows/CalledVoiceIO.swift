import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// The session's voice, as the Mac's `CalledVoice` and its open conversation do it. The sentence said after pressing
/// Falar is marked as a request (`RequestOrigin.shortcut`). What the same microphone hears next goes on to the session
/// only when it is for the assistant (`isRequest`), answers its question or stops it: talk with somebody else in the
/// room ends here.
// PORT: an order heard over sound passes on the Mac when what it is about is open here (`HeardVoice.hasItsTarget`, `TargetHere`). It needs
// the titles of the tabs a browser shows (`OpenTabsReading`) and when a key was last pressed.
// PORT: going on with a conversation without the name (`RecentConversation.mayGoOn`), and words only the model can tell whom they are for
// (`Transcript.goesOn`, the Mac's `WordsInDoubt`).
final class CalledVoiceIO: VoiceIO, @unchecked Sendable {
    /// Who the next sentence is for.
    private enum Next { case request, answer, anybody }
    /// What the microphone was last opened for.
    enum Reason: Equatable, Sendable {
        /// `held`: the shortcut ends it, and not a pause.
        case request(held: Bool)
        /// To a question that ended the turn before.
        case answer
        case conversation
    }

    private let base: any WindowsRequestVoice
    private let soundPlaying: @Sendable () async -> Bool
    private let isRequest: @Sendable (_ words: String, _ soundPlaying: Bool) async -> Bool
    /// True when the final text is plainly in a language the person does not use (V48).
    private let isForeign: @Sendable (_ words: String) -> Bool
    /// What the microphone says of an answer heard over sound: whether somebody in the room said it.
    private let measure: @Sendable (Transcript) async -> MeasuredVoice?
    /// Before the session gets words. False: the person types instead.
    private let wordsCount: @Sendable () -> Bool
    /// A test run writes down all that the microphone brings, also what goes no further than here.
    private let heard: (@Sendable (VoiceEvent) async -> Void)?
    /// V41: what to say when sound alone made the conversation set words aside. Once for each conversation.
    private let soundHint: (@Sendable (_ words: String) -> String?)?
    private let showSoundHint: (@Sendable (_ hint: String) -> Void)?
    private let lock = NSLock()
    private var opening = Next.answer
    private var origin = RequestOrigin.shortcut
    private var isJudged = false
    private var unfinishedCall: WindowsUnwrittenCall?
    private var held = false
    private var next = Next.anybody
    private var open = false
    private var talking = false
    private var heardSound = false
    private var conversing = false
    private var asking = false
    private var gaveSoundHint = false
    /// Replies being read aloud.
    private var readings = 0
    private var presses = 0
    /// How many conversations ended: words said in one of them are no request in the next.
    private var ended = 0
    private var reason = Reason.answer
    private var question: Question?
    /// The question on the screen as each final came, by the final: judging the words takes a moment, and it may be gone after it.
    private var saidTo: [UUID: UUID] = [:]
    private var speaking: WindowsLiveSpeech?
    private var midRequest = false
    /// Finals `live` took: they ran in part, or run there.
    private var taken: Set<UUID> = []

    /// The question on the screen, for who hears words said to it.
    struct Question: Sendable {
        var pending: @Sendable () async -> UUID?
        /// Whether these words can only be an answer to it.
        var isAnswer: @Sendable (String) async -> Bool
    }

    init(_ base: any WindowsRequestVoice, soundPlaying: @escaping @Sendable () async -> Bool = { false },
         isRequest: @escaping @Sendable (_ words: String, _ soundPlaying: Bool) async -> Bool = { _, _ in true },
         isForeign: @escaping @Sendable (_ words: String) -> Bool = { _ in false },
         measure: @escaping @Sendable (Transcript) async -> MeasuredVoice? = { _ in nil },
         wordsCount: @escaping @Sendable () -> Bool = { true }, heard: (@Sendable (VoiceEvent) async -> Void)? = nil,
         soundHint: (@Sendable (_ words: String) -> String?)? = nil,
         showSoundHint: (@Sendable (_ hint: String) -> Void)? = nil) {
        self.base = base
        self.soundPlaying = soundPlaying
        self.isRequest = isRequest
        self.isForeign = isForeign
        self.measure = measure
        self.wordsCount = wordsCount
        self.heard = heard
        self.soundHint = soundHint
        self.showSoundHint = showSoundHint
    }

    /// The person pressed the button: the next microphone to open is for their request. `conversation`: "Ativar escuta", which goes on
    /// after it. A held shortcut never does. `origin`: `.wakePhrase` when it was the name that opened it. No key was pressed then: a
    /// video can say the name, so the words prove nobody's hand, and they stay on this computer.
    @discardableResult
    func press(held: Bool = false, conversation: Bool = false, origin: RequestOrigin = .shortcut,
               isJudged: Bool = false, unfinishedCall: WindowsUnwrittenCall? = nil) -> Int {
        lock.withLock {
            (opening, conversing, self.held, gaveSoundHint) = (.request, conversation && !held, held, false)
            (self.origin, self.isJudged, self.unfinishedCall) = (origin, isJudged, unfinishedCall)
            presses += 1
            return presses
        }
    }
    /// The same, with who opens the microphone. The session may refuse, with the screen locked: the next microphone, which nobody pressed
    /// for, is then not for a request.
    func press(held: Bool = false, conversation: Bool = false, origin: RequestOrigin = .shortcut,
               isJudged: Bool = false, unfinishedCall: WindowsUnwrittenCall? = nil, open: @Sendable () async -> Void) async {
        let press = press(held: held, conversation: conversation, origin: origin, isJudged: isJudged, unfinishedCall: unfinishedCall)
        await open()
        lock.withLock {
            // Not of a press that came meanwhile.
            guard opening == .request, presses == press else { return }
            (opening, conversing, self.held, self.isJudged, self.unfinishedCall) = (.answer, false, false, false, nil)
        }
    }
    func finishUtterance() async {
        await live?.released()
        await base.finishUtterance()
    }
    func expectVoice(like level: Float?) async { await base.expectVoice(like: level) }
    /// The next microphone to open goes on with the conversation.
    func goOn() { lock.withLock { opening = .anybody } }
    func endConversation() {
        lock.withLock {
            (conversing, ended) = (false, ended + 1)
            if opening == .anybody { opening = .answer }
        }
    }
    /// A confirmation waits for its yes or no.
    func setAsking(_ value: Bool) { lock.withLock { asking = value } }

    /// The session that asks. Without one, only the words that answer any question do.
    func answers(_ question: Question) { lock.withLock { self.question = question } }
    /// The question that was on the screen when `heard` came. Asked once.
    func question(of heard: Transcript) -> UUID? { lock.withLock { saidTo.removeValue(forKey: heard.id) } }
    var listensFor: Reason { lock.withLock { reason } }
    /// How long after the microphone opened the sound of the computer goes down; nil, it stays as it is. Only for who holds the shortcut,
    /// which by then is no tap, and for who called by name: any other microphone waits with nobody speaking most of the time.
    var lowersTheSound: Duration? {
        lock.withLock {
            guard case let .request(held) = reason else { return nil }
            return held ? ShortcutHold.tapLimit : origin == .wakePhrase ? .zero : nil
        }
    }

    /// Runs what is said before its end. Without it, only finished sentences go on.
    var live: WindowsLiveSpeech? {
        get { lock.withLock { speaking } }
        set { lock.withLock { speaking = newValue } }
    }
    /// A part of a sentence ran, and its end is still to be said or done: the session at rest is not the end of the request.
    func setMidRequest(_ value: Bool) { lock.withLock { midRequest = value } }
    var isMidRequest: Bool { lock.withLock { midRequest } }
    /// Nothing of `heard` is the session's to run. Asked once.
    func wasTaken(_ heard: Transcript) -> Bool { lock.withLock { taken.remove(heard.id) } != nil }
    var conversationsEnded: Int { lock.withLock { ended } }

    var isConversing: Bool { lock.withLock { conversing } }
    var isOpen: Bool { lock.withLock { open } }
    /// What is heard now, or was when the microphone failed, nobody asked to be heard.
    var hearsAnybody: Bool { lock.withLock { next == .anybody } }
    /// The assistant reads something aloud, a question too.
    var isSpeaking: Bool { lock.withLock { readings > 0 } }
    /// Somebody is in the middle of a sentence.
    var isHearing: Bool { lock.withLock { open && talking } }

    var events: AsyncStream<VoiceEvent> {
        let (events, passed) = AsyncStream<VoiceEvent>.makeStream()
        let forwarding = Task { [source = base.events, weak self] in
            for await event in source {
                guard let self else { break }
                for event in await passEvents(event) { passed.yield(event) }
            }
            passed.finish()
        }
        passed.onTermination = { _ in forwarding.cancel() }
        return events
    }

    private func passEvents(_ event: VoiceEvent) async -> [VoiceEvent] {
        guard let event = await pass(event) else { return [] }
        return lock.withLock {
            guard var call = unfinishedCall else { return [event] }
            let forwarded = call.take(event)
            unfinishedCall = call.isOver ? nil : call
            return forwarded
        }
    }

    private func pass(_ event: VoiceEvent) async -> VoiceEvent? {
        await heard?(event)
        switch event {
        case .userSpeechStarted:
            let playing = await soundPlaying()
            lock.withLock { (talking, heardSound) = (true, playing) }
            return event
        case .endpointReached:
            lock.withLock { talking = false }
            await live?.sentenceEnded()
            return event
        case .bargeInDetected:
            // Said to nobody's reply: the person goes on with the sentence a part of which was answered. The voice is quiet already.
            return await live?.isMidRequest == true ? nil : event
        case let .transcript(transcript):
            let asked = transcript.isFinal ? await lock.withLock({ question })?.pending() : nil
            guard let heard = await judged(transcript) else { return nil }
            guard TextNormalizer.normalize(heard.text).isEmpty || wordsCount() else { return nil }
            if let live {
                let playing = lock.withLock { heardSound }
                let playsNow = playing || heard.isFinal ? playing : await soundPlaying()
                if await live.takes(heard, soundPlaying: playsNow, saidTo: asked) {
                    if heard.isFinal { _ = lock.withLock { taken.insert(heard.id) } }
                    return .transcript(heard)
                }
            }
            if let asked { lock.withLock { saidTo[heard.id] = asked } }
            return .transcript(heard)
        default:
            return event
        }
    }

    private func judged(_ heard: Transcript) async -> Transcript? {
        var transcript = heard
        let (saidFor, calledBy, judgedCall, answers, conversation) = lock.withLock {
            defer { if heard.isFinal { next = .anybody } }
            return (next, origin, isJudged, asking, ended)
        }
        if saidFor == .request { transcript.origin = calledBy }
        let acted = heard.isFinal ? await live?.hasActed == true : false
        let isAnswer = heard.isFinal && answers ? await self.isAnswer(heard.text) : false
        if heard.isFinal, !acted,
           !StopPhrases.isStop(normalized: TextNormalizer.normalize(heard.text), config: .default),
           !isAnswer,
           isForeign(heard.text) {
            WindowsTrace.log("speech in another language, set aside chars=\(heard.text.count)")
            return nil
        }
        if saidFor == .request, calledBy == .wakePhrase || judgedCall, heard.isFinal {
            let playsNow = await soundPlaying()
            let playing = lock.withLock { heardSound } || playsNow
            transcript.soundWhileSaid = playing
            if playing, !StopPhrases.stopsTheAssistant(heard.text) {
                transcript.measured = await measure(heard)
                // What this computer itself said is nobody's request.
                if transcript.measured == .loudspeaker { transcript.text = "" }
            }
            if judgedCall {
                transcript.isJudgedRequest = playing == false || transcript.measured?.isSomebodyNear == true
            }
            return transcript
        }
        guard saidFor == .anybody, heard.isFinal else { return transcript }
        if StopPhrases.isStop(normalized: TextNormalizer.normalize(heard.text), config: .default) { return transcript }
        let playsNow = await soundPlaying()
        let playing = lock.withLock { heardSound } || playsNow
        if isAnswer {
            // An answer keeps its own proof of who said it: over sound, what the microphone says of these very words. In silence it is
            // the question that knows, which listened the whole time it was there.
            if playing { (transcript.soundWhileSaid, transcript.measured) = (true, await measure(heard)) }
            return transcript
        }
        // What ran of a sentence is not judged again: only the rest is, by `live`.
        let isForIt = acted ? true : await isRequest(heard.text, playing)
        // The conversation ended meanwhile: what was said in it is let go.
        guard lock.withLock({ ended == conversation }) else { return nil }
        guard isForIt else {
            WindowsTrace.log("conversation: not a request, ignored chars=\(heard.text.count) sound=\(playing)")
            if playing { showHint(for: heard.text) }
            return nil
        }
        transcript.conversation = playing ? .playing : .silence
        return transcript
    }

    /// Only words set aside over sound get the hint, and only the first ones of a conversation.
    private func showHint(for words: String) {
        guard lock.withLock({ !gaveSoundHint }), let hint = soundHint?(words) else { return }
        lock.withLock { gaveSoundHint = true }
        showSoundHint?(hint)
    }

    private func isAnswer(_ words: String) async -> Bool {
        guard let question = lock.withLock({ question }) else { return ConfirmationMatcher.isAnswer(words) }
        return await question.isAnswer(words)
    }

    var errors: AsyncStream<VersaillesError> {
        let (errors, passed) = AsyncStream<VersaillesError>.makeStream()
        let forwarding = Task { [source = base.errors, weak self] in
            for await error in source {
                await self?.failed()
                passed.yield(error)
            }
            passed.finish()
        }
        passed.onTermination = { _ in forwarding.cancel() }
        return errors
    }

    /// The microphone or the recognizer died: it does not open again by itself.
    private func failed() async {
        lock.withLock { (open, talking, conversing, isJudged, unfinishedCall) = (false, false, false, false, nil) }
        await live?.closed()
    }

    func startListening(locale: String, format: AudioFormat) async throws {
        // The sentence goes on, and with it whose it is and what ends it. Nobody pressed anything.
        if lock.withLock({ open && opening == .answer }), await live?.isMidRequest == true { return }
        let (manual, isAsked, runsEarly) = lock.withLock {
            defer { held = false }
            next = opening
            // Opened by nobody else: the session itself, for the answer to what it just asked.
            opening = .answer
            open = true
            let manual = next == .request && held
            reason = switch next { case .request: .request(held: manual); case .answer: .answer; case .anybody: .conversation }
            // After the name, whose words they are is only known at the end.
            return (manual, next == .request && origin == .shortcut, next == .anybody || next == .request && origin == .shortcut)
        }
        await live?.opened(runsEarly: runsEarly, held: manual)
        do {
            await base.setManualEndpointing(manual)
            try await OnlyTheRequestLeaves.$isAsked.withValue(isAsked) { try await base.startListening(locale: locale, format: format) }
        } catch {
            await failed()
            throw error
        }
    }

    func stopListening() async {
        if await live?.takesTheMicrophoneBack() == true { return }
        lock.withLock { (open, talking, next, isJudged, unfinishedCall) = (false, false, .anybody, false, nil) }
        await live?.closed()
        await base.stopListening()
    }

    func speak(_ text: String, voice: String?, locale: String) async throws {
        lock.withLock { readings += 1 }
        defer { lock.withLock { readings -= 1 } }
        try await base.speak(text, voice: voice, locale: locale)
    }

    func stopSpeaking() async { await base.stopSpeaking() }
}

/// Adapts a wake call whose request was not written yet, delegating all matching rules to `WakePhraseDetector`, `Addressing`, and `NameInTheSound`.
struct WindowsUnwrittenCall: Sendable {
    private enum Stage { case call, request, late, over }
    private let names: WakePhraseDetector
    private let isInTheSound: @Sendable () -> Bool
    private let requestWithoutTheName: (@Sendable (Transcript) -> String?)?
    private var stage: Stage?

    var isOver: Bool { stage == .over }

    init(names: WakePhraseDetector, isInTheSound: @escaping @Sendable () -> Bool,
         requestWithoutTheName: (@Sendable (Transcript) -> String?)? = nil) {
        self.names = names
        self.isInTheSound = isInTheSound
        self.requestWithoutTheName = requestWithoutTheName
    }

    mutating func take(_ event: VoiceEvent) -> [VoiceEvent] {
        switch event {
        case .transcript, .userSpeechStarted, .endpointReached: if stage == nil { stage = isInTheSound() ? .call : .over }
        default: return [event]
        }
        guard stage != .over else { return [event] }
        switch event {
        case let .transcript(transcript):
            guard transcript.isFinal || stage != .late else { return [] }
            guard let request = request(in: transcript) else { return [] }
            let before = stage
            stage = before == .late ? .over : .request
            return (before == .request ? [] : [.userSpeechStarted]) + [.transcript(request)] + (before == .late ? [.endpointReached] : [])
        case .userSpeechStarted:
            guard stage == .late else { return [] }
            stage = .over
            return [event]
        case .endpointReached:
            defer { stage = stage == .request ? .over : .late }
            return stage == .request ? [event] : []
        default:
            return [event]
        }
    }

    private func request(in transcript: Transcript) -> Transcript? {
        var said = transcript
        if case .match(_, let request?) = names.evaluate(transcript.text, isFinal: transcript.isFinal) {
            said.text = withoutTheName(transcript.text) ?? request
        } else if transcript.isFinal, !names.onlyMentionsTheName(transcript.text), let request = requestWithoutTheName?(transcript) {
            said.text = request
        } else {
            return nil
        }
        let left = said.text.split(whereSeparator: \.isWhitespace).count
        if let times = said.wordTimes, times.count > left + 1 { said.wordTimes = times.suffix(left + 1) }
        return said
    }

    private func withoutTheName(_ text: String) -> String? {
        let stripped = Addressing.stripWake(normalized: TextNormalizer.normalize(text), original: text, config: .default)
        guard stripped.hasWakeWord, let rest = stripped.originalRemainder, names.evaluate(rest, isFinal: true) == .noMatch else { return nil }
        return rest
    }
}
