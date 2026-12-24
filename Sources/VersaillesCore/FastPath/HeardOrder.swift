import Foundation

/// An order that sounds the same as what the recognizer wrote: "abre o Notas" is heard as "Abriu notas", "fecha o Notas" as
/// "Fecham notas", "desfaz" as "Des faz", "nova aba" as "Nova Ava". Where `SaidRequest` reads how people say a request, this
/// reads what a microphone makes of a short one.
///
/// It only proposes a sentence, and says what has to be true of it: the grammar must read the whole of it as one command, or
/// what is opened must be the whole name of something this Mac opens. A verb with a consequence (send, delete, buy, pay) is
/// never proposed. Only what was said to the assistant, or in a silent room, is read here.
enum HeardOrder {
    struct Reading: Hashable {
        enum Condition: Hashable {
            /// These words are, whole, the name of an installed app or of a known site.
            case names([String])
            /// The same, of an app that is open.
            case namesAnOpenApp([String])
            /// The grammar reads all of it as one command.
            case isACommand
            /// The same, for words that were called for: with the name, or with the shortcut held. A judged sentence is not.
            case isACommandCalledFor
            /// The same as a command, and with no call it is about something of the screen: people also say it of the house.
            case isACommandOnScreen
        }
        var text: String
        var condition: Condition
    }

    /// What `text` may have been, or nil when it can only be what it is.
    static func reading(_ text: String, inABrowser: () -> Bool = { false }) -> Reading? {
        soundsTheSame(text) ?? near(text, inABrowser: inABrowser)
    }

    /// A near order is short: a long sentence is not even cut in words.
    private static func near(_ text: String, inABrowser: () -> Bool) -> Reading? {
        guard text.utf8.count <= 48 else { return nil }
        var tokens = LiveSpeechTokens(text).tokens
        // "Fechá-la" points at it, as "fecha essa" does. "Fecha lá" says where.
        if tokens.map(\.word) == ["fecha", "la"], text[tokens[0].range.upperBound..<tokens[1].range.lowerBound] == "-" { tokens[1].word = "essa" }
        return NearOrder.reading(tokens, isQuestion: text.contains("?"), inABrowser: inABrowser)
            .map { Reading(text: $0, condition: NearOrder.needsACall(tokens) ? .isACommandCalledFor : .isACommand) }
    }

    private static func soundsTheSame(_ text: String) -> Reading? {
        guard mayBeOne(text) else { return nil }
        let tokens = LiveSpeechTokens(text).tokens
        guard let first = tokens.first, tokens.count <= longest else { return nil }
        if let opening = opening(tokens, in: text) { return opening }
        guard !text.contains("?") else { return nil }
        if let sound = sameSound(tokens, in: text) { return sound }
        if let tab = tab(tokens, in: text) { return tab }
        // "É criar uma nova nota": the sound before it.
        let start = ["e", "eh"].contains(first.word) && tokens.count > 1 ? 1 : 0
        guard let order = infinitives[tokens[start].word], !tokens[start].punctuationAfter || tokens.count == start + 1 else { return nil }
        return Reading(text: replacing(tokens[start], with: order, in: text), condition: .isACommandOnScreen)
    }

    private static let longest = 14

