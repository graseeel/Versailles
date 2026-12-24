import Foundation
import VersaillesCore

/// Says how much the sound of a sentence's first moment is that of the name, whatever a recognizer writes for it. The Mac side
/// implements it (`SoundOfTheName`).
public protocol NameSoundScoring: Sendable {
    /// Gets ready, when the listening turns on. False when it cannot: everything goes by the words then, as without it.
    func load() -> Bool
    /// Lets the memory go, when the listening turns off.
    func unload()
    /// 0...1 for ``NameWindow/length`` samples, with speech starting ``NameWindow/lead`` into them; nil when it cannot tell.
    func score(_ window: [Float]) -> Float?
}

/// A call whose name was heard in the sound and written as something else: "Nessa abre o Safari", "For sales, mute".
///
/// - **The sound only says that the name was said.** What follows it decides whether that is a call: something done at once, a
///   clear order or a question. "Versailles fica na França" sounds just as much like the name, and asks nothing.
/// - **It gives no authority.** Such a call is worth what words of the open window are, said by anyone near the microphone
///   (`RequestSpeaker.anyone`), and not what a call by name is.
public enum NameInTheSound {
    // MARK: Limits

    /// From here on the sound has the name, and what the grammar does at once is done.
    static let limit: Float = 0.6
    /// For what goes to the model, a clear order or a question, and for a stop.
    static let limitForTheModel: Float = 0.903
    /// For nothing but the name, which no request confirms.
    static let limitForTheNameAlone: Float = 0.93
    /// The only name the model knows.
    static let name = "versailles"
    /// The name alone is written as one word or two.
    static let mostWordsOfTheName = 2

    /// The score that counts as the name with these settings; nil when the sound is not to be asked: "Exata" goes by what is
    /// written, and no other name is known.
    public static func limit(for settings: WakeSettings) -> Float? {
        guard settings.sensitivity != .strict,
              settings.phrases.contains(where: { WakeText.tokens(in: $0).last?.normalized == name }) else { return nil }
        return limit
    }

    /// Whether `text` may be the name and nothing else.
    public static func mayBeTheNameAlone(_ text: String) -> Bool {
        let words = WakeText.tokens(in: text).map(\.normalized)
        return (1...mostWordsOfTheName).contains(words.count) && !GivenNames.areCalled(in: words)
    }

    /// Whether the first words of `text` call somebody else, however much they sound like the name: "Rafael, abre…", "Ei Siri".
    public static func isForSomebodyElse(_ text: String) -> Bool {
        let words = WakeText.tokens(in: text).map(\.normalized)
        return UnwrittenName.opening.contains { $0 <= words.count && GivenNames.areCalled(in: words.prefix($0)) }
    }

    /// Whether both say the same words.
    public static func saysTheSame(_ one: String, _ other: String) -> Bool {
        WakeText.tokens(in: one).map(\.normalized) == WakeText.tokens(in: other).map(\.normalized)
    }

    // MARK: The request

