import Foundation
import Testing
@testable import VersaillesCore

private func control(_ label: String?, help: String? = nil, title: String? = nil, role: ElementRole = .button) -> ScreenElement {
    ScreenElement(id: ElementID(rawValue: "e1"), role: role, rawRole: "AXButton", title: title, label: label, value: nil, help: help,
                  app: AppRef(bundleID: "dev.test.browser", name: "Browser", pid: 3))
}

/// A button charges however it words the price or the way to pay.
@Suite("A button that charges in other words")
struct ChargingFollowButtonTests {
    @Test(arguments: [
        // A saved card or the balance of an account.
        "Subscribe with Visa •••• 4242", "Inscrever-se com Visa final 4242", "Subscribe with saved card", "Follow with saved card", "Subscribe with your saved card",
        "Inscrever-se com saldo da conta", "Subscribe with account balance",
        // An amount with no sign of a currency, after a mark.
        "Inscrever-se · 9,90", "Seguir · 9,90", "Inscrever-se - 9,90", "Inscrever-se (9,90)", "Subscribe for 4.99", "Inscrever-se · 10 por mês", "Seguir · 10/mês",
        "Subscribe · 10 a month", "Inscrever-se por 10 ao mês",
        // A code, or cents.
        "Subscribe · 4.99 CAD", "Follow · 120 JPY", "Subscribe for 99 cents", "Inscrever-se por 99 centavos",
        // Said to be charged.
        "Subscribe (billed monthly)", "Inscrever-se (assinatura paga)", "Inscrever-se · cobrança mensal", "Subscribe · Paid membership",
        "Inscrever-se em 3 parcelas", "Inscrever-se em 12x", "Subscribe in 3 installments",
        // After a name, what charges still counts: a price that ends the label, or a way to pay that does.
        "Subscribe to Ana $4.99/month", "Inscrever-se em Oficina da Lia R$ 9,90", "Subscribe to Ana with PayPal", "Inscrever-se no canal com Pix",
        "Subscribe to Ana with Apple Pay", "Inscrever-se em Oficina da Lia com cartão de crédito",
        // Without a mark: cents, by the month, or at the end.
        "Subscribe to Pro $4.99 monthly plan", "Subscribe to Pro $5 now", "Inscrever-se em Oficina da Lia 10 reais", "Subscribe to Ana 10 reais por mês",
        "Subscribe to Ana with Visa ending 4242", "Subscribe to Ana XXXX-4242", "Seguir Viver com 100 Reais",
        "Subscribe to Ana billed yearly", "Inscrever-se no Premium cobrado mensalmente", "Subscribe to Ana paid membership",
    ])
    func itCharges(_ label: String) {
        #expect(PaidFollow.charges(control(label)), "\(label)")
        #expect(PaidFollow.charges(control(nil, title: label)), "\(label)")
    }

    /// The help and the description of a button do not have to repeat its verb.
    @Test(arguments: [
        "Cobrado no cartão final 4242", "Visa •••• 4242", "Billed monthly", "Cobrança mensal no seu cartão", "Assinatura paga", "Paid subscription",
        "Pague com seu saldo", "Uses your saved card", "3 parcelas no cartão", "99 cents", "9,90 por mês",
    ])
    func whatItsHelpSaysCounts(_ help: String) {
        #expect(PaidFollow.charges(control("Seguir", help: help)), "\(help)")
        #expect(PaidFollow.charges(control("Subscribe", help: help)), "\(help)")
        #expect(PaidFollow.charges(control(help, title: "Inscrever-se")), "\(help)")
    }

    /// What comes right after the verb, or after "em", "no" and "to", is a name until a mark.
    @Test(arguments: [
        "Inscrever-se em Ganhar Dinheiro com Cripto", "Seguir Contos com Libras", "Subscribe to Learning with Wise Owl", "Subscribe to 5 Dollar Dinners",
        "Follow 5 Dollar Dinners", "Subscribe to $100 Startups", "Follow Final 2026", "Inscrever-se no canal Grana com Cartas", "Subscribe to Fun with Card Tricks",
        "Subscribe to Sense and Money", "Follow Money with Katie", "Subscribe to Cooking for Two", "Seguir Amor por Cães",
        "Inscrever-se no Método 3 Parcelas de Gratidão", "Follow Billed Monthly",
    ])
    func theNameOfAChannelChargesNothing(_ label: String) {
        #expect(!PaidFollow.charges(control(label)), "\(label)")
        #expect(PaidFollow.price(on: control(label)) == nil, "\(label)")
    }

