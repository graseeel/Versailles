import Foundation

/// "Não" before a verb asks for the opposite: "não rola pra baixo", "não fecha a aba". A "não" with a pause after it answers
/// or corrects, and what follows is an order: "não, rola pra cima".
///
/// The only place that knows the words that deny and the ones that stop. The grammar asks it about an order it read, and
/// `NameInTheSound` about the words it leaves out with the name.
public enum DeniedOrder {
    /// How `text` denies an order at its start; nil when it does not.
    enum Reading { case alone, withMoreAfter }

    static func reading(_ text: String) -> Reading? {
        let tokens = LiveSpeechTokens(text).tokens
        var index = 0
        while index < tokens.count {
            if opens(tokens, at: index) {
                let end = tokens[index...].firstIndex(where: \.punctuationAfter) ?? tokens.count - 1
                return end < tokens.count - 1 ? .withMoreAfter : .alone
            }
            guard leadIns.contains(tokens[index].word) || length(tokens, at: index) == 1 && tokens[index].punctuationAfter else { return nil }
            index += 1
        }
        return nil
    }

    /// Whether word `index` denies the verb right after it.
    static func opens(_ tokens: [LiveSpeechToken], at index: Int) -> Bool {
        let length = length(tokens, at: index)
        guard length > 0, !tokens[index..<index + length].contains(where: \.punctuationAfter) else { return false }
        var next = index + length
        while next < tokens.count, between.contains(tokens[next].word) { next += 1 }
        return next < tokens.count && verbs.contains(tokens[next].word)
    }

    /// How many words the denial takes at `index`; 0 when there is none. "Don't" is read as two.
    private static func length(_ tokens: [LiveSpeechToken], at index: Int) -> Int {
        // "Sem parar, rola a página" only says how.
        if denials.contains(tokens[index].word), !["sem", "without"].contains(tokens[index].word) { return 1 }
        guard index + 1 < tokens.count else { return 0 }
        return ["don t", "do not"].contains(tokens[index].word + " " + tokens[index + 1].word) ? 2 : 0
    }

    private static let leadIns: Set<String> = [
        "por", "favor", "please", "voce", "you", "agora", "now", "ok", "okay", "entao", "ai", "e", "and", "mas", "but", "olha", "para", "mim",
        // "Chega, não rola pra baixo", "pode cancelar, não desce a página".
        "chega", "ja", "enough", "pode", "can", "cancelar", "cancel",
    ]
    private static let between: Set<String> = ["me", "se", "nos", "o", "a", "mais", "ever"]
    /// Every order, in the forms said after a denial, and what asks for one: "não quero que role", "não precisa rolar", "não é
    /// pra rolar".
    private static let verbs: Set<String> = CalledByName.imperatives.union(LiveSpeechSegmenter.actionVerbs)
        .union(LiveSpeechSegmenter.stopVerbs).union(MediaCommands.continuousScrollWords)
        .union(ActionVerbs.forms(["rolar", "descer", "subir", "pausar", "tocar", "pular", "avancar", "voltar", "abrir", "fechar", "trocar", "mudar"]))
        .union(["quero", "queria", "precisa", "precisava", "e", "era", "pode", "deve", "fica", "fique", "vai", "va", "want", "need", "go", "keep"])

    /// "Chega de tela cheia", "ah, já chega de rolar", "enough of that": what is said after it is what the person does not want.
    static func isEnoughOf(_ words: [String]) -> Bool {
        ([0] + LeadWords.cuts(words)).contains { cut in
            let rest = words[cut...].drop { leadIns.contains($0) && !["chega", "enough"].contains($0) }.prefix(2).joined(separator: " ")
            return ["chega de", "enough of", "enough with"].contains(rest)
        }
    }

    // MARK: - Said last

