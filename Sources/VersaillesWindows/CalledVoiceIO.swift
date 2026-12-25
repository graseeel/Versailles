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
    /// Asked of judged calls heard over sound when `measure` could prove neither way.
    private let isItsTargetHere: @Sendable (String, MeasuredVoice?) async -> Bool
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
    private var unfinishedCall: UnwrittenCall?
    private var held = false
    private var next = Next.anybody
    private var open = false
    private var talking = false
    private var heardSound = false
    private var conversing = false
    /// The person talked over a reply, which gave way, and what they say is still to be heard to its end.
    private var talksOver = false
    /// The last final said over a reply.
    private var saidOver: UUID?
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
         isItsTargetHere: @escaping @Sendable (String, MeasuredVoice?) async -> Bool = { _, _ in false },
         wordsCount: @escaping @Sendable () -> Bool = { true }, heard: (@Sendable (VoiceEvent) async -> Void)? = nil,
         soundHint: (@Sendable (_ words: String) -> String?)? = nil,
         showSoundHint: (@Sendable (_ hint: String) -> Void)? = nil) {
        self.base = base
        self.soundPlaying = soundPlaying
        self.isRequest = isRequest
        self.isForeign = isForeign
        self.measure = measure
        self.isItsTargetHere = isItsTargetHere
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
               isJudged: Bool = false, unfinishedCall: UnwrittenCall? = nil) -> Int {
        lock.withLock {
            (opening, conversing, self.held, gaveSoundHint, talksOver) = (.request, conversation && !held, held, false, false)
            (self.origin, self.isJudged, self.unfinishedCall) = (origin, isJudged, unfinishedCall)
            presses += 1
            return presses
        }
    }
    /// The same, with who opens the microphone. The session may refuse, with the screen locked: the next microphone, which nobody pressed
    /// for, is then not for a request.
    func press(held: Bool = false, conversation: Bool = false, origin: RequestOrigin = .shortcut,
               isJudged: Bool = false, unfinishedCall: UnwrittenCall? = nil, open: @Sendable () async -> Void) async {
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
    func expectVoice(like level: Float?) async {
        if let pipeline = base as? VoicePipeline {
            await pipeline.expectVoice(like: level)
        } else {
            await base.expectVoice(like: level)
        }
    }
    /// The next microphone to open goes on with the conversation.
    func goOn() { lock.withLock { opening = .anybody } }
    func endConversation() {
        lock.withLock {
            (conversing, talksOver, ended) = (false, false, ended + 1)
            if opening == .anybody { opening = .answer }
        }
    }
    /// A confirmation waits for its yes or no.
    func setAsking(_ value: Bool) { lock.withLock { asking = value } }

    /// The session that asks. Without one, only the words that answer any question do.
    func answers(_ question: Question) { lock.withLock { self.question = question } }
    /// The question that was on the screen when `heard` came. Asked once.
    func question(of heard: Transcript) -> UUID? { lock.withLock { saidTo.removeValue(forKey: heard.id) } }
    var listensFor: Reason { lock.withLock { listeningFor } }
    /// With the lock held. The session says it listens before it opens the microphone: until then it is what the next one is for.
    private var listeningFor: Reason { open && opening == .answer ? reason : Self.reason(for: opening, held: held) }
    private static func reason(for next: Next, held: Bool) -> Reason {
        switch next { case .request: .request(held: held); case .answer: .answer; case .anybody: .conversation }
    }
    /// How long after the microphone opened the sound of the computer goes down; nil, it stays as it is. Only for who holds the shortcut,
    /// which by then is no tap, and for who called by name: any other microphone waits with nobody speaking most of the time.
    var lowersTheSound: Duration? {
        lock.withLock {
            guard case let .request(held) = listeningFor else { return nil }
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

    /// The microphone goes on after what is going on now.
    var isConversing: Bool { lock.withLock { conversing || talksOver } }
    /// `heard` was said over a reply, which is quiet since its first sound.
    func wasOverAReply(_ heard: Transcript) -> Bool { lock.withLock { saidOver == heard.id } }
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
            unfinishedCall = call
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
            // The voice is quiet already, and reading a reply is the last thing a request does: nothing is left to stop. Told of it, the
            // session would close the microphone the person is speaking in. `speak` knows of it.
            return nil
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
            defer {
                if heard.isFinal {
                    if talksOver { saidOver = heard.id }
                    (next, talksOver) = (.anybody, false)
                }
            }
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
                if let measured = transcript.measured, measured.isInDoubt {
                    let words = lock.withLock { unfinishedCall?.words(of: heard) } ?? heard.text
                    transcript.isJudgedRequest = await isItsTargetHere(words, measured)
                }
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
        lock.withLock { (open, talking, conversing, talksOver, isJudged, unfinishedCall) = (false, false, false, false, false, nil) }
        await live?.closed()
    }

    func startListening(locale: String, format: AudioFormat) async throws {
        // The sentence goes on, and with it whose it is and what ends it. Nobody pressed anything.
        if lock.withLock({ open && opening == .answer }), await live?.isMidRequest == true { return }
        // Re-entering an open conversation whose microphone stayed live must not discard an utterance already in progress.
        if lock.withLock({ open && opening == .anybody && next == .anybody }), await live?.isMidSentence == true {
            lock.withLock { opening = .answer }
            return
        }
        let (manual, isAsked, runsEarly) = lock.withLock {
            defer { held = false }
            next = opening
            // Opened by nobody else: the session itself, for the answer to what it just asked.
            opening = .answer
            open = true
            let manual = next == .request && held
            reason = Self.reason(for: next, held: manual)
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
        let before = await base.timesSpokenOver
        try await base.speak(text, voice: voice, locale: locale)
        // Before the session goes on: its turn ends here, and with it a microphone that was open for one request.
        guard await base.timesSpokenOver != before, await live?.isMidRequest != true else { return }
        lock.withLock { talksOver = open }
    }

    func stopSpeaking() async { await base.stopSpeaking() }
}
