import Foundation

/// A short order whose words a microphone changed: "rola para baixo" heard as "Cola para baixo", "fecha essa aba" as "Fecha
/// saba", "diminui o zoom" as "Diminuiu o zoom". Where `HeardOrder` reads words that sound the same, this reads near ones, so
/// it asks for more: the sentence is short, ends there and asks nothing, and all of it but the word heard wrong is what one
/// order of the grammar takes.
///
/// The words are compared by sound with the grammar's own: there is no list of mistakes here. Only what is taken back by
/// asking for the opposite is ever proposed (scrolling, zoom, a tab, a time of the media, undo). The volume is not: up and
/// down sound alike. A tab is closed only when the verb was heard, and only what sounds like "aba" follows it. What is said
/// of a tab counts only with a browser in front.
enum NearOrder {
    /// What `words` may have been. `inABrowser` is asked only when the answer depends on it.
    static func reading(_ tokens: [LiveSpeechToken], isQuestion: Bool, inABrowser: () -> Bool) -> String? {
        guard (1...longest).contains(tokens.count), !isQuestion, !tokens.dropLast().contains(where: \.punctuationAfter) else { return nil }
        let words = tokens.map(\.word)
        if let order = direction(words) ?? conjugated(words) ?? undo(words) { return order }
        guard let tab = tab(words), inABrowser() else { return nil }
        return tab
    }

    static let longest = 6

    // MARK: - A way, after a verb that takes none

    /// Not "abaixo" and "acima": "coloca abaixo" is where something is put.
    private static let ways: [[String]: String] = [
        ["para", "baixo"]: "rola para baixo", ["pra", "baixo"]: "rola para baixo",
        ["para", "cima"]: "rola para cima", ["pra", "cima"]: "rola para cima",
    ]
    /// Orders for a thing or a person that go up or down too.
    private static let takeAWay = ActionVerbs.forms(["olhar", "virar", "puxar", "levar", "mover", "arrastar", "passar", "mudar", "girar", "pular", "voltar"])
        .union(["olha", "olhe", "vira", "vire", "vai", "va", "anda", "corre", "joga"])
    private static let roll = Sound.key("rola")

    /// "Cola para baixo", "Fala para cima": an order in other sentences, which goes nowhere up or down.
    private static func direction(_ words: [String]) -> String? {
        guard let verb = words.first, let order = ways[Array(words.dropFirst())], CalledByName.imperatives.contains(verb),
              !takeAWay.contains(verb), !MisheardVerb.verbs.contains(where: { $0.verb == verb }),
              Sound.distance(Sound.key(verb), roll) < 0.45 else { return nil }
        return order
    }

    // MARK: - Another person or tense of the verb

    /// What each verb is said of here, and nothing else: "diminuiu o preço" tells something.
    private static let objects: [String: Set<String>] = {
        let zoom: Set<String> = ["o zoom", "zoom"], page: Set<String> = ["a pagina", "pagina"]
        let closed: Set<String> = ["a aba fechada", "aba fechada", "a ultima aba", "a ultima aba fechada"]
        return ["diminui": zoom, "aumenta": zoom, "reabre": closed, "atualiza": page, "recarrega": page, "rola": Set(ways.keys.map { $0.joined(separator: " ") }),
                "minimiza": ["a janela", "esta janela", "essa janela"]]
    }()
    /// "Diminuo" for each, and "diminuiu", "reabri" for the verbs in "-ir", whose past is a weak vowel away. "Aumentou" and
    /// "atualizou" are not: they tell.
    private static let forms: [String: String] = {
        var forms = ["diminuo": "diminui", "diminuiu": "diminui", "reabro": "reabre", "reabri": "reabre", "reabriu": "reabre"]
        for verb in ["aumenta", "atualiza", "recarrega", "rola", "minimiza"] { forms[verb.dropLast() + "o"] = verb }
        return forms
    }()
    private static let jumps: [String: String] = ["volto": "volta", "avanco": "avanca", "pulo": "pula", "adianto": "adianta"]

