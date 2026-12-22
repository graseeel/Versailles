import Foundation

/// Formats safety decisions for local logs without carrying action payloads or secret values.
public enum SafetyLogFormatter {
    private static let previewLimit = 300

    /// One line for the log of the app when the gate asks or refuses: what it decided and on what kind of thing. Nothing
    /// of the screen, of the request or of the action's content is in it, not even the key pressed.
    public static func decisionLine(for evaluation: SafetyEvaluation, step: ActionStep, element: ScreenElement?) -> String {
        let (kind, target) = shape(of: step.action)
        var parts = [
            "gate verdict=\(evaluation.verdict.rawValue)", "risk=\(evaluation.risk.rawValue)",
            "reasons=\(evaluation.reasons.isEmpty ? "none" : evaluation.reasons.map(\.rawValue).joined(separator: ","))",
            "origin=\(step.origin.rawValue)", "action=\(kind)", "target=\(target)", "role=\(element?.role.rawValue ?? "none")",
        ]
        if let element {
            parts.append("enabled=\(element.isEnabled)")
            parts.append("named=\(ConfirmationQuestion.name(of: element) != nil)")
        }
        return parts.joined(separator: " ")
    }

    private static func shape(of action: Action) -> (kind: String, target: String) {
        func place(_ target: ActionTarget?) -> String {
            switch target {
            case .element?: return "element"
            case .point?: return "point"
            case .focused?, nil: return "focus"
            }
        }
        switch action {
        case let .click(target, _, _): return ("click", place(target))
        case let .scroll(target, _, _): return ("scroll", place(target))
        case let .typeText(_, target): return ("type", place(target))
        case .press: return ("press", "focus")
        case .setValue: return ("setValue", "element")
        case .performElementAction: return ("elementAction", "element")
        case .drag: return ("drag", "point")
        case .moveMouse: return ("moveMouse", "point")
        case .openApplication: return ("openApplication", "none")
        case .openURL: return ("openURL", "none")
        case .activate: return ("activate", "none")
        case .wait: return ("wait", "none")
        }
    }

    /// Returns a single-line payload-free summary of one evaluation.
    public static func redactedSummary(for evaluation: SafetyEvaluation, step: ActionStep) -> String {
        let redactedSummary = PrivacyRedactor().redactText(evaluation.summary).text
        let truncatedSummary = String(redactedSummary.prefix(previewLimit))
        let reasons = evaluation.reasons.map(\.rawValue).joined(separator: ",")
        let action = SafetyTextAnalysis.actionDescription(step.action)
        return "verdict=\(evaluation.verdict.rawValue) risk=\(evaluation.risk.rawValue) origin=\(step.origin.rawValue) action=\(action) reasons=[\(reasons)] summary=\"\(truncatedSummary)\""
    }
}
