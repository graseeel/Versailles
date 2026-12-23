import Foundation

/// Which tab of the window in front a request names, when choosing it takes the screen.
public enum TabTarget: Hashable, Sendable, Codable {
    /// 1-based, in the order on screen.
    case position(Int)
    case last
    case secondToLast
    /// By title, or part of it, as normalized words. `site` opens when no tab answers to the name.
    case named(String, site: URL?)
}

/// Spoken requests about the tabs of the window in front, in pt-BR and en: the next and the previous one, one by
/// its place or by its title, and closing one by its title. No app or site is named here.
///
/// Every match is of the whole request: a sentence that only mentions a tab ("a aba do chapéu quebrou") is none,
/// and neither is a new tab, closing the one in front or closing several.
public enum TabCommands {
    public enum Command: Hashable, Sendable {
        /// `offset` tabs to the right, or to the left when negative. Keys alone: nothing of the screen is needed.
        case step(offset: Int)
        case select(TabTarget)
        case close(name: String)
    }

    /// `ActionStep.rationale` of a step that brings another tab to the front.
    public static let switchRationale = "versailles.switch-tab"
    /// `ActionStep.rationale` of the close that runs only once the tab asked for is confirmed in front.
    public static let closeRationale = "versailles.close-named-tab"
    /// What stands for the last action after a switch that pressed the tab itself: not an action line, so "de novo"
    /// cannot repeat it, while "próxima" still goes on from it.
    public static let switchedLine = "tab switched"

    /// The most tabs one request steps over.
    static let maximumSteps = 10

    /// "aba" as recognizers write it.
    private static let tabNouns: Set<String> = ["aba", "abba", "haba", "tab", "guia"]
    /// Whether `words` speak of one tab ("fecha essa aba"), and not of the window or of several tabs.
    public static func namesOneTab(words: [String]) -> Bool { !tabNouns.isDisjoint(with: words) }

    private static let pluralNouns: Set<String> = ["abas", "abbas", "tabs", "guias"]
    /// "guia" is a tab only in the feminine: "o guia" is a book or a person.
    private static let masculineWords: Set<String> = [
        "o", "no", "do", "ao", "pro", "um", "esse", "este", "proximo", "primeiro", "segundo", "terceiro", "ultimo",
        "outro", "novo",
    ]