    /// "Rola para baixo não", "faz isso não": in Portuguese the "não" may also come after the order, with no pause before it. After
    /// a pause it takes the order back or asks for a yes, and a question mark asks for one: "rola para baixo, não?".
    ///
    /// The verb, the words without the "não", and the same words with it before the verb; nil when they do not end so.
    static func saidLast(_ text: String) -> (verb: String, order: String, denied: String)? {
        guard endsInNo(text) else { return nil }
        let all = LiveSpeechTokens(text), tokens = all.tokens
        // "Fecha a aba não não" says it twice.
        guard let end = tokens.lastIndex(where: { $0.word != "nao" }), end + 1 < tokens.count, !text[tokens[end + 1].range.upperBound...].contains("?"),
              text[tokens[end].range.upperBound..<tokens[end + 1].range.lowerBound].allSatisfy({ $0 == " " }),
              let verb = tokens.firstIndex(where: { !leadIns.contains($0.word) }), verb <= end, verbs.contains(tokens[verb].word) else { return nil }
        let before = text[..<tokens[verb].range.lowerBound], order = all.text(of: verb..<end + 1)
        return (tokens[verb].word, before + order, before + "não " + order)
    }

    /// Quick, for every sentence heard: whether the last word is "não".
    static func endsInNo(_ text: String) -> Bool {
        let last = text.reversed().drop { !$0.isLetter && !$0.isNumber }.prefix { $0.isLetter || $0.isNumber }
        return last.count == 3 && TextNormalizer.normalize(String(last.reversed())) == "nao"
    }

    static func opensOrCloses(_ verb: String) -> Bool { ActionVerbs.open.contains(verb) || ActionVerbs.close.contains(verb) }

    /// Whether `order` leaves no place for a name or for words that the "não" could be part of: it only points ("faz isso", "apaga
    /// isso aí"), or it is all of an opening or a closing ("abre não"). "Escreve isso não" may say what to write.
    static func namesNothing(_ order: String) -> Bool {
        let words = Array(CalledByName.words(order).drop(while: leadIns.contains))
        guard let verb = words.first, CalledByName.imperatives.contains(verb), !takingWords.contains(verb) else { return false }
        return words.count == 1 ? opensOrCloses(verb) : CalledByName.isOnlyPointedAt(Array(words.dropFirst()))
    }
    private static let takingWords = DirectWriteRequest.writeVerbs.union(FieldTypingRequest.typingVerbs)
        .union(ActionVerbs.forms(["comentar", "responder", "pesquisar", "procurar", "buscar"]))

    // MARK: - Further on

    /// Whether what `text` does is what a word in the same clause denies or stops: "acho que não rola para baixo", "não sei se
    /// rola para baixo", "I told you to stop scroll down". The grammar does some orders whatever comes before them, and that word
    /// turns them around.
    ///
    /// `isDone`: whether the grammar does these words. `doesTheSame`: whether with them it does what it does with the whole. After
    /// "digita" a "não" is only written, and "rola para baixo, não para cima" says it before the "não". A denied verb counts though
    /// the whole does something else: "the sails don't close this tab" is not the name of a tab, and "the don't panic tab" is.
    static func isDeniedFurtherOn(_ text: String, isDone: (String) -> Bool, doesTheSame: (String) -> Bool) -> Bool {
        let all = LiveSpeechTokens(text), tokens = all.tokens
        // Where each one starts, and where what comes before the word that denies it ends.
        var before = Before(), denied: [(order: Int, end: Int)] = []
        for index in tokens.indices.dropFirst() {
            before.add(tokens[index - 1].word)
            if denies(tokens, before: index) || stops.contains(tokens[index - 1].word) {
                denied.append((index, index - 1))
            } else if before.ties(tokens[index...].prefix(2).map(\.word)) {
                // The "de" is in the order itself, and what comes before it is whole: "rola para baixo de novo" asks again.
                denied.append((index, index))
            }
        }
        guard !denied.isEmpty else { return false }
        // The last clause that is the order by itself: "não gostei, desce a página" scrolls.
        let start = tokens.indices.last { ($0 == 0 || tokens[$0 - 1].punctuationAfter) && doesTheSame(all.text(from: $0)) } ?? 0
        return denied.contains { index, end in
            guard index > start else { return false }
            let order = all.text(from: index)
            if doesTheSame(order) { return !doesTheSame(all.text(of: start..<end)) }
            return verbs.contains(tokens[index].word) && isDone(order) && !isDone(all.text(of: start..<index))
        }
    }

