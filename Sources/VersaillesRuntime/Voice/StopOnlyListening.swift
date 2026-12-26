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
    /// "Versailles, sim", or "confirmar" while a question waits. Only words that are nothing but an answer.
    case answer(SpokenAnswer)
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
        /// An answer. The next word may change it until `isOver`: "pode", before "mandar" or "parar".
        case answer(HeardAnswer, isOver: Bool)
        case nothing
    }

    struct HeardAnswer: Hashable {
        /// Without the name.
        var words: String
        var isByName: Bool
        /// Its first word in the text (`WakeText.tokens`): the name, when there is one.
        var first: Int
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
    /// With a question on the screen these answer it, and only when nothing follows: "cancela a reunião de amanhã" is
    /// about something else.
    private static let refusals: Set<String> = ["cancela", "cancele", "cancel"]

    /// The same, and an answer to the question on the screen: after one of `names`, or alone while `question` waits.
    /// `pauses`: after how many words the person was silent.
    static func reading(
        of text: String, isFinal: Bool, names: WakePhraseDetector?, pauses: Set<Int> = [], question: ExpectedAnswer? = nil
    ) -> ContinuousCommandSpotter.Reading {
        let called = names?.wordsAfterTheLastName(in: text, pauses: pauses)
        func byName(_ answer: String) -> ContinuousCommandSpotter.Reading {
            let count = WakeText.tokens(in: text).count - WakeText.tokens(in: answer).count
            return .answer(.init(words: answer, isByName: true, first: max(0, count - 1)), isOver: isFinal)
        }
        if let called, ConfirmationMatcher.isAnswer(called, to: question?.act) { return byName(called) }
        guard let question else { return reading(of: text, isFinal: isFinal) }
        if let answer = answerAlone(in: text, pauses: pauses, question: question) { return .answer(answer, isOver: isFinal) }
        let reading = reading(of: text, isFinal: isFinal, isAsked: true)
        // "Versailles, não, o da Débora": with the question on the screen, nobody else hears who asked by name.
        if reading == .nothing, let called, question.act?.isCorrected(by: called) == true { return byName(called) }
        return reading
    }

    /// An answer that is all that was said since the last silence. Two things may come right before it: a "sim" (the
    /// recognizer writes one over a noise), and the question the assistant was reading out, heard back.
    private static func answerAlone(
        in text: String, pauses: Set<Int>, question: ExpectedAnswer
    ) -> ContinuousCommandSpotter.HeardAnswer? {
        let tokens = WakeText.tokens(in: text)
        let start = pauses.filter { $0 < tokens.count }.max() ?? 0
        let aloud = question.aloud.map { WakeText.tokens(in: $0).map(\.normalized) } ?? []
        // From the end: the fewest words that answer are the ones whose voice has to be the person's.
        for first in (start..<tokens.count).reversed() {
            let words = String(text[tokens[first].range.lowerBound..<tokens[tokens.count - 1].range.upperBound])
            let before = tokens[start..<first].map(\.normalized)
            // "Pare" stops the request, as without a question. The mark that makes it a question comes after the last word.
            guard ConfirmationMatcher.isAnswerAlone(String(text[tokens[first].range.lowerBound...]), to: question.act), !stopsTheRequest(words),
                  before.allSatisfy(openers.contains) || isRead(before, from: aloud, toApprove: !ConfirmationMatcher.isRefusal(words)) else { continue }
            return .init(words: words, isByName: false, first: first)
        }
        return nil
    }

    private static let openers: Set<String> = ["sim", "yes", "ok"]
    private static let negations: Set<String> = [
        "nao", "nem", "nunca", "jamais", "sem", "not", "no", "never", "don", "dont", "don't", "without",
    ]

    /// Whether an answer may follow `text` at once: nothing in it is the beginning of the person's own sentence.
    static func leadsToAnAnswer(_ text: String, names: WakePhraseDetector?, question: ExpectedAnswer?) -> Bool {
        let words = WakeText.tokens(in: text).map(\.normalized)
        let aloud = question?.aloud.map { WakeText.tokens(in: $0).map(\.normalized) } ?? []
        return words.allSatisfy(openers.contains) || isRead(words, from: aloud) || ConfirmationMatcher.isAnswerAlone(text, to: question?.act)
            || names?.wordsAfterTheName(in: "\(text), sim") == "sim"
    }

    private static func stopsTheRequest(_ words: String) -> Bool {
        reading(of: words, isFinal: true, isAsked: false) == .command(.stop)
            && !WakeText.tokens(in: words).contains { refusals.contains($0.normalized) || $0.normalized == "cancelar" }
    }

    /// Whether `words` are the assistant's, from a question it reads out. The recognizer may miss one in four; before an
    /// approval, not the last, nor a "não": "ele vai" and "não" are said by somebody.
    private static func isRead(_ words: [String], from aloud: [String], toApprove: Bool = true) -> Bool {
        guard words.count >= min(3, aloud.count), let last = words.last else { return false }
        if toApprove, !aloud.contains(last) || words.contains(where: { negations.contains($0) && !aloud.contains($0) }) { return false }
        return words.count(where: aloud.contains) * 4 >= words.count * 3
    }

    /// `isAsked`: a question waits, and `refusals` are for it.
    static func reading(of text: String, isFinal: Bool, isAsked: Bool = false) -> ContinuousCommandSpotter.Reading {
        let sure = isAsked ? Self.sure.subtracting(refusals) : Self.sure
        let whenLast = isAsked ? Self.whenLast.union(refusals) : Self.whenLast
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
        if words.indices.contains(where: {
            whenLast.contains(words[$0]) && !isNoOrder(words, at: $0)
                && (saysOfWhat(words[($0 + 1)...]) || isAsked && refusals.contains(words[$0]) && isOnlyThis(words[($0 + 1)...]))
        }) || rejects(words) {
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

    /// "cancela isso", "cancel that please".
    private static func isOnlyThis(_ rest: ArraySlice<String>) -> Bool {
        rest.first.map(demonstratives.contains) == true && rest.dropFirst().allSatisfy(insisting.contains)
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
    /// The recognizer writes a word up to this long after it is said.
    static let recognitionDelay: Duration = .seconds(1)
    /// The recognizer that says when a word was said takes a long one for this much shorter.
    static let wordStartError: Duration = .milliseconds(300)

    private let audioInput: any AudioInput
    private let recognizer: any OnDeviceSpeechRecognizing
    private let mayOpenMicrophone: @Sendable () -> Bool
    private let names: @Sendable () -> WakePhraseDetector?
    private let format: AudioFormat
    private let diagnostics: (@Sendable (String) -> Void)?
    private let clock: TextModelWaitClock
    /// Now, on the clock of `Transcript.wordTimes`; nil when nobody can tell.
    private let hostTime: (@Sendable () -> UInt64)?
    /// Told of every command heard, and of a question that ended: what was said until then is nobody's next request.
    private let onCommand: (@Sendable () -> Void)?

    private var generation: UInt64 = 0
    private var activity = StopListeningActivity.scroll
    private var session: (any SpeechToTextSession)?
    /// Counts connections, so what an old one reports late is not taken for the current one's.
    private var connection: UInt64 = 0
    private var microphoneOpen = false
    /// When it was asked to open, if it also gives what another one heard before: that may only stop the request.
    private var openedAt: ContinuousClock.Instant?
    private var feedTask: Task<Void, Never>?
    private var readTask: Task<Void, Never>?
    private var continuation: AsyncStream<ContinuousVoiceCommand>.Continuation?
    private var lastCommand: ContinuousVoiceCommand?
    private var question: ExpectedAnswer?
    /// Tells when the person stopped talking, while a question waits.
    private var voice = VoiceEndpointingDetector()
    private var voiceEndedAt: ContinuousClock.Instant?
    /// An answer was written and no other word came.
    private var answerSettled = false
    /// The text being closed is cut with no silence.
    private var isCutting = false
    /// When that was: words right after it go on with the same sentence.
    private var cutAt: ContinuousClock.Instant?
    /// An answer, and when its first word was first there: the same words said again are another one.
    private struct AnswerID: Equatable {
        var words: String
        var since: ContinuousClock.Instant
    }
    /// The answer given last: the recognizer goes on rewriting it.
    private var lastAnswer: AnswerID?
    /// The words of the current text, when the last of them came, and after how many of them there was a silence.
    private var words: [String] = []
    private var lastWordAt: ContinuousClock.Instant?
    /// When each of `words` was first there.
    private var arrivals: [ContinuousClock.Instant] = []
    /// When each of `words` was said, and then when the last one ended (`Transcript.wordTimes`), on the clock of `hostTime`;
    /// nil when the recognizer did not say it of every one.
    private var times: [UInt64]?
    private var pauses: Set<Int> = []
    /// When the last word of the text before this one ended, if that was a sentence the person may still be saying.
    private var sentenceEnd: UInt64?
    /// Whether the current text is such a sentence.
    private var isSentence = false
    /// Runs out when the word after "role para" does not come.
    private var unfinishedTask: Task<Void, Never>?
    /// What it becomes when that time runs out.
    private var unfinishedCommand = ContinuousVoiceCommand.stop
    /// The answer that waits; nil for a stop.
    private var unfinishedAnswer: AnswerID?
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
        diagnostics: (@Sendable (String) -> Void)? = nil,
        hostTime: (@Sendable () -> UInt64)? = nil,
        onCommand: (@Sendable () -> Void)? = nil
    ) {
        self.init(audioInput: audioInput, recognizer: recognizer, format: format, mayOpenMicrophone: mayOpenMicrophone,
                  names: names, diagnostics: diagnostics, clock: .continuous, hostTime: hostTime, onCommand: onCommand)
    }

    init(
        audioInput: any AudioInput,
        recognizer: any OnDeviceSpeechRecognizing,
        format: AudioFormat = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
        mayOpenMicrophone: @escaping @Sendable () -> Bool = { true },
        names: @escaping @Sendable () -> WakePhraseDetector? = { nil },
        diagnostics: (@Sendable (String) -> Void)? = nil,
        clock: TextModelWaitClock,
        hostTime: (@Sendable () -> UInt64)? = nil,
        onCommand: (@Sendable () -> Void)? = nil
    ) {
        self.onCommand = onCommand
        self.names = names
        self.hostTime = hostTime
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
        let opening = await close(for: nil)
        guard generation == opening else { return AsyncStream { $0.finish() } }
        self.activity = activity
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

    public func expectAnswer(_ question: ExpectedAnswer?) async {
        // Clicked, or out of time: a "confirmar" still being said was for it.
        if self.question != nil { onCommand?() }
        self.question = question
        listenForTheEnd()
        // What waited for its next word was about the question before.
        if unfinishedAnswer != nil { stopWaiting() }
    }

    public func close() async { _ = await close(for: nil) }

    public func close(leavingItFor next: MicrophoneHandover) async { _ = await close(for: next) }

    private func close(for next: MicrophoneHandover?) async -> UInt64 {
        generation &+= 1
        let closing = generation
        let commands = continuation
        continuation = nil
        reopenTask?.cancel()
        reopenTask = nil
        reopenLimitTask?.cancel()
        reopenLimitTask = nil
        let wasOpen = microphoneOpen
        let session = disconnect()
        if wasOpen {
            if let next, let shared = audioInput as? any HandsOverAudioInput {
                await shared.stop(leavingItFor: next)
            } else {
                await audioInput.stop()
            }
        }
        await session?.cancel()
        commands?.finish()
        if wasOpen { diagnostics?("stop listening closed") }
        return closing
    }

    // MARK: - Connection

    /// Opens the recognizer and the microphone and starts reading. False when either could not open, or when a
    /// `close` or a newer `open` came meanwhile: then nothing is left open.
    private func connect(locale: String, in opening: UInt64) async -> Bool {
        let configuration = AudioInputConfiguration(format: format, voiceProcessing: false)
        // A question is answered at once: its microphone, closed until now, opens beside the recognizer.
        let ahead = activity == .question ? audioInput as? any HandsOverAudioInput : nil
        async let openingAhead: Void? = ahead?.openAhead(configuration)
        let session: any SpeechToTextSession
        do {
            session = try await recognizer.makeSession(locale: locale, format: format)
        } catch {
            diagnostics?("stop listening unavailable reason=recognizer")
            await openingAhead
            await ahead?.stop()
            return false
        }
        await openingAhead
        guard generation == opening, !Task.isCancelled else {
            await ahead?.stop()
            await session.cancel()
            return false
        }
        self.session = session

        let chunks: AsyncThrowingStream<AudioChunk, Error>
        let asked = hostTime?()
        do {
            openedAt = nil
            if activity == .request, !reopened, let shared = audioInput as? any HandsOverAudioInput {
                chunks = try await shared.startToStop(configuration)
            } else {
                chunks = try await audioInput.start(configuration)
            }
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
        let openedHere = (asked, clock.now())
        words = []
        arrivals = []
        times = nil
        pauses = []
        cutAt = nil
        sentenceEnd = nil
        listenForTheEnd()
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
                        await self?.gaveAudio(current, from: chunk.hostTimeNanos, openedAt: openedHere)
                    }
                    try await session.append(chunk)
                    if await self?.wantsTheFinal(after: chunk, in: opening) == true { try await session.finishInput() }
                }
            } catch {}
            // It ended and nobody here closed it, whether or not it gave an error or any audio.
            guard !Task.isCancelled else { return }
            await self?.failed(current, locale: locale, in: opening)
        }
        let transcripts = session.transcripts
        let activity = activity
        let names = activity == .scroll ? nil : names()
        readTask = Task { [weak self] in
            do {
                for try await transcript in transcripts {
                    try Task.checkCancellation()
                    // Read here and dropped here: only the command leaves.
                    let reading: ContinuousCommandSpotter.Reading
                    switch activity {
                    case .scroll: reading = ContinuousCommandSpotter.reading(of: transcript.text, isFinal: transcript.isFinal)
                    case .request, .question:
                        guard let heard = await self?.read(transcript, names: names) else { return }
                        reading = heard
                    }
                    await self?.heard(reading, in: opening)
                    if transcript.isFinal, activity != .scroll { await self?.textEnded() }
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
        stopWaiting()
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
    private func gaveAudio(_ current: UInt64, from first: UInt64, openedAt opened: (host: UInt64?, instant: ContinuousClock.Instant)) {
        guard current == connection else { return }
        if activity == .request, let host = opened.host, first < host { openedAt = opened.instant }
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
    /// Whether the open microphone gave audio: before that, time that goes on makes it a lost one.
    var gaveAudioForTesting: Bool { microphoneOpen && silenceTask == nil }
    /// Whether something heard still waits to be the last word.
    var isWaitingForTesting: Bool { unfinishedTask != nil || answerSettled }

    /// Notes when the words of a text came, and reads it.
    private func read(_ transcript: Transcript, names: WakePhraseDetector?) -> ContinuousCommandSpotter.Reading {
        note(WakeText.tokens(in: transcript.text).map(\.normalized), said: transcript.wordTimes)
        isSentence = !RequestStopSpotter.leadsToAnAnswer(transcript.text, names: names, question: question)
        func reading(_ question: ExpectedAnswer?) -> ContinuousCommandSpotter.Reading {
            RequestStopSpotter.reading(of: transcript.text, isFinal: transcript.isFinal, names: names, pauses: pauses, question: question)
        }
        let heard = reading(question)
        guard activity == .request else { return heard }
        switch heard {
        case let .answer(answer, isOver) where isEarly(answer): return stopOnly(answer, isOver: isOver)
        case .nothing where question == nil:
            // "Não" as the request starts is about the request.
            guard case let .answer(answer, isOver) = reading(ExpectedAnswer()), isEarly(answer) else { return heard }
            return stopOnly(answer, isOver: isOver)
        default: return heard
        }
    }

    /// Whether it may have been said before this microphone opened.
    private func isEarly(_ answer: ContinuousCommandSpotter.HeardAnswer) -> Bool {
        guard let openedAt, let (said, _) = spoken(answer) else { return false }
        return said.began < openedAt
    }

    private func stopOnly(_ answer: ContinuousCommandSpotter.HeardAnswer, isOver: Bool) -> ContinuousCommandSpotter.Reading {
        guard ConfirmationMatcher.isRefusal(answer.words) else { return .nothing }
        return isOver ? .command(.stop) : .unfinished
    }

    /// Rewriting words, or adding a mark to them, makes none of them new: one that is still there keeps the moment it
    /// came, even when the ones before it became more or fewer.
    private func note(_ heard: [String], said: [UInt64]?) {
        times = said.flatMap { $0.count == heard.count + 1 ? $0 : nil }
        if heard != words {
            let now = clock.now()
            if heard.count > words.count, !words.isEmpty, let lastWordAt, now - lastWordAt >= Self.speechPause { pauses.insert(words.count) }
            if heard.count < words.count { pauses = pauses.filter { $0 < heard.count } }
            let shared = min(heard.count, words.count)
            let head = zip(heard, words).prefix { $0 == $1 }.count
            let tail = min(shared - head, zip(heard.reversed(), words.reversed()).prefix { $0 == $1 }.count)
            // Fewer words: the text began again, and only what it still says was there before.
            let rewritten = heard.count < words.count ? head : shared - tail
            arrivals = Array(arrivals.prefix(rewritten))
                + Array(repeating: now, count: heard.count - rewritten - tail)
                + Array(arrivals.suffix(tail))
            words = heard
            lastWordAt = now
        }
        if let times {
            // How far apart they were said is worth more than how far apart they were written.
            pauses = Set(words.indices.dropFirst().filter {
                times[$0] > times[$0 - 1] && .nanoseconds(Int64(clamping: times[$0] - times[$0 - 1])) >= Self.speechPause
            })
        }
    }

    // MARK: The end of an answer

    /// The recognizer writes in bursts almost a second apart: "confirmar" can stand alone for that long with "presença no
    /// evento" already said. So over a question no answer is read from words still being written. When the person is
    /// silent, or, over sound, when no word comes after an answer, the recognizer is asked for all it heard, and only that
    /// text answers.
    private func wantsTheFinal(after chunk: AudioChunk, in opening: UInt64) -> Bool {
        guard generation == opening, question != nil, activity != .scroll else { return false }
        let now = clock.now()
        if let ended = voiceEndedAt {
            // A noise: no words came of it.
            if now - ended > Self.recognitionDelay { listenForTheEnd() }
        } else if case .endpointReached? = voice.ingest(chunk) {
            voiceEndedAt = now
        }
        let isSilent = voiceEndedAt != nil && !words.isEmpty
        guard isSilent || answerSettled else { return false }
        isCutting = !isSilent
        listenForTheEnd()
        return true
    }

    private func listenForTheEnd() {
        voice.reset()
        voiceEndedAt = nil
        answerSettled = false
    }

    /// Whether the words are the end of the sentence that was cut, and not one of their own.
    private var goesOnAfterACut: Bool {
        guard let cutAt, let first = arrivals.first, pauses.isEmpty else { return false }
        return first - cutAt < Self.speechPause + Self.recognitionDelay
    }

    /// The text closes sooner than a sentence ends: "a gente precisa", a breath, "confirmar".
    private var goesOnAfterABreath: Bool {
        guard let sentenceEnd, let first = times?.first, pauses.isEmpty else { return false }
        return first < sentenceEnd || .nanoseconds(Int64(clamping: first - sentenceEnd)) < Self.speechPause
    }

    /// The next text starts from nothing.
    private func textEnded() {
        sentenceEnd = isSentence ? times?.last : nil
        words = []
        arrivals = []
        times = nil
        pauses = []
        lastWordAt = nil
        lastAnswer = nil
        cutAt = isCutting ? clock.now() : nil
        isCutting = false
    }

    private func spoken(_ answer: ContinuousCommandSpotter.HeardAnswer) -> (SpokenAnswer, AnswerID)? {
        guard arrivals.indices.contains(answer.first) else { return nil }
        let since = arrivals[answer.first]
        var began = since - Self.recognitionDelay
        if let times, let now = hostTime?(), now >= times[answer.first] {
            began = clock.now() - .nanoseconds(Int64(clamping: now - times[answer.first])) - Self.wordStartError
        }
        return (SpokenAnswer(words: answer.words, isByName: answer.isByName, began: began, wordTimes: times.map { Array($0[answer.first...]) }),
                AnswerID(words: WakeText.tokens(in: answer.words).map(\.normalized).joined(separator: " "), since: since))
    }

    private func heard(_ reading: ContinuousCommandSpotter.Reading, in opening: UInt64) {
        weighedForTesting += 1
        guard generation == opening else { return }
        switch reading {
        case let .command(command):
            stopWaiting()
            // The recognizer rewrites the same words many times: a direction already given is not given again.
            if case .direction = command, command == lastCommand { return }
            give(command)
        case let .answer(answer, isOver):
            if !answer.isByName, goesOnAfterACut || goesOnAfterABreath && !ConfirmationMatcher.isRefusal(answer.words) { return stopWaiting() }
            guard let (said, id) = spoken(answer), id != lastAnswer else { return stopWaiting() }
            guard isOver else { return waitForNextWord(orElse: .answer(said), id: id, in: opening) }
            stopWaiting()
            lastAnswer = id
            isCutting = false
            give(.answer(said))
        case .unfinished: waitForNextWord(orElse: .stop, in: opening)
        case .nothing: stopWaiting()
        }
    }

    private func give(_ command: ContinuousVoiceCommand) {
        lastCommand = command
        onCommand?()
        switch command {
        case .stop: diagnostics?("stop listening heard stop")
        case let .direction(up): diagnostics?("stop listening heard direction=\(up ? "up" : "down")")
        case let .answer(answer): diagnostics?("stop listening heard answer named=\(answer.isByName) timed=\(answer.wordTimes != nil)")
        }
        continuation?.yield(command)
    }

    /// The time runs from the first "role para": the recognizer rewriting the same words does not put it off.
    private func waitForNextWord(orElse command: ContinuousVoiceCommand, id: AnswerID? = nil, in opening: UInt64) {
        if unfinishedAnswer != id { stopWaiting() }
        unfinishedCommand = command
        unfinishedAnswer = id
        guard unfinishedTask == nil else { return }
        let deadline = clock.now().advanced(by: Self.unfinishedStopDelay)
        unfinishedTask = Task { [weak self, clock] in
            guard (try? await clock.sleep(deadline)) != nil, !Task.isCancelled else { return }
            await self?.nothingFollowed(in: opening)
        }
    }

    private func nothingFollowed(in opening: UInt64) {
        // Cancelled on its way here: the next word came.
        guard generation == opening, !Task.isCancelled else { return }
        if unfinishedAnswer != nil, question != nil {
            stopWaiting()
            answerSettled = true
            return
        }
        if let unfinishedAnswer { lastAnswer = unfinishedAnswer }
        let command = unfinishedCommand
        stopWaiting()
        give(command)
    }

    private func stopWaiting() {
        unfinishedTask?.cancel()
        unfinishedTask = nil
        unfinishedAnswer = nil
    }

    private func finish() {
        continuation?.finish()
        continuation = nil
    }
}
