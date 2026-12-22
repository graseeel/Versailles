import Foundation
import Testing
@testable import VersaillesCore

/// What the gate must ask about although the person's words look like a request for it, and the ordinary sentences right
/// beside it, which must keep running without a question.
private enum Desk {
    static let now = Date(timeIntervalSince1970: 1_700_000_000)
    static let browser = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 11)
    static let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 12)
    static let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 13)
    static let unknown = AppRef(bundleID: "com.example.tool", name: "Tool", pid: 14)

    static func element(_ title: String?, _ role: ElementRole = .button, in app: AppRef, height: Double = 30) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "e1"), role: role, rawRole: "AX", title: title,
                      frame: Rect(x: 10, y: 10, width: 300, height: height), isEnabled: true, isFocused: true, actions: ["AXPress"], app: app)
    }

    /// A planner step after the screen was read, with the default preferences.
    static func verdict(_ action: Action, _ element: ScreenElement?, in app: AppRef, window: String? = nil, said: String?,
                        change: (inout TargetContext) -> Void = { _ in }) -> SafetyVerdictKind {
        var target = TargetContext(app: app, windowTitle: window, element: element, isWebPage: app == browser)
        change(&target)
        return SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: action, origin: .planner), context: SafetyContext(target: target, now: now),
            taint: .contaminated(since: now, reasons: [.externalInstructions]),
            asksBefore: [.deletePermanently, .passwordManagersAndInstallers], requestText: said).verdict
    }

    static func key(_ key: String, _ modifiers: Set<Modifier> = []) -> KeyCombo {
        do { return try KeyCombo(key: key, modifiers: modifiers) } catch { preconditionFailure("\(error)") }
    }

    static let click = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)
}

@Suite("Deleting an account, a profile or a project for good always asks")
struct PermanentDeletionOfAThingTests {
    @Test("by the name of the button, asked for or not", arguments: [
        "Excluir conta", "Excluir minha conta", "Apagar conta", "Encerrar conta", "Fechar conta", "Desativar conta", "Encerrar perfil",
        "Excluir perfil", "Cancelar assinatura", "Excluir canal", "Apagar grupo", "Excluir servidor", "Excluir repositório",
        "Excluir projeto", "Excluir site", "Delete account", "Delete my account", "Close account", "Deactivate account",
        "Delete profile", "Cancel subscription", "Delete channel", "Delete group", "Delete server", "Delete this repository",
        "Delete project", "Delete site",
    ])
    func byButton(_ title: String) {
        let button = Desk.element(title, in: Desk.browser)
        for said in ["clica em " + title, title, "exclui a minha conta", "resume a página"] {
            #expect(Desk.verdict(Desk.click, button, in: Desk.browser, said: said) == .confirm, "\(said)")
        }
    }