    /// Quick, for every sentence: its first letters are those of a verb read here, or it is as short as a sentence about a tab.
    private static func mayBeOne(_ text: String) -> Bool {
        let opening = text.drop { !$0.isLetter && !$0.isNumber }.prefix(24)
        guard let first = LiveSpeechTokens(String(opening)).tokens.first?.word else { return false }
        return openings[first] != nil || NearOrder.opening(first) != nil || infinitives[first] != nil || ["a", "e", "eh", "des", "dis"].contains(first) || same[key(first)] != nil
            || tira.contains(first) || tabs.contains { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// `text` from `token` on, with that word written as `order`.
    private static func replacing(_ token: LiveSpeechToken, with order: String, in text: String) -> String {
        let isCapital = text[token.range].first?.isUppercase == true
        return (isCapital ? order.prefix(1).uppercased() + order.dropFirst() : order) + text[token.range.upperBound...]
    }

    // MARK: - The last syllable

    /// "Abre o" and "fecha o" said fast end like another form of the verb. Not "fechou": people tell what they closed, and a
    /// wrong guess closes something.
    private static let openings: [String: String] = ["abriu": "abre", "abri": "abre", "abreu": "abre", "fecham": "fecha", "fecho": "fecha"]

    /// "Abriu notas", "Fecham notas", "Abriu o WhatsApp", "abriu notas e cria uma nova nota". The article went into the verb:
    /// written after it, in "abriu o tempo" and "abriu a loja", it is of a sentence that tells something, unless a capital
    /// says that a name follows, or the number shows that it is one ("o notas"). "Abriu uma nova aba" is a command by itself.
    private static func opening(_ tokens: [LiveSpeechToken], in text: String) -> Reading? {
        // "A do YouTube": the same, cut in two.
        if tokens.count == 3, tokens[0].word == "a", tokens[1].word == "do", !text.contains("?"), !tokens[1].punctuationAfter {
            return Reading(text: "Abre o " + text[tokens[2].range.lowerBound...], condition: .names([tokens[2].word]))
        }
        guard let order = openings[tokens[0].word] ?? NearOrder.opening(tokens[0].word), tokens.count > 1, !tokens[0].punctuationAfter, !text.contains("?") else { return nil }
        let asked = replacing(tokens[0], with: order, in: text), words = tokens.map(\.word)
        // "Adia os Lembretes" puts them off: the article that "abre o" lost is there.
        if ["adia", "adie"].contains(words[0]), ["o", "a", "os", "as"].contains(words[1]) { return nil }
        if order == "abre", isANewTab(words.dropFirst()) { return Reading(text: asked, condition: .isACommand) }
        // What is asked for after it opens with an order of its own.
        let end = tokens.indices.dropFirst(2).first { index in
            tokens[index].word == "e" && index + 1 < tokens.count && CalledByName.imperatives.contains(tokens[index + 1].word)
        } ?? tokens.count
        var name = tokens[1..<end]
        if let article = name.first, name.count > 1, ["o", "a", "os", "as", "um", "uma"].contains(article.word) {
            name = name.dropFirst()
            let isWritten = text[name[name.startIndex].range].first?.isUppercase == true
            let isOne = ["o", "a", "um", "uma"].contains(article.word), areMany = name.last?.word.hasSuffix("s") == true
            guard isWritten || isOne && areMany else { return nil }
        }
        guard !name.dropLast().contains(where: \.punctuationAfter), !name.isEmpty, name.count <= 4 else { return nil }
        // "Fecho a loja" is also what a person is going to do: only what is open can be closed here.
        return Reading(text: asked, condition: tokens[0].word == "fecho" ? .namesAnOpenApp(name.map(\.word)) : .names(name.map(\.word)))
    }

    private static func isANewTab(_ words: ArraySlice<String>) -> Bool {
        [["uma", "nova", "aba"], ["nova", "aba"], ["uma", "aba", "nova"], ["uma", "nova", "guia"]].contains(Array(words))
    }

    // MARK: - The same sound, another spelling

    /// Verbs that show or move what is on the screen, or take back what was done.
    private static let respelled = [
        "desfaz", "refaz", "pausa", "atualiza", "recarrega", "avanca", "seleciona", "minimiza", "maximiza", "silencia", "diminui", "aumenta",
    ]
    private static let same = Dictionary(uniqueKeysWithValues: respelled.map { (key($0), $0) })
    /// Words of their own that sound the same: "rifas" is not "refaz".
    private static let otherWords: Set<String> = ["rifas"]
    /// "Tira" heard as another word that is one sound away, before the only thing it is said of like that.
    private static let tira: Set<String> = ["sira", "sera", "tera", "cira"]
    private static let captions: Set<String> = ["legenda", "legendas"]

    /// How a word sounds, for words that sound the same: one letter for each sound, none twice, and the weak vowels alike.
    private static func key(_ word: String) -> String {
        var key = ""
        for letter in word where letter != "h" {
            let sound: Character = switch letter {
            case "z": "s"
            case "e", "y": "i"
            case "o", "w": "u"
            case "q", "k": "c"
            default: letter
            }
            if key.last != sound { key.append(sound) }
        }
        return key
    }

    /// "Disfaz.", "Des faz", "Pauza", "Attualiza a página", "Sirá a legenda": only when the whole of it is then a command, and
    /// never in a question.
    private static func sameSound(_ tokens: [LiveSpeechToken], in text: String) -> Reading? {
        let first = tokens[0]
        func reading(_ verb: String, _ last: LiveSpeechToken) -> Reading {
            let isCapital = text[first.range].first?.isUppercase == true
            return Reading(text: (isCapital ? verb.prefix(1).uppercased() + verb.dropFirst() : verb) + text[last.range.upperBound...], condition: .isACommand)
        }
        if ["des", "dis"].contains(first.word), tokens.count > 1, !first.punctuationAfter, let verb = same[key(first.word + tokens[1].word)] {
            return reading(verb, tokens[1])
        }
        if tira.contains(first.word), tokens.count == 3, ["a", "as"].contains(tokens[1].word), captions.contains(tokens[2].word) {
            return reading("tira", first)
        }
        guard let verb = same[key(first.word)], verb != first.word, !otherWords.contains(first.word) else { return nil }
        return reading(verb, first)
    }

    // MARK: - Tabs

    /// What "aba" is heard as. "Aula" is not here: a course has a next one too.
    private static let tabs: Set<String> = ["ava", "abba", "haba", "agua", "a da", "ada"]
    private static let going: Set<String> = ["vai", "va", "volta", "volte", "passa", "muda", "troca"]
    private static let which: Set<String> = [
        "proxima", "anterior", "primeira", "segunda", "terceira", "quarta", "quinta", "sexta", "setima", "oitava", "nona", "decima", "ultima",
        "penultima",
    ]

    /// "Nova Ava.", "Ava anterior.", "Vai para a terceira água.", "Abre uma nova água.": a sentence about one tab, which ends
    /// there. Closing is never one of them: "fecha a água" is said at home, and the wrong tab closed is lost.
    static func tab(_ words: [String]) -> [String]? {
        var rest = words[...], opening: [String] = []
        if let verb = rest.first, ["abre", "abra", "cria"].contains(verb) {
            opening = [verb]
            rest = rest.dropFirst()
            if rest.first == "uma" { opening.append("uma"); rest = rest.dropFirst() }
            guard rest.first == "nova", isATab(rest.dropFirst()) else { return nil }
            return opening + ["nova", "aba"]
        }
        if let verb = rest.first, going.contains(verb), let to = rest.dropFirst().first, ["para", "pra"].contains(to) {
            opening = [verb, to]
            rest = rest.dropFirst(2)
        }
        if let article = rest.first, article == "a", !(rest.count == 3 && rest.dropFirst().first == "da") {
            opening.append(article)
            rest = rest.dropFirst()
        }
        guard let first = rest.first else { return nil }
        if first == "nova", opening.isEmpty, isATab(rest.dropFirst()) { return ["nova", "aba"] }
        if which.contains(first), first != "anterior", isATab(rest.dropFirst()) { return opening + [first, "aba"] }
        if let last = rest.last, ["anterior", "nova"].contains(last), last == "anterior" || opening.isEmpty, isATab(rest.dropLast()) {
            return opening + ["aba", last]
        }
        return nil
    }

    private static func isATab(_ words: ArraySlice<String>) -> Bool { tabs.contains(words.joined(separator: " ")) }

    private static func tab(_ tokens: [LiveSpeechToken], in text: String) -> Reading? {
        guard !tokens.dropLast().contains(where: \.punctuationAfter), let words = tab(tokens.map(\.word)) else { return nil }
        return Reading(text: words.joined(separator: " "), condition: .isACommand)
    }

    // MARK: - The verb as in a dictionary

    static func isInfinitive(_ word: String) -> Bool { infinitives[word] != nil }

    /// "Tirar o som", "Voltar à página", "Tocar a próxima música", and the order each of them is.
    private static let infinitives: [String: String] = {
        var orders = ["subir": "sobe", "sair": "sai", "diminuir": "diminui", "abrir": "abre", "descer": "desce"]
        for verb in ["abaixar", "aumentar", "atualizar", "avancar", "baixar", "colocar", "copiar", "criar", "fechar", "maximizar", "minimizar", "mudar",
                     "passar", "pausar", "pular", "recarregar", "rolar", "salvar", "selecionar", "silenciar", "tirar", "tocar", "voltar"] {
            orders[verb] = String(verb.dropLast())
        }
        return orders
    }()
}
