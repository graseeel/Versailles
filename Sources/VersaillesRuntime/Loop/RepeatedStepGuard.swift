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
        /// The planner answer it came from. Within one answer the model wrote the repetition on purpose.
        var round: Int
    }

    enum Kind: Equatable, Sendable {
        /// Makes, opens or closes something. When the screen did not change it may have been lost, and may be tried again.
        case onceIfItWorked
        /// Sends, pays or deletes: never again on a guess, whatever the screen shows.
        case once
    }

    static func refuses(_ action: Action, scene: StepScene, focusTakesText: Bool, after last: Worked?, round: Int, request: String) -> Bool {
        guard let last, last.round < round, isSame(action, scene, last),
              let kind = kind(of: action, scene: scene, focusTakesText: focusTakesText),
              kind == .once || last.changedScreen else { return false }
        return !asksForSeveral(request)
    }

    static func kind(of action: Action, scene: StepScene, focusTakesText: Bool) -> Kind? {
        switch action {
        case .openApplication, .openURL:
            return .onceIfItWorked
        case let .press(combo):
            let modifiers = Set(combo.modifiers)
            guard modifiers.contains(.command) else {
                return combo.key == "delete" && modifiers.isEmpty && !focusTakesText ? .once : nil
            }
            if ["n", "t", "w", "q"].contains(combo.key) { return .onceIfItWorked }
            return combo.key == "return" || combo.key == "delete" && !focusTakesText ? .once : nil
        case .click(.element, .left, _), .performElementAction:
            // The tab just chosen is the one in front: choosing it again is never what is left.
            if scene.targetRole == .tab { return .onceIfItWorked }
            guard let role = scene.targetRole, [.button, .menuItem, .link].contains(role), let name = scene.targetName else { return nil }
            let asked = ConfirmationCategoryPolicy.requestedCategories(in: name)
            if !asked.isDisjoint(with: [.sendOrPublish, .payOrBuy, .deleteRecoverably, .deletePermanently]) { return .once }
            return words(name).first.map(makingWords.contains) == true ? .onceIfItWorked : nil
        default:
            return nil
        }
    }

    private static func isSame(_ action: Action, _ scene: StepScene, _ last: Worked) -> Bool {
        switch (action, last.action) {
        case (.click(.element, _, _), .click(.element, _, _)), (.click(.element, _, _), .performElementAction),
             (.performElementAction, .click(.element, _, _)), (.performElementAction, .performElementAction):
            // The number of an element is another one on every screen: the same control is told by its name.
            return scene.targetName != nil && scene.targetName == last.scene.targetName && scene.targetRole == last.scene.targetRole
        default:
            return action == last.action
        }
    }

    /// Whether the words ask for more than one, or for it again: a number, "outra", "de novo"; a second object ("e o
    /// próximo", "e pro Caio"); the same thing asked twice ("abre uma aba e depois abre uma aba"); or a plural that is what
    /// the verb acts on ("apaga os rascunhos"). A plural further on ("uma aba com os preços") says nothing of how many
    /// tabs, and neither does one that is only written.
    static func asksForSeveral(_ request: String) -> Bool {
        let words = words(request.replacingOccurrences(of: "e-mail", with: "email", options: .caseInsensitive))
        if words.contains(where: { severalWords.contains($0) || (Int($0) ?? 0) > 1 }) { return true }
        let pairs = Array(zip(words, words.dropFirst()))
        if pairs.contains(where: { $0 == "de" && $1 == "novo" || moreWords.contains($0) && oneWords.contains($1)
            || $0 == "one" && $1 == "more" }) { return true }
        let clauses = words.split { joiningWords.contains($0) }.map(Array.init)
        for (index, clause) in clauses.enumerated() {
            if index > 0, let first = clause.first {
                if prepositions.contains(first) { return true }
                if ["o", "a", "the"].contains(first), clause.count > 1, followingWords.contains(clause[1]) { return true }
                let said = Set(clause.dropFirst()).subtracting(smallWords)
                if clauses[..<index].contains(where: { $0.first == first && !said.isDisjoint(with: $0.dropFirst()) }) { return true }
            }
            if actsOnPlural(clause) { return true }
        }
        return false
    }

    /// Whether what follows the verb, before any preposition, is a plural.
    private static func actsOnPlural(_ clause: [String]) -> Bool {
        guard let verb = clause.first, !writingWords.contains(verb) else { return false }
        let object = clause.dropFirst().prefix { !prepositions.contains($0) }
        if object.contains(where: pluralWords.contains) { return true }
        // "the old drafts": English marks the plural only in the noun.
        return object.indices.contains { index in
            ["the", "my", "his", "her", "our", "their"].contains(object[index])
                && object[(index + 1)...].prefix(2).contains { $0.count > 3 && $0.hasSuffix("s") && !$0.hasSuffix("ss") }
        }
    }

    /// The round after a refused step is told what happened. The line carries sizes, never typed text.
    static func note(for action: Action) -> String {
        let line = ActionJournal.sanitizedActionLine(for: action) ?? LoopDiagnostics.verb(of: action)
        return "Your step \(line) did not run: it repeats the last step of <history>, which worked, and the request asks "
            + "for it once. Write only what is left, from this screen; if nothing is left, write only done."
    }

    private static func words(_ text: String) -> [String] { TextNormalizer.words(TextNormalizer.normalize(text)) }

    private static let makingWords: Set<String> = ["novo", "nova", "criar", "cria", "adicionar", "adiciona", "new", "create", "add"]

    private static let severalWords: Set<String> = [
        "dois", "duas", "tres", "quatro", "cinco", "seis", "sete", "oito", "nove", "dez", "varios", "varias", "todos", "todas",
        "ambos", "ambas", "cada", "vezes", "novamente", "outro", "outra", "outros", "outras", "vez", "uns", "umas",
        "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "several", "both", "all", "each", "every", "times",
        "twice", "again", "another", "these", "those",
    ]
    private static let moreWords: Set<String> = ["mais", "more"]
    private static let oneWords: Set<String> = ["um", "uma", "one"]
    private static let pluralWords: Set<String> = ["os", "as", "esses", "essas", "estes", "estas", "meus", "minhas", "seus", "suas"]
    private static let joiningWords: Set<String> = ["e", "depois", "and", "then"]
    private static let followingWords: Set<String> = [
        "proximo", "proxima", "seguinte", "segundo", "segunda", "terceiro", "terceira", "ultimo", "ultima",
        "next", "second", "third", "last",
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