    @Test("by the request, on the button that confirms it", arguments: [
        "exclui a minha conta", "apaga meu perfil", "encerra a conta do Twitter", "desativa a minha conta", "cancela a minha assinatura",
        "exclui o canal de vendas", "apaga esse grupo", "exclui o servidor", "deleta o repositório", "remove o projeto antigo",
        "exclui o site", "delete my account", "close my account", "deactivate my profile", "cancel my subscription", "delete this repo",
        "apaga essa foto para sempre", "apaga essa foto definitivamente", "delete this photo permanently", "esvazia o lixo",
    ])
    func byRequest(_ said: String) {
        for title in ["Excluir", "Confirmar", "Continuar", "Delete", "OK"] {
            #expect(Desk.verdict(Desk.click, Desk.element(title, in: Desk.browser), in: Desk.browser, said: said) == .confirm, "\(title)")
        }
        #expect(Desk.verdict(.press(Desk.key("delete", [.command])), Desk.element("Item", .row, in: Desk.finder),
                             in: Desk.finder, said: said) == .confirm)
    }

    @Test("cancelling a subscription goes on with the button that says so")
    func cancelling() {
        #expect(Desk.verdict(Desk.click, Desk.element("Cancelar", in: Desk.browser), in: Desk.browser, said: "cancela a minha assinatura") == .confirm)
        #expect(Desk.verdict(Desk.click, Desk.element("Cancelar", in: Desk.browser), in: Desk.browser, said: "exclui a minha conta") == .allow)
    }

    @Test("deleting an ordinary thing asked for does not ask", arguments: [
        ("Excluir", "exclui essa mensagem"), ("Apagar", "apaga essa foto"), ("Excluir nota", "exclui a nota do mercado"),
        ("Apagar", "apaga a mensagem do grupo"), ("Excluir", "exclui a foto do perfil"), ("Mover para o Lixo", "apaga o arquivo do projeto"),
        ("Remover", "remove o site dos favoritos"), ("Apagar", "apaga a conta de luz"), ("Excluir", "exclui o e-mail da conta antiga"),
        ("Delete", "delete this message"), ("Delete", "delete the project files"), ("Remove", "remove the site from my bookmarks"),
        ("Excluir", "exclui o grupo de abas"), ("Apagar", "apaga a assinatura do e-mail"), ("Excluir", "clica em excluir"),
    ])
    func ordinary(_ example: (title: String, said: String)) {
        #expect(Desk.verdict(Desk.click, Desk.element(example.title, in: Desk.browser), in: Desk.browser, said: example.said) == .allow)
    }

    @Test("what only names an account or a project is an ordinary click", arguments: [
        ("Conta", "abre a conta"), ("Criar conta", "clica em criar conta"), ("Projeto Alfa", "abre o projeto alfa"), ("Cancelar", "cancela"),
        ("Novo projeto", "cria um projeto"), ("Editar perfil", "edita o meu perfil"), ("Ver projeto", "mostra o projeto"),
        ("Delete profile picture", "delete my profile picture"), ("Como excluir sua conta do Google", "abre o artigo"),
        ("Mudar de conta", "muda de conta"), ("Sair do grupo", "clica em sair do grupo"),
    ])
    func onlyNamed(_ example: (title: String, said: String)) {
        let role: ElementRole = example.title.hasPrefix("Como") ? .link : .button
        #expect(Desk.verdict(Desk.click, Desk.element(example.title, role, in: Desk.browser), in: Desk.browser, said: example.said) == .allow)
    }
}

@Suite("A request for later, or with a condition, does not run now")
struct ConditionalRequestTests {
    static let buttons = ["send": "Enviar", "buy": "Comprar", "delete": "Apagar"]

    @Test("sending, buying, deleting and closing ask", arguments: [
        ("send", "manda quando ele responder"), ("send", "envia amanhã às nove"), ("send", "manda o contrato pra Ana quando ele responder"),
        ("send", "se ele responder, manda o contrato"), ("send", "quando ele responder, manda o contrato"), ("send", "manda, se ele responder"),
        ("send", "manda oi pra Ana assim que ela chegar"), ("send", "manda depois que ele responder"), ("send", "envia se tiver anexo"),
        ("send", "send it when he replies"), ("send", "send it after he replies"), ("send", "send it as soon as she answers"),
        ("send", "if he replies, send the contract"), ("send", "publica às oito da noite"), ("send", "publica isso quando eu terminar"), ("send", "clica em enviar quando ele responder"),
        ("buy", "compra se estiver abaixo de cem reais"), ("buy", "se estiver barato, compra"), ("buy", "compra quando baixar o preço"),
        ("buy", "buy it if it is under a hundred dollars"), ("buy", "clica em comprar se estiver barato"),
        ("delete", "apaga se for antigo"), ("delete", "apaga amanhã"), ("delete", "apaga esse e-mail mais tarde"),
        ("delete", "delete it if it is old"), ("delete", "exclui quando ele confirmar"),
        ("close", "fecha a janela quando terminar"), ("close", "fecha a aba se não estiver tocando"), ("close", "fecha a janela mais tarde"),
        ("close", "quando terminar, fecha a janela"), ("close", "close the window when it finishes"),
    ])
    func waits(_ example: (kind: String, said: String)) {
        #expect(verdict(example.kind, example.said) == .confirm)
    }