    /// Whether `text` denies or stops an order somewhere after its first word, as far as the words tell: "olha, não fecha a aba".
    static func deniesAnOrder(_ text: String) -> Bool {
        let tokens = LiveSpeechTokens(text).tokens
        return tokens.indices.dropFirst().contains { index in
            guard CalledByName.imperatives.contains(tokens[index].word) else { return false }
            let before = tokens[index - 1].word
            return denies(tokens, before: index) || stops.contains(before)
                || before == "de" && index > 1 && stopsWithDe.contains(spelled(tokens[index - 2].word))
        }
    }

    /// Whether the word before `index` denies what is there, with no pause between them. "Don't" is read as two.
    private static func denies(_ tokens: [LiveSpeechToken], before index: Int) -> Bool {
        let before = tokens[index - 1]
        return !before.punctuationAfter && (denials.contains(before.word) || before.word == "t" && index > 1 && tokens[index - 2].word.hasSuffix("n"))
    }

    /// Whether `word`, normalized, denies what follows it.
    public static func isDenial(_ word: String) -> Bool { denials.contains(word) || word.hasSuffix("n't") }

    /// What the words said so far do to the ones that follow: "para de tocar a música" and "stop scroll down" ask for the opposite
    /// of "tocar a música" and "scroll down".
    public struct Before: Sendable {
        private var isStop = false, mayTie = false, isTo = false

        public init() {}

        /// The next word, normalized.
        public mutating func add(_ word: String) {
            let word = DeniedOrder.spelled(word)
            if DeniedOrder.stops.contains(word) { isStop = true }
            if DeniedOrder.stopsWithDe.contains(word) { mayTie = true }
            if ["para", "pare", "parar"].contains(word) { isTo = true }
        }

        /// Whether they stop what `rest` says. After "stop" and "cancela" it is whatever comes. With neither these nor "de", "para
        /// a música" is whole, and "para, abre o Safari" goes on to something else. A word or two that only say when may come before
        /// the "de": "para agora de rolar". Recognizers also write "para já de tocar" as "para Jade tocar".
        public func stop(_ rest: [String]) -> Bool {
            if isStop || isTo && DeniedOrder.isInfinitive(rest.first) || ties(Array(rest.prefix(2))) { return true }
            // "Me lembra de ligar" stops nothing.
            guard mayTie else { return false }
            let end = rest.firstIndex(where: CalledByName.imperatives.contains) ?? rest.count
            return rest.indices.dropFirst().prefix(2).contains { $0 <= end && ties(Array(rest[$0...].prefix(2))) }
        }

        /// In Portuguese "de" ties the two, and a verb after it is never an order by itself: "chega de tocar", "lembra de ligar".
        /// "Deixa de uma nova aba" is the name, and "abre" written wrong.
        func ties(_ next: [String]) -> Bool {
            guard next.first == "de" else { return false }
            return DeniedOrder.isInfinitive(next.last) || mayTie && !["um", "uma"].contains(next.last)
        }
    }

    private static func isInfinitive(_ word: String?) -> Bool { ["ar", "er", "ir"].contains { word?.hasSuffix($0) == true } }
    private static func spelled(_ word: String) -> String { StopPhrases.recognizerSpellings[word] ?? word }

    private static let denials: Set<String> = ["nao", "nunca", "jamais", "nem", "sem", "not", "never", "without", "dont", "cannot"]
    private static let stops: Set<String> = ["stop", "cancel", "cancela", "cancele", "cancelar"]
    private static let stopsWithDe: Set<String> = [
        "para", "pare", "parar", "parou", "chega", "deixa", "deixe", "deixar", "desiste", "desista", "nada",
    ]
}
