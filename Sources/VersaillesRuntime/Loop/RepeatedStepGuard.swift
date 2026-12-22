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

    /// Whether the words ask for more than one, or for it again. In doubt they do: refusing a wanted step costs more.
    static func asksForSeveral(_ request: String) -> Bool {
        let words = words(request)
        if words.contains(where: { severalWords.contains($0) || (Int($0) ?? 0) > 1 }) { return true }
        if zip(words, words.dropFirst()).contains(where: { $0 == "de" && $1 == "novo" }) { return true }
        // "the old drafts": English marks the plural only in the noun.
        return words.indices.contains { index in
            ["the", "my", "all", "his", "her", "our", "their"].contains(words[index])
                && words[(index + 1)...].prefix(2).contains { $0.count > 3 && $0.hasSuffix("s") && !$0.hasSuffix("ss") }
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
        "ambos", "ambas", "cada", "vezes", "novamente", "outro", "outra", "outros", "outras", "mais", "vez", "os", "as", "uns", "umas",
        "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "several", "both", "all", "each", "every", "times",
        "twice", "again", "another", "more", "these", "those",
    ]
}
