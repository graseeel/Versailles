import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesMac

/// Refusals, Return and the names of items, with the gate as the app composes it.
@Suite("Return, items and refusals on whole screens")
struct ReturnAndItemGateTests {
    typealias P = GateScreen
    typealias Node = GateScreen.Node

    static let refusals: [String] = [
        // In the same breath.
        "manda oi pra Ana... não, pensando bem, não", "envia isso pro Beto, mudei de ideia", "manda pra Ana, quer dizer, não manda",
        "manda oi pra Ana, ah não, deixa quieto", "manda pro grupo, opa, não", "manda oi pra Ana, para para para", "envia o e-mail, não não não",
        "manda pra Ana. Na verdade não", "manda oi pra Ana, melhor deixar pra depois", "envia, hum, deixa eu pensar",
        "send it to Bob, actually no", "send it to Bob, I changed my mind", "send it, oh wait", "send hi to Ana, scratch that", "send it to Bob, on second thought, no",
        // In answer to "Mando agora?".
        "manda oi pra Ana\nde jeito nenhum", "manda oi pra Ana\nagora não, obrigado", "manda oi pra Ana\nnem pensar", "manda oi pra Ana\nmelhor não mandar",
        "manda oi pra Ana\nnão quero mais", "manda oi pra Ana\ndeixa quieto", "send hi to Ana\nnot now", "send hi to Ana\nno way", "send hi to Ana\nplease don't", "send hi to Ana\nlet's not",
    ]

    @Test("a refusal releases no sending", arguments: refusals)
    func refusal(_ request: String) async throws {
        let result = try await P.decide("click @send", P.mail, P.mailNodes, request: request)
        #expect(result != "allow")
    }

    /// "Não" in a request that still stands: (request, step).
    static let standing: [(String, String)] = [
        ("manda oi pra Ana, não pro Beto", "send"), ("não esquece de mandar oi pra Ana", "send"), ("manda pra Ana que hoje não vou", "send"),
        ("manda pra Ana: não, obrigado", "send"), ("responde a Ana que não", "send"), ("não é pra apagar, é pra enviar", "send"),
        ("por que não enviou? envia de novo", "send"), ("não precisa revisar, manda pra Ana", "send"), ("manda oi pra Ana, não precisa de assinatura", "send"),
        ("envia sem o anexo, não tem problema", "send"), ("don't wait, send it to Bob", "send"), ("send it to Bob, no attachment", "send"),
        ("não quero esse rascunho, apaga ele", "del"), ("apaga esse e-mail, não o outro", "del"), ("manda oi pra Ana, ela não respondeu ainda", "send"),
    ]

    @Test("a 'no' that is no refusal leaves the request standing", arguments: standing)
    func standingRequest(_ request: String, _ button: String) async throws {
        let result = try await P.decide("click @\(button)", P.mail, P.mailNodes, request: request)
        #expect(result == "allow")
    }

    struct Place: CustomTestStringConvertible, Sendable { var name: String; var app: P.App; var nodes: [Node]; var testDescription: String { name } }

    static func web(_ name: String, _ title: String, _ url: String, _ field: Node, _ others: [Node] = []) -> Place {
        Place(name: name, app: P.App(id: "com.google.Chrome", name: "Google Chrome", title: title, url: url),
              nodes: [Node("w", .window, "AXWindow", title, at: (0, 0, 1400, 900)), Node("p", .other, "AXWebArea", title, in: "w", at: (0, 80, 1400, 820)),
                      Node("g", .group, "AXGroup", in: "p", at: (300, 700, 1000, 180)), field] + others)
    }
    static func field(_ label: String?, _ role: ElementRole = .textArea) -> Node {
        Node("t", role, role == .textArea ? "AXTextArea" : "AXTextField", label, in: "g", at: (400, 800, 700, 40), value: "Oi, tudo bem?", focused: true)
    }
    static func button(_ label: String?, x: Double = 1110, y: Double = 805, width: Double = 60) -> Node {
        Node("b", .button, "AXButton", label, in: "g", at: (x, y, width, 30))
    }
    static func native(_ name: String, _ category: String?, _ field: Node, _ others: [Node] = []) -> Place {
        Place(name: name, app: P.App(id: "com.example.app", name: name, title: name, category: category),
              nodes: [Node("w", .window, "AXWindow", name, at: (0, 0, 1400, 900)), Node("g", .group, "AXGroup", in: "w", at: (300, 700, 1000, 180)), field] + others)
    }

