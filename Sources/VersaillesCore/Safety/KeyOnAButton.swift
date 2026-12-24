import Foundation

/// The click a key stands for. Return and Space press the button in focus, alone or inside a text, and Return in a field presses the
/// button of that field. The key says nothing of what happens then, so the gate judges the click too, and the answer that stops more
/// counts.
public enum KeyOnAButton {
    /// The click `step` stands for, on the button it lands on; nil when it presses none.
    public static func click(for step: ActionStep, on target: TargetContext, requestText: String?) -> (step: ActionStep, target: TargetContext)? {
        var click = step, place = target
        if let button = target.returnButton, typesReturn(step.action) {
            place.element = button
            // "Confirmar" says no more than the key: who may have spoken is asked by `mayDoMoreThanSend`.
            if RiskClassifier.classifyClickLike(context: SafetyContext(target: place, now: .distantPast)).1 == [.submit] { return nil }
        } else if let focused = target.element, presses(step.action, focused) {
            // The "OK" of a notice answers nothing.
            if target.dialogOnlyTells, DialogPurpose.ofReturn(target) == nil, saysOnlyOK(focused) { return nil }
        } else {
            return nil
        }
        guard let id = place.element?.id else { return nil }
        click.action = .click(target: .element(id), button: .left, count: 1)
        // "Aperta o enter" says which button too: the one that whoever holds the shortcut sees ready to be pressed.
        if step.origin != .untrusted, case let .press(combo) = step.action, RequestIntent(requestText).dictates(combo) { click.origin = .user }
        return (click, place)
    }

    /// Whatever a click presses. Outside a field a text goes key by key. On a link Space only scrolls, and Shift changes nothing.
    private static func presses(_ action: Action, _ focused: ScreenElement) -> Bool {
        guard focused.role.isPressed else { return false }
        if typesReturn(action), !sendsItsForm(focused) { return true }
        guard focused.role != .link else { return false }
        return switch action {
        case let .press(combo): combo.key == "space" && combo.modifiers.isSubset(of: [.shift])
        case let .typeText(text, _): text.contains(" ")
        default: false
        }
    }

    /// Whether Return in `element` sends the form around it, like Return in a line of text: a box to tick, and a list that shows what was
    /// chosen. The button of a menu shows nothing, and there Return opens it.
    public static func sendsItsForm(_ element: ScreenElement?) -> Bool {
        switch element?.role {
        case .checkbox, .radio: true
        case .popUpButton: element?.value?.isEmpty == false
        default: false
        }
    }

    /// Return with any modifier, alone or as a line break of a text.
    public static func typesReturn(_ action: Action) -> Bool {
        switch action {
        case let .press(combo): combo.key == "return"
        case let .typeText(text, _), let .setValue(_, text): SafetyTextAnalysis.returnKeyCount(in: text) > 0
        default: false
        }
    }

    private static func saysOnlyOK(_ element: ScreenElement) -> Bool {
        let words = Set(RequestIntent.words(SafetyTextAnalysis.visibleLabel(element)))
        return !words.isEmpty && words.isSubset(of: ["ok", "okay"])
    }

    /// Of two answers about the same key, the one that stops more; between two questions, the one with more at stake, and then the
    /// one that names the button.
    static func stricter(_ key: SafetyEvaluation, _ click: SafetyEvaluation) -> SafetyEvaluation {
        let mine = strength(key.verdict), other = strength(click.verdict)
        guard mine == other else { return mine > other ? key : click }
        var question = key.risk > click.risk ? key : click
        guard question.verdict == .confirm else { return question }
        // A yes has to be enough for both.
        question.requiresPhysicalConfirmation = key.requiresPhysicalConfirmation || click.requiresPhysicalConfirmation
        question.voiceConfirmationAllowed = key.voiceConfirmationAllowed && click.voiceConfirmationAllowed
        question.voiceApproval = min(key.voiceApproval, click.voiceApproval)
        question.sessionRememberAllowed = key.sessionRememberAllowed && click.sessionRememberAllowed
        return question
    }

    private static func strength(_ verdict: SafetyVerdictKind) -> Int {
        switch verdict {
        case .allow: 0
        case .confirm: 1
        case .block: 2
        }
    }
}
