import Foundation
import Testing
@testable import VersaillesCore

@Suite("What a click does, when a video may have asked for it")
struct TabAndHarmlessClickTests {
    private let chrome = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 7)

    private func element(_ role: ElementRole, _ title: String, value: String? = nil) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "x"), role: role, rawRole: "AX", title: title, value: value, actions: ["AXPress"], app: chrome)
    }

    @Test("changing tabs never asks, whoever asked and whatever the title says", arguments: [
        "Pagamento", "Excluir conta - Ajuda", "Enviar dinheiro", "Comprar agora", "Checkout",
    ])
    func tabs(title: String) {
        for speaker in [RequestSpeaker.person, .caller, .anyone, .loudspeaker] {
            for origin in [ActionOrigin.planner, .fastPath, .user] {
                let step = ActionStep(id: UUID(), action: .click(target: .element(ElementID(rawValue: "x")), button: .left, count: 1), origin: origin)
                let context = SafetyContext(target: TargetContext(app: chrome, windowTitle: title, element: element(.tab, title), sensitiveFlows: [.checkout]),
                                            now: Date(timeIntervalSince1970: 1_700_000_000))
                for taint in [TaintState.clean, .contaminated(since: Date(timeIntervalSince1970: 0), reasons: [.externalInstructions])] {
                    let verdict = SafetyGate().evaluate(step: step, context: context, taint: taint, asksBefore: Set(ConfirmationCategory.allCases),
                                                        requestText: "vai pra outra aba", speaker: speaker).verdict
                    #expect(verdict == .allow, "\(speaker) \(origin)")
                }
            }
        }
    }

    @Test(arguments: [
        "Próxima", "Voltar", "Abrir", "Ver mais", "Mostrar detalhes", "Reproduzir", "Pausar", "Pular anúncio", "Tela cheia", "Fechar", "Agora não",
        "Expandir", "Search", "Next page", "Play", "Show more", "Full screen", "Close", "Skip intro",
    ])
    func harmlessButtons(title: String) {
        #expect(HarmlessClick.isHarmless(element(.button, title)))
    }

    @Test(arguments: [
        "Aceito os termos", "Encerrar reunião", "Iniciar gravação", "Ativar microfone", "Tornar público", "Go live", "Apostar", "Votar",
        "Connect wallet", "Deploy", "Merge", "Abrir conta", "Ver e aceitar", "Dar lance", "Redefinir", "Continuar", "", "Vermelho",
    ])
    func everyOtherButtonWaits(title: String) {
        #expect(!HarmlessClick.isHarmless(element(.button, title)))
    }

    @Test func contentOpensUnlessItIsACommand() {
        for (role, title) in [(ElementRole.link, "Como o palácio foi construído em etapas"), (.row, "Reunião de segunda"), (.link, "Notícias"),
                              (.textField, "Nome"), (.staticText, "Capítulo 3")] {
            #expect(HarmlessClick.isHarmless(element(role, title)), "\(title)")
        }
        for title in ["Connect wallet", "Aceitar convite", "Deploy now", "Baixar app.dmg", "setup.pkg", "fotos.zip"] {
            #expect(!HarmlessClick.isHarmless(element(.link, title)), "\(title)")
        }
        #expect(!HarmlessClick.isHarmless(element(.link, "Baixe aqui", value: "https://example.com/a/setup.dmg?x=1")))
        #expect(!HarmlessClick.isHarmless(nil), "nobody knows what is there")
    }
}