    /// What is asked in `text`, whose first one to three words are the name written as something else; nil when nothing is.
    /// The only place that says where the name ends, and how sure of the name each request needs the sound to be.
    ///
    /// 1. The first word came late: the name was not written, and the whole text is asked. When that word may be the end of the
    ///    name ("sai, que horas são"), what follows it goes before a whole text that only the model would do ("sai da conta").
    /// 2. Of the three cuts, the first that is done at once.
    /// 3. If none is, the first that is a clear order or a question, which recognizers seldom end with its mark, and that
    ///    leaves out as much as the name lasts.
    /// 4. When what was chosen still opens with what may be the end of the name ("Ver sai, que horas são em Tóquio"), and what
    ///    follows that word is asked too, that goes. "Sai da conta" and "vai para a segunda aba" stay whole.
    ///
    /// Nothing is asked when the words left out call somebody else (`GivenNames`), with or without more words after that name
    /// ("mãe do céu, que horas são"), or when they end in who does what follows ("ela fecha a loja"). What a word before it denies
    /// or stops is never asked by itself: "não fecha a loja", "para de tocar a música".
    ///
    /// `score`: how much the sound is that of the name. `wordTimes` and `voiceBegan`: when each word and the voice began, on one
    /// clock; without them every cut may be the end of the name. `isWhole`: false for what was written so far, where a question
    /// may still become something else. `actsAtOnce`: whether the grammar does these words now.
    public static func request(in text: String, score: Float, wordTimes: [UInt64]? = nil, voiceBegan: UInt64? = nil, isWhole: Bool = true,
                               actsAtOnce: (String) -> Bool) -> String? {
        let tokens = WakeText.tokens(in: text), mayGoToTheModel = score >= limitForTheModel
        guard score >= limit, tokens.count <= UnwrittenName.mostWords else { return nil }
        func isAsked(_ rest: String) -> Bool {
            // "Presales me": one word, which asks for nothing unless it is a command.
            if WakeText.tokens(in: rest).count == 1, !CalledByName.isCommandInOneWord(rest) { return false }
            return mayGoToTheModel && (CalledByName.isClearOrder(rest) || isWhole && CalledByName.isClearOrder(rest + "?"))
        }
        // What stops, after a name nobody wrote, is only "para", "pare" or "stop" by itself (or "pausa", for what is playing), and
        // the name has to be surer: ordinary sentences also end as a stop does, "they're safe enough", "traduz isso para inglês".
        func mayFollow(_ rest: String) -> Bool {
            let said = TextNormalizer.normalize(rest)
            // "O Safari travou de novo", "my phone died again": how a sentence ends, and as an order it repeats the last one.
            if repeats.contains(WakeText.tokens(in: rest).map(\.normalized).joined(separator: " ")) { return false }
            return !StopPhrases.isStop(normalized: said, config: .default) && !StopPhrases.isRequestAtRest(normalized: said, config: .default)
                || mayGoToTheModel && StopPhrases.isBarePause(normalized: said, config: .default)
        }
        // The time, the date and a sum are told by this Mac, with no model.
        func isDoneNow(_ request: String) -> Bool { actsAtOnce(request) || isWhole && isAnsweredHere(request) }
        // "First, I não desce a página", "For sales, stop scroll down": the grammar does the last words of some sentences whatever
        // comes before them, and sees a denial or a stop only where the order begins. After "digita" they are what is written, and
        // "rola sem parar" denies no order.
        let denied = tokens.indices.dropFirst().filter { isDenied(tokens, at: $0, in: text) }
        func isOrderNow(_ words: Substring) -> Bool {
            isDoneNow(String(words)) && !StopPhrases.isStop(normalized: TextNormalizer.normalize(String(words)), config: .default)
        }
        func turnsAround(from first: Int) -> Bool {
            denied.contains { index in
                guard index > first else { return false }
                let start = tokens[first].range.lowerBound, said = tokens[index].range.lowerBound
                return isOrderNow(text[said...]) && isOrderNow(text[start...]) && !isOrderNow(text[start..<said])
            }
        }
        if let first = wordTimes?.first, let voiceBegan, first >= voiceBegan + withoutTheName, !turnsAround(from: 0) {
            if isDoneNow(text) { return text }
            let mayBeTheEnd = tokens.first.map { ends.contains($0.normalized) } == true
            if mayBeTheEnd, tokens.count > 1 {
                let rest = String(text[tokens[1].range.lowerBound...])
                if mayFollow(rest), !turnsAround(from: 1), !isOfTheOrder(tokens[...], in: text),
                   isDoneNow(rest) || isAsked(rest) || mayGoToTheModel && goesSomewhere(tokens.dropFirst(), in: text) { return rest }
            }
            // Of a text still being written, nobody knows yet what follows.
            if isAsked(text), isWhole || !mayBeTheEnd { return text }
        }
        let starts = cuts(tokens), rests = starts.map { String(text[$0...]) }
        func mayStart(_ at: Int) -> Bool { time(of: starts[at], in: text, wordTimes, since: voiceBegan).map(lengths.contains) ?? true }
        func isCut(_ at: Int) -> Bool { mayFollow(rests[at]) && !saysWhoDoesIt(tokens[at]) && !turnsAround(from: at + 1) }
        guard var cut = rests.indices.first(where: { isDoneNow(rests[$0]) && isCut($0) })
                ?? rests.indices.first(where: { isAsked(rests[$0]) && isCut($0) && mayStart($0) }) else { return nil }
        // The end of the name goes too. What is done at once is not left for what only the model would do.
        while rests.indices.contains(cut + 1), ends.contains(tokens[cut + 1].normalized), isCut(cut + 1), mayStart(cut + 1),
              !isOfTheOrder(tokens[(cut + 1)...], in: text),
              isDoneNow(rests[cut + 1])
                || !isDoneNow(rests[cut]) && (isAsked(rests[cut + 1]) || goesSomewhere(tokens.dropFirst(cut + 2), in: text)) {
            cut += 1
        }
        // "Vê sai, vai para o meio": the verb is not the end of the name.
        let request = goesSomewhere(tokens[cut...], in: text) ? String(text[tokens[cut].range.lowerBound...]) : rests[cut]
        let leftOut = tokens.prefix { $0.range.lowerBound < starts[cut] }.map(\.normalized)
        let isForSomebodyElse = leftOut.indices.contains { GivenNames.areCalled(in: leftOut[...$0]) }
        return isForSomebodyElse ? nil : request
    }