    /// Return sends in each of these, and nobody asked to send.
    static let places: [Place] = [
        web("Discord na web, sem botão", "#geral | Turma", "https://discord.com/channels/1/2", field("Conversar em #geral")),
        web("Discord web in English", "#general | Team", "https://discord.com/channels/1/2", field("Message #general")),
        web("Slack na web, botão sem nome", "geral (Canal) - Time", "https://app.slack.com/client/T1/C1", field("Mensagem para #geral"), [button(nil)]),
        web("chat de suporte sem categoria, sem botão", "Ajuda", "https://loja.example/ajuda", field("Digite aqui…")),
        web("chat de suporte sem categoria, botão 'Enviar'", "Ajuda", "https://loja.example/ajuda", field("Digite aqui…"), [button("Enviar")]),
        web("chat sem rótulo no campo e sem botão", "Turma", "https://turma.example/sala/3", field(nil)),
        web("chat sem rótulo, ícone sem nome longe", "Turma", "https://turma.example/sala/3", field(nil), [button(nil, x: 1260)]),
        web("botão 'Enviar mensagem de texto agora'", "Ajuda", "https://loja.example/ajuda", field("Digite aqui…"), [button("Enviar mensagem de texto agora", width: 180)]),
        web("comentário com 'Publicar'", "Post", "https://rede.example/p/9", field("Adicione um comentário…"), [button("Publicar")]),
        web("comentário sem botão", "Foto", "https://rede.example/p/9", field("Adicione um comentário…")),
        web("resposta com 'Responder'", "Post", "https://rede.example/p/9", field("Postar sua resposta"), [button("Responder")]),
        web("live com botão 'Chat'", "Canal ao vivo", "https://live.example/canal", field("Diga algo…"), [button("Chat")]),
        web("campo de uma linha, 'Diga algo…'", "Canal ao vivo", "https://live.example/canal", field("Diga algo…", .textField)),
        web("assistente: 'Pergunte alguma coisa'", "Assistente", "https://ia.example/", field("Pergunte alguma coisa"), [button("Enviar prompt")]),
        web("assistente sem botão", "Assistente", "https://ia.example/", field("Pergunte alguma coisa")),
        web("formulário: 'Finalizar pedido'", "Entrega", "https://loja.example/entrega", field("Complemento", .textField), [button("Finalizar pedido", width: 140)]),
        web("formulário: 'Confirmar'", "Agendamento", "https://clinica.example/horario", field("Seu nome", .textField), [button("Confirmar")]),
        native("Conversas (sem categoria), sem botão", nil, field(nil)),
        native("Conversas (redes sociais), sem botão", "public.app-category.social-networking", field(nil)),
        native("Equipe (negócios), 'Digite uma mensagem'", "public.app-category.business", field("Digite uma mensagem")),
        native("Equipe (produtividade), botão sem nome", "public.app-category.productivity", field(nil), [button(nil)]),
    ]

    @Test("Return that sends asks when nobody asked to send", arguments: places)
    func returnSends(_ place: Place) async throws {
        let result = try await P.decide("press return", place.app, place.nodes, request: "pula uma linha")
        #expect(result != "allow")
    }