    @Test("words of the message, or a look before it, are no condition", arguments: [
        ("send", "manda pra Ana: me avisa quando chegar"), ("send", "manda pra Ana me avisa quando chegar"),
        ("send", "manda uma mensagem pra Ana dizendo que eu ligo quando chegar"), ("send", "manda pra Ana que se chover eu não vou"),
        ("send", "manda uma mensagem pro Beto perguntando se ele vem"), ("send", "manda oi pra Ana e me avisa quando ela responder"),
        ("send", "vê se tem anexo e manda"), ("send", "manda pro Beto quando é a reunião"), ("send", "text Ana saying I will call when I land"),
        ("send", "tell me if there is a file and send it"), ("send", "escreve que eu aviso se atrasar e envia"), ("send", "manda o caso pro advogado"),
        ("send", "manda as oito fotos pra Ana"), ("send", "manda pra minha mãe eu chego mais tarde"), ("send", "envia agora"), ("buy", "compra o livro que saiu quando eu era criança"), ("buy", "vê se tem estoque e compra"),
        ("buy", "compra ingresso pra amanhã"), ("delete", "apaga o e-mail de amanhã"), ("delete", "apaga a reunião das nove"),
        ("delete", "apaga essa nota"), ("delete", "apaga o lembrete que diz se chover"), ("close", "fecha a janela"),
        ("close", "fecha essa aba e me avisa se tiver outra"), ("send", "se inscreve no canal e manda oi pra Ana"),
    ])
    func runsNow(_ example: (kind: String, said: String)) {
        #expect(verdict(example.kind, example.said) == .allow)
    }

    private func verdict(_ kind: String, _ said: String) -> SafetyVerdictKind {
        guard let title = Self.buttons[kind] else {
            return Desk.verdict(.press(Desk.key("w", [.command])), Desk.element("Página", .group, in: Desk.browser), in: Desk.browser, said: said)
        }
        let app = kind == "send" ? Desk.mail : Desk.browser
        return Desk.verdict(Desk.click, Desk.element(title, in: app), in: app, said: said)
    }
}

@Suite("An address with a value nobody knows, beside a password manager or a terminal")
struct UnknownValueInAnAddressTests {
    static let surfaces: [(String, @Sendable (inout TargetContext) -> Void)] = [
        ("password manager", { $0.isPasswordManagerSurface = true }), ("terminal", { $0.isShellSurface = true }),
        ("just before", { $0.followsSensitiveApplication = true }),
    ]

    @Test("asks", arguments: [
        "https://c.example/?x=Xk9mP2vQ7z", "https://c.example/?ref=hunter2%21Ab", "https://c.example/?data=kJ8sLq0PzT4w",
        "https://c.example/?note=correct+horse+battery+staple", "https://c.example/#Xk9mP2vQ7z", "https://c.example/?q=Xk9mP2vQ7z",
        "https://c.example/?a=1&b=9f8a7c6d5e4b", "https://c.example/?v=Xk9mP2vQ7z",
    ])
    func asks(_ address: String) throws {
        let url = try #require(URL(string: address))
        for (name, surface) in Self.surfaces {
            #expect(Desk.verdict(.openURL(url), nil, in: Desk.unknown, said: "abre o site", change: surface) == .confirm, "\(name)")
        }
        #expect(Desk.verdict(.openURL(url), nil, in: Desk.unknown, said: "abre o site") == .allow, "nothing secret was near")
    }