    /// Whether the last word left out is who does what follows, and nobody is asked for it.
    private static func saysWhoDoesIt(_ word: WakeToken) -> Bool { subjects.contains(word.normalized) }

    /// Whether the first of `tokens`, which may be the end of the name, is the verb of what follows it: "sai da tela cheia", which
    /// without it asks for the opposite, "sign in with Google", "vai para o meio".
    private static func isOfTheOrder(_ tokens: ArraySlice<WakeToken>, in text: String) -> Bool {
        tokens.dropFirst().first.map { completions.contains($0.normalized) } == true || goesSomewhere(tokens, in: text)
    }

    /// Whether `tokens`, to the end of `text`, are an order to go somewhere: "vai para o meio", where "para" by itself would stop
    /// something. Not "vai, para a música", with a mark between them, nor "vai para", the end of the name and a stop.
    private static func goesSomewhere(_ tokens: ArraySlice<WakeToken>, in text: String) -> Bool {
        let words = Array(tokens.prefix(3))
        return words.count == 3 && words[0].normalized == "vai" && words[1].normalized == "para"
            && text[words[0].range.upperBound..<words[1].range.lowerBound].allSatisfy(\.isWhitespace)
    }

    /// Not "I": recognizers write the end of the name like that.
    private static let subjects: Set<String> = [
        "ele", "ela", "eles", "elas", "gente", "voce", "voces", "he", "she", "we", "you", "they",
    ]
    private static let repeats: Set<String> = ["de novo", "outra vez", "mais uma vez", "again", "once again", "once more"]

    /// What completes a verb before it, and opens no order.
    private static let completions: Set<String> = [
        "da", "do", "das", "dos", "de", "desse", "dessa", "deste", "desta", "na", "no", "nas", "nos", "em", "com", "pra", "pro",
        "in", "out", "up", "off", "of", "on", "to", "from", "with",
    ]

    /// A first word this long after the voice, in nanoseconds: what was said before it was not written.
    private static let withoutTheName: UInt64 = 350_000_000
    /// How recognizers write the end of the name, when its start is lost.
    private static let ends: Set<String> = [
        "sai", "sae", "sais", "sair", "sal", "si", "say", "sigh", "sight", "sign", "site", "side", "sides", "sale", "sales", "sails", "seles", "salhes",
        "silles", "cells", "lhes", "les", "ais", "ai", "vai", "i", "eye",
    ]
    /// How long the name takes to say, in seconds.
    private static let lengths = 0.4...1.3