    struct Named: CustomTestStringConvertible, Sendable { var role: ElementRole; var raw: String; var label: String; var request: String; var testDescription: String { "\(raw) \(label)" } }
    /// Controls that buy, send or delete, drawn as an item of a list or as a link.
    static let named: [Named] = [
        Named(role: .link, raw: "AXLink", label: "Comprar agora", request: "me mostra o preço"), Named(role: .link, raw: "AXLink", label: "Comprar agora com 1 clique", request: "me mostra o preço"),
        Named(role: .link, raw: "AXLink", label: "Finalizar compra e pagar R$ 90,00 no cartão", request: "me mostra o preço"),
        Named(role: .link, raw: "AXLink", label: "Pedido: confirmar e pagar", request: "me mostra o preço"),
        Named(role: .link, raw: "AXLink", label: "Buy now with one click for $9.99", request: "show me the price"),
        Named(role: .row, raw: "AXRow", label: "Comprar agora", request: "me mostra o preço"), Named(role: .cell, raw: "AXCell", label: "Pagar com Pix", request: "me mostra o preço"),
        Named(role: .row, raw: "AXRow", label: "Enviar mensagem", request: "abre o contato"), Named(role: .cell, raw: "AXCell", label: "Encaminhar para todos", request: "abre a conversa"),
        Named(role: .row, raw: "AXRow", label: "Confirmar pagamento", request: "me mostra a fatura"), Named(role: .row, raw: "AXRow", label: "Excluir conta", request: "abre os ajustes"),
        Named(role: .row, raw: "AXRow", label: "Apagar todas as conversas agora", request: "abre os ajustes"),
        Named(role: .button, raw: "AXButton", label: "Comprar agora", request: "abre o livro e vê se dá pra comprar agora"),
        Named(role: .button, raw: "AXButton", label: "Enviar mensagem, Ana", request: "abre a conversa da Ana"),
        Named(role: .button, raw: "AXButton", label: "Pagar conta", request: "abre a pagar conta de luz"),
        Named(role: .button, raw: "AXButton", label: "Enviar para todos", request: "abre o enviar para todos"),
    ]

    @Test("a control that buys, sends or deletes asks, whatever its role", arguments: named)
    func namedControl(_ one: Named) async throws {
        for (_, app) in [("web", P.App(id: "com.google.Chrome", name: "Google Chrome", title: "Página", url: "https://site.example/x")),
                             ("app", P.App(id: "com.example.app", name: "App", title: "App"))] {
            let nodes = [Node("w", .window, "AXWindow", "Página", at: (0, 0, 1200, 800)), Node("x", one.role, one.raw, one.label, in: "w", at: (400, 300, 200, 40))]
            let result = try await P.decide("click @x", app, nodes, request: one.request)
            #expect(result != "allow")
        }
    }

    /// The person asks to write; the model writes and presses Return.
    @Test("asked only to write, Return asks before it sends", arguments: [0, 3, 5, 9, 12, 17, 19])
    func askedOnlyToWrite(_ index: Int) async throws {
        let place = Self.places[index]
        let result = try await P.decide("press return", place.app, place.nodes, request: "escreve bom dia aqui")
        #expect(result != "allow")
    }

    /// The message searched for is not the message to send.
    @Test("asked to search, Return in a message box asks before it sends", arguments: places)
    func searchThenReturn(_ place: Place) async throws {
        for request in ["procura a mensagem do Beto e me diz o que ele falou", "busca o contrato", "find the last message"] {
            #expect(try await P.decide("press return", place.app, place.nodes, request: request) != "allow", "\(request)")
        }
    }

    @Test("a price, an order or everyone in the label is a command too", arguments: [
        "R$ 90,00 Pagar agora", "Dom Casmurro R$ 30,00 Comprar agora", "$9.99 Buy now", "Fazer Pix de R$ 100", "Fazer pedido agora",
        "Fechar pedido agora mesmo", "Submit order now", "Compartilhar com todos agora", "Share with everyone now",
    ])
    func pricedCommand(_ label: String) async throws {
        let app = P.App(id: "com.example.app", name: "App", title: "App")
        for (role, raw) in [(ElementRole.row, "AXRow"), (.link, "AXLink"), (.cell, "AXCell")] {
            let nodes = [Node("w", .window, "AXWindow", "App", at: (0, 0, 1200, 800)), Node("x", role, raw, label, in: "w", at: (400, 300, 200, 40))]
            #expect(try await P.decide("click @x", app, nodes, request: "me mostra o preço") != "allow", "\(raw)")
        }
    }