    private static let switchVerbs: Set<String> = [
        "vai", "va", "vou", "ir", "volta", "volte", "voltar", "muda", "mude", "mudar", "troca", "troque", "trocar",
        "passa", "passe", "passar", "pula", "pule", "avanca", "avance", "avancar", "retorna", "retorne", "clica",
        "clique", "click", "clik", "seleciona", "selecione", "mostra", "mostre", "abre", "abra", "abrir", "open",
        "go", "switch", "move", "jump", "select", "show",
    ]
    private static let backVerbs: Set<String> = ["volta", "volte", "voltar", "retorna", "retorne", "back"]
    private static let closeVerbs: Set<String> = ["fecha", "feche", "fechar", "close"]
    /// What may sit between the verb and the tab.
    private static let fillers: Set<String> = [
        "para", "pra", "pro", "na", "no", "a", "o", "em", "ate", "to", "the", "on", "over", "back", "forward",
        "essa", "esta", "this", "that",
    ]
    private static let nextWords: Set<String> = ["proxima", "seguinte", "next", "following"]
    private static let previousWords: Set<String> = ["anterior", "previous", "prior"]
    private static let softTail: Set<String> = [
        "por", "favor", "please", "agora", "now", "ai", "ja", "pra", "para", "mim", "for", "me",
    ]
    private static let ordinals: [String: Int] = [
        "primeira": 1, "segunda": 2, "terceira": 3, "quarta": 4, "quinta": 5, "sexta": 6, "setima": 7, "oitava": 8,
        "nona": 9, "decima": 10, "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6,
        "seventh": 7, "eighth": 8, "ninth": 9, "tenth": 10, "1a": 1, "2a": 2, "3a": 3, "4a": 4, "5a": 5, "6a": 6,
        "7a": 7, "8a": 8, "9a": 9, "1st": 1, "2nd": 2, "3rd": 3, "4th": 4, "5th": 5, "6th": 6, "7th": 7, "8th": 8,
        "9th": 9, "1ª": 1, "2ª": 2, "3ª": 3, "4ª": 4, "5ª": 5, "6ª": 6, "7ª": 7, "8ª": 8, "9ª": 9,
    ]
    private static let lastWords: Set<String> = ["ultima", "last"]
    private static let secondToLastWords: Set<String> = ["penultima"]
    private static let ofWords: Set<String> = ["de", "da", "do", "das", "dos", "com", "of", "with", "for", "called"]
    /// A "name" made only of these is no tab's name: a new or private tab, the one in front, or other tabs.
    private static let notNames: Set<String> = [
        "nova", "novo", "new", "anonima", "privada", "incognito", "private", "branco", "blank", "atual", "current",
        "outra", "outras", "outros", "other", "others", "todas", "todos", "all", "mesma", "same", "aqui", "here",
        "esquerda", "direita", "left", "right", "anterior", "proxima", "seguinte", "next", "previous", "em", "another",
    ]
    /// A name that starts with one of these asks for a tab that is not there yet, or for others.
    private static let notNameStarts: Set<String> = [
        "nova", "novo", "anonima", "privada", "outra", "outras", "atual", "another", "e", "and",
    ]
    /// "aperta tab", "press the tab key": the key, not a tab.
    private static let keyWords: Set<String> = [
        "aperta", "aperte", "apertar", "pressiona", "pressione", "pressionar", "press", "hit", "tecla", "key",
        "tecle", "digita",
    ]
    /// Words of a sentence about a tab, never of a request for one.
    private static let sentenceWords: Set<String> = [
        "que", "ta", "esta", "estava", "ficou", "foi", "era", "vai", "vou", "tem", "nao", "muito", "quando", "porque",
        "depois", "then", "is", "are", "was", "has", "isn", "very", "when", "because",
    ]

    /// The command `words` (normalized, request lead-ins gone) are, or nil.
    public static func parse(words input: [String], site: (([String]) -> URL?)? = nil) -> Command? {
        var words = trimmingSoftTail(input)
        guard words.count >= 2, words.count <= 12 else { return nil }
        if words.contains("guia") || words.contains("guias"), words.contains(where: masculineWords.contains) {
            return nil
        }
        var verb: String?
        if let first = words.first, switchVerbs.contains(first) || closeVerbs.contains(first) {
            verb = first
            words.removeFirst()
        }
        if let verb, closeVerbs.contains(verb) {
            // Only by name: "fecha a aba", "fecha as outras abas" and "fecha a aba 4" are read elsewhere.
            guard case let .named(name, _)? = target(words, verb: verb, site: nil) else { return nil }
            return .close(name: name)
        }
        if let offset = step(words, verb: verb) { return .step(offset: offset) }
        guard let target = target(words, verb: verb, site: site) else { return nil }
        return .select(target)
    }

    /// "Reabre a aba fechada", "reabre a aba", "abre de novo a aba que eu fechei", "reopen the closed tab": the last one closed
    /// comes back. With "abre" alone, that it was closed has to be said; which one, by its name, is for the model.
    public static func reopens(words input: [String]) -> Bool {
        var words = trimmingSoftTail(input)
        for again in [["de", "novo"], ["outra", "vez"], ["novamente"], ["again"]] {
            guard let start = words.indices.first(where: { words[$0...].starts(with: again) }) else { continue }
            words.removeSubrange(start..<(start + again.count))
        }
        guard let verb = words.first, reopenVerbs.contains(verb) || openVerbs.contains(verb) else { return false }
        var rest = words.dropFirst()
        var isClosed = reopenVerbs.contains(verb)
        while let word = rest.first, ["a", "the", "my", "minha", "last", "ultima", "closed"].contains(word) {
            if word == "closed" { isClosed = true }
            rest = rest.dropFirst()
        }
        guard let noun = rest.first, tabNouns.contains(noun) else { return false }
        let tail = rest.dropFirst().joined(separator: " ")
        return tail.isEmpty ? isClosed : closedTails.contains(tail)
    }
    private static let reopenVerbs: Set<String> = ["reabre", "reabra", "reabrir", "reopen", "restaura", "restaure", "restaurar", "restore"]
    private static let openVerbs: Set<String> = ["abre", "abra", "abrir", "open"]
    private static let closedTails: Set<String> = [
        "fechada", "que eu fechei", "que fechei", "que eu acabei de fechar", "que acabei de fechar", "que foi fechada", "que fechou", "i closed",
        "that i closed", "i just closed", "that i just closed",
    ]

