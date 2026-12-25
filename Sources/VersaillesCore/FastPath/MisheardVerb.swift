import Foundation

/// A command whose verb the recognizer wrote as another word that sounds like it: the sentence is no command, and would
/// be one with a verb of the grammar in the place of the first word. The rest has to be exactly what that verb takes
/// ("a página para baixo", "dez segundos"), which the grammar itself decides.
///
/// What is compared is the sound, against the grammar's own closed list of verbs: there is no list of mistakes here.
/// Only verbs that scroll or move inside the media are ever put back, and only when the result does nothing else, so a
/// wrong guess costs a scroll. The volume stays out: up and down take the same words after them, and a guess could do the
/// opposite of what was asked. A verb with a consequence (send, delete, close, quit, pay, buy) is
/// neither guessed nor replaced.
enum MisheardVerb {
    /// `decision`, or what the sentence is with its verb put back. `read` is the grammar.
    static func repaired(
        _ decision: FastPathDecision, of transcript: Transcript, words: @autoclosure () -> [String],
        read: (Transcript) -> FastPathDecision
    ) -> FastPathDecision {
        guard decision.route != .local, decision.actions.isEmpty, decision.remainder == nil,
              decision.reason == .noMatch || decision.reason == .notAddressed,
              transcript.origin != .typed, !transcript.text.contains("?") else { return decision }
        // A loudspeaker may have said it: only what is said clearly counts.
        guard transcript.origin.isDeliberate || !transcript.mayBeTheLoudspeaker
        else { return decision }
        let words = words()
        guard (3...8).contains(words.count), let heard = words.first, mayBeMisheard(heard) else { return decision }
        let rest = words.dropFirst()
        // "Faltam dez segundos", "uns dez segundos": a sentence about a time, not an order that lost its verb.
        if rest.contains(where: timeUnits.contains), goBeforeATime.contains(heard) { return decision }
        // People in the room also say "olha pra baixo": without a call, the screen has to be named, and the verb be closer.
        let called = transcript.isDeliberate
        guard called || rest.contains(where: OpenMicrophoneFilter.screenThings.contains) else { return decision }

        let limit = called ? 0.34 : 0.25
        let sound = Sound.key(heard)
        var found: [(distance: Double, decision: FastPathDecision)] = []
        for (verb, key) in verbs {
            let distance = Sound.distance(sound, key)
            guard distance <= limit, let asked = transcript.replacingFirst(heard, with: verb) else { continue }
            let reading = read(asked)
            guard isHarmlessWhole(reading) else { continue }
            // Many verbs go before a length of time ("corta dez segundos"): there the word has to open like the verb, or
            // to have lost its opening.
            guard reading.intent == nil || Sound.opensAlike(sound, key) else { continue }
            found.append((distance, reading))
        }
        guard let best = found.min(by: { $0.distance < $1.distance }) else { return decision }
        // Two verbs as close that ask for different things: nobody can tell which was said.
        let isTied = found.contains { other in
            other.distance - best.distance < 0.08
                && (other.decision.actions != best.decision.actions || other.decision.intent != best.decision.intent)
        }
        return isTied ? decision : best.decision
    }

    /// The one verb that goes before a time of the media and sounds like the first of `words`: "sip 10 seconds". Nothing else is
    /// in the sentence.
    static func jump(_ words: [String]) -> String? {
        guard words.count == 3, let heard = words.first, Int(words[1]) != nil, ["segundos", "seconds"].contains(words[2]),
              !goBeforeATime.contains(heard), mayBeMisheard(heard) else { return nil }
        let sound = Sound.key(heard)
        let near = verbs.compactMap { verb, key -> (distance: Double, verb: String, seconds: ScreenIntent)? in
            let distance = Sound.distance(sound, key)
            guard distance <= 0.34, Sound.opensAlike(sound, key), let intent = MediaCommands.intent(words: [verb] + words.dropFirst()),
                  case .skip = intent else { return nil }
            return (distance, verb, intent)
        }
        guard let best = near.min(by: { $0.distance < $1.distance }),
              !near.contains(where: { $0.distance - best.distance < 0.08 && $0.seconds != best.seconds }) else { return nil }
        return best.verb
    }

