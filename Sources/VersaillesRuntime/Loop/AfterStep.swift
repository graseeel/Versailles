import Foundation
import VersaillesCore

/// What is waited for after a step of a plan that was decided whole.
enum AfterStep {
    /// The full wait and a new reading.
    case reobserve
    /// The next step needs no element: only the conditions it needs (`Observer.readiness`).
    case awaitReady(next: Action)
    /// This step and the next are the system's own keys ("aumenta o volume" is several): nothing on screen to wait for.
    case goOn
    /// Nothing comes after: the request ends, and the screen is read behind it.
    case verifyBehind

    /// Only the person's own local plan: a step a model chose keeps the full reading.
    init(after step: ActionStep, next: ActionStep?) {
        guard step.origin == .fastPath else {
            self = .reobserve
            return
        }
        guard let next else {
            self = .verifyBehind
            return
        }
        if case let .press(key) = step.action, case let .press(following) = next.action, next.origin == .fastPath,
           SuspiciousPagePolicy.isSystemKey(key), SuspiciousPagePolicy.isSystemKey(following) {
            self = .goOn
            return
        }
        // Only right after an application was opened or brought forward: after a key that opens a window or a page,
        // the old field may still have the focus.
        let brings = switch step.action {
        case .openApplication, .activate: true
        default: false
        }
        self = brings && next.origin == .fastPath && Self.needsNoElement(next.action)
            ? .awaitReady(next: next.action) : .reobserve
    }

    /// A shortcut that neither sends nor deletes nor pastes, typing into whatever has the focus, or an address.
    static func needsNoElement(_ action: Action) -> Bool {
        switch action {
        case let .press(combo):
            combo.targetsFrontApplication && !DeletingKeyGuard.deletes(combo)
                && ![KeyName.return.rawValue, KeyName.space.rawValue, "v", "x"].contains(combo.key)
        case let .typeText(text, target):
            (target == nil || target == .focused) && !text.contains(where: \.isNewline)
        case .openURL:
            true
        default:
            false
        }
    }
}
