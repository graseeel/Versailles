import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

/// A speech recognizer that runs on this Mac: no model behind a network, no audio leaving the machine.
///
/// Only such a recognizer may serve `StopOnlyListener`, so the type itself keeps a cloud recognizer out of the
/// stop-only microphone. Conform a provider only when that is true of every session it makes.
public protocol OnDeviceSpeechRecognizing: SpeechToTextProvider {}

/// What the stop-only microphone can make of speech while a continuous scroll runs: stop it, or turn it round.
public enum ContinuousVoiceCommand: Hashable, Sendable {
    /// "pare", "para", "chega", "stop".
    case stop
    /// "agora role para cima", "sobe", "desce", "scroll down": the same loop, the other way.
    case direction(up: Bool)
    /// "Versailles, sim": an answer said by name while a request runs. Only words that are nothing but an answer.
    case answer(String)
}

/// Reads what the stop-only microphone heard as a `ContinuousVoiceCommand`. In doubt it is a stop: a false stop only
/// ends a scroll early.
///
/// - A stop word anywhere stops, whatever comes after it: "para de descer", "chega de rolar", "stop scrolling down".
///   The way the recognizer misspells "pare" (`StopPhrases.recognizerSpellings`) counts.
/// - "para cima" and "para baixo" are always a direction: they have no other reading.
/// - Any other "para" is a preposition only right after a verb of motion in the same sentence ("vai para o fim").
///   With a full stop between them ("Continua. Para."), or no such verb, it is the verb.
/// - "role para", the recognizer still writing, is not decided yet (`Reading.unfinished`). A "para" with no such verb
///   stops at once, even if "cima" was coming: stopping fast is worth more.
/// - After a verb of motion that names no direction, the top of the page is up and its end is down: "volta para o
///   topo", "vai para o fim".
public enum ContinuousCommandSpotter {
    /// What a text says so far.
    enum Reading: Hashable, Sendable {
        case command(ContinuousVoiceCommand)
        /// It ends in a "para" that the next word makes a direction or, if none comes, leaves a stop.
        case unfinished
        /// An answer the next word may change: "pode", before "mandar" or "parar".
        case answering(String)
        case nothing
    }

