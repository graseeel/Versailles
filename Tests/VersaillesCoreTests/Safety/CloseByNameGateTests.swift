import Foundation
import Testing
@testable import VersaillesCore

@Suite("The gate and closing by name")
struct CloseByNameGateTests {
    private static let browser = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 7)

    private func asked(_ request: String, title: String, origin: ActionOrigin = .planner, rationale: String? = nil, key: String = "w") throws -> Bool {
        let step = ActionStep(id: UUID(), action: .press(try KeyCombo(key: key, modifiers: [.command])), rationale: rationale, origin: origin)
        let context = SafetyContext(target: TargetContext(app: Self.browser, windowTitle: title, isWebPage: true),
                                    now: Date(timeIntervalSince1970: 0))
        return ConfirmationCategoryPolicy.askedFor(.closeOrQuit, step: step, context: context, requestText: request,
                                                   applicationNameFromUserRequest: false)
    }

    @Test("the page in front, by its name, was asked to close", arguments: ["Fecha o X?", "fecha o X", "Fechar o X?", "Você pode fechar o X?", "Agora vai fecha o X", "close X"])
    func named(request: String) throws {
        #expect(try asked(request, title: "Home / X - Google Chrome"))
        #expect(try !asked(request, title: "Banco - Google Chrome"), "another page")
        #expect(try !asked(request, title: "Home / X - Google Chrome", key: "q"), "the browser was not asked to quit")
        #expect(try asked(request, title: "Banco - Google Chrome", origin: .fastPath, rationale: NamedClose.rationale))
        #expect(try !asked(request, title: "Banco - Google Chrome", origin: .planner, rationale: NamedClose.rationale), "only the local path vouches")
    }

    @Test("a question, a denial or talk asks for nothing", arguments: [
        "O que é o X?", "não fecha o X", "Fechar essa conta vale a pena?", "fecha que horas?", "mãe, fecha o X",
    ])
    func notAsked(request: String) throws {
        #expect(try !asked(request, title: "Home / X - Google Chrome"))
    }

    @Test("the words before an order release nothing that sends, pays or deletes")
    func otherKinds() {
        for request in ["vai manda a mensagem", "certo paga a conta", "legal apaga a nota"] {
            #expect(RequestIntent(request).acts.isEmpty, "\(request)")
        }
        #expect(RequestIntent("Comprar esse livro vale a pena?").acts.isEmpty)
        #expect(RequestIntent("Enviar?").acts.isEmpty)
    }
}