    /// "Diminuiu o zoom", "Reabri a aba fechada", "Volto 10 segundos". "Volto em 10 segundos" is somebody going out.
    private static func conjugated(_ words: [String]) -> String? {
        guard let first = words.first else { return nil }
        let rest = Array(words.dropFirst())
        if let order = jumps[first], rest.count == 2, Int(rest[0]) != nil, ["segundo", "segundos"].contains(rest[1]) {
            return ([order] + rest).joined(separator: " ")
        }
        guard let order = forms[first] else { return order(ofATabLikeOne: words) }
        let object = rest.joined(separator: " ")
        if objects[order]?.contains(object) == true { return order + " " + object }
        return order == "reabre" ? self.order(ofATabLikeOne: [order] + rest) : nil
    }

    /// "Reabri a ava fechada": closed things that are opened again, with a word that sounds like "aba".
    private static func order(ofATabLikeOne words: [String]) -> String? {
        guard words.count == 4, words[0] == "reabre", words[1] == "a", words[3] == "fechada",
              Sound.distance(Sound.key(words[2]), tabName) <= 0.34 else { return nil }
        return "reabre a aba fechada"
    }

    /// "Defaz", "Sfaz", alone: the verb with a sound lost.
    private static func undo(_ words: [String]) -> String? {
        guard words.count == 1, words[0].hasSuffix("faz"), words[0] != "desfaz", words[0] != "refaz",
              Sound.distance(Sound.key(words[0]), Sound.key("desfaz")) < 0.2 else { return nil }
        return "desfaz"
    }

    // MARK: - "Abre"

    /// "Adio YouTube", "Adia WhatsApp", "Abbe os ajustes": "abre o" with its middle lost, one of the two sounds made there and then
    /// vowels only. What follows has to be the whole name of something that opens (`HeardOrder.Condition.names`).
    static func opening(_ word: String) -> String? {
        var sounds = Sound.key(word)
        // A final "l" is said "u": "Abil YouTube" is "abriu". Abel is somebody.
        if sounds.last == "l", sounds.starts(with: ["a", "b"]), word != "abel" { sounds[sounds.count - 1] = "u" }
        guard sounds.first == "a", (3...4).contains(sounds.count), word != "aba", word != "ada", "bd".contains(sounds[1]),
              sounds[2...].allSatisfy({ "aeiou".contains($0) }) else { return nil }
        return "abre"
    }

    // MARK: - Tabs, in a browser

    private static let which: Set<String> = [
        "proxima", "primeira", "segunda", "terceira", "quarta", "quinta", "sexta", "setima", "oitava", "nona", "ultima",
    ]
    private static let thisTab = Sound.key("esaaba"), tabName = Sound.key("aba"), englishTab = Sound.key("tab")

    /// "Fecha saba", "Feche essa", "Abre uma nova área", "Vai para a terceira ala", "Next tap".
    private static func tab(_ words: [String]) -> String? {
        guard let first = words.first else { return nil }
        let rest = Array(words.dropFirst())
        if words.count == 1 { return runTogether[Sound.key(first)] ?? (isANewTabInOneWord(first) ? "nova aba" : nil) }
        if first == "nova", rest.count == 1, isNearlyATab(rest[0]) { return "nova aba" }
        if ["fecha", "feche"].contains(first) { return closesATab(rest) ? "fecha essa aba" : nil }
        if ["abre", "abra", "abriu", "abri"].contains(first), rest.starts(with: ["uma", "nova"]) {
            // "Abriu uma nova", with nothing named, tells of a shop as well.
            return rest.count == 2 && ["abre", "abra"].contains(first) || rest.count == 3 && mayBeATab(rest[2]) ? "abre uma nova aba" : nil
        }
        if ["vai", "va", "volta"].contains(first), rest.count == 4, ["para", "pra"].contains(rest[0]), rest[1] == "a", which.contains(rest[2]),
           mayBeATab(rest[3]) {
            return (words.dropLast() + ["aba"]).joined(separator: " ")
        }
        if ["next", "previous", "new"].contains(first), rest.count == 1, rest[0] != "tab", Sound.distance(Sound.key(rest[0]), englishTab) <= 0.15 {
            return first + " tab"
        }
        return nil
    }