    static let upWords: Set<String> = ["sobe", "subindo", "subir", "suba", "up", "upward", "upwards"]
    static let downWords: Set<String> = ["desce", "descendo", "descer", "desca", "down", "downward", "downwards"]
    /// Places that say the way after one of `motionVerbs`. After "sobe" they do not: "sobe até o fim" goes up.
    static let topWords: Set<String> = ["topo", "inicio", "comeco", "top"]
    static let bottomWords: Set<String> = ["fim", "final", "bottom"]
    /// Verbs of motion that name no direction of their own.
    static let motionVerbs: Set<String> = [
        "rola", "role", "rolar", "rolando", "enrola", "enrolando", "volta", "volte", "voltar", "vai", "va", "ir",
        "vamos", "continua", "continue", "segue", "siga", "vira", "vire", "muda", "mude", "inverte", "inverta",
        "move", "mova", "scroll", "scrolling", "go",
    ]
    /// Of those, the ones that go on with what was being done: "continua para a página" is no place to go to.
    private static let continuingVerbs: Set<String> = ["continua", "continue"]
    private static let prepositions: Set<String> = ["para", "pra", "pro"]
    /// What may follow the "para" of a place right after a verb of motion: "vai para o fim", "volta para trás".
    private static let placeOpeners: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "la", "frente", "tras", "esquerda", "direita",
    ]
    private static let sentenceEnds: Set<Character> = [".", "!", "?", "…", ";", "\n"]

    /// The command in `text`; nil when there is none, or none yet. `isFinal`: no more words are coming.
    public static func command(
        in text: String, isFinal: Bool = false, config: FastPathConfig = .default
    ) -> ContinuousVoiceCommand? {
        guard case let .command(command) = reading(of: text, isFinal: isFinal, config: config) else { return nil }
        return command
    }

    static func reading(of text: String, isFinal: Bool = false, config: FastPathConfig = .default) -> Reading {
        var latest = Reading.nothing
        var rest = Substring(text)
        while !rest.isEmpty {
            let end = rest.firstIndex(where: sentenceEnds.contains)
            let sentence = String(rest[..<(end ?? rest.endIndex)])
            rest = end.map { rest[rest.index(after: $0)...] } ?? ""
            switch read(sentence, isOver: end != nil || isFinal, config: config) {
            case .command(.stop): return .command(.stop)
            case .nothing: continue
            case let reading: latest = reading
            }
        }
        return latest
    }

    /// One sentence. `isOver`: it ended, so a "para" at its end waits for nothing.
    private static func read(_ sentence: String, isOver: Bool, config: FastPathConfig) -> Reading {
        let words = TextNormalizer.words(TextNormalizer.normalize(sentence))
            .map { StopPhrases.recognizerSpellings[$0] ?? $0 }
        if StopPhrases.isStopSaidAlone(words) { return .command(.stop) }
        let phrases = config.stopPhrases.map(TextNormalizer.words).filter { $0.count > 1 && $0[0] != "para" }
        var reading = Reading.nothing
        /// The verb of motion whose direction may still come.
        var verb: Int?
        /// A verb of `motionVerbs` whose place ("o topo") may still come.
        var placeMayCome = false
        var negated = false
        var index = 0
        while index < words.count {
            let word = words[index]
            let next = index + 1 < words.count ? words[index + 1] : nil
            if prepositions.contains(word) {
                if let next, let up = way(next) {
                    reading = .command(.direction(up: up))
                    verb = nil
                    placeMayCome = false
                    index += 2
                    continue
                }
                if word == "para" {
                    guard let motion = verb else { return .command(.stop) }
                    guard let next else { return isOver ? .command(.stop) : .unfinished }
                    guard motion == index - 1, !continuingVerbs.contains(words[motion]), placeOpeners.contains(next),
                          index + 2 >= words.count || words[index + 2] != "rolagem"
                    else { return .command(.stop) }
                    verb = nil
                }
            } else if StopPhrases.stopVerbs.contains(word)
                        || phrases.contains(where: { words[index...].starts(with: $0) }) {
                return .command(.stop)
            } else if let up = way(word) {
                if verb != nil { reading = .command(.direction(up: up)) }
                verb = nil
                placeMayCome = false
            } else if placeMayCome, topWords.contains(word) || bottomWords.contains(word) {
                reading = .command(.direction(up: topWords.contains(word)))
                verb = nil
                placeMayCome = false
            } else if upWords.contains(word) || downWords.contains(word) {
                reading = .command(.direction(up: upWords.contains(word)))
                verb = index
                placeMayCome = false
            } else if motionVerbs.contains(word) {
                verb = index
                placeMayCome = true
            } else if negated, word == "mais" || word == "anymore", reading != .nothing || verb != nil {
                // "não desce mais", "don't scroll down anymore".
                return .command(.stop)
            } else if word == "nao" || word == "don" || word == "dont" {
                negated = true
            }
            index += 1
        }
        return reading
    }

    /// "cima" and "baixo": the way to go, after "para" or a verb of motion ("em cima" is neither). True is up.
    private static func way(_ word: String) -> Bool? {
        switch word {
        case "cima": true
        case "baixo": false
        default: nil
        }
    }
}

/// Reads a stop while a request runs. Unlike a scroll, a request says and plays things of its own, and stopping it by
/// mistake loses work: "para a Ana", "ela chega amanhã" and "pausa a música" are no stop.
enum RequestStopSpotter {
    /// Said by nobody who does not want something to stop, when it is an order (`isNoOrder`).
    private static let sure: Set<String> = ["pare", "stop", "cancela", "cancele", "cancel", "interrompe", "aborta", "abort", "halt"]
    /// A stop only when nothing follows, or what follows only says of what ("para com isso", "chega de rolar").
    private static let whenLast: Set<String> = StopPhrases.stopVerbs.union(["basta", "enough"]).subtracting(sure)
    private static let insisting: Set<String> = ["agora", "ai", "ja", "tudo", "por", "favor", "now", "please"]
    private static let demonstratives: Set<String> = ["isso", "isto", "that", "this", "it"]

