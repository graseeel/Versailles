import Foundation

/// Clicks and keys that run without a question although the gate would ask (voice test of 21/12/2026, 15h25:
/// the click on a video and the Space that plays it each asked).
///
/// It covers only steps the classifier ties to no kind of action:
/// - a click or `AXPress` on a known, enabled control that shows no words, on an ordinary surface;
/// - a plain key (Space, arrows, letters), also when the focused element cannot be read;
/// - a common shortcut (`CommonActionPolicy.isCommonShortcut`).
///
/// Sending, closing, quitting, copying and pasting are never decided here, whatever the focus: they belong to
/// `ConfirmationCategoryPolicy`, which lets them run when the person's own words asked for them. A step with
/// any reason of its own (send, payment, data loss, install...) is refused by the same rule.
enum EverydayActionPolicy {
    /// Whether `step`, which the gate would confirm, runs without a question.
    ///
    /// - Parameter strongContamination: an injection signal or any contamination stronger than screen reading.
    static func runsWithoutQuestion(
        _ step: ActionStep,
        risk: RiskLevel,
        reasons: [SafetyReason],
        context: SafetyContext,
        strongContamination: Bool
    ) -> Bool {
        let target = context.target
        guard step.origin != .untrusted, !strongContamination,
              target.app != nil,
              !target.isShellSurface,
              !target.isSystemSettingsSurface,
              !target.isPasswordManagerSurface,
              !target.isSystemSecurityDialog,
              !target.isOwnConfirmationUI,
              !SafetyTextAnalysis.isSecureTextField(target),
              !target.isFocusedElementSecure else { return false }

        let own = Set(reasons).subtracting([.contaminatedSession])
        switch step.action {
        case .click:
            return risk == .low && own.isEmpty && isHarmlessControl(target)
        case let .performElementAction(_, name):
            return SafetyTextAnalysis.normalized(name) == "axpress"
                && risk == .low && own.isEmpty && isHarmlessControl(target)
        case let .press(combo):
            // An unknown focus is the only thing that may be wrong with the key.
            return own.isSubset(of: [.unknownTarget]) && isHarmlessKey(combo, context: context)
        default:
            return false
        }
    }

    /// A known control in no sensitive flow whose label, if any, says nothing risky. In a conversation an
    /// unnamed button may be Send, so it keeps its question.
    private static func isHarmlessControl(_ target: TargetContext) -> Bool {
        guard let element = target.element, target.sensitiveFlows.isEmpty else { return false }
        let label = SafetyTextAnalysis.visibleLabel(element)
        guard !label.isEmpty, !label.contains(where: { $0.isLetter || $0.isNumber }) else { return true }
        // A label made only of symbols does say something ("✈" sends, "🗑" deletes): only player marks pass.
        return label.unicodeScalars.allSatisfy {
            playerSymbols.contains($0) || $0.properties.isWhitespace || $0.properties.isVariationSelector
        }
    }

    private static let playerSymbols = Set("▶►⏵⏸⏯⏹⏺⏭⏮⏩⏪🔇🔈🔉🔊⛶".unicodeScalars)

    private static func isHarmlessKey(_ combo: KeyCombo, context: SafetyContext) -> Bool {
        let target = context.target
        let isShortcut = CommonActionPolicy.isCommonShortcut(combo, in: target.app, webPage: target.isWebPage)
        let isNavigation = navigationKeys.contains(combo.key) && combo.modifiers.isSubset(of: [.shift])
        // Moving around or finding something in a conversation sends nothing.
        if isShortcut || isNavigation { return target.sensitiveFlows.isSubset(of: [.messaging]) }

        // Return sends or submits and Delete deletes. Digits keep their question so that a card number cannot
        // be keyed one digit at a time into a field nobody could read.
        guard combo.modifiers.isSubset(of: [.shift]), target.sensitiveFlows.isEmpty,
              !["return", "enter", "delete", "forward-delete"].contains(combo.key),
              !combo.key.allSatisfy(\.isNumber) else { return false }
        // Space on a focused control presses it, so it is judged as that click.
        if combo.key == "space", let element = target.element, !textRoles.contains(element.role) {
            let click = RiskClassifier.classifyClickLike(context: context)
            return click.0 == .low && click.1.isEmpty && isHarmlessControl(target)
        }
        return true
    }

    private static let navigationKeys: Set<String> = [
        "up", "down", "left", "right", "page-up", "page-down", "home", "end", "tab", "escape",
    ]
    private static let textRoles: Set<ElementRole> = [.textField, .textArea, .comboBox]
}
