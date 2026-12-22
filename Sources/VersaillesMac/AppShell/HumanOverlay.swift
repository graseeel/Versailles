import Foundation
import VersaillesCore
import VersaillesPlatform

/// Presentation-only translation of canonical action details for the pill.
public enum HumanActionPresentation: Sendable {
    public static func detail(state: AgentState, technicalDetail: String?) -> String? {
        guard state == .acting, let technicalDetail else { return technicalDetail }
        if technicalDetail.range(of: #"^type \([0-9]+ chars\)( @\S+)?$"#, options: .regularExpression) != nil {
            return "Digitando"
        }
        if technicalDetail.range(of: #"^set-value @\S+ \([0-9]+ chars\)$"#, options: .regularExpression) != nil {
            return "Preenchendo um campo"
        }
        guard let action = Action(line: technicalDetail) else { return technicalDetail }
        return label(for: action)
    }

    private static func label(for action: Action) -> String {
        switch action {
        case let .openApplication(name):
            return "Abrindo \(name)"
        case let .activate(app):
            return "Ativando \(app.name)"
        case let .click(_, button, count):
            switch (button, count) {
            case (.left, 1): return "Clicando"
            case (.left, 2): return "Clicando duas vezes"
            case (.right, _): return "Clicando com o botão direito"
            case (.middle, _): return "Clicando com o botão do meio"
            default: return "Clicando \(count) vezes"
            }
        case .moveMouse:
            return "Movendo o cursor"
        case .drag:
            return "Arrastando"
        case .scroll:
            return "Rolando a tela"
        case .typeText:
            return "Digitando"
        case .press:
            return "Pressionando uma tecla"
        case .openURL:
            return "Abrindo um link"
        case .performElementAction:
            return "Clicando em um controle"
        case .setValue:
            return "Preenchendo um campo"
        case .wait:
            return "Aguardando"
        }
    }
}

/// Keeps technical action details in the coordinator and journal; only the pill receives Portuguese.
public struct HumanOverlay: Overlay {
    let base: any Overlay

    public init(base: any Overlay) {
        self.base = base
    }

    public func show(state: AgentState, detail: String?) async {
        await base.show(state: state, detail: HumanActionPresentation.detail(state: state, technicalDetail: detail))
    }

    public func highlight(_ rect: Rect, style: HighlightStyle) async {
        await base.highlight(rect, style: style)
    }

    public func showPointerIntent(at point: Point) async {
        await base.showPointerIntent(at: point)
    }

    public func requestConfirmation(_ request: ConfirmationRequest) async -> Bool {
        await base.requestConfirmation(request)
    }

    public func showConfirmationHint(_ text: String) async {
        await base.showConfirmationHint(text)
    }

    public func showAnswer(_ text: String, isComplete: Bool) async {
        await base.showAnswer(text, isComplete: isComplete)
    }

    public func hide() async {
        await base.hide()
    }
}