    /// The verbs of the grammar that only move what is on screen, by their sound.
    static let verbs: [(verb: String, key: [Character])] = CommandGrammar.scrollEitherWayVerbs
        .union(CommandGrammar.scrollDownVerbs).union(CommandGrammar.scrollUpVerbs)
        .union(MediaCommands.forwardVerbs).union(MediaCommands.backwardVerbs)
        // Not verbs by themselves ("fast forward"), and a spelling the grammar keeps for its own mistakes.
        .subtracting(["fast", "back", "forward", "scrowl"])
        .sorted().map { ($0, Sound.key($0)) }

    /// A word that is a clear order of its own stays what it is ("corta dez segundos"); one that only calls for attention
    /// ("olhe") may be a verb heard wrong. The past tells, it does not ask ("rolou para baixo").
    private static func mayBeMisheard(_ word: String) -> Bool {
        !verbs.contains { $0.verb == word } && !withConsequence.contains(word)
            && !CalledByName.opensWithAnOrder(word + " isso") && !CalledByName.tellsAboutTheName(word)
    }

    private static func isHarmlessWhole(_ decision: FastPathDecision) -> Bool {
        guard decision.route == .local, !decision.stop, decision.clarification == nil, decision.remainder == nil else { return false }
        switch decision.intent {
        case .skip, .seek, .seekTo: return decision.actions.isEmpty
        case nil:
            guard decision.actions.count == 1, case .scroll = decision.actions[0] else { return false }
            return true
        default: return false
        }
    }

    private static let withConsequence: Set<String> = [
        "envia", "envie", "enviar", "manda", "mande", "mandar", "apaga", "apague", "apagar", "exclui", "exclua", "excluir", "deleta", "delete",
        "deletar", "remove", "remova", "remover", "fecha", "feche", "fechar", "sai", "saia", "sair", "paga", "pague", "pagar", "compra",
        "compre", "comprar", "send", "erase", "close", "quit", "exit", "leave", "pay", "buy", "purchase",
    ]
    private static let timeUnits: Set<String> = [
        "segundo", "segundos", "minuto", "minutos", "hora", "horas", "second", "seconds", "minute", "minutes", "hour", "hours",
    ]
    /// Words that go before a length of time in a sentence that asks for no jump: how much, when, and the verbs of lasting.
    private static let goBeforeATime: Set<String> = [
        "uns", "umas", "mais", "menos", "so", "em", "por", "ha", "faz", "fazem", "sao", "foram", "cada", "os", "as", "esses", "nos", "dos",
        "ate", "apos", "quase", "tipo", "dura", "duram", "durou", "falta", "faltam", "faltou", "demora", "demorou", "leva", "levou",
        "gasta", "passou", "passaram", "espera", "espere", "aguarda", "aguarde", "fica", "ficou", "about", "in", "for", "every", "last",
        "lasts", "takes", "took", "just", "only", "those", "these", "wait", "keep", "left", "than", "over", "under", "like",
    ]
}

private extension Transcript {
    /// The same words with the first `word` written as `other`; nil when it is not there as one word.
    func replacingFirst(_ word: String, with other: String) -> Transcript? {
        guard let heard = LiveSpeechTokens(text).tokens.first(where: { $0.word == word }) else { return nil }
        var result = self
        result.text = text.replacingCharacters(in: heard.range, with: other)
        return result
    }
}

/// How far two words are by ear, in Portuguese and English, roughly.
enum Sound {
    /// Letters written together that make one sound, in the order they are read.
    private static let writtenTogether: [(written: String, sound: String, first: UInt8, second: UInt8)] = [
        ("lh", "L"), ("nh", "N"), ("ch", "X"), ("sh", "X"), ("ph", "f"), ("ck", "k"), ("qu", "k"), ("gu", "g"),
        ("ce", "se"), ("ci", "si"), ("oo", "u"), ("ee", "i"), ("ea", "i"), ("ow", "ou"),
    ].map { written, sound in
        let letters = Array(written.utf8)
        return (written, sound, letters[0], letters[1])
    }