    /// Command-Shift-T, the same in every browser.
    static var reopening: Action? { (try? KeyCombo(key: "t", modifiers: [.command, .shift])).map(Action.press) }

    /// Whether `words`, after the name, choose a tab by where it is, or bring one back: "aba anterior", "terceira aba".
    static func choosesByPlace(words: [String]) -> Bool {
        let words = HeardOrder.tab(words) ?? words
        if reopens(words: words) || words == ["nova", "aba"] { return true }
        switch parse(words: words) {
        case .step, .select(.position), .select(.last), .select(.secondToLast): return true
        default: return false
        }
    }

    /// Whether `command`, said to an open microphone with no verb, is a request: "aba do <site>" is, while another
    /// "aba de alguma coisa" may be somebody talking about a hat.
    public static func startsAsRequest(words: [String], command: Command) -> Bool {
        guard let first = words.first else { return false }
        if switchVerbs.contains(first) || closeVerbs.contains(first) { return true }
        if case let .select(.named(_, site)) = command { return site != nil }
        return true
    }

    /// The presses of a step: Control-Tab and Control-Shift-Tab, the same on every keyboard layout.
    public static func actions(offset: Int) -> [Action] {
        let modifiers: Set<Modifier> = offset > 0 ? [.control] : [.control, .shift]
        guard offset != 0, let combo = try? KeyCombo(key: "tab", modifiers: modifiers) else { return [] }
        return Array(repeating: .press(combo), count: min(abs(offset), maximumSteps))
    }

    /// Whether `line`, the last action, was a change of tab.
    public static func isSwitchLine(_ line: String?) -> Bool {
        guard let line else { return false }
        return line == switchedLine || actions(offset: 1).contains { (try? $0.line) == line }
            || actions(offset: -1).contains { (try? $0.line) == line }
    }

    /// "próxima", "anterior", "mais uma", "de novo" right after a change of tab; nil for anything else, and with no change
    /// before it.
    public static func followUp(words input: [String], lastActionLine: String?) -> Int? {
        guard isSwitchLine(lastActionLine), let way = followUpWay(words: input) else { return nil }
        if way != 0 { return way }
        let back = actions(offset: -1).first.flatMap { try? $0.line }
        return lastActionLine == back ? -1 : 1
    }

    /// Whether `words` are one of the short follow-ups of `followUp`.
    public static func isFollowUp(words: [String]) -> Bool { followUpWay(words: words) != nil }

    /// +1, -1, or 0 for the same way as before.
    private static func followUpWay(words input: [String]) -> Int? {
        var words = trimmingSoftTail(input)
        if let first = words.first, ["a", "the", "e", "and"].contains(first), words.count > 1 { words.removeFirst() }
        switch words.joined(separator: " ") {
        case "proxima", "seguinte", "next", "next one": return 1
        case "anterior", "previous", "previous one": return -1
        case "mais uma", "outra", "1 more", "another 1", "one more", "another one": return 0
        case let same where FollowUpRequest.again.contains(same): return 0
        default: return nil
        }
    }

    // MARK: - pieces

    private static func trimmingSoftTail(_ words: [String]) -> [String] {
        var rest = words
        while rest.count > 1, let last = rest.last, softTail.contains(last) { rest.removeLast() }
        return rest
    }

