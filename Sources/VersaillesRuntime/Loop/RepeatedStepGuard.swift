import Foundation
import VersaillesCore

/// Keeps a new round from doing again, right away, the step the round before it already did: a second new note, the
/// same message sent twice, another item deleted. Only steps that by nature are not repeated count, and only when the
/// person's words ask for one. Reads the step, the name of the control and the request; never an app or a site.
enum RepeatedStepGuard {
    /// The last step of this turn that worked; a wait does not count.
    struct Worked: Sendable {
        var action: Action
        var scene: StepScene
        /// Whether the screen read after it was another one.
        var changedScreen: Bool
        /// How much of the picture changed with it, from 0 to 1; nil when nobody measured it.
        var pictureChange: Double?
        /// The planner answer it came from. Within one answer the model wrote the repetition on purpose.
        var round: Int
        /// Chosen by the model, and not one of the request's own local steps.
        var byModel = true
        /// Its line in the history the model is shown.
        var stepID: UUID?
    }

    enum Kind: Equatable, Sendable {
        /// Makes, opens or closes something. When the screen did not change it may have been lost, and may be tried again.
        case onceIfItWorked
        /// Sends, pays or deletes: never again on a guess, whatever the screen shows.
        case once
    }

    /// `before`: the steps of this turn that worked before `last`, oldest first. When the words say how many, that many
    /// run and no more, even with other steps in between; when they ask for one, only the repetition right away is refused.
    static func refuses(
        _ action: Action, scene: StepScene, focusTakesText: Bool, after last: Worked?, before: [Worked] = [], round: Int,
        request: String, on system: HostSystem = .current
    ) -> Bool {
        guard let last, let kind = kind(of: action, scene: scene, focusTakesText: focusTakesText, on: system),
              let asked = timesAsked(request) else { return false }
        // "Marca o arroz e o feijão": the second box may come to stand where the first one was.
        if isBox(scene), clauses(of: request).count > 1 { return false }
        let repeatsLast = isSame(action, scene, last)
        // "Apagar" in the dialog that "Apagar" opened answers it: it is still the first one.
        if repeatsLast, scene.isInDialog, !last.scene.isInDialog { return false }
        guard asked > 1 else { return repeatsLast && last.round < round && (kind == .once || last.changedScreen) }
        var done = 0
        var previous: Worked?
        for step in before + [last] {
            defer { previous = step }
            guard isSame(action, scene, step), kind == .once || step.changedScreen else { continue }
            if step.scene.isInDialog, let previous, !previous.scene.isInDialog, isSame(action, scene, previous) { continue }
            done += 1
        }
        return done >= asked
    }

    /// The same plain key, alone in this many answers of the model in a row, is a request already done.
    static let sameKeyRounds = 3

    /// Whether the model only presses, answer after answer, the key it already pressed. Not when the words say how many
    /// times; "desce 5 páginas" gets its five. Nor while the screen changes and the words ask to look for something ("desce
    /// até achar o preço"): there the limit is the turn's own (`maxStepsPerTurn`), which says that it stopped. `worked`: the steps of this turn, oldest first, up to answer `round`.
    static func onlyRepeatsAKey(_ worked: [Worked], round: Int, request: String) -> Bool {
        guard let last = worked.last, last.round == round, case let .press(combo) = last.action, combo.modifiers.isEmpty,
              timesAsked(request) ?? 1 == 1,
              !last.changedScreen || !words(request).contains(where: searchingWords.contains) else { return false }
        let needed = max(sameKeyRounds, linesOrPages(in: clauses(of: request)) ?? 0)
        let presses = worked.suffix(needed)
        return presses.count == needed && worked.dropLast(needed).last?.round != round - needed + 1
            && zip(presses, (round - needed + 1)...).allSatisfy { $0.byModel && $0.action == last.action && $0.round == $1 }
    }

    static func kind(of action: Action, scene: StepScene, focusTakesText: Bool, on system: HostSystem = .current) -> Kind? {
        switch action {
        case .openApplication, .openURL:
            return .onceIfItWorked
        case let .press(combo):
            let modifiers = Set(combo.modifiers)
            // What deletes an item there is Del, and Ctrl+D in the Explorer and in the mail.
            if system == .windows, !focusTakesText, combo.mayDelete(on: system) { return .once }
            guard modifiers.contains(.command) else {
                return combo.key == "delete" && modifiers.isEmpty && !focusTakesText ? .once : nil
            }
            if ["n", "t", "w", "q", "v"].contains(combo.key) { return .onceIfItWorked }
            return combo.key == "return" || combo.key == "delete" && !focusTakesText ? .once : nil
        case .click(.element, .left, _), .performElementAction:
            // The tab just chosen is the one in front: choosing it again is never what is left. A box pressed again is as it was.
            if scene.targetRole == .tab || isBox(scene) { return .onceIfItWorked }
            guard let role = scene.targetRole, [.button, .menuItem, .link].contains(role), let name = scene.targetName else { return nil }
            let asked = ConfirmationCategoryPolicy.requestedCategories(in: name)
            if !asked.isDisjoint(with: [.sendOrPublish, .payOrBuy, .deleteRecoverably, .deletePermanently]) { return .once }
            return words(name).first.map(makingWords.contains) == true ? .onceIfItWorked : nil
        case .typeText:
            return .onceIfItWorked
        default:
            return nil
        }
    }