    /// The same, and an answer to the question on the screen said after one of `names`.
    /// `pauses`: after how many words the person was silent.
    static func reading(
        of text: String, isFinal: Bool, names: WakePhraseDetector?, pauses: Set<Int> = []
    ) -> ContinuousCommandSpotter.Reading {
        if let answer = names?.wordsAfterTheLastName(in: text, pauses: pauses), ConfirmationMatcher.isAnswer(answer) {
            return isFinal ? .command(.answer(answer)) : .answering(answer)
        }
        return reading(of: text, isFinal: isFinal)
    }

    static func reading(of text: String, isFinal: Bool) -> ContinuousCommandSpotter.Reading {
        // A pause parts "não, cancela", which stops, from "não cancele".
        let clauses = text.split(whereSeparator: { ",;:.!?…".contains($0) }).map { clause in
            TextNormalizer.words(TextNormalizer.normalize(String(clause))).map { StopPhrases.recognizerSpellings[$0] ?? $0 }
        }
        for words in clauses where words.indices.contains(where: { sure.contains(words[$0]) && !isNoOrder(words, at: $0) }) {
            return .command(.stop)
        }
        guard let words = clauses.last(where: { !$0.allSatisfy(insisting.contains) }) else { return .nothing }
        if let last = words.lastIndex(where: { !insisting.contains($0) }), whenLast.contains(words[last]), !isNoOrder(words, at: last) {
            return isFinal ? .command(.stop) : .unfinished
        }
        if words.indices.contains(where: { whenLast.contains(words[$0]) && saysOfWhat(words[($0 + 1)...]) && !isNoOrder(words, at: $0) })
            || rejects(words) {
            return .command(.stop)
        }
        // Its stop word forbids or tells, so the clause gives nothing up either: "nunca cancele".
        if words.indices.contains(where: { (sure.contains(words[$0]) || whenLast.contains(words[$0])) && isNoOrder(words, at: $0) }) {
            return .nothing
        }
        // "deixa" may still become "deixa a janela aberta".
        if RequestRefusal.withdrawnTail(words) > 0 || RequestRefusal.dropsRequest(words.joined(separator: " ")) {
            return isFinal ? .command(.stop) : .unfinished
        }
        return .nothing
    }

    /// The verb at `index` tells, forbids or offers instead of ordering.
    private static func isNoOrder(_ words: [String], at index: Int) -> Bool {
        let word = words[index]
        let before = index > 0 ? words[index - 1] : "", earlier = index > 1 ? words[index - 2] : ""
        let after = index + 1 < words.count ? words[index + 1] : "", later = index + 2 < words.count ? words[index + 2] : ""
        // "nunca pare", "sem parar", "don't stop".
        if ["nunca", "jamais", "sem", "never", "dont", "don't", "not", "non", "without"].contains(before) { return true }
        if before == "t", ["don", "can", "won", "doesn", "didn"].contains(earlier) { return true }
        // Portuguese forbids with the subjunctive: "não pare", "não cancele". "Não cancela" may be a "não" and an order.
        if before == "nao", ["pare", "cancele", "para", "parar"].contains(word) { return true }
        // "você cancela", "it stops", but "can you stop" asks for it.
        if ["voce", "vc", "ele", "ela", "gente", "you", "it", "he", "she", "we", "they"].contains(before),
           !["can", "could", "would", "will"].contains(earlier) { return true }
        // "cancela quando quiser", "cancel anytime": whenever, so not now.
        if ["quando", "se", "anytime", "whenever", "when", "if"].contains(after) { return true }
        if after == "any" && later == "time" || after == "a" && later == "qualquer" { return true }
        // "pare para pensar", "stop to think".
        return (["para", "pra"].contains(after) && later.count > 2 && later.hasSuffix("r")) || (after == "to" && !later.isEmpty)
    }

    /// "com isso", "disso", "de rolar", "of this".
    private static func saysOfWhat(_ rest: ArraySlice<String>) -> Bool {
        guard let first = rest.first else { return false }
        if ["disso", "disto"].contains(first) { return true }
        guard let second = rest.dropFirst().first else { return false }
        switch first {
        case "com", "with", "of": return demonstratives.contains(second)
        case "de": return demonstratives.contains(second) || (second.count > 2 && second.hasSuffix("r"))
        default: return false
        }
    }

