import Foundation
import Testing
@testable import VersaillesCore

/// Following somebody is free, and a button that charges often opens with the same verb.
@Suite("A button that follows and charges")
struct PaidFollowLabelTests {
    private func control(_ label: String?, help: String? = nil, title: String? = nil, value: String? = nil, role: ElementRole = .button) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "e1"), role: role, rawRole: "AXButton", title: title, label: label, value: value, help: help,
                      app: AppRef(bundleID: "dev.test.browser", name: "Browser", pid: 3))
    }

    @Test(arguments: [
        "Subscribe · $4.99/month", "Subscribe for $1/week", "Follow • US$ 5", "Subscribe 4.99/month", "Subscribe for €3", "Subscribe · 149 kr/month", "Subscribe for 4.99",
        "Inscrever-se por R$ 9,90/mês", "Seguir · 9,90/mês", "Inscrever-se · 10 reais por mês", "Seguir por 9,90", "Seguir e assinar por R$ 10/mês",
        "Subscribe and pay", "Subscribe & pay", "Inscrever-se e pagar", "Seguir e assinar", "Follow and buy now", "Subscribe · Buy now", "Subscribe\nBuy now",
        "Subscribe with PayPal", "Subscribe with Apple Pay", "Follow using your card", "Inscrever-se com Pix", "Seguir com cartão",
        "Inscrever-se e finalizar a compra", "Subscribe & place your order", "Seguir e confirmar pagamento", "Inscrever-se (pago)", "Subscribe · Paid", "Subscribe with GPay",
    ])
    func itCharges(_ label: String) {
        #expect(PaidFollow.charges(control(label)), "\(label)")
        #expect(PaidFollow.charges(control(nil, title: label)), "\(label)")
        #expect(PaidFollow.charges(control("Seguir", help: label)), "\(label)")
    }

    /// Who is followed may be called by a price or by a way to pay, and a number may only count.
    @Test(arguments: [
        "Seguir", "Seguir @lia", "Follow", "Follow @lia", "Inscrever-se", "Subscribe", "Inscrever-se em Oficina da Lia", "Seguindo", "Subscribe for free", "Subscribe · $0",
        "Inscrever-se · R$ 0,00", "Seguir · 1.234 seguidores", "Inscrever-se · 1,25 mi de inscritos", "Subscribe · 1.25M subscribers", "Follow · 4.85 ★", "Follow 50 Cent",
        "Follow PayPal", "Seguir Compra Certa", "Seguir Farmácia Pague Menos", "Inscrever-se em Doe Sangue", "Subscribe to Channel 4", "Follow Law and Order",
        "Seguir com notificações", "Subscribe by email", "Subscribe with notifications on", "Follow 24/7 News", "Seguir desde 12/05/2026",
        "Inscrever-se · 7 dias grátis", "Subscribe · 7-day free trial", "Follow Paid Search Weekly", "Seguir Pedido Certo", "Seguir e confirmar presença", "Follow · Order of the Day",
    ])
    func itIsFree(_ label: String) {
        #expect(!PaidFollow.charges(control(label)), "\(label)")
        #expect(PaidFollow.price(on: control(label)) == nil, "\(label)")
    }

    @Test(arguments: [
        ("Subscribe · $4.99/month", "$4.99/month"), ("Subscribe for $1/week, cancel anytime", "$1/week"), ("Inscrever-se por R$ 9,90/mês", "R$ 9,90/mês"),
        ("Seguir · 9,90/mês · 30 vídeos", "9,90/mês"), ("Subscribe · 149 kr/month", "149 kr/month"), ("Grátis hoje, depois R$ 5 por mês", "R$ 5 por mês"),
        ("$0 today, then $7.99/month", "$7.99/month"),
    ])
    func thePriceIsAsItIsWritten(label: String, price: String) { #expect(PaidFollow.price(on: control(label)) == price, "\(label)") }

    // MARK: - What a question shows

    @Test func theNameKeepsThePrice() throws {
        let long = "Inscrever-se no canal da Oficina da Lia para ver todas as aulas de origami da semana · R$ 9,90/mês"
        let name = try #require(ConfirmationQuestion.shownName(of: control(long)))
        #expect(name.hasPrefix("Inscrever-se no canal da Oficina") && name.hasSuffix(" · R$ 9,90/mês") && name.count <= 62, "\(name)")
        #expect(ConfirmationQuestion.shownName(of: control("Subscribe", help: "$4.99/month")) == "Subscribe · $4.99/month")
        #expect(ConfirmationQuestion.shownName(of: control("Subscribe · $4.99/month")) == "Subscribe · $4.99/month")
        #expect(ConfirmationQuestion.shownName(of: control("Seguir @lia")) == "Seguir @lia")
        // What somebody wrote in a field is not what a button costs.
        #expect(ConfirmationQuestion.shownName(of: control("Lance", value: "R$ 50", role: .textField)) == "Lance")
    }

    // MARK: - The gate

    private func verdict(
        _ element: ScreenElement, said: String, origin: ActionOrigin = .fastPath, rationale: String = ItemRequest.rationale, by speaker: RequestSpeaker = .person,
        dialog: String? = nil, flows: Set<SensitiveFlow> = [], asksBefore: Set<ConfirmationCategory> = [.deletePermanently, .passwordManagersAndInstallers]
    ) -> SafetyEvaluation {
        var target = TargetContext(app: element.app, windowTitle: "Perfil", url: URL(string: "https://site.example/lia"), element: element, sensitiveFlows: flows, isWebPage: true)
        target.dialogText = dialog
        return SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: .performElementAction(element.id, name: "AXPress"), rationale: rationale, origin: origin),
            context: SafetyContext(target: target, now: Date(timeIntervalSince1970: 1_700_000_000)), taint: .clean, asksBefore: asksBefore, requestText: said, speaker: speaker)
    }

    /// The finder is the first to refuse these. If one gets by, whoever asked is asked, with what it costs in the question.
    @Test(arguments: [RequestSpeaker.person, .caller, .anyone, .loudspeaker])
    func whatHasAPriceIsAskedAboutWhoeverSpoke(_ speaker: RequestSpeaker) {
        for (said, element) in [
            ("Segue a Ana", control("Seguir · R$ 9,90/mês")), ("Segue a Ana", control("Seguir", help: "R$ 9,90/mês")), ("Follow Ana", control("Follow · $4.99/month")),
            ("Follow Ana", control("Follow · $4.99/month", role: .link)), ("Curte esse post", control("Curtir · R$ 2", value: "0", role: .checkbox)),
            ("Save this post", control("Save · $3", role: .button)),
        ] {
            let asked = verdict(element, said: said, by: speaker)
            let price = PaidFollow.price(on: element) ?? "?"
            #expect(asked.verdict == .confirm && asked.summary.contains(price), "\(said) \(speaker) \(asked)")
            #expect(asked.reasons.contains(.payment), "\(said) \(speaker)")
        }
    }

    @Test(arguments: ["Seguir", "Seguir @lia", "Follow", "Follow @lia", "Inscrever-se", "Subscribe", "Inscrever-se em Oficina da Lia"])
    func whatIsFreeHasNoNewQuestion(_ label: String) {
        for element in [control(label), control(label, role: .link)] { #expect(verdict(element, said: "Segue esse perfil").verdict == .allow, "\(label)") }
    }

    /// "Clica em…" names the button: the rules of paying are the ones there were.
    @Test func namingTheButtonIsStillAskingForIt() {
        let paid = control("Inscrever-se por R$ 9,90/mês")
        #expect(verdict(paid, said: "clica em inscrever-se por R$ 9,90/mês", rationale: "click").verdict == .allow)
        #expect(verdict(paid, said: "clica em inscrever-se por R$ 9,90/mês", rationale: "click", by: .caller).verdict == .confirm)
    }

    /// "Se inscreve" alone goes to the model, and the words are also of following.
    @Test(arguments: ["Se inscreve", "Se inscreva nesse canal", "Subscribe", "Subscribe to this channel", "Follow", "Segue"])
    func askingToFollowIsNoAskingToPay(_ said: String) {
        for paid in ["Inscrever-se · R$ 9,90/mês", "Subscribe for $4.99", "Subscribe with PayPal", "Inscrever-se e pagar", "Assinar por R$ 9,90", "Comprar agora", "Pay now"] {
            #expect(verdict(control(paid), said: said, origin: .planner, rationale: "").verdict == .confirm, "\(said) \(paid)")
        }
        let sheet = "Assinatura do canal: R$ 9,90 por mês. Cancele quando quiser."
        #expect(verdict(control("Inscrever-se"), said: said, origin: .planner, rationale: "", dialog: sheet).verdict == .confirm, "\(said)")
        #expect(verdict(control("Subscribe"), said: said, origin: .planner, rationale: "", flows: [.checkout]).verdict == .confirm, "\(said)")
    }

    @Test(arguments: [("Se inscreve", "Inscrever-se"), ("Se inscreva nesse canal", "Inscrever-se em Oficina da Lia"), ("Subscribe", "Subscribe"), ("Subscribe to this channel", "Subscribe")])
    func followingForFreeThroughTheModelIsStillAllowed(said: String, label: String) {
        #expect(verdict(control(label), said: said, origin: .planner, rationale: "").verdict == .allow)
    }

    @Test(arguments: [
        ("Assina esse canal por R$ 9,90", "Assinar por R$ 9,90"), ("Compra agora", "Comprar agora"), ("Se inscreve e paga", "Inscrever-se e pagar"), ("Buy it", "Buy now"),
    ])
    func askingToPayIsStillAskingToPay(said: String, label: String) {
        #expect(verdict(control(label), said: said, origin: .planner, rationale: "").verdict == .allow)
    }
}