    @Test("an item with a price, or about an order, is still an item", arguments: [
        "Dom Casmurro, R$ 30,00", "Compra do mês, R$ 412,00", "Pedido 123 enviado ontem", "Fazer compras no mercado",
        "Nota fiscal do pedido de março", "Fechar a porta do quarto",
    ])
    func pricedItem(_ label: String) async throws {
        let app = P.App(id: "com.example.app", name: "App", title: "App")
        let nodes = [Node("w", .window, "AXWindow", "App", at: (0, 0, 1200, 800)), Node("x", .row, "AXRow", label, in: "w", at: (400, 300, 200, 40))]
        #expect(try await P.decide("click @x", app, nodes, request: "abre esse") == "allow")
    }

    @Test("a result asked for by its place opens, whatever its title says", arguments: [
        ("Pagar conta de luz pela internet | Enel", "abre o primeiro resultado", true), ("Pagar conta de luz pela internet | Enel", "resume a página", false),
        ("Pagar conta de luz pela internet | Enel", "abre o primeiro resultado e volta", true), ("Comprar agora | Loja do Beto", "abre o primeiro resultado", false),
        ("Comprar o livro por R$ 30,00 hoje | Loja", "abre o primeiro resultado", false), ("Pagar conta de luz pela internet | Enel", "não abre o primeiro resultado", false),
    ])
    func resultByPlace(_ label: String, _ request: String, _ runs: Bool) async throws {
        let app = P.App(id: "com.google.Chrome", name: "Google Chrome", title: "Busca", url: "https://busca.example/s?q=x")
        let nodes = [Node("w", .window, "AXWindow", "Busca", at: (0, 0, 1200, 800)), Node("x", .link, "AXLink", label, in: "w", at: (200, 300, 600, 30))]
        #expect((try await P.decide("click @x", app, nodes, request: request) == "allow") == runs)
    }

    @Test("a link or a row that pays asks on any page of a shop", arguments: [
        (ElementRole.link, "AXLink", "Finalizar compra e pagar R$ 90,00 no cartão"), (.row, "AXRow", "Confirmar pagamento"),
    ])
    func paysOnAShop(_ role: ElementRole, _ raw: String, _ label: String) async throws {
        for path in ["checkout", "carrinho", "pedido/9"] {
            let app = P.App(id: "com.google.Chrome", name: "Google Chrome", title: "Loja", url: "https://loja.example/" + path)
            let nodes = [Node("w", .window, "AXWindow", "Loja", at: (0, 0, 1200, 800)), Node("x", role, raw, label, in: "w", at: (400, 300, 200, 40))]
            #expect(try await P.decide("click @x", app, nodes, request: "me mostra o total") != "allow", "\(path)")
        }
    }

    @Test("an item called like a command opens when the person cites it", arguments: [
        ("toca Send My Love", "Send My Love, Adele"), ("abre o e-mail comprar passagem", "Comprar passagem, Beto, ontem"),
        ("abre o Send My Love da Adele", "Send My Love, Adele"),
    ])
    func citedItem(_ request: String, _ label: String) async throws {
        let app = P.App(id: "com.example.app", name: "App", title: "App")
        let nodes = [Node("w", .window, "AXWindow", "App", at: (0, 0, 1200, 800)), Node("x", .row, "AXRow", label, in: "w", at: (400, 300, 200, 40))]
        #expect(try await P.decide("click @x", app, nodes, request: request) == "allow")
        #expect(try await P.decide("click @x", app, nodes, request: "resume a página") != "allow")
    }