    /// What runs is not what was asked: "não era isso", "não foi isso que eu pedi", "that's not it", "not what I asked".
    private static func rejects(_ words: [String]) -> Bool {
        let asked: Set<String> = ["queria", "quero", "quis", "pedi", "disse", "falei", "wanted", "want", "asked", "meant", "said"]
        return words.indices.contains { index in
            let rest = words[(index + 1)...]
            if words[index] == "nao", let copula = rest.first, ["e", "era", "foi"].contains(copula),
               let thing = rest.dropFirst().first, demonstratives.contains(thing) {
                let tail = rest.dropFirst(2)
                return tail.allSatisfy(insisting.contains) || !asked.isDisjoint(with: tail.prefix(3))
            }
            guard words[index] == "not" || words[index] == "t", let thing = rest.first else { return false }
            if thing == "what" { return !asked.isDisjoint(with: rest.dropFirst().prefix(2)) }
            return demonstratives.contains(thing) && rest.dropFirst().allSatisfy(insisting.contains)
        }
    }
}

/// The microphone opened only to hear "pare" / "stop" (or a change of direction) while a continuous action runs
/// (`StopOnlyListening`).
///
/// - Recognition is the on-device recognizer's (`OnDeviceSpeechRecognizing`); no model is asked.
/// - Nothing heard leaves this actor: no transcript is published, logged, journaled or routed. Only the command
///   read from it (`ContinuousVoiceCommand`) comes out, and the same command is not repeated while the
///   recognizer rewrites the same words.
/// - A "para" that may still become "para cima" is a stop when no word follows it for `unfinishedStopDelay`: the
///   recognizer gives no final text in the middle of a scroll, so nothing else would decide it.
/// - When the recognizer or the microphone fails, both are opened again once, within `reopenLimit`. If that does not
///   work, or they fail again, the stream finishes and the microphone closes: a dead microphone never passes for one
///   that hears.
/// - A microphone that opened and gives no audio for `silentMicrophoneLimit` is lost at once, not opened again: that
///   would only double the time nobody hears.
/// - The microphone opens only when `mayOpenMicrophone` says the person already allowed it: this never asks for a
///   permission.
/// - `close()` closes it; a newer `open` or a `close` during an `open` still under way wins, so the microphone
///   never stays open for nobody.
public actor StopOnlyListener: StopOnlyListening {
    /// The longest the scroll goes on unheard while listening is opened again.
    static let reopenLimit: Duration = .seconds(1)
    /// How long an open microphone may take to give its first audio. A wireless headset is slow to wake up.
    static let silentMicrophoneLimit: Duration = .seconds(2)
    /// How long "role para" waits for "cima" or "baixo".
    static let unfinishedStopDelay: Duration = .milliseconds(700)
    /// No new word for this long is a silence, not the recognizer catching up.
    static let speechPause: Duration = .seconds(1)

    private let audioInput: any AudioInput
    private let recognizer: any OnDeviceSpeechRecognizing
    private let mayOpenMicrophone: @Sendable () -> Bool
    private let names: @Sendable () -> WakePhraseDetector?
    private let format: AudioFormat
    private let diagnostics: (@Sendable (String) -> Void)?
    private let clock: TextModelWaitClock

    private var generation: UInt64 = 0
    private var activity = StopListeningActivity.scroll
    private var session: (any SpeechToTextSession)?
    /// Counts connections, so what an old one reports late is not taken for the current one's.
    private var connection: UInt64 = 0
    private var microphoneOpen = false
    private var feedTask: Task<Void, Never>?
    private var readTask: Task<Void, Never>?
    private var continuation: AsyncStream<ContinuousVoiceCommand>.Continuation?
    private var lastCommand: ContinuousVoiceCommand?
    /// The answer given last, while the recognizer still rewrites it.
    private var lastAnswer: String?
    /// The words of the current text, when the last of them came, and after how many of them there was a silence.
    private var words: [String] = []
    private var lastWordAt: ContinuousClock.Instant?
    /// When each of `words` was first there.
    private var arrivals: [ContinuousClock.Instant] = []
    public private(set) var answerBegan: ContinuousClock.Instant?
    /// `Transcript.wordTimes` of the text the last answer came in: with them the microphone can say who spoke.
    public private(set) var answerWordTimes: [UInt64]?
    private var wordTimes: [UInt64]?
    private var pauses: Set<Int> = []
    /// Runs out when the word after "role para" does not come.
    private var unfinishedTask: Task<Void, Never>?
    /// What it becomes when that time runs out.
    private var unfinishedCommand = ContinuousVoiceCommand.stop
    /// Runs out when an open microphone gives no audio.
    private var silenceTask: Task<Void, Never>?
    /// Listening failed once since `open` and was opened again: the next failure ends it.
    private var reopened = false
    private var reopenTask: Task<Void, Never>?
    private var reopenLimitTask: Task<Void, Never>?

    public init(
        audioInput: any AudioInput,
        recognizer: any OnDeviceSpeechRecognizing,
        format: AudioFormat = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
        mayOpenMicrophone: @escaping @Sendable () -> Bool = { true },
        names: @escaping @Sendable () -> WakePhraseDetector? = { nil },
        diagnostics: (@Sendable (String) -> Void)? = nil
    ) {
        self.init(audioInput: audioInput, recognizer: recognizer, format: format,
                  mayOpenMicrophone: mayOpenMicrophone, names: names, diagnostics: diagnostics, clock: .continuous)
    }

    init(
        audioInput: any AudioInput,
        recognizer: any OnDeviceSpeechRecognizing,
        format: AudioFormat = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
        mayOpenMicrophone: @escaping @Sendable () -> Bool = { true },
        names: @escaping @Sendable () -> WakePhraseDetector? = { nil },
        diagnostics: (@Sendable (String) -> Void)? = nil,
        clock: TextModelWaitClock
    ) {
        self.names = names
        self.audioInput = audioInput
        self.recognizer = recognizer
        self.format = format
        self.mayOpenMicrophone = mayOpenMicrophone
        self.diagnostics = diagnostics
        self.clock = clock
    }

    /// Whether the microphone is open now.
    public var isListening: Bool { microphoneOpen }

    public func open(locale: String) async -> AsyncStream<ContinuousVoiceCommand> {
        await open(locale: locale, during: .scroll)
    }

    public func open(locale: String, during activity: StopListeningActivity) async -> AsyncStream<ContinuousVoiceCommand> {
        await close()
        generation &+= 1
        self.activity = activity
        let opening = generation
        // Every command is kept: a direction said right after "pare" must never replace the stop.
        let (stream, continuation) = AsyncStream.makeStream(of: ContinuousVoiceCommand.self)
        lastCommand = nil
        lastAnswer = nil
        reopened = false
        guard mayOpenMicrophone() else {
            diagnostics?("stop listening unavailable reason=microphoneNotAllowed")
            continuation.finish()
            return stream
        }
        self.continuation = continuation
        if await connect(locale: locale, in: opening) {
            diagnostics?("stop listening open")
        } else if generation == opening {
            finish()
        } else {
            continuation.finish()
        }
        return stream
    }

    public func close() async {
        generation &+= 1
        reopenTask?.cancel()
        reopenTask = nil
        reopenLimitTask?.cancel()
        reopenLimitTask = nil
        let wasOpen = microphoneOpen
        let session = disconnect()
        if wasOpen { await audioInput.stop() }
        await session?.cancel()
        finish()
        if wasOpen { diagnostics?("stop listening closed") }
    }

    // MARK: - Connection

    /// Opens the recognizer and the microphone and starts reading. False when either could not open, or when a
    /// `close` or a newer `open` came meanwhile: then nothing is left open.
    private func connect(locale: String, in opening: UInt64) async -> Bool {
        let session: any SpeechToTextSession
        do {
            session = try await recognizer.makeSession(locale: locale, format: format)
        } catch {
            diagnostics?("stop listening unavailable reason=recognizer")
            return false
        }
        guard generation == opening, !Task.isCancelled else {
            await session.cancel()
            return false
        }
        self.session = session

        let chunks: AsyncThrowingStream<AudioChunk, Error>
        do {
            chunks = try await audioInput.start(AudioInputConfiguration(format: format, voiceProcessing: false))
        } catch {
            diagnostics?("stop listening unavailable reason=microphone")
            if generation == opening { self.session = nil }
            await session.cancel()
            return false
        }
        guard generation == opening, !Task.isCancelled else {
            // Closed while the microphone was opening: it is closed again at once.
            await audioInput.stop()
            await session.cancel()
            return false
        }
        microphoneOpen = true
        words = []
        arrivals = []
        pauses = []
        connection &+= 1
        let current = connection

        let silenceDeadline = clock.now().advanced(by: Self.silentMicrophoneLimit)
        silenceTask = Task { [weak self, clock] in
            guard (try? await clock.sleep(silenceDeadline)) != nil, !Task.isCancelled else { return }
            await self?.gaveNoAudio(current, in: opening)
        }
        feedTask = Task { [weak self] in
            var gaveAudio = false
            do {
                for try await chunk in chunks {
                    try Task.checkCancellation()
                    if !gaveAudio {
                        gaveAudio = true
                        await self?.gaveAudio(current)
                    }
                    try await session.append(chunk)
                }
            } catch {}
            // It ended and nobody here closed it, whether or not it gave an error or any audio.
            guard !Task.isCancelled else { return }
            await self?.failed(current, locale: locale, in: opening)
        }
        let transcripts = session.transcripts
        let activity = activity
        let names = activity == .request ? names() : nil
        readTask = Task { [weak self] in
            do {
                for try await transcript in transcripts {
                    try Task.checkCancellation()
                    // Read here and dropped here: only the command leaves.
                    let reading: ContinuousCommandSpotter.Reading
                    switch activity {
                    case .scroll: reading = ContinuousCommandSpotter.reading(of: transcript.text, isFinal: transcript.isFinal)
                    case .request:
                        guard let pauses = await self?.pauses(in: transcript.text, saidAt: transcript.wordTimes) else { return }
                        reading = RequestStopSpotter.reading(of: transcript.text, isFinal: transcript.isFinal, names: names, pauses: pauses)
                    }
                    await self?.heard(reading, in: opening)
                }
            } catch {}
            // Ended by itself, with or without an error: nobody hears any more.
            guard !Task.isCancelled else { return }
            await self?.failed(current, locale: locale, in: opening)
        }
        return true
    }

    /// Lets go of the current connection. The caller stops the microphone and cancels the session returned.
    private func disconnect() -> (any SpeechToTextSession)? {
        feedTask?.cancel()
        feedTask = nil
        readTask?.cancel()
        readTask = nil
        unfinishedTask?.cancel()
        unfinishedTask = nil
        silenceTask?.cancel()
        silenceTask = nil
        microphoneOpen = false
        defer { session = nil }
        return session
    }

    /// Connection `failed` stopped hearing: open another one, the first time; otherwise listening is over.
    private func failed(_ failed: UInt64, locale: String, in opening: UInt64) async {
        // The microphone and the recognizer may both report the same failure.
        guard generation == opening, failed == connection, microphoneOpen else { return }
        // "Role para", and then nothing: whether "cima" was coming will never be known.
        if unfinishedTask != nil, unfinishedCommand == .stop { return heard(.command(.stop), in: opening) }
        guard !reopened else { return await giveUp(in: opening) }
        let session = disconnect()
        reopened = true
        diagnostics?("stop listening failed; opening again")
        let deadline = clock.now().advanced(by: Self.reopenLimit)
        reopenLimitTask = Task { [weak self, clock] in
            guard (try? await clock.sleep(deadline)) != nil else { return }
            await self?.lost(in: opening)
        }
        reopenTask = Task { [weak self] in
            await self?.reopen(locale: locale, in: opening, after: session)
        }
    }

    /// The microphone of connection `current` works.
    private func gaveAudio(_ current: UInt64) {
        guard current == connection else { return }
        silenceTask?.cancel()
        silenceTask = nil
    }

    private func gaveNoAudio(_ silent: UInt64, in opening: UInt64) async {
        guard generation == opening, silent == connection, microphoneOpen else { return }
        diagnostics?("stop listening failed reason=noAudio")
        await giveUp(in: opening)
    }

    /// Closes the connection there is and says that listening is over.
    private func giveUp(in opening: UInt64) async {
        let session = disconnect()
        await lost(in: opening)
        await audioInput.stop()
        await session?.cancel()
    }

    private func reopen(locale: String, in opening: UInt64, after failed: (any SpeechToTextSession)?) async {
        await audioInput.stop()
        await failed?.cancel()
        guard generation == opening, !Task.isCancelled else { return }
        let connected = await connect(locale: locale, in: opening)
        guard generation == opening else { return }
        reopenLimitTask?.cancel()
        reopenLimitTask = nil
        reopenTask = nil
        guard connected else { return await lost(in: opening) }
        diagnostics?("stop listening open again")
    }

    /// Listening is over and nobody asked for it: whoever reads the stream sees it finish.
    private func lost(in opening: UInt64) async {
        guard generation == opening else { return }
        diagnostics?("stop listening lost")
        finish()
        await close()
    }

    // MARK: - Commands

    /// How many readings were weighed: a test on its own time waits for each before it lets that time go on.
    private(set) var weighedForTesting = 0

    /// After how many words of `text`, the newest there is, the person was silent. Rewriting the last words, or adding a
    /// mark to them, is no new word.
    private func pauses(in text: String, saidAt times: [UInt64]?) -> Set<Int> {
        wordTimes = times
        let now = clock.now(), heard = WakeText.tokens(in: text).map(\.normalized)
        guard heard != words else { return pauses }
        if heard.count > words.count, !words.isEmpty, let lastWordAt, now - lastWordAt >= Self.speechPause { pauses.insert(words.count) }
        if heard.count < words.count {
            pauses = pauses.filter { $0 < heard.count }
            // Fewer words: the text began again, and only what it still opens with was there before.
            arrivals = Array(arrivals.prefix(zip(heard, words).prefix { $0 == $1 }.count))
        }
        arrivals += Array(repeating: now, count: heard.count - arrivals.count)
        words = heard
        lastWordAt = now
        return pauses
    }

    private func arrival(ofTheNameBefore answer: String) -> ContinuousClock.Instant? {
        let said = WakeText.tokens(in: answer).map(\.normalized)
        guard !said.isEmpty, words.count >= said.count, arrivals.count == words.count else { return nil }
        let start = (0...(words.count - said.count)).last { Array(words[$0..<$0 + said.count]) == said }
        return start.map { arrivals[max(0, $0 - 1)] }
    }

    private func heard(_ reading: ContinuousCommandSpotter.Reading, in opening: UInt64) {
        weighedForTesting += 1
        guard generation == opening else { return }
        guard case let .command(command) = reading else {
            switch reading {
            case .unfinished: waitForNextWord(orElse: .stop, in: opening)
            case let .answering(words): waitForNextWord(orElse: .answer(words), in: opening)
            default:
                stopWaiting()
                lastAnswer = nil
            }
            return
        }
        stopWaiting()
        // The recognizer rewrites the same words many times: a direction already given is not given again.
        if case .direction = command, command == lastCommand { return }
        if case let .answer(words) = command {
            if words == lastAnswer { return }
            lastAnswer = words
            answerBegan = arrival(ofTheNameBefore: words)
            answerWordTimes = wordTimes
        }
        lastCommand = command
        switch command {
        case .stop: diagnostics?("stop listening heard stop")
        case let .direction(up): diagnostics?("stop listening heard direction=\(up ? "up" : "down")")
        case .answer: diagnostics?("stop listening heard answer")
        }
        continuation?.yield(command)
    }

    /// The time runs from the first "role para": the recognizer rewriting the same words does not put it off.
    private func waitForNextWord(orElse command: ContinuousVoiceCommand, in opening: UInt64) {
        if case let .answer(words) = command, words == lastAnswer { return }
        if unfinishedCommand != command { stopWaiting() }
        guard unfinishedTask == nil else { return }
        unfinishedCommand = command
        let deadline = clock.now().advanced(by: Self.unfinishedStopDelay)
        unfinishedTask = Task { [weak self, clock] in
            guard (try? await clock.sleep(deadline)) != nil, !Task.isCancelled else { return }
            await self?.heard(.command(command), in: opening)
        }
    }

    private func stopWaiting() {
        unfinishedTask?.cancel()
        unfinishedTask = nil
    }

    private func finish() {
        continuation?.finish()
        continuation = nil
    }
}