    private static func isBox(_ scene: StepScene) -> Bool { scene.targetRole == .checkbox || scene.targetRole == .radio }

    private static func isSame(_ action: Action, _ scene: StepScene, _ last: Worked) -> Bool {
        switch (action, last.action) {
        case (.click(.element, _, _), .click(.element, _, _)), (.click(.element, _, _), .performElementAction),
             (.performElementAction, .click(.element, _, _)), (.performElementAction, .performElementAction):
            // The number of an element is another one on every screen: the same control is told by its name. A box is told by
            // its place: "Mark as completed" is "Mark as incomplete" once pressed, and a list has the same name on every box.
            guard scene.targetRole == last.scene.targetRole else { return false }
            if isBox(scene) { return PlannerRoundPolicy.isSamePlace(scene.targetFrame, last.scene.targetFrame) }
            return scene.targetName != nil && scene.targetName == last.scene.targetName
        case let (.typeText(text, _), .typeText(typed, _)):
            return text == typed && scene.targetRole == last.scene.targetRole && scene.targetName == last.scene.targetName
                // A field may grow with what is written in it, but its corner stays.
                && PlannerRoundPolicy.isSameCorner(scene.targetFrame, last.scene.targetFrame)
        default:
            return action == last.action
        }
    }

    /// How many times the words ask for the same step; nil when they ask for several without saying how many. Known: one
    /// number of things ("duas abas", "três vezes"), the same thing asked again ("abre uma aba e depois abre uma aba"), one
    /// thing after another ("esse e o próximo", "a primeira e a segunda", "isso, e isso também"). Two of those together, a
    /// number of something else or a plural ("apaga os rascunhos") is several: refusing a wanted step costs more. A plural
    /// further on ("uma aba com os preços") says nothing of how many tabs, and neither does one that is only written. A
    /// number with its unit ("10 segundos", "50 reais") measures and counts nothing; lines and pages may be the things.
    static func timesAsked(_ request: String) -> Int? {
        let clauses = clauses(of: request)
        let words = clauses.flatMap(\.words)
        let pairs = zip(words, words.dropFirst())
        if words.contains(where: severalWords.contains) || pairs.contains(where: {
            $0 == "de" && $1 == "novo" || moreWords.contains($0) && oneWords.contains($1) || $0 == "1" && $1 == "more"
        }) { return nil }

        if linesOrPages(in: clauses) != nil { return nil }

        var things = 1, repeated = 1
        for (index, clause) in clauses.enumerated() where index > 0 {
            guard let first = clause.words.first else { continue }
            // "manda oi pra Ana e pro Caio".
            if clause.isJoined, prepositions.contains(first) { return nil }
            let listsContent = clauses[index - 1].words.contains(where: contentWords.contains)
            if pluralWords.contains(first), !listsContent { return nil }
            if namesAnother(clause.words), !listsContent || articles.contains(first) { things += 1 }
        }
        for clause in clauses {
            guard let verb = clause.words.first else { continue }
            let said = Set(clause.words.dropFirst())
            let alike = clauses.filter { other in
                guard let start = other.words.firstIndex(of: verb) else { return false }
                let object = other.words[(start + 1)...]
                return !said.subtracting(smallWords).isDisjoint(with: object)
                    || namesAnother(Array(object)) && namesAnother(Array(clause.words.dropFirst()))
            }
            repeated = max(repeated, alike.count)
        }
        // Said without a pause: "a primeira a segunda e a terceira".
        if things > 1 { things = max(things, words.count { orderWords.contains($0) || demonstratives.contains($0) }) }

        let plurals = clauses.filter { actsOnPlural($0.words) }
        let numbers = words.compactMap { doubleWords.contains($0) ? 2 : Int($0).flatMap { $0 > 1 ? $0 : nil } }
        if let number = numbers.first {
            guard numbers.count == 1, things == 1, repeated == 1,
                  let counted = clauses.first(where: { countsWhatIsDone($0.words) }),
                  clauses.count(where: { $0.words.contains(counted.words[0]) }) == 1,
                  plurals.allSatisfy({ $0.words == counted.words }) else { return nil }
            return number
        }
        guard plurals.isEmpty, !words.contains(where: timesWords.contains), things == 1 || repeated == 1 else { return nil }
        return max(things, repeated)
    }