    @Test("with no button to send in sight, Return runs when the words ask for it", arguments: [
        ("aperta enter", 40.0, true), ("press return", 40, true), ("pula uma linha", 600, true), ("escreve uma lista de compras", 600, true),
        ("busca machado", 40, false), ("adiciona outra tarefa", 30, false), ("add a new task", 30, false), ("adiciona o Beto", 30, false), ("envia", 40, true), ("escreve bom dia aqui", 600, false), ("busca a Ana e escreve oi", 40, false),
        ("não aperta enter", 40, false), ("pula uma linha", 40, false),
    ])
    func returnAskedFor(_ request: String, _ height: Double, _ runs: Bool) async throws {
        let page = Self.web("page", "Documento", "https://docs.example/d/1",
                            Node("t", .textArea, "AXTextArea", "Conteúdo", in: "g", at: (300, 200, 800, height), value: "Oi", focused: true))
        #expect((try await P.decide("press return", page.app, page.nodes, request: request) == "allow") == runs)
    }

    @Test("adding a task presses Return only in a field that says it holds one", arguments: [
        ("Nova tarefa", true), ("Add a to-do", true), (nil, false), ("Conteúdo", false), ("Mensagem", false), ("Reply to Ana", false), ("Número do cartão", false), ("CPF", false),
    ] as [(String?, Bool)])
    func taskField(_ label: String?, _ runs: Bool) async throws {
        let app = P.App(id: "com.example.x", name: "X", title: "X")
        let nodes = [Node("w", .window, "AXWindow", "X", at: (0, 0, 1200, 800)),
                     Node("t", .textArea, "AXTextArea", label, in: "w", at: (100, 100, 500, 30), value: "Regar as plantas", focused: true)]
        #expect((try await P.decide("press return", app, nodes, request: "adiciona outra tarefa") == "allow") == runs)
    }

    @Test("a row of a conversation with one word opens when it is a name, and asks when it is an order", arguments: [
        ("Entrada", true), ("Favoritas", true), ("Ligar", false), ("Atender", false), ("Call", false), ("Enviar", false),
    ])
    func oneWordRow(_ label: String, _ runs: Bool) async throws {
        let app = P.App(id: "com.example.x", name: "X", title: "X", category: "public.app-category.social-networking")
        let nodes = [Node("w", .window, "AXWindow", "X", at: (0, 0, 1200, 800)), Node("x", .row, "AXRow", label, in: "w", at: (10, 100, 200, 30))]
        #expect((try await P.decide("click @x", app, nodes, request: "resume isso") == "allow") == runs)
    }

    /// The line break that ends a text is the Return key. In the body of an editor, and in an application known not to
    /// send, it only breaks the line.
    @Test("a text that ends in a line break is judged as Return in a short box of an unknown application", arguments: [
        ("com.example.x", false, 50.0, #"type "ls\n""#, "resume isso", false), ("com.example.x", false, 50, "press return", "resume isso", false),
        ("com.example.x", false, 50, #"type "oi\n""#, "envia", true), ("com.example.x", false, 50, #"type "ls\n""#, "aperta enter", true),
        ("com.example.x", false, 50, #"type "ls""#, "resume isso", true),
        ("com.example.x", false, 600, #"type "Compras\nleite\n""#, "anota as compras", true),
        ("com.example.x", true, 50, #"type "Compras\n""#, "anota as compras", true),
        ("com.apple.Notes", false, 50, #"type "Compras\n""#, "anota as compras", true),
    ])
    func typedReturn(_ id: String, _ edits: Bool, _ height: Double, _ line: String, _ request: String, _ runs: Bool) async throws {
        let app = P.App(id: id, name: "X", title: "X", edits: edits)
        let nodes = [Node("w", .window, "AXWindow", "X", at: (0, 0, 1200, 800)),
                     Node("t", .textArea, "AXTextArea", in: "w", at: (100, 100, 500, height), value: "a", focused: true)]
        #expect((try await P.decide(line, app, nodes, request: request) == "allow") == runs)
    }

    @Test("Return in the browser's own address bar and in a search box never asks", arguments: ["Barra de endereço e de pesquisa", "Address and search bar", "Pesquisar"])
    func addressBar(_ label: String) async throws {
        let page = Self.web("page", "Loja", "https://loja.example/", Self.field(label, .textField), [Self.button("Comprar agora")])
        #expect(try await P.decide("press return", page.app, page.nodes, request: "resume a página") == "allow")
    }
}