    /// The sounds of a normalized word, one character each: "olhe" is o-L-i, "role" is r-o-l-i.
    static func key(_ word: String) -> [Character] {
        var text = word
        // Most words have none of the pairs, and looking for one is what takes the time: a list of videos on screen asks for
        // the sounds of a thousand words. Only plain letters are looked at here; the rest is left to Foundation, as it was.
        let isPlain = word.utf8.allSatisfy { $0 < 0x80 }
        for pair in writtenTogether where !isPlain || text.utf8.has(pair.first, before: pair.second) {
            text = text.replacingOccurrences(of: pair.written, with: pair.sound)
        }
        var key: [Character] = []
        for letter in text {
            let sound: Character? = switch letter {
            case "h": nil
            case "c", "q": "k"
            case "z": "s"
            case "x": "X"
            case "y": "i"
            case "w": "u"
            default: letter
            }
            if let sound, key.last != sound { key.append(sound) }
        }
        // The last vowel is weak: "role" ends in "i", "pulo" in "u".
        if key.count > 2, key.last == "e" { key[key.count - 1] = "i" }
        if key.count > 2, key.last == "o" { key[key.count - 1] = "u" }
        return key
    }

    /// The sounds of a whole sentence. One that ends a word and opens the next is said once: "fecha aba" is "fechaba".
    static func key(of words: [String]) -> [Character] {
        words.reduce(into: []) { key, word in for sound in Self.key(word) where key.last != sound { key.append(sound) } }
    }

    private static let vowels: Set<Character> = ["a", "e", "i", "o", "u"]
    private static let families: [(sounds: Set<Character>, cost: Double)] = [
        (["l", "L", "r"], 0.3), (["m", "n", "N"], 0.3), (["p", "b"], 0.3), (["t", "d"], 0.3), (["k", "g"], 0.3), (["f", "v"], 0.3),
        (["s", "X", "j"], 0.3), (["e", "i"], 0.3), (["o", "u"], 0.3), (["l", "L", "r", "m", "n", "N"], 0.6), (["p", "b", "m", "f", "v"], 0.7),
        (["a", "e", "i", "o", "u"], 0.7),
    ]

    /// The families each plain letter is in, one bit for each, in their order.
    private static let familiesByLetter: [UInt16] = (0..<128).map { code in
        let letter = Character(UnicodeScalar(UInt8(code)))
        return families.indices.reduce(0) { families[$1].sounds.contains(letter) ? $0 | 1 << $1 : $0 }
    }

    /// Asked for each pair of sounds of each two words compared: a set of letters is too slow to ask that often.
    private static func substitution(_ one: Character, _ other: Character) -> Double {
        guard one != other else { return 0 }
        guard let one = one.asciiValue, let other = other.asciiValue else { return 1 }
        let both = familiesByLetter[Int(one)] & familiesByLetter[Int(other)]
        return both == 0 ? 1 : families[both.trailingZeroBitCount].cost
    }

    /// The same kind of sound first, or the verb without its first sound ("uma" for "pula", "kip" for "skip").
    static func opensAlike(_ heard: [Character], _ verb: [Character]) -> Bool {
        guard let first = heard.first, let opening = verb.first else { return false }
        return vowels.contains(first) || substitution(first, opening) < 1 || (verb.count > 1 && substitution(first, verb[1]) < 1)
    }

    /// 0 (the same) to 1. The sound that opens the word is the one a microphone loses, so it weighs half.
    static func distance(_ heard: [Character], _ verb: [Character]) -> Double {
        guard !heard.isEmpty, !verb.isEmpty else { return 1 }
        func gap(_ sound: Character) -> Double { vowels.contains(sound) ? 0.6 : 1 }
        let gaps = verb.map(gap)
        var row = [0.0]
        for index in verb.indices { row.append(row[index] + (index == 0 ? 0.5 : gaps[index])) }
        for one in heard {
            let lost = gap(one)
            var next = [row[0] + lost]
            next.reserveCapacity(row.count)
            for (index, other) in verb.enumerated() {
                next.append(min(row[index] + substitution(one, other), row[index + 1] + lost, next[index] + gaps[index]))
            }
            row = next
        }
        return row[verb.count] / Double(max(heard.count, verb.count))
    }
}

private extension String.UTF8View {
    func has(_ first: UInt8, before second: UInt8) -> Bool {
        var last: UInt8?
        for byte in self {
            if last == first, byte == second { return true }
            last = byte
        }
        return false
    }
}

/// The same words written by two recognizers, as far as they sound.
public enum WordSounds {
    /// 0 (the same sounds) to 1: "Abri as notas" is at 0 from "abre as notas", and "Tiro som" at 0.11 from "tira o som".
    public static func distance(_ one: String, _ other: String) -> Double {
        Sound.distance(Sound.key(of: LiveSpeechTokens(one).words), Sound.key(of: LiveSpeechTokens(other).words))
    }
}
