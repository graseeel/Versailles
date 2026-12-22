import VersaillesCore
import VersaillesPlatform

/// Why a step cannot be carried out, known from the approval alone and before anyone is asked.
///
/// The executor refuses the same cases on its own, against the live screen. This exists so that a person is
/// never asked to confirm something that is then refused.
struct StepRefusal: Equatable, Sendable {
    /// For the journal and the planner.
    let reason: String
    /// For the person, in their language.
    let userMessage: String

    /// - Parameters:
    ///   - target: the element approved for the step; nil when none is known.
    ///   - application: the application in front when the step was checked.
    static func check(_ action: Action, target: ScreenElement?, application: AppRef?) -> StepRefusal? {
        if case let .typeText(text, _) = action, ControlCharacterPolicy.containsForbidden(text) {
            return StepRefusal(
                reason: ActionExecutor.controlCharacterReason,
                userMessage: ControlCharacterPolicy.refusal
            )
        }
        // B: text, or a paste, needs an application to check against the one in front.
        if let target, target.app == nil {
            switch action {
            case .typeText:
                return StepRefusal(
                    reason: noApplicationReason,
                    userMessage: appText("Não sei de qual app é esse campo, então não digitei nada.", "I don't know which app this field belongs to, so I didn't type anything.")
                )
            case let .press(combo) where combo.isPaste:
                return StepRefusal(
                    reason: noApplicationReason,
                    userMessage: appText("Não sei de qual app é esse campo, então não colei nada.", "I don't know which app this field belongs to, so I didn't paste anything.")
                )
            default:
                break
            }
        }
        switch action {
        case let .press(combo) where combo.targetsFrontApplication:
            guard application == nil else { return nil }
            return StepRefusal(
                reason: "No application known to be in front",
                userMessage: appText("Não sei qual app está na frente, então não usei o atalho.", "I don't know which app is in front, so I didn't use the shortcut.")
            )
        case let .press(combo):
            guard target == nil else { return nil }
            return unknownFocus(combo.isPaste
                ? appText("Não sei em qual campo colar. Clique no campo e peça de novo.", "I don't know which field to paste into. Click the field and ask again.")
                : appText("Não sei qual campo receberia essa tecla. Clique no campo e peça de novo.", "I don't know which field would get that key. Click the field and ask again."))
        case .typeText(_, .some(.point)):
            guard target == nil else { return nil }
            return StepRefusal(
                reason: "No element found at the point to type into",
                userMessage: appText("Não encontrei um campo nesse ponto, então não digitei nada.", "I couldn't find a field at that point, so I didn't type anything.")
            )
        case .typeText(_, .none), .typeText(_, .some(.focused)):
            guard target == nil else { return nil }
            return unknownFocus(appText("Não sei em qual campo digitar. Clique no campo e peça de novo.", "I don't know which field to type in. Click the field and ask again."))
        case .scroll(.focused, _, _):
            // The area chosen for it (`ScrollAreaChooser`); nil only with no window to scroll.
            guard target == nil else { return nil }
            return StepRefusal(reason: "Nothing to scroll in front", userMessage: appText("Não achei o que rolar aqui.", "I couldn't find anything to scroll here."))
        case .click(.focused, _, _):
            guard let target else {
                return unknownFocus(appText("Não sei qual controle está em foco, então não fiz nada.", "I don't know which control is focused, so I didn't do anything."))
            }
            return target.refusesClicks ? disabled(target) : nil
        case .click(.element, _, _), .scroll(.element, _, _):
            return target.flatMap { $0.refusesClicks ? disabled($0) : nil }
        case .typeText(_, .some(.element)), .setValue:
            return target.flatMap(disabled)
        default:
            return nil
        }
    }

    /// N6: the query saw an element at a point of the action, but the reading handed to the planner cut it
    /// away, so nothing about it (role, state, owner's field type) was checked. The click or drag is not sent.
    /// Typing at a point is already refused for want of a known element.
    static func unseenElement(at action: Action) -> StepRefusal? {
        let reason = "An element at the point is not part of the reading"
        switch action {
        case .click(.point, _, _):
            return StepRefusal(
                reason: reason,
                userMessage: appText("Há algo nesse ponto que não consigo ler, então não cliquei.", "There's something at that point I can't read, so I didn't click.")
            )
        case .drag:
            return StepRefusal(
                reason: reason,
                userMessage: appText("Há algo nesse ponto que não consigo ler, então não arrastei.", "There's something at that point I can't read, so I didn't drag.")
            )
        default:
            return nil
        }
    }

    private static let noApplicationReason = "No application known for the approved field"

    private static func unknownFocus(_ userMessage: String) -> StepRefusal {
        StepRefusal(reason: "No focused element available", userMessage: userMessage)
    }

    private static func disabled(_ target: ScreenElement) -> StepRefusal? {
        guard !target.isEnabled else { return nil }
        return StepRefusal(
            reason: "Element is disabled: \(target.id.rawValue)",
            userMessage: appText("Esse controle está desativado agora, então não fiz nada.", "That control is turned off right now, so I didn't do anything.")
        )
    }
}

extension KeyCombo {
    var isPaste: Bool { key == "v" && modifiers.contains(.command) }

    /// A shortcut such as Cmd+W is handled by the application in front, wherever its focus is. Shift and
    /// Option alone compose characters, and a paste writes text, so those are aimed at the focused field. A
    /// deleting key (Cmd+Delete moves the selected file to the Trash) acts on what has the focus, so it goes only to
    /// the element approved to take it, checked live (`DeletingKeyGuard`). A media key acts on whatever plays and
    /// never on a field, so it needs no focused element either.
    var targetsFrontApplication: Bool {
        !isPaste && !DeletingKeyGuard.deletes(self)
            && (!modifiers.isDisjoint(with: [.command, .control]) || KeyName(rawValue: key)?.isSystemKey == true)
    }
}
