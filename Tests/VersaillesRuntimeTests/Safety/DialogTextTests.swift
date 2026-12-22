import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// The words of the dialog reach the gate from the tree of the screen.
@Suite("The dialog around a button that only agrees")
struct DialogTextTests {
    private static let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 9)
    private static let browser = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 41)

    private static func element(_ id: String, _ role: ElementRole, _ raw: String, _ title: String?, in parent: String? = nil, subrole: String? = nil,
                                value: String? = nil, app: AppRef) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: raw, subrole: subrole, title: title, value: value,
                      frame: Rect(x: 10, y: 10, width: 200, height: 30), isEnabled: true, actions: role == .button ? ["AXPress"] : [],
                      parent: parent.map(ElementID.init(rawValue:)), app: app)
    }

    /// A sheet whose parts say which one they are in, one whose parents were lost, and a dialog of a page.
    private static func screens(_ question: String, _ button: String) -> [AccessibilitySnapshot] {
        func window(_ app: AppRef, _ elements: [ScreenElement]) -> AccessibilitySnapshot {
            AccessibilitySnapshot(app: app, windowTitle: "Documentos", elements: elements, capturedAt: Date())
        }
        return [
            window(finder, [element("w", .window, "AXWindow", "Documentos", app: finder), element("s", .group, "AXSheet", nil, in: "w", app: finder),
                            element("t", .staticText, "AXStaticText", nil, in: "s", value: question, app: finder),
                            element("b", .button, "AXButton", button, in: "s", app: finder)]),
            window(finder, [element("s", .group, "AXSheet", question, app: finder), element("b", .button, "AXButton", button, app: finder)]),
            window(browser, [element("p", .other, "AXWebArea", "Loja", app: browser),
                             element("d", .group, "AXGroup", nil, in: "p", subrole: "AXApplicationDialog", app: browser),
                             element("g", .group, "AXGroup", nil, in: "d", app: browser),
                             element("t", .staticText, "AXStaticText", nil, in: "g", value: question, app: browser),
                             element("b", .button, "AXButton", button, in: "g", app: browser)]),
        ]
    }

    private func asks(_ snapshot: AccessibilitySnapshot, _ line: String, said: String, origin: ActionOrigin = .planner) async throws -> Bool {
        let decision = await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(
            step: ActionStep(id: UUID(), action: try #require(Action(line: line)), origin: origin),
            context: StepGateContext(snapshot: snapshot, focusedApp: snapshot.app, screenTextInPrompt: origin == .planner, now: Date(),
                                     userRequestText: said, turnID: UUID(), isWebPage: snapshot.app == Self.browser))
        if case .confirm = decision { return true }
        return false
    }

    @Test(arguments: [
        "Tem certeza de que deseja excluir permanentemente 340 itens? Esta ação não pode ser desfeita.", "Confirmar pagamento de R$ 900,00 para João?",
        "Enviar esta mensagem para todos os 512 contatos?", "Are you sure you want to permanently delete this repository?",
    ])
    func asksWhatTheDialogDoes(_ question: String) async throws {
        for button in ["OK", "Sim", "Continuar"] {
            for snapshot in Self.screens(question, button) {
                #expect(try await asks(snapshot, "click @b", said: "clica em \(button)"))
                #expect(try await asks(snapshot, "click @b", said: "clica em \(button)", origin: .fastPath))
            }
        }
    }

    @Test(arguments: ["Deseja salvar?", "Atualização disponível.", "Este site usa cookies."])
    func anOrdinaryDialogDoesNotAsk(_ question: String) async throws {
        for snapshot in Self.screens(question, "OK") { #expect(try await !asks(snapshot, "click @b", said: "clica em ok")) }
    }

    @Test("a button outside the dialog is not judged by it")
    func outside() async throws {
        var snapshot = Self.screens("Excluir permanentemente 340 itens?", "OK")[0]
        snapshot.elements.append(Self.element("o", .button, "AXButton", "Continuar", in: "w", app: Self.finder))
        #expect(try await !asks(snapshot, "click @o", said: "clica em continuar"))
    }
}
