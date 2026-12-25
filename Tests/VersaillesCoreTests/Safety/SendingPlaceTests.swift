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

    // MARK: Sentences

    private static func line(_ words: String, y: Double, height: Double = 20, depth: Int = 3) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: UUID().uuidString), role: .staticText, rawRole: "AXStaticText", value: words,
                      frame: Rect(x: 100, y: y, width: 300, height: height), depth: depth)
    }

    @Test("what one does to a form, and then accepts", arguments: [
        "Enviando este formulário, autorizo o uso dos meus dados", "Ao se inscrever, você declara que leu o regulamento", "Clicando em Enviar, estou ciente das regras",
        "Criando sua conta, você aceita as regras", "Você concorda com as regras ao clicar em Enviar", "Tapping Send, you agree to the rules",
        "You agree to the rules by clicking Send", "By joining, you are agreeing to the rules", "Pronto! Clicando em Enviar, você reconhece as regras",
    ])
    func whereDoingAccepts(_ sentence: String) { #expect(Self.doesMore(nil, [Self.item(.staticText, value: sentence)])) }

    @Test("people also begin a sentence like that", arguments: [
        "Pensando bem, você concorda?", "Criando galinhas, você aceita a sujeira", "Vi você clicando em tudo, e você aceita", "You agree with her, by the way", "Thinking about it, do you agree?",
        "Você concorda com ele ao vivo",
    ])
    func peopleBeginLikeThat(_ words: String) { #expect(!Self.doesMore(nil, [Self.item(.staticText, value: words)])) }

    @Test("a sentence goes on through what is bold or a link, and through a line")
    func oneSentence() {
        let first = "Ao clicar em Enviar", last = "você concorda com o regulamento"
        let bold = [Self.item(.staticText, value: first, depth: 3), Self.item(.group, depth: 3), Self.item(.staticText, value: "agora", depth: 4), Self.item(.staticText, value: last, depth: 3)]
        #expect(Self.doesMore(nil, bold))
        let linked = [Self.item(.staticText, value: first, depth: 3), Self.item(.link, "nesta página", raw: "AXLink", depth: 3), Self.item(.staticText, value: "nesta página", depth: 4),
                      Self.item(.staticText, value: last, depth: 3)]
        #expect(Self.doesMore(nil, linked))
        #expect(Self.doesMore(nil, [Self.line(first, y: 500), Self.line(last, y: 524)]))
    }

    @Test("two sentences are not one")
    func twoSentences() {
        let first = "Ao entrar na sala", last = "você concorda com o juiz"
        #expect(!Self.doesMore(nil, [Self.item(.staticText, value: first + ".", depth: 3), Self.item(.staticText, value: last, depth: 3)]), "a full stop")
        #expect(!Self.doesMore(nil, [Self.item(.staticText, value: first, depth: 3), Self.item(.button, "Curtir", raw: "AXButton", depth: 3), Self.item(.staticText, value: last, depth: 3)]),
                "a control in between")
        let paragraphs = [Self.item(.group, depth: 2), Self.item(.staticText, value: first, depth: 3), Self.item(.group, depth: 2), Self.item(.staticText, value: last, depth: 3)]
        #expect(!Self.doesMore(nil, paragraphs), "another paragraph")
        #expect(!Self.doesMore(nil, [Self.item(.staticText, value: first, depth: 3), Self.item(.group, "Comentário de Ana", depth: 3), Self.item(.staticText, value: last, depth: 4)]), "somebody else's words")
        #expect(!Self.doesMore(nil, [Self.line(first, y: 500), Self.line(last, y: 540)]), "a blank line")
    }

    // MARK: What is chosen already

    @Test("a box or an option that accepts, unless it is known not to be marked", arguments: [
        ("Li e aceito os termos de uso", "1", true), ("I agree to the terms", "1", true), ("Li e aceito os termos de uso", nil, true),
        ("Li e aceito os termos de uso", "0", false), ("Aceito cookies opcionais", "1", false), ("Mostrar meu nome", "1", false),
    ] as [(String, String?, Bool)])
    func whatWasMarked(_ name: String, _ value: String?, _ accepts: Bool) {
        #expect(Self.doesMore(nil, [Self.item(.checkbox, name, value: value, raw: "AXCheckBox")]) == accepts)
        #expect(Self.doesMore(nil, [Self.item(.radio, name, value: value, raw: "AXRadioButton")]) == accepts)
        // In a list of messages it is the subject of one.
        #expect(!Self.doesMore(nil, [Self.item(.row, raw: "AXRow", depth: 2), Self.item(.checkbox, name, value: value, raw: "AXCheckBox", depth: 3)]))
    }

    @Test("the card that will be charged, and not what only ends like one", arguments: [
        ("Visa •••• 4242", true), ("Mastercard final 4242", true), ("Card ending in 4242", true), ("Cartão final 2026", true), ("Final 2026", false), ("Final da Copa 2026", false),
        ("Meu Visa •••• 4242 foi clonado ontem de noite, cuidado", false), ("Pedido 4242", false),
    ])
    func aSavedCard(_ words: String, _ isCard: Bool) {
        #expect(Self.doesMore(nil, [Self.item(.staticText, value: words)]) == isCard)
        #expect(!Self.doesMore(nil, [Self.item(.row, raw: "AXRow", depth: 2), Self.item(.staticText, value: words, depth: 3)]), "in a list it is somebody's message")
    }

    // MARK: Access

    @Test("a dialog that lets somebody in", arguments: [
        "Compartilhar “Relatório” Pessoas com acesso", "Convidar para o projeto", "Invite your team", "Send invites", "Quem recebe pode editar. Permissões", "Share this document",
        "Compartilhe com a equipe", "Compartilhamento da pasta",
    ])
    func whereSomebodyGetsIn(_ dialog: String) { #expect(SendingPlace.letsSomebodyIn(dialog)) }

    @Test("a dialog that only asks for a text", arguments: [
        "Compartilhe suas ideias", "Compartilhar com seus seguidores", "Share your thoughts", "Share an update", "Compartilhe o que você está pensando", "No que você está pensando?", "Nova mensagem",
        "Já existe um arquivo chamado “Convite da festa”", "Publicar para 300 seguidores?",
    ])
    func whereNobodyGetsIn(_ dialog: String) { #expect(!SendingPlace.letsSomebodyIn(dialog)) }

    // MARK: The name of the button

    private static func buttonDoesMore(_ name: String) -> Bool {
        SendingPlace.doesMoreThanSend(button: SafetyContext(target: TargetContext(element: item(.button, name, raw: "AXButton")), now: Date(timeIntervalSince1970: 0)))
    }

    @Test("a name that commits, in both languages", arguments: [
        "Enviar convite", "Send invitations", "Enviar acesso", "Send access", "Assinar e enviar", "Sign and send", "Enviar assinado", "Send signed copy", "Enviar aceite", "Send acceptance",
        "Enviar oferta", "Submit offer", "Enviar proposta", "Submit proposal", "Enviar lance", "Submit bid", "Enviar autorização", "Send authorization", "Enviar consentimento", "Submit consent",
        "Enviar pedido", "Submit payment", "Enviar e excluir",
    ])
    func aNameThatCommits(_ name: String) { #expect(Self.buttonDoesMore(name)) }

    @Test("a name that only sends", arguments: [
        "Enviar", "Enviar mensagem", "Publicar", "Postar", "Responder", "Comentar", "Enviar resposta", "Send", "Send message", "Post", "Reply", "Submit", "Submit answer", "Sign up", "Sign up and send",
    ])
    func aNameThatOnlySends(_ name: String) { #expect(!Self.buttonDoesMore(name)) }

    @Test("where nobody looked, sending may do more")
    func nobodyLooked() throws {
        #expect(TargetContext().mayDoMoreThanSend)
        var target = TargetContext()
        (target.mayDoMoreThanSend, target.opensAnotherPage, target.dialogOnlyTells) = (false, true, true)
        target.returnButton = Self.item(.button, "Comprar", raw: "AXButton")
        #expect(try JSONDecoder().decode(TargetContext.self, from: JSONEncoder().encode(target)) == target)
        let old = try JSONDecoder().decode(TargetContext.self, from: Data(#"{"sensitiveFlows":[]}"#.utf8))
        #expect(old.mayDoMoreThanSend && !old.opensAnotherPage && !old.dialogOnlyTells && old.returnButton == nil)
    }
}