    private struct Clause {
        var words: [String]
        /// After "e", "depois": a comma alone may only be a pause.
        var isJoined: Bool
    }

    private static func clauses(of request: String) -> [Clause] {
        var clauses: [Clause] = []
        for piece in withoutWrittenMeasures(request).split(whereSeparator: { ",;".contains($0) }) {
            var clause = Clause(words: [], isJoined: false)
            for word in withoutMeasures(words(String(piece))) where !alsoWords.contains(word) {
                if joiningWords.contains(word) {
                    if !clause.words.isEmpty { clauses.append(clause) }
                    clause = Clause(words: [], isJoined: true)
                } else {
                    clause.words.append(word)
                }
            }
            if !clause.words.isEmpty { clauses.append(clause) }
        }
        return clauses
    }

    /// Measures told by a sign or an abbreviation, which the words lose: "R$ 1.250,50", "10%", "1h30", "10s".
    private static func withoutWrittenMeasures(_ request: String) -> String {
        let number = #"\d+(?:[.,]\d+)*"#
        var text = request.replacingOccurrences(of: "e-mail", with: "email", options: .caseInsensitive)
        for measure in [#"(?:\bR|\bUS)?[$€£]\s*"# + number, number + #"\s*%"#, #"\b\d+\s*h(?:\s*\d+)?(?:\s*min)?\b"#,
                        #"\b"# + number + #"\s*(?:s|seg|min|ms)\b"#] {
            text = text.replacingOccurrences(of: measure, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        // "1,5 hora": the comma parts no clause.
        return text.replacingOccurrences(of: #"\b(\d+)(?:[.,]\d+)+\b"#, with: "$1", options: .regularExpression)
    }

    /// Without "10 segundos", "10 ou 15 minutos", "10 por cento", nor the lines and pages something has ("uma nota de 3 linhas").
    private static func withoutMeasures(_ words: [String]) -> [String] {
        var kept: [String] = []
        var index = 0
        while index < words.count {
            var end = index + 1
            if Int(words[index]) != nil {
                if end + 1 < words.count, ["ou", "or", "a", "to"].contains(words[end]), Int(words[end + 1]) != nil { end += 2 }
                if end + 1 < words.count, words[end] == "por", words[end + 1] == "cento" { end += 1 }
                if end < words.count, measureUnits.contains(words[end])
                    || lineUnits.contains(words[end]) && kept.contains(where: prepositions.contains) {
                    index = end + 1
                    continue
                }
            }
            kept.append(words[index])
            index += 1
        }
        return kept
    }

    /// How many lines or pages the verb acts on: "apaga 3 linhas", "desce 5 páginas".
    private static func linesOrPages(in clauses: [Clause]) -> Int? {
        for clause in clauses {
            for (number, unit) in zip(clause.words, clause.words.dropFirst()) where lineUnits.contains(unit) {
                if let count = Int(number), count > 1 { return count }
            }
        }
        return nil
    }

    /// "o próximo", "a segunda", "isso", "this one": one more thing for the verb already said.
    private static func namesAnother(_ words: [String]) -> Bool {
        guard let first = words.first else { return false }
        if demonstratives.contains(first) { return true }
        return articles.contains(first) && words.count > 1 && orderWords.contains(words[1])
    }

    /// Whether the number of the clause is of what the verb acts on ("cria 3 pastas", "aperta 2 vezes"), not of something
    /// further on ("uma aba com 3 textos").
    private static func countsWhatIsDone(_ clause: [String]) -> Bool {
        guard let verb = clause.first, !writingWords.contains(verb) else { return false }
        func counts(_ word: String) -> Bool { doubleWords.contains(word) || (Int(word) ?? 0) > 1 }
        if zip(clause, clause.dropFirst()).contains(where: { counts($0) && timesWords.contains($1) }) { return true }
        return clause.dropFirst().prefix { !prepositions.contains($0) }.contains(where: counts) || clause.contains("twice")
    }

    /// Whether what follows the verb, before any preposition, is a plural.
    private static func actsOnPlural(_ clause: [String]) -> Bool {
        guard let verb = clause.first, !writingWords.contains(verb) else { return false }
        let object = clause.dropFirst().prefix { !prepositions.contains($0) }
        // "Mark the first one as done": there "as" is the English word. The article has a plural, or a number, right after it.
        if object.indices.contains(where: { index in
            let next = object[(index + 1)...].first ?? ""
            return pluralWords.contains(object[index]) && (object[index] != "as" || next.hasSuffix("s") || Int(next) != nil)
        }) { return true }
        // "the old drafts": English marks the plural only in the noun.
        return object.indices.contains { index in
            ["the", "my", "his", "her", "our", "their"].contains(object[index])
                && object[(index + 1)...].prefix(2).contains { $0.count > 3 && $0.hasSuffix("s") && !$0.hasSuffix("ss") }
        }
    }

    /// The round after a refused step is told what happened. The line carries sizes, never typed text.
    static func note(for action: Action, request: String) -> String {
        let line = ActionJournal.sanitizedActionLine(for: action) ?? LoopDiagnostics.verb(of: action)
        let asked = timesAsked(request) ?? 1
        let why = asked > 1
            ? "it already ran \(asked) times in <history>, which is how many the request asks for."
            : "it repeats the last step of <history>, which worked, and the request asks for it once."
        return "Your step \(line) did not run: \(why) Write only what is left, from this screen; if nothing is left, "
            + "write only done."
    }

    private static func words(_ text: String) -> [String] { TextNormalizer.words(TextNormalizer.normalize(text)) }

    private static let makingWords: Set<String> = ["novo", "nova", "criar", "cria", "adicionar", "adiciona", "new", "create", "add"]

    private static let searchingWords: Set<String> = [
        "ate", "procura", "procure", "procurar", "procurando", "acha", "ache", "achar", "encontra", "encontre", "encontrar", "localiza", "localize",
        "until", "till", "find", "look", "locate",
    ]
    private static let severalWords: Set<String> = [
        "varios", "varias", "todos", "todas", "cada", "novamente", "outro", "outra", "outros", "outras", "vez", "uns", "umas",
        "several", "all", "each", "every", "again", "another", "these", "those",
    ]
    private static let doubleWords: Set<String> = ["ambos", "ambas", "both", "twice"]
    private static let measureUnits: Set<String> = [
        "segundo", "segundos", "minuto", "minutos", "hora", "horas", "porcento", "cento", "real", "reais", "centavo", "centavos",
        "dolar", "dolares", "euro", "euros", "grau", "graus", "second", "seconds", "minute", "minutes", "hour", "hours", "percent",
        "dollar", "dollars", "cents", "degree", "degrees",
    ]
    private static let lineUnits: Set<String> = ["linha", "linhas", "pagina", "paginas", "line", "lines", "page", "pages"]
    private static let timesWords: Set<String> = ["vezes", "times"]
    private static let alsoWords: Set<String> = ["tambem", "also", "too"]
    private static let articles: Set<String> = ["o", "a", "the"]
    private static let demonstratives: Set<String> = [
        "esse", "essa", "este", "esta", "isso", "isto", "aquele", "aquela", "aquilo", "this", "that",
    ]
    /// What comes after them is what the thing is about or holds, not another thing.
    private static let contentWords: Set<String> = ["com", "sobre", "que", "with", "about", "that", "called"]
    private static let moreWords: Set<String> = ["mais", "more"]
    private static let oneWords: Set<String> = ["um", "uma", "one", "1"]
    private static let pluralWords: Set<String> = ["os", "as", "esses", "essas", "estes", "estas", "meus", "minhas", "seus", "suas"]
    private static let joiningWords: Set<String> = ["e", "depois", "and", "then"]
    private static let orderWords: Set<String> = [
        "primeiro", "primeira", "segundo", "segunda", "terceiro", "terceira", "quarto", "quarta", "quinto", "quinta",
        "proximo", "proxima", "seguinte", "ultimo", "ultima", "first", "second", "third", "fourth", "fifth", "next", "last",
    ]
    private static let prepositions: Set<String> = [
        "com", "de", "do", "da", "dos", "das", "em", "no", "na", "nos", "nas", "pra", "pro", "pras", "pros", "para", "por", "sobre",
        "que", "ate", "sem", "with", "of", "in", "on", "at", "to", "for", "from", "about", "that", "called",
    ]
    /// What they are followed by is a text, however many things it names.
    private static let writingWords: Set<String> = [
        "escreve", "escreva", "escrever", "digita", "digite", "anota", "anote", "write", "type",
    ]
    private static let smallWords: Set<String> = prepositions.union(["o", "a", "um", "uma", "esse", "essa", "the", "an", "this", "that"])
}
