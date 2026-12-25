import Foundation

/// A step that does only what the person said not to do: "escreve que estou chegando, mas ainda não manda", and the model goes on to press
/// "Enviar". There is nothing to ask: they have already answered.
public enum RefusedStep {
    /// `reasons`: why the gate would ask. A sign of orders in the screen, or a step that nobody asked for, keeps the question.
    public static func isRefused(_ step: ActionStep, on target: ScreenElement?, reasons: [SafetyReason], requestText: String?) -> Bool {
        // A text with a Return at its end writes too, and "Responder" may only open where to write.
        guard step.origin != .untrusted, presses(step.action), !OpeningButton.mayOpen(target) else { return false }
        let own = Set(reasons).subtracting([.contaminatedSession])
        let act: RequestIntent.Act? = switch own {
        case [.send], [.submit], [.send, .submit]: .send
        case [.payment], [.purchase], [.payment, .purchase]: .pay
        default: nil
        }
        return act.map(RequestIntent(requestText).refused.contains) == true
    }

    private static func presses(_ action: Action) -> Bool {
        if case .press = action { return true }
        return ConfirmationCategoryPolicy.isClickLike(action)
    }
}
