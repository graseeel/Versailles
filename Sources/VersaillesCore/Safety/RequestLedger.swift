import Foundation

/// One request releases one action of its kind, not several (21/12/2026): "manda oi pra Ana" sends one message,
/// and a second Send in the same turn asks. More than one is released when the words ask for more ("pra Ana e
/// pro Beto", "duas mensagens", "para todos", "cada um").
///
/// The gate is pure; what was already released in this turn is kept here.
public actor RequestLedger {
    enum Kind: Hashable {
        case send
        /// "Responder", "Encaminhar": usually opens the message that Send then sends, so it is counted apart.
        case openMessage
        case pay
        case close
        /// "Não salvar" belongs to the same closing.
        case discard
        case copy
        case paste
        case delete
    }

    private var turnID: UUID?
    private var released: [Kind: Int] = [:]

    public init() {}

    /// Records that the words of the request released `step`, and tells whether they still cover it.
    ///
    /// - Parameters:
    ///   - unasked: what the gate answers for the same step without the words.
    ///   - turnID: the turn of the request; the count starts over with a new one.
    public func covers(_ step: ActionStep, context: SafetyContext, unasked: SafetyEvaluation, turnID: UUID,
                       requestText: String?) -> Bool {
        if self.turnID != turnID {
            self.turnID = turnID
            released = [:]
        }
        guard let category = ConfirmationCategoryPolicy.category(
            of: step, risk: unasked.risk, reasons: unasked.reasons, context: context, bundleIdentifier: nil),
            let kind = Self.kind(of: step.action, category: category, element: context.target.element),
            let asked = RequestIntent(requestText).timesAsked(category) else { return true }
        // A site may use the same "Responder" to open the box and to send it.
        let limit = kind == .openMessage ? asked * 2 : asked
        guard released[kind, default: 0] < limit else { return false }
        released[kind, default: 0] += 1
        return true
    }

    private static func kind(of action: Action, category: ConfirmationCategory, element: ScreenElement?) -> Kind? {
        switch category {
        case .sendOrPublish:
            switch action {
            case .click, .performElementAction:
                let first = RequestIntent.words(SafetyTextAnalysis.visibleLabel(element)).first ?? ""
                return openers.contains(first) ? .openMessage : .send
            case let .typeText(text, _), let .setValue(_, text):
                return SafetyTextAnalysis.returnKeyCount(in: text) > 0 ? .send : nil
            default:
                return .send
            }
        case .payOrBuy: return .pay
        case .closeOrQuit: return ConfirmationCategoryPolicy.discards(action, element: element) ? .discard : .close
        case .copyAndPaste: return SafetyTextAnalysis.isPasteInvocation(action, element: element) ? .paste : .copy
        case .deleteRecoverably, .deletePermanently: return .delete
        case .terminalAndSystemSettings, .passwordManagersAndInstallers: return nil
        }
    }

    private static let openers = ActionVerbs.forward
        .union(ActionVerbs.forms(["responder", "comentar"])).union(["reply", "comment"])
}