    /// A sum, or the time or the date where the person is. Of another place only a slower look tells whether this Mac knows it.
    private static func isAnsweredHere(_ request: String) -> Bool {
        if let question = ClockQuestion.read(request) { return question.place == nil }
        return ["pt-BR", "en-US"].contains { SpokenArithmetic.answer(request, locale: $0) != nil }
    }

    /// Where `text` goes on without its first word, its first two and its first three.
    private static func cuts(_ tokens: [WakeToken]) -> [String.Index] {
        var starts: [String.Index] = []
        for count in UnwrittenName.opening where count < tokens.count {
            // "Nessa não fecha o Safari" does not ask to close it, and neither does "Não fecha o Safari", with the name left out.
            if denials.contains(tokens[count - 1].normalized) || isStopped(tokens[count...], after: tokens[..<count]) { break }
            starts.append(tokens[count].range.lowerBound)
        }
        return starts
    }

    /// Whether the words before `index` deny or stop what follows them. "Não, desce a página" answers, and then asks.
    private static func isDenied(_ tokens: [WakeToken], at index: Int, in text: String) -> Bool {
        let before = tokens[index - 1]
        return denials.contains(before.normalized) && text[before.range.upperBound..<tokens[index].range.lowerBound].allSatisfy(\.isWhitespace)
            || isStopped(tokens[index...], after: tokens[..<index])
    }

    /// Whether a word of `before` stops what `rest` says, which by itself asks for the opposite: "para de tocar a música".
    ///
    /// After "stop" and "cancela" it is whatever comes. In Portuguese "de" ties the two, and a verb after it is never an order by
    /// itself: "chega de tocar", "lembra de ligar". Recognizers also write "para já de tocar" as "para Jade tocar". With neither,
    /// "para a música" is whole, and "para, abre o Safari" goes on to something else.
    private static func isStopped(_ rest: ArraySlice<WakeToken>, after before: ArraySlice<WakeToken>) -> Bool {
        let said = Set(before.map { StopPhrases.recognizerSpellings[$0.normalized] ?? $0.normalized }), next = rest.prefix(2).map(\.normalized)
        func isVerb(_ word: String?) -> Bool { ["ar", "er", "ir"].contains { word?.hasSuffix($0) == true } }
        if !said.isDisjoint(with: stops) { return true }
        guard next.first == "de" else { return isVerb(next.first) && !said.isDisjoint(with: ["para", "pare", "parar"]) }
        // "Deixa de uma nova aba" is the name, and "abre" written wrong.
        return isVerb(next.last) || !said.isDisjoint(with: stopsWithDe) && !["um", "uma"].contains(next.last)
    }

    private static let stops: Set<String> = ["stop", "cancel", "cancela", "cancele", "cancelar"]
    private static let stopsWithDe: Set<String> = [
        "para", "pare", "parar", "parou", "chega", "deixa", "deixe", "deixar", "desiste", "desista", "nada",
    ]

    /// How long after the voice the word at `start` began; nil when the times are not of these words.
    private static func time(of start: String.Index, in text: String, _ wordTimes: [UInt64]?, since voiceBegan: UInt64?) -> Double? {
        // The last time is when the last word ended.
        guard let wordTimes, let voiceBegan, wordTimes.count == text.split(whereSeparator: \.isWhitespace).count + 1 else { return nil }
        let before = text[..<start], words = before.split(whereSeparator: \.isWhitespace).count
        // "Ver-sales": inside one word, which has one time.
        let word = before.last?.isWhitespace == false ? words - 1 : words
        return (Double(wordTimes[word]) - Double(voiceBegan)) / 1e9
    }

    private static let denials: Set<String> = [
        "nao", "nunca", "nem", "sem", "not", "never", "without", "dont", "don't", "didn't", "doesn't", "can't", "won't",
    ]
}

