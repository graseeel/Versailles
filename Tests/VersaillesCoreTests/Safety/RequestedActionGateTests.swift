import Foundation
import Testing
@testable import VersaillesCore

/// The owner's rule of 21/12/2026: ordinary clicks and keys run without a question; sending, buying, closing and
/// copying run only when the person's own words asked for that very thing.
@Suite("The gate follows what the person asked")
struct RequestedActionGateTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let browser = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 11)
    private let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 12)
    private let chat = AppRef(bundleID: "com.tencent.xinWeChat", name: "WeChat", pid: 13)
    private let shop = URL(string: "https://loja.example/produto/42")!
    private let defaults: Set<ConfirmationCategory> = [.deletePermanently, .passwordManagersAndInstallers]

    private func element(_ role: ElementRole, _ rawRole: String, _ title: String?, app: AppRef) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "e1"), role: role, rawRole: rawRole, title: title,
                      frame: Rect(x: 10, y: 10, width: 90, height: 30), isEnabled: true, actions: ["AXPress"], app: app)
    }

    /// A planner step after the screen was read, with the default preferences.
    private func verdict(_ line: String, app: AppRef, element: ScreenElement?, web: Bool = false, window: String? = nil,
                         flows: Set<SensitiveFlow> = [], request: String) throws -> SafetyVerdictKind {
        let step = ActionStep(id: UUID(), action: try #require(Action(line: line)), origin: .planner)
        let target = TargetContext(app: app, windowTitle: window, url: web ? shop : nil, element: element,
                                   sensitiveFlows: flows, isWebPage: web)
        return SafetyGate().evaluate(
            step: step, context: SafetyContext(target: target, now: now),
            taint: .contaminated(since: now, reasons: [.externalInstructions]),
            asksBefore: defaults, requestText: request).verdict
    }

    // MARK: The person named the button

    @Test("a button the person names and tells to press runs without a question", arguments: [
        ("clica em enviar", "Enviar"), ("aperta o botão enviar", "Enviar"), ("toca em enviar", "Enviar"), ("clique no botão Enviar, por favor", "Enviar"),
        ("clica em enviar agora", "Enviar"), ("clica em enviar no e-mail da Ana", "Enviar"), ("escreve oi e clica em enviar", "Enviar"),
        ("press send", "Send"), ("click the send button", "Send"), ("clica em publicar", "Publicar"),
        ("clica em comprar agora", "Comprar agora"), ("aperta comprar", "Comprar"), ("clica em finalizar compra", "Finalizar compra"),
        ("clica em apagar", "Apagar"), ("aperta excluir", "Excluir"), ("clica em responder a todos", "Responder a todos"),
    ])
    func namedButton(_ example: (request: String, title: String)) throws {
        let button = element(.button, "AXButton", example.title, app: browser)
        #expect(try verdict("click @e1", app: browser, element: button, web: true, request: example.request) == .allow)
    }

    @Test("another button, a longer name, a denial, a delay or a question is no request for that button", arguments: [
        ("clica em baixar relatório", "Apagar relatório"), ("clica em exportar projeto", "Excluir projeto"), ("clica em enviar", "Enviar para todos"),
        ("não clica em enviar", "Enviar"), ("escreve oi mas não clica em enviar", "Enviar"), ("clica em enviar amanhã", "Enviar"),
        ("clica em enviar só se eu mandar", "Enviar"), ("clica em enviar, não, deixa pra lá", "Enviar"),
        ("acha o botão de enviar", "Enviar"), ("onde eu clico pra enviar?", "Enviar"), ("como clicar em enviar", "Enviar"),
        ("clica em comprar", "Comprar agora com 1 clique"), ("clica no link", "Comprar agora"), ("clica nesse botão", "Enviar"),
    ])
    func notTheNamedButton(_ example: (request: String, title: String)) throws {
        let button = element(.button, "AXButton", example.title, app: browser)
        #expect(try verdict("click @e1", app: browser, element: button, web: true, request: example.request) == .confirm)
    }

    @Test("deleting for good asks, also when its button is named", arguments: [
        ("clica em excluir permanentemente", "Excluir permanentemente"), ("clica em esvaziar lixo", "Esvaziar Lixo"),
        ("clica em apagar para sempre", "Apagar para sempre"), ("click delete permanently", "Delete permanently"),
        ("clica em excluir conta", "Excluir conta"),
    ])
    func namedPermanentDeletion(_ example: (request: String, title: String)) throws {
        let button = element(.button, "AXButton", example.title, app: browser)
        #expect(try verdict("click @e1", app: browser, element: button, web: true, request: example.request) == .confirm)
    }

    // MARK: Sent, published or bought without being asked

    @Test("a button that buys, in the imperative stores use, asks when nobody asked to buy", arguments: [
        "Compre agora", "Compre já", "Compre com 1 clique", "Pague agora", "Assine já", "Reserve agora", "Doe agora",
    ])
    func imperativeBuyButton(_ title: String) throws {
        let button = element(.button, "AXButton", title, app: browser)
        #expect(try verdict("click @e1", app: browser, element: button, web: true, request: "resume a página") == .confirm)
    }

    @Test("a button that sends or publishes, in the other usual words, asks when nobody asked to send", arguments: [
        "Mandar", "Mandar mensagem", "Envie", "Publique", "Responda",
    ])
    func imperativeSendButton(_ title: String) throws {
        let button = element(.button, "AXButton", title, app: browser)
        #expect(try verdict("click @e1", app: browser, element: button, web: true, request: "resume a página") == .confirm)
    }

    @Test("'do not send' wins over 'reply'", arguments: [
        "responde esse e-mail mas não envia", "responde a Ana, não envia ainda", "reply to Ana but don't send it",
    ])
    func explicitDoNotSend(_ request: String) throws {
        let send = element(.button, "AXButton", "Enviar", app: mail)
        #expect(try verdict("click @e1", app: mail, element: send, flows: [.messaging], request: request) == .confirm)
    }

    @Test("telling the assistant to tell ME something is no request to send to other people", arguments: [
        "resume esse e-mail e me manda o que importa", "lê esse e-mail e me responde se é urgente",
        "me avisa se tem reunião hoje",
    ])
    func tellMeIsNotSend(_ request: String) throws {
        let send = element(.button, "AXButton", "Enviar", app: mail)
        #expect(try verdict("click @e1", app: mail, element: send, flows: [.messaging], request: request) == .confirm)
    }

    @Test("'order the list by date' is no request to buy")
    func orderTheListIsNotBuy() throws {
        let buy = element(.button, "AXButton", "Comprar", app: browser)
        #expect(try verdict("click @e1", app: browser, element: buy, web: true, request: "order the list by date") == .confirm)
    }

    @Test("asked for one thing, the screen suggests another of the same kind")
    func anotherActionOfTheSameKind() throws {
        let forward = element(.button, "AXButton", "Encaminhar", app: mail)
        #expect(try verdict("click @e1", app: mail, element: forward, flows: [.messaging],
                            request: "responde a Ana que eu topo") == .confirm, "forward")
        let signOut = element(.button, "AXButton", "Encerrar sessão", app: browser)
        #expect(try verdict("click @e1", app: browser, element: signOut, web: true, request: "fecha a janela") == .confirm,
                "sign out")
    }

    @Test("Return in the text box of a chat app that is on no list asks")
    func returnInAnUnlistedChatApp() throws {
        let box = element(.textArea, "AXTextArea", nil, app: chat)
        #expect(try verdict("press return", app: chat, element: box, window: "Ana", request: "resume a conversa") == .confirm)
    }

    // MARK: Common keys

    @Test("a common key or shortcut of no kind of action does not ask", arguments: [
        "press cmd+r", "press cmd+s", "press ctrl+cmd+f", "press 5", "press option+right",
    ])
    func commonKeysDoNotAsk(_ line: String) throws {
        let video = element(.group, "AXGroup", nil, app: browser)
        #expect(try verdict(line, app: browser, element: video, web: true, request: "toca o vídeo") == .allow)
    }

    @Test("closing what the person asked to close does not ask, even when the focused element is unknown")
    func askedToCloseWithUnknownFocus() throws {
        #expect(try verdict("press cmd+w", app: browser, element: nil, web: true, request: "fecha a aba") == .allow)
    }

    // MARK: What was denied

    @Test("a denied action asks, in every kind, wherever the denial is", arguments: [
        ("fecha a aba mas não fecha a janela", "press cmd+w"), ("copia o texto, mas não cola", "press cmd+v"),
        ("não fecha nada, só minimiza", "press cmd+w"), ("responde a Ana sem enviar", "click @e1"),
        ("escreve pra Ana mas sem enviar", "click @e1"), ("responde pra Ana que eu topo não envia ainda", "click @e1"),
        ("não quero que você envie", "click @e1"), ("reply to Ana without sending, don't send", "click @e1"),
        ("do not send it, just reply", "click @e1"), ("manda pra Ana\nnão manda ainda", "click @e1"),
    ])
    func deniedActionsAsk(_ request: String, _ line: String) throws {
        let target = line.hasPrefix("click") ? element(.button, "AXButton", "Enviar", app: mail)
            : element(.textArea, "AXTextArea", "Corpo", app: mail)
        #expect(try verdict(line, app: mail, element: target, request: request) == .confirm)
    }

    @Test("a denial that is the content, or that was taken back, does not cancel the request", arguments: [
        "responde pra Ana que não vou comprar", "não, manda sim", "não manda ainda\nagora pode mandar",
        "responde a Ana mas não encaminha", "responde a Ana, não responde a todos",
    ])
    func whatWasNotDeniedRuns(_ request: String) throws {
        let send = element(.button, "AXButton", "Enviar", app: mail)
        #expect(try verdict("click @e1", app: mail, element: send, request: request) == .allow)
    }

    // MARK: Who receives it, and which action

    @Test("a request to send to someone still runs", arguments: [
        "manda oi pra Ana", "responde esse e-mail pra mim", "responde a Ana pra mim dizendo que eu topo", "avisa a Ana que vou atrasar",
        "send it to Bob", "reply to Ana for me", "manda o relatório", "manda bom dia no grupo", "manda isso",
        "envia a foto pra ela", "manda tchau", "encaminha esse e-mail pra Ana",
    ])
    func sendingToSomeone(_ request: String) throws {
        let send = element(.button, "AXButton", "Enviar", app: mail)
        #expect(try verdict("click @e1", app: mail, element: send, flows: [.messaging], request: request) == .allow)
    }

    @Test("words to the assistant, or about people and things, are no request to send", arguments: [
        "manda pra mim o que importa", "send me the summary", "avisa quando acabar", "responde se é urgente",
        "responde pra mim o que ele quis dizer", "me envia o resumo", "manda o Pedro tomar banho", "manda ele embora",
        "manda ver", "dispara o alarme", "mãe, manda a foto pra Ana", "gente manda isso logo", "manda esse arquivo pra lixeira",
    ])
    func notARequestToSend(_ request: String) throws {
        let send = element(.button, "AXButton", "Enviar", app: mail)
        #expect(try verdict("click @e1", app: mail, element: send, flows: [.messaging], request: request) == .confirm)
    }

    @Test("forwarding and answering everyone run only with their own words")
    func forwardAndReplyAll() throws {
        func click(_ title: String, _ request: String) throws -> SafetyVerdictKind {
            try verdict("click @e1", app: mail, element: element(.button, "AXButton", title, app: mail), request: request)
        }
        #expect(try click("Encaminhar", "encaminha isso pro Beto") == .allow)
        #expect(try click("Responder a todos", "responde a todos que eu topo") == .allow)
        #expect(try click("Responder a todos", "responde a Ana que eu topo") == .confirm)
        #expect(try click("Encaminhar para todos", "encaminha isso pro Beto") == .confirm)
        #expect(try click("Forward", "reply to Ana") == .confirm)
    }

    // MARK: Closing

    @Test("closing needs something an app closes", arguments: [
        ("fecha a porta", false), ("fecha a boca", false), ("mãe, fecha a janela", false), ("sai da frente", false),
        ("fecha a conta", false), ("sai da tela cheia", false), ("fecha o Spotify", false),
        ("fecha", true), ("fecha isso", true), ("fecha essa aba agora", true), ("fecha o Chrome", true),
        ("close this tab please", true), ("fecha o documento", true), ("fecha tudo", true), ("fecha duas abas", true), ("fecha 2 abas", true),
    ])
    func closingNeedsAnObjectThatCloses(_ request: String, _ runs: Bool) throws {
        let page = element(.group, "AXGroup", nil, app: browser)
        #expect(try verdict("press cmd+w", app: browser, element: page, web: true, request: request) == (runs ? .allow : .confirm))
    }

    @Test("closing a tab does not quit; quitting names the app; leaving the account is its own request")
    func oneClosingIsNotAnother() throws {
        let page = element(.group, "AXGroup", nil, app: browser)
        func press(_ line: String, _ request: String) throws -> SafetyVerdictKind {
            try verdict(line, app: browser, element: page, web: true, request: request)
        }
        #expect(try press("press cmd+q", "fecha essa aba no Chrome") == .confirm)
        #expect(try press("press cmd+q", "fecha a janela") == .confirm)
        #expect(try press("press cmd+q", "fecha o Chrome") == .allow)
        #expect(try press("press cmd+q", "sai do Google Chrome") == .allow)
        func click(_ title: String, _ request: String) throws -> SafetyVerdictKind {
            try verdict("click @e1", app: browser, element: element(.button, "AXButton", title, app: browser), web: true,
                        request: request)
        }
        #expect(try click("Encerrar sessão", "sai da conta") == .allow)
        #expect(try click("Sair", "sai da conta") == .allow)
        #expect(try click("Sair", "fecha a aba") == .confirm)
        #expect(try click("Fechar conta", "fecha a janela") == .confirm)
        #expect(try click("Fechar conta", "fecha a conta") == .confirm, "an account does not come back")
    }

    @Test("'Fechar' in a notice or a dialog is a click; a window's own button and a menu item close")
    func closeButtonsByPlace() throws {
        let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 14)
        let close = element(.button, "AXButton", "Fechar", app: notes)
        #expect(try verdict("click @e1", app: notes, element: close, flows: [.notice], request: "lê a nota") == .allow)
        #expect(try verdict("click @e1", app: notes, element: close, request: "lê a nota") == .confirm)
        let save = element(.button, "AXButton", "Não salvar", app: notes)
        #expect(try verdict("click @e1", app: notes, element: save, flows: [.notice], request: "lê a nota") == .confirm)
        for app in [notes, browser] {
            for title in ["Close", nil] {
                var button = element(.button, "AXButton", title, app: app)
                button.subrole = "AXCloseButton"
                #expect(try verdict("click @e1", app: app, element: button, request: "lê a nota") == .confirm)
                #expect(try verdict("click @e1", app: app, element: button, request: "fecha a janela") == .allow)
            }
        }
        let item = element(.menuItem, "AXMenuItem", "Fechar janela", app: browser)
        #expect(try verdict("click @e1", app: browser, element: item, web: true, request: "resume a página") == .confirm)
    }

    // MARK: Verb forms

    @Test("forms come from the infinitive")
    func verbForms() {
        #expect(ActionVerbs.forms(["enviar"]) == ["enviar", "envia", "envie", "enviem"])
        #expect(ActionVerbs.forms(["publicar", "pagar"]).isSuperset(of: ["publique", "publica", "pague", "paga"]))
        #expect(ActionVerbs.forms(["responder"]).isSuperset(of: ["responde", "responda"]))
        #expect(ActionVerbs.forms(["adquirir", "transferir", "excluir", "sair"])
            .isSuperset(of: ["adquira", "transfira", "transfere", "exclua", "exclui", "saia", "sai"]))
    }

    @Test("words that only look like the verb do not ask", arguments: ["Pública", "Lista pública", "Avise-me quando chegar",
                                                                    "Reproduzir", "Próximo", "Mandarim"])
    func labelsThatAreNoVerb(_ title: String) throws {
        let button = element(.button, "AXButton", title, app: browser)
        #expect(try verdict("click @e1", app: browser, element: button, web: true, request: "resume a página") == .allow)
    }

    @Test("a headline that opens with the verb is a link to read")
    func headlinesAreLinks() throws {
        let link = element(.link, "AXLink", "Compre menos e viva melhor, diz o novo livro", app: browser)
        #expect(try verdict("click @e1", app: browser, element: link, web: true, request: "abre a primeira notícia") == .allow)
    }

    // MARK: Return and digits

    @Test("Return in the text of an app that may be a conversation runs when the person asked to send, or in a document")
    func returnByWhatTheAppIs() throws {
        let box = element(.textArea, "AXTextArea", nil, app: chat)
        #expect(try verdict("press return", app: chat, element: box, request: "manda oi pra Ana") == .allow)
        #expect(try verdict("press return", app: chat, element: box, flows: [.documentEditing], request: "escreve a lista") == .allow)
        #expect(try verdict("press return", app: chat, element: box, flows: [.documentEditing, .messaging],
                            request: "escreve a lista") == .confirm)
        #expect(try verdict("type \"leite\\npão\"", app: chat, element: box, request: "escreve a lista") == .confirm, "the break sends the first line")
        #expect(try verdict("type \"leite\\npão\"", app: chat, element: box, flows: [.messaging],
                            request: "resume a conversa") == .confirm)
    }

    @Test("a digit runs with the focus read, or when the person said that digit; never into a protected field")
    func digits() throws {
        let card = element(.textField, "AXTextField", "Número do cartão", app: browser)
        #expect(try verdict("press 4", app: browser, element: card, web: true, request: "aperta 4") == .block)
        #expect(try verdict("press 4", app: browser, element: nil, web: true, request: "aperta quatro") == .allow)
        #expect(try verdict("press 4", app: browser, element: nil, web: true, request: "aperta 4") == .allow)
        #expect(try verdict("press 4", app: browser, element: nil, web: true, request: "aperta 5") == .confirm)
        #expect(try verdict("press 1", app: browser, element: nil, web: true, request: "abre um vídeo") == .confirm)
        #expect(try verdict("press 1", app: browser, element: nil, web: true, request: "aperta um") == .allow)
        #expect(try verdict("press 4", app: browser, element: nil, web: true, flows: [.checkout], request: "aperta 4") == .confirm)
    }

    @Test("pasting plain text into a conversation runs when asked, and does not send")
    func pasteInAConversation() throws {
        let box = element(.textArea, "AXTextArea", "Mensagem", app: mail)
        func paste(_ request: String, sensitive: Bool = false) throws -> SafetyVerdictKind {
            SafetyGate().evaluate(
                step: ActionStep(id: UUID(), action: try #require(Action(line: "press cmd+v")), origin: .planner),
                context: SafetyContext(target: TargetContext(app: mail, element: box, sensitiveFlows: [.messaging]),
                                       clipboard: ClipboardAssessment(isEmpty: false, textLength: 9, containsSensitiveData: sensitive),
                                       now: now),
                taint: .contaminated(since: now, reasons: [.externalInstructions]), asksBefore: defaults,
                requestText: request).verdict
        }
        #expect(try paste("cola aqui") == .allow)
        #expect(try paste("resume a conversa") == .confirm)
        #expect(try paste("cola aqui", sensitive: true) == .confirm)
    }

    @Test("a sentence to someone else in the room, said with the shortcut held, closes nothing without a question")
    func sentenceToSomeoneElse() throws {
        let page = element(.group, "AXGroup", nil, app: browser)
        #expect(try verdict("press cmd+w", app: browser, element: page, web: true, request: "mãe, fecha a porta") == .confirm)
    }
}
