import Foundation
import Testing
@testable import VersaillesCore

/// What is around a button that sends, when the person chose not to be asked without the shortcut: a payment and terms still ask.
@Suite("Where sending does more than send")
struct SendingPlaceTests {
    private static func item(_ role: ElementRole, _ name: String? = nil, value: String? = nil, raw: String = "AXGroup", depth: Int = 2, placeholder: String? = nil) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: UUID().uuidString), role: role, rawRole: raw, label: name, value: value, placeholder: placeholder, depth: depth)
    }

    private static func page(_ inside: [ScreenElement], around: [ScreenElement] = []) -> [ScreenElement] {
        [item(.window, "Página", raw: "AXWindow", depth: 0)] + around + [item(.other, "Página", raw: "AXWebArea", depth: 1)] + inside
    }

    private static func doesMore(_ dialog: String? = nil, _ inside: [ScreenElement] = []) -> Bool {
        SendingPlace.doesMoreThanSend(dialog: dialog, elements: page(inside))
    }

    @Test("a control that takes a payment, or an identity document", arguments: [
        item(.textField, "Número do cartão"), item(.textField, placeholder: "MM/AA"), item(.textField, "Card"), item(.textField, "Validade"), item(.textField, "CPF"),
        item(.textField, "Valor"), item(.textField, "Your bid"), item(.textArea, "Chave Pix"), item(.comboBox, "Forma", value: "Boleto"), item(.radio, "Pix"),
        item(.radio, "PayPal"), item(.popUpButton, "Como pagar", value: "Cartão de crédito"), item(.checkbox, "Usar o cartão salvo"),
    ])
    func whereOnePays(_ control: ScreenElement) {
        #expect(Self.doesMore(nil, [control]))
        #expect(SendingPlace.doesMoreThanSend(dialog: nil, elements: [control]), "an application has no page around it")
    }

    @Test("a control that only looks like one", arguments: [
        item(.textArea, "Comentário", value: "Aceito Pix e cartão"), item(.textField, "Buscar", value: "cartão"), item(.radio, "Público"), item(.checkbox, "Curtir"),
        item(.popUpButton, "Todos podem responder"), item(.button, "Cartão"), item(.link, "Pix"), item(.tab, "Fatura do cartão"), item(.staticText, value: "Paguei com cartão"),
    ])
    func whereNobodyPays(_ control: ScreenElement) { #expect(!Self.doesMore(nil, [control])) }

    @Test("the boxes of an inbox are named after its messages")
    func aList() {
        let box = Self.item(.checkbox, "Sua fatura do cartão chegou", depth: 4), row = Self.item(.row, depth: 2), cell = Self.item(.cell, depth: 3)
        #expect(!Self.doesMore(nil, [row, cell, box, cell, box]))
        // After the list, a box is the form's.
        #expect(Self.doesMore(nil, [row, cell, box, Self.item(.checkbox, "Usar o cartão salvo", depth: 2)]))
    }

    @Test("what is in the browser around the page is not the page's")
    func theBrowser() {
        let extra = Self.item(.popUpButton, "Cupons para PayPal", depth: 1)
        #expect(!SendingPlace.doesMoreThanSend(dialog: nil, elements: Self.page([Self.item(.textArea, "Texto do post")], around: [extra])))
        #expect(!SendingPlace.doesMoreThanSend(dialog: nil, elements: Self.page([Self.item(.textArea, "Texto do post")]) + [extra]))
        #expect(SendingPlace.doesMoreThanSend(dialog: nil, elements: Self.page([Self.item(.radio, "PayPal")], around: [extra])))
    }

    @Test("a form whose own words accept something", arguments: [
        "Ao se cadastrar, você concorda com nossos", "Ao clicar em Enviar, declaro que li o regulamento", "Ao enviar este formulário, autorizo o uso dos meus dados",
        "Ao continuar, você aceita a", "By signing up, you agree to the", "By clicking Submit, I accept the rules of the contest", "BY SUBMITTING THIS FORM YOU CONSENT TO",
    ])
    func whereSendingAccepts(_ sentence: String) { #expect(Self.doesMore(nil, [Self.item(.staticText, value: sentence)])) }

    @Test("people say those words too", arguments: [
        "Concordo com você, e aceito o convite", "Do you agree? I accept anything", "Jogo ao vivo hoje, e ninguém aceita", "By the way, I agree with her",
        "Ao contrário do que dizem, eu concordo", "Os termos do acordo saíram", "Comprei com Pix, forma de pagamento sem taxa",
    ])
    func posts(_ words: String) { #expect(!Self.doesMore(nil, [Self.item(.staticText, value: words)])) }

    @Test("what the dialog around the button says")
    func theDialog() {
        for dialog in [
            "Será cobrado R$ 50,00 no seu cartão. Continuar?", "You will be charged $5.00", "Sua conta será excluída para sempre.", "This can't be undone. Delete the page?",
            "Ao enviar, você concorda com os termos de uso.", "By sending this you accept the terms.", "Leia os Termos antes de enviar",
        ] { #expect(Self.doesMore(dialog), "\(dialog)") }
        for dialog in ["Todos podem responder", "Everyone can reply", "Nova mensagem", "Aceita imagens JPG e PNG", "Publicar para 300 seguidores?"] {
            #expect(!Self.doesMore(dialog), "\(dialog)")
        }
    }

    @Test("where nobody looked, sending may do more")
    func nobodyLooked() throws {
        #expect(TargetContext().mayDoMoreThanSend)
        var target = TargetContext()
        (target.mayDoMoreThanSend, target.opensAnotherPage) = (false, true)
        #expect(try JSONDecoder().decode(TargetContext.self, from: JSONEncoder().encode(target)) == target)
        let old = try JSONDecoder().decode(TargetContext.self, from: Data(#"{"sensitiveFlows":[]}"#.utf8))
        #expect(old.mayDoMoreThanSend && !old.opensAnotherPage)
    }
}