    /// A count, a rating or a date is no price.
    @Test(arguments: [
        "Seguir · 1.234", "Inscrever-se · 2 mil inscritos", "Follow · 4.85 ★", "Subscribe · 1.25M", "Follow · 10", "Inscrever-se (12)", "Seguir - 3 posts por semana",
        "Follow · 12.05.2026", "Subscribe · 99% match",
    ])
    func aCountIsNoPrice(_ label: String) {
        #expect(!PaidFollow.charges(control(label)), "\(label)")
        #expect(PaidFollow.price(on: control(label)) == nil, "\(label)")
    }

    @Test(arguments: [
        "Siga para receber as novidades", "Cancele quando quiser", "Get notified of new videos", "Follow to see their posts in your feed",
        "Grátis para sempre", "Join 10,000 readers",
    ])
    func helpThatOnlyExplainsChargesNothing(_ help: String) {
        #expect(!PaidFollow.charges(control("Seguir", help: help)), "\(help)")
    }
}

/// "Se inscreve" and "subscribe" are also words of paying: whatever the model picks, only a button that follows is taken for them.
@Suite("Asking to follow presses no button that buys")
struct FollowOnlyRequestTests {
    private func verdict(
        _ element: ScreenElement, said: String, by speaker: RequestSpeaker, asksBefore: Set<ConfirmationCategory>?, withoutShortcut: Bool = true,
        origin: ActionOrigin = .planner
    ) -> SafetyVerdictKind {
        let target = TargetContext(app: element.app, windowTitle: "Canal", url: URL(string: "https://site.example/lia"), element: element, isWebPage: true)
        return SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: .performElementAction(element.id, name: "AXPress"), rationale: "", origin: origin),
            context: SafetyContext(target: target, now: Date(timeIntervalSince1970: 1_700_000_000)), taint: .clean, asksBefore: asksBefore,
            requestText: said, speaker: speaker, asksWithoutShortcut: withoutShortcut).verdict
    }

    private static let settings: [Set<ConfirmationCategory>?] = [nil, [], [.deletePermanently, .passwordManagersAndInstallers], Set(ConfirmationCategory.allCases)]

    @Test(arguments: [
        "Finalizar compra", "Confirmar e pagar", "Place order", "Complete purchase", "Order now", "Fazer pagamento", "Renovar assinatura", "Renew subscription",
        "Reservar", "Book now", "Assinar Premium", "Assinar agora", "Ver planos de assinatura", "Pagamento", "Clique para comprar", "Click here to buy",
    ])
    func itAsksFirst(_ label: String) {
        for said in ["Se inscreve", "Se inscreve nesse canal", "Subscribe", "Subscribe to this channel"] {
            for speaker in [RequestSpeaker.person, .caller, .anyone, .loudspeaker] {
                for asksBefore in Self.settings {
                    for withoutShortcut in [true, false] {
                        #expect(verdict(control(label), said: said, by: speaker, asksBefore: asksBefore, withoutShortcut: withoutShortcut) == .confirm,
                                "\(label) \(said) \(speaker) \(String(describing: asksBefore))")
                    }
                }
            }
        }
    }

    @Test(arguments: [
        "Inscrever-se", "Inscreva-se", "Subscribe", "Inscrever-se em Oficina da Lia", "Subscribe to the newsletter", "Assinar", "Assinar o canal", "Assinar newsletter",
        "Se inscrever", "Clique para se inscrever", "Click here to subscribe",
    ])
    func theButtonThatFollowsIsStillOneClick(_ label: String) {
        for said in ["Se inscreve", "Se inscreve nesse canal", "Subscribe to this channel"] {
            #expect(verdict(control(label), said: said, by: .person, asksBefore: []) == .allow, "\(label) \(said)")
        }
    }

    /// Whoever also asked to pay, or named the button, gets what they asked for.
    @Test(arguments: [
        ("Se inscreve e paga", "Confirmar e pagar"), ("Se inscreve e finaliza a compra, pode comprar", "Finalizar compra"), ("Subscribe and buy it", "Place order"),
        ("Clica em finalizar compra", "Finalizar compra"), ("Click place order", "Place order"),
    ])
    func askingToPayIsStillEnough(said: String, label: String) {
        #expect(verdict(control(label), said: said, by: .person, asksBefore: []) == .allow, "\(said) \(label)")
    }
}