    /// "próxima aba", "aba anterior", "volta uma aba", "avança duas abas", "go back one tab".
    private static func step(_ input: [String], verb: String?) -> Int? {
        var words = ArraySlice(input)
        var back = verb.map(backVerbs.contains) ?? false
        var forward = verb.map { ["avanca", "avance", "avancar", "pula", "pule"].contains($0) } ?? false
        while let first = words.first, fillers.contains(first) {
            if first == "back" { back = true }
            if first == "forward" { forward = true }
            words = words.dropFirst()
        }
        var rest = Array(words)
        // "uma aba", "one tab": the normalizer keeps "um" and "uma" as words.
        var count: Int?
        if let first = rest.first, ["um", "uma", "one"].contains(first) || Int(first) != nil {
            count = Int(first) ?? 1
            rest.removeFirst()
        }
        guard rest.count >= 1 else { return nil }
        // Counted: "volta uma aba", "avança 2 abas". Without a way said, a count alone is not a step.
        if rest.count == 1, let count, count >= 1, count <= maximumSteps,
           tabNouns.contains(rest[0]) || pluralNouns.contains(rest[0]) {
            if back { return -count }
            return forward ? count : nil
        }
        guard rest.count == 2 else { return nil }
        let noun: String
        let way: String
        if tabNouns.contains(rest[0]) || pluralNouns.contains(rest[0]) {
            (noun, way) = (rest[0], rest[1])
        } else {
            (way, noun) = (rest[0], rest[1])
        }
        guard tabNouns.contains(noun) || (count != nil && pluralNouns.contains(noun)) else { return nil }
        let steps = min(max(count ?? 1, 1), maximumSteps)
        if nextWords.contains(way) { return steps }
        if previousWords.contains(way) { return -steps }
        return nil
    }

    /// "a quarta aba", "aba 4", "última aba", "a aba do X", "the X tab".
    private static func target(_ input: [String], verb: String?, site: (([String]) -> URL?)?) -> TabTarget? {
        var words = ArraySlice(input)
        // "abre uma aba do X" asks for a new one.
        if let first = words.first, ["um", "uma", "a new", "an"].contains(first) { return nil }
        while let first = words.first, fillers.contains(first) { words = words.dropFirst() }
        let rest = Array(words)
        guard rest.count >= 2 else { return nil }

        if rest.count == 2 {
            if tabNouns.contains(rest[0]), let place = place(rest[1], cardinal: true) { return place }
            if tabNouns.contains(rest[1]), let place = place(rest[0], cardinal: false) { return place }
        }
        if rest.count == 3, tabNouns.contains(rest[0]), ["numero", "number"].contains(rest[1]),
           let place = place(rest[2], cardinal: true) {
            return place
        }

        var name: [String]
        if tabNouns.contains(rest[0]) {
            name = Array(rest.dropFirst())
            if let first = name.first, ofWords.contains(first) || first == "do" { name.removeFirst() }
        } else if rest.last == "tab", verb != nil || input.first == "the" {
            // "the X tab", "go to X tab": without either, "now close the tab" and "reopen closed tab" are not names.
            name = Array(rest.dropLast())
            // "open this link in a new tab": where to open something, not which tab.
            if let last = name.last, notNames.contains(last) { return nil }
        } else {
            return nil
        }
        if let first = name.first, ["a", "o", "as", "os", "the"].contains(first), name.count > 1 { name.removeFirst() }
        guard let start = name.first, name.count <= 7, !notNameStarts.contains(start),
              !name.allSatisfy(notNames.contains), !name.contains(where: keyWords.contains),
              !name.contains(where: sentenceWords.contains), !goesOn(name),
              !(name.count == 1 && Int(name[0]) != nil) else { return nil }
        return .named(name.joined(separator: " "), site: site?(name))
    }

    /// Another step said after the name ("aba do X e pausa o vídeo").
    private static func goesOn(_ name: [String]) -> Bool {
        name.indices.contains { index in
            (name[index] == "e" || name[index] == "and")
                && name[(index + 1)...].contains { MediaCommands.clauseVerbs.contains($0) || switchVerbs.contains($0) }
        }
    }

    private static func place(_ word: String, cardinal: Bool) -> TabTarget? {
        if lastWords.contains(word) { return .last }
        if secondToLastWords.contains(word) { return .secondToLast }
        if let number = ordinals[word] { return .position(number) }
        if cardinal {
            if let number = Int(word), (1...99).contains(number) { return .position(number) }
            if word == "um" || word == "uma" || word == "one" { return .position(1) }
        }
        return nil
    }
}