    /// "Fecha essa" is said of a drawer or a door too, also with the name of who is asked ("fecha essa, Ana"), and "nova alba" or
    /// "novada" of something else: they count only for whoever called.
    static func needsACall(_ tokens: [LiveSpeechToken]) -> Bool {
        let words = tokens.map(\.word)
        switch words.count {
        case 1: return runTogether[Sound.key(words[0])] == nil && isANewTabInOneWord(words[0])
        case 2: return ["fecha", "feche"].contains(words[0]) && words[1] == "essa" || words[0] == "nova"
        case 3: return ["fecha", "feche"].contains(words[0]) && ["essa", "esta"].contains(words[1])
        default: return false
        }
    }

    // MARK: Said fast

    /// "Fechaba", "Novaba", "Newtab": an order about a tab written as one word, with every sound it has and no other. So exact,
    /// one that closes counts too.
    private static let runTogether: [[Character]: String] = Dictionary(
        ["fecha a aba", "fecha essa aba", "nova aba", "proxima aba", "reabre a aba", "close tab", "close the tab", "close this tab", "new tab", "next tab"]
            .map { (Sound.key(asOneWord($0)), $0) }, uniquingKeysWith: { first, _ in first })

    /// A letter that ends a word and opens the next is said once.
    private static func asOneWord(_ words: String) -> String {
        words.split(separator: " ").reduce(into: "") { $0 += $0.last == $1.first ? $1.dropFirst() : $1 }
    }

    /// "Novada", "Novala": "nova aba" in one word, with its last consonant heard as another. "Novata" is somebody.
    private static func isANewTabInOneWord(_ word: String) -> Bool {
        guard word.count == 6, word.hasPrefix("nova"), word.hasSuffix("a"), let sound = word.dropFirst(4).first else { return false }
        return !"aeiou".contains(sound) && word != "novata"
    }

    /// "Nova arba", "nova alba": the noun with one sound more, or a lip sound for the other. A wing and an area are farther.
    private static func isNearlyATab(_ word: String) -> Bool {
        (3...4).contains(word.count) && word.hasPrefix("a") && word.hasSuffix("a") && !TabCommands.namesOneTab(words: [word])
            && Sound.distance(Sound.key(word), tabName) <= 0.25
    }

    /// "Saba", "a saga", "essa": "essa aba" with its first vowel in the verb, or cut short. What a house has stays there.
    private static func closesATab(_ rest: [String]) -> Bool {
        if rest == ["essa"] { return true }
        guard (1...2).contains(rest.count), let noun = rest.last, noun.count == 4 || rest.count == 2 && noun.count == 3,
              rest.count == 1 || ["a", "essa", "esta"].contains(rest[0]), !TabCommands.namesOneTab(words: [noun]),
              !OpenMicrophoneFilter.house.contains(noun), !closedToo.contains(noun), noun.hasSuffix("a"),
              !"aeiou".contains(noun[noun.index(noun.endIndex, offsetBy: -2)]) else { return false }
        if noun.hasPrefix("sa") { return Sound.distance(Sound.key("e" + noun), thisTab) <= 0.21 }
        return noun.count == 3 && noun.hasPrefix("a") && Sound.distance(Sound.key(noun), tabName) <= 0.34
    }

    /// Words of their own, of things that are closed too: the minutes of a meeting, a wing, a sack, a person's name.
    private static let closedToo: Set<String> = ["ata", "asa", "ala", "saca", "sara"]

    /// The place of "aba" in an order that can be about nothing else: a short word that opens and ends as it does. A class has
    /// a next one too.
    private static func mayBeATab(_ word: String) -> Bool {
        (3...4).contains(word.count) && word.hasPrefix("a") && word.hasSuffix("a") && !["aula", "ata"].contains(word) && !TabCommands.namesOneTab(words: [word])
    }
}