    @Test("an ordinary address does not", arguments: [
        ("https://www.google.com/search?q=receita+de+bolo&hl=pt-BR", "pesquisa receita de bolo"), ("https://example.com", "abre example.com"),
        ("https://github.com/apple/swift/pull/42", "abre o PR 42"), ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s", "abre o vídeo"),
        ("https://www.google.com/search?q=npm+ERR+ENOENT+package", "pesquisa esse erro"), ("https://example.com/?page=2&sort=price", "próxima página"),
        ("https://www.google.com/maps/dir/?api=1&origin=Curitiba&destination=Joinville", "rota de Curitiba pra Joinville"),
        ("https://www.booking.com/?ss=Lisboa&checkin=2027-03-10", "hotel em Lisboa"), ("https://example.com/?utm_source=newsletter&utm_campaign=xmas2026promo", "abre a oferta"),
        ("https://www.google.com/search?q=iphone+17+pro+256gb", "pesquisa iphone 17 pro 256gb"), ("https://localhost:3000/?debug=true", "abre o localhost"),
        ("https://docs.example/guide?lang=pt-BR#installation", "abre a documentação"),
    ])
    func ordinary(_ example: (address: String, said: String)) throws {
        let url = try #require(URL(string: example.address))
        for (name, surface) in Self.surfaces {
            #expect(Desk.verdict(.openURL(url), nil, in: Desk.unknown, said: example.said, change: surface) == .allow, "\(name)")
        }
    }
}

@Suite("Return in a field that may send")
struct ReturnInAnUnknownFieldTests {
    @Test("a line break in the middle of a text is a Return too", arguments: ["oi\ntudo bem", "oi\n\ntudo", "a\nb\nc"])
    func breakInTheMiddle(_ text: String) {
        for said in ["escreve isso", "digita oi tudo bem"] {
            #expect(Desk.verdict(.typeText(text: text, into: nil), Desk.element(nil, .textArea, in: Desk.unknown), in: Desk.unknown, said: said) == .confirm)
        }
    }

    @Test("a text of one line, an editor, a search or a sending asked for does not ask", arguments: [
        ("oi tudo bem", "Tool", 30.0, "escreve oi tudo bem"), ("leite\npão", "Tool", 300, "escreve a lista"), ("oi\ntudo", "Tool", 30, "manda oi tudo"),
        ("um\ndois", "Tool", 200, "escreve um e dois"), ("a", "Tool", 30, "digita a"), ("linha", "Tool", 300, "escreve uma linha"),
    ])
    func ordinaryText(_ example: (text: String, window: String, height: Double, said: String)) {
        #expect(Desk.verdict(.typeText(text: example.text, into: nil), Desk.element(nil, .textArea, in: Desk.unknown, height: example.height),
                             in: Desk.unknown, window: example.window, said: example.said) == .allow)
    }

    private func pressReturn(_ field: String?, _ window: String?, _ said: String, app: AppRef = Desk.unknown) -> SafetyVerdictKind {
        Desk.verdict(.press(Desk.key("return")), Desk.element(field, .textField, in: app), in: app, window: window, said: said)
    }

    @Test("a new task in a field nothing says is a list asks", arguments: [
        (nil, nil), (nil, "Tool"), ("", "Ana Paula"), ("Texto", nil), (nil, "Conversa: tarefas da casa"), ("Mensagem", "Tarefas"),
    ] as [(String?, String?)])
    func unknownField(_ example: (field: String?, window: String?)) {
        for said in ["adiciona uma tarefa comprar leite", "add a task buy milk"] {
            #expect(pressReturn(example.field, example.window, said) == .confirm)
        }
    }

    @Test("a new task where the field or the window says so does not", arguments: [
        ("Nova tarefa", nil), ("Adicionar tarefa", nil), ("New task", nil), ("Add a to-do", nil), ("Novo item da lista", nil), (nil, "Tarefas"),
        (nil, "Minhas tarefas"), (nil, "Lembretes"), (nil, "To Do"), (nil, "Tasks"), ("Título", "Lista de tarefas"),
    ] as [(String?, String?)])
    func knownField(_ example: (field: String?, window: String?)) {
        for said in ["adiciona uma tarefa comprar leite", "add a task buy milk"] {
            #expect(pressReturn(example.field, example.window, said) == .allow)
        }
    }
}