/// The 1.5 s of a sentence that the model hears, from three starts, taken from the sound as it arrives. In memory, and only until they are heard.
struct NameWindow {
    static let rate = 16_000.0
    static let length = 24_000
    /// How far into them the speech starts.
    static let lead = 2_400
    /// Speech is looked for from this long before the gate heard it: the first consonant is soft.
    private static let before = 4_000
    /// With less than this of speech there is nothing to hear.
    private static let least = 6_400
    private static let hop = 160
    /// 50 ms to each side.
    private static let shifts = [-800, 0, 800]

    enum Reading: Equatable {
        /// More of the sentence has to come.
        case waits
        /// From a little before the start that was found, from it and from a little after: it may be off. The best score counts.
        case windows([[Float]])
        /// It cannot be heard.
        case none
    }

    private var samples: [Float] = []
    /// How loud each 10 ms of them is.
    private var levels: [Float] = []
    /// Where the gate heard the voice begin.
    private let voiceAt: Int
    private var cannotBeRead = false

    /// `sound`: heard before the recognizer started. `voiceAgo`: how long before its end the voice began.
    init(_ sound: [AudioChunk], voiceAgo: Duration) {
        let heard = sound.reduce(0) { $0 + WakePreRollBuffer.seconds(of: $1) }
        voiceAt = max(0, Int((heard - voiceAgo / .seconds(1)) * Self.rate))
        sound.forEach { append($0) }
    }

    mutating func append(_ chunk: AudioChunk) {
        guard !cannotBeRead else { return }
        guard chunk.format.sampleRate == Self.rate, chunk.format.channelCount == 1 else {
            cannotBeRead = true
            samples = []
            return
        }
        samples += ChunkRMSLevel.samples(of: chunk).map { Float($0) }
        while (levels.count + 1) * Self.hop <= samples.count {
            let piece = samples[levels.count * Self.hop..<(levels.count + 1) * Self.hop]
            levels.append((piece.reduce(0) { $0 + $1 * $1 } / Float(Self.hop) + 1e-12).squareRoot())
        }
    }

    /// `isOver`: nothing more comes, and what is missing is silence.
    func reading(isOver: Bool) -> Reading {
        guard !cannotBeRead else { return .none }
        let needed = Self.length - Self.lead + (Self.shifts.max() ?? 0)
        guard isOver || samples.count >= voiceAt + needed else { return .waits }
        let start = startOfSpeech() ?? voiceAt
        guard isOver || samples.count >= start + needed else { return .waits }
        guard samples.count >= start + Self.least else { return .none }
        return .windows(Self.shifts.map { shift in
            let from = start + shift - Self.lead
            return (from..<from + Self.length).map { samples.indices.contains($0) ? samples[$0] : 0 }
        })
    }

    /// The first 10 ms of speech, found as in the training: louder than the room for most of 150 ms. Nil when the sound around
    /// is as loud before it, and only the gate knows.
    private func startOfSpeech() -> Int? {
        guard levels.count >= 10 else { return nil }
        let sorted = levels.sorted()
        func part(_ share: Float) -> Float {
            let at = share * Float(sorted.count - 1), low = Int(at)
            return sorted[low] + (at - Float(low)) * (sorted[min(low + 1, sorted.count - 1)] - sorted[low])
        }
        let floor = part(0.10), peak = part(0.97)
        let bar = floor < peak * 0.2 ? max(floor * 2.5, peak * 0.06) : (floor * peak).squareRoot()
        let isLoud = levels.map { $0 > bar }
        let isOn = isLoud.indices.map { at in
            isLoud[max(0, at - 2)...min(isLoud.count - 1, at + 2)].count { $0 } >= 3
        }
        let from = max(0, voiceAt - Self.before) / Self.hop
        guard from < isOn.count, !isOn[from] else { return nil }
        return isOn.indices[from...].first { at in
            let next = isOn[at..<min(at + 15, isOn.count)]
            return isOn[at] && Double(next.count { $0 }) > 0.6 * Double(next.count)
        }.map { max(0, $0 - 1) * Self.hop }
    }
}
