// PORT: an older form of `VersaillesWindows/CalledVoiceIO.swift`, until Linux has what that one asks of the system.
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// What the Mac's `HeardVoice` is to its panel. Here that file is compiled only for its rule of the open conversation.
public protocol InvocationVoiceControlling: Sendable {}

/// The session's voice, as the Mac's `CalledVoice` and its open conversation do it. The sentence said after pressing
/// Falar is marked as a request (`RequestOrigin.shortcut`). What the same microphone hears next goes on to the session
/// only when it is for the assistant (`isRequest`), answers its question or stops it: talk with somebody else in the
/// room ends here.
final class CalledVoiceIO: VoiceIO, @unchecked Sendable {
    /// Who the next sentence is for.
    private enum Next { case request, answer, anybody }

    private let base: any VoiceIO
    private let soundPlaying: @Sendable () async -> Bool
    private let isRequest: @Sendable (_ words: String, _ soundPlaying: Bool) async -> Bool
    /// Who said words heard over that sound.
    private let measure: @Sendable (Transcript) async -> MeasuredVoice?
    /// Whether what an order is about is on this computer (`TargetHere`), for one that sound proves neither way.
    private let isItsTargetHere: @Sendable (_ words: String, MeasuredVoice) async -> Bool
    /// Before the session gets words. False: the person types instead.
    private let wordsCount: @Sendable () -> Bool
    private let names: @Sendable () -> [String]
    private let lock = NSLock()
    private var opening = Next.answer
    private var called = RequestOrigin.shortcut
    private var next = Next.anybody
    private var open = false
    private var talking = false
    private var heardSound = false
    private var conversing = false
    private var asking = false

    init(_ base: any VoiceIO, soundPlaying: @escaping @Sendable () async -> Bool = { false },
         isRequest: @escaping @Sendable (_ words: String, _ soundPlaying: Bool) async -> Bool = { _, _ in true },
         measure: @escaping @Sendable (Transcript) async -> MeasuredVoice? = { _ in nil },
         isItsTargetHere: @escaping @Sendable (_ words: String, MeasuredVoice) async -> Bool = { _, _ in false },
         wordsCount: @escaping @Sendable () -> Bool = { true },
         names: @escaping @Sendable () -> [String] = { WakeSettings.load().phrases }) {
        self.base = base
        self.soundPlaying = soundPlaying
        self.isRequest = isRequest
        self.measure = measure
        self.isItsTargetHere = isItsTargetHere
        self.wordsCount = wordsCount
        self.names = names
    }

    /// The person pressed the button, or said the name: a conversation starts, and the next microphone to open is for their
    /// request.
    func press(by origin: RequestOrigin = .shortcut) { lock.withLock { (opening, conversing, called) = (.request, true, origin) } }
    /// The request came with the name: the conversation starts after it.
    func converse() { lock.withLock { conversing = true } }
    /// The next microphone to open goes on with the conversation.
    func goOn() { lock.withLock { opening = .anybody } }
    func endConversation() { lock.withLock { conversing = false } }
    /// A confirmation waits for its yes or no.
    func setAsking(_ value: Bool) { lock.withLock { asking = value } }

    var isConversing: Bool { lock.withLock { conversing } }
    var isOpen: Bool { lock.withLock { open } }
    var isListening: Bool { isOpen }
    /// Somebody is in the middle of a sentence.
    var isHearing: Bool { lock.withLock { open && talking } }

    var events: AsyncStream<VoiceEvent> {
        let (events, passed) = AsyncStream<VoiceEvent>.makeStream()
        let forwarding = Task { [source = base.events, weak self] in
            for await event in source {
                guard let self else { break }
                if let event = await pass(event) { passed.yield(event) }
            }
            passed.finish()
        }
        passed.onTermination = { _ in forwarding.cancel() }
        return events
    }

    private func pass(_ event: VoiceEvent) async -> VoiceEvent? {
        switch event {
        case .userSpeechStarted:
            let playing = await soundPlaying()
            lock.withLock { (talking, heardSound) = (true, playing) }
            return event
        case .endpointReached:
            lock.withLock { talking = false }
            return event
        case let .transcript(transcript):
            guard let heard = await judged(transcript) else { return nil }
            guard TextNormalizer.normalize(heard.text).isEmpty || wordsCount() else { return nil }
            return .transcript(heard)
        default:
            return event
        }
    }

    /// "Versais, quanto é 2 mais 2?": once the conversation is open nobody needs the name, and a recognizer may write it as a word
    /// the grammar does not know. Before a mark, what only sounds like it goes. Nil when `text` opens with nothing like it.
    static func withoutTheName(_ text: String, names: [String]) -> String? {
        guard let mark = text.firstIndex(where: { ",.!?".contains($0) }), !NameInTheSound.isForSomebodyElse(text) else { return nil }
        let words = TextNormalizer.normalize(String(text[..<mark])).split(separator: " ").map(String.init)
        let rest = text[mark...].drop { !$0.isLetter && !$0.isNumber }
        let isTheName = (1...3).contains(words.count) && names.contains { name in
            TextNormalizer.normalize(name).split(separator: " ").last.map { SoundOfAName.isNear(words, to: String($0)) } == true
        }
        return isTheName && !rest.isEmpty ? String(rest) : nil
    }

    private func judged(_ said: Transcript) async -> Transcript? {
        var heard = said
        if heard.isFinal, let request = Self.withoutTheName(heard.text, names: names()) { heard.text = request }
        var transcript = heard
        let (saidFor, answers, called, overSound) = lock.withLock {
            defer { if heard.isFinal { next = .anybody } }
            return (next, asking, self.called, heardSound)
        }
        if saidFor == .request {
            transcript.origin = called
            // A video may say the name too, and what comes after it.
            if called != .shortcut {
                transcript.soundWhileSaid = overSound
                if overSound, heard.isFinal { transcript.measured = await measure(said) }
            }
            // After a name that only the sound had.
            if called == .openMicrophone {
                transcript.isJudgedRequest = !overSound || transcript.measured?.isSomebodyNear == true
                if heard.isFinal, !transcript.isJudgedRequest { transcript.isJudgedRequest = await hasItsTarget(transcript) }
            }
        }
        guard saidFor == .anybody, heard.isFinal else { return transcript }
        if StopPhrases.isStop(normalized: TextNormalizer.normalize(heard.text), config: .default) { return transcript }
        // An answer keeps its own proof of who said it.
        if answers, ConfirmationMatcher.isAnswer(heard.text) { return transcript }
        let playsNow = await soundPlaying()
        let playing = lock.withLock { heardSound } || playsNow
        if playing { transcript.measured = await measure(said) }
        // Said by somebody in the room, words are judged as in silence.
        var isAsked = false
        if transcript.measured != .loudspeaker { isAsked = await isRequest(heard.text, playing && transcript.measured?.isSomebodyNear != true) }
        if !isAsked, await hasItsTarget(transcript) { (isAsked, transcript.isJudgedRequest) = (true, true) }
        guard isAsked else {
            WindowsTrace.log("conversation: not a request, ignored chars=\(heard.text.count) sound=\(playing) said=\(transcript.measured?.rawValue ?? "?")")
            return nil
        }
        transcript.conversation = playing && transcript.measured != .silence ? .playing : .silence
        if transcript.measured == .room { transcript.isJudgedRequest = true }
        return transcript
    }

    private func hasItsTarget(_ said: Transcript) async -> Bool {
        guard let measured = said.measured, measured.isInDoubt, await isRequest(said.text, false) else { return false }
        return await isItsTargetHere(said.text, measured)
    }

    var errors: AsyncStream<VersaillesError> {
        let (errors, passed) = AsyncStream<VersaillesError>.makeStream()
        let forwarding = Task { [source = base.errors, weak self] in
            for await error in source {
                self?.failed()
                passed.yield(error)
            }
            passed.finish()
        }
        passed.onTermination = { _ in forwarding.cancel() }
        return errors
    }

    /// The microphone or the recognizer died: it does not open again by itself.
    private func failed() { lock.withLock { (open, talking, conversing) = (false, false, false) } }

    func startListening(locale: String, format: AudioFormat) async throws {
        lock.withLock {
            next = opening
            // Opened by nobody else: the session itself, for the answer to what it just asked.
            opening = .answer
            open = true
        }
        do {
            try await base.startListening(locale: locale, format: format)
        } catch {
            failed()
            throw error
        }
    }

    func stopListening() async {
        lock.withLock { (open, talking, next) = (false, false, .anybody) }
        await base.stopListening()
    }

    func speak(_ text: String, voice: String?, locale: String) async throws {
        try await base.speak(WindowsOverlay.asCalledHere(text), voice: voice, locale: locale)
    }

    func stopSpeaking() async { await base.stopSpeaking() }
}
