import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Steps that do no harm go without a question for whoever is near this Mac. Beside each one is the screen that looks alike and
/// where the same step may send, share or change something else.
@Suite("What the screen shows to do no harm does not ask")
struct HarmlessStepsOnTheScreenTests {
    private typealias Node = StepScreen.Node

    private static func post(_ kids: [Node], index: Int = 0, at y: Double = 100) -> Node {
        StepScreen.group("post\(index)", subrole: "AXDocumentArticle", frame: Rect(x: 0, y: y, width: 600, height: 200),
                         [StepScreen.text("words\(index)", "Um texto inventado", at: 0, y)] + kids)
    }
    private static func press(_ id: String = "go") -> Action { .on(id) }
    private static func click(_ id: String = "go") -> Action { .click(target: .element(ElementID(rawValue: id)), button: .left, count: 1) }

    // MARK: Where one writes a reply

    static let opening = ["Responder", "Responder a todos", "Encaminhar", "Comentar", "Reply", "Reply All", "Forward", "Comment"]

    @Test("a reply, a forward and a comment, with nothing written yet", arguments: opening)
    func reply(name: String) async {
        let button = StepScreen.button("go", name, at: 0, 250)
        for screen in [
            StepScreen.page([Self.post([button])]), StepScreen.page([StepScreen.text("t", "Uma mensagem"), button]),
            StepScreen.page([Self.post([button, StepScreen.box("box", "Adicione um comentário", "", at: 0, 280)])]),
            // A text of its own page, a search, and what another post has written, far from here.
            StepScreen.page([StepScreen.line("search", "Buscar", "praia", at: 0, 90), Self.post([button]),
                             Self.post([StepScreen.box("far", "Adicione um comentário", "Que lindo", at: 0, 800)], index: 1, at: 700)]),
            StepScreen(app: StepScreen.mail, title: "Entrada", nodes: [button, StepScreen.line("search", "Buscar", "orçamento", at: 500, 0)]),
            StepScreen(app: StepScreen.other, title: "Mural", nodes: [button, StepScreen.box("box", "Resposta", "", at: 0, 300)]),
        ] {
            await screen.expectOnlyNear(Self.press())
            #expect(await screen.answer(Self.click()) == .runs)
        }
    }

    @Test("with something written, the same button may send it", arguments: ["Responder", "Comentar", "Encaminhar", "Reply", "Comment", "Forward"])
    func written(name: String) async {
        let button = StepScreen.button("go", name, at: 0, 250)
        // Written, hidden by the reading, not told, or in a text inside the box.
        let inside = StepScreen.box("box", "Adicione um comentário", "", at: 0, 280).with { $0.kids = [StepScreen.text("line", "Que lindo", at: 0, 280)] }
        for box in ["Que lindo", "<hidden len=9>", nil].map({ StepScreen.box("box", "Adicione um comentário", $0, at: 0, 280) }) + [inside] {
            await StepScreen.page([Self.post([button, box])]).expectQuestion(Self.press(), "in the same item")
            await StepScreen.page([Self.post([button]), box]).expectQuestion(Self.press(), "beside it")
            await StepScreen.page([button, box.with { $0.frame.origin.y = 600 }]).expectQuestion(Self.press(), "in a page with no items")
            await StepScreen.page([Self.post([StepScreen.group("dialog", subrole: "AXApplicationDialog", [button, box.with { $0.frame.origin.y = 700 }])])])
                .expectQuestion(Self.press(), "in the same dialog")
            await StepScreen(app: StepScreen.mail, title: "Nova mensagem", nodes: [button, box]).expectQuestion(Self.press(), "in the window")
        }
    }

    @Test("what nobody could see asks")
    func unseen() async {
        let button = StepScreen.button("go", "Responder", at: 0, 250), empty = StepScreen.box("box", "Resposta", "", at: 0, 280)
        // A page inside the page may be the text itself.
        await StepScreen.page([Self.post([button, StepScreen.group("frame", "AXWebArea", frame: Rect(x: 0, y: 280, width: 400, height: 90), [])])]).expectQuestion(Self.press())
        // A dialog open somewhere else, and an application that shows no field at all.
        await StepScreen.page([Self.post([button]), StepScreen.group("dialog", subrole: "AXApplicationDialog", [empty])]).expectQuestion(Self.press())
        await StepScreen(app: StepScreen.other, title: "Mural", nodes: [button]).expectQuestion(Self.press())
        // What a dialog forwards was chosen before.
        let forward = StepScreen.group("dialog", subrole: "AXApplicationDialog", [StepScreen.button("go", "Encaminhar", at: 0, 250), empty])
        await StepScreen.page([forward]).expectQuestion(Self.press())
        await StepScreen(app: StepScreen.mail, title: "Mail", nodes: [forward.with { ($0.raw, $0.subrole) = ("AXSheet", nil) }]).expectQuestion(Self.press())
        await StepScreen.page([forward.with { $0.kids[0].name = "Responder" }]).expectOnlyNear(Self.press())
    }

    @Test("a reading that left a part out is asked again, and in doubt the question comes")
    func askedAgain() async {
        let button = StepScreen.button("go", "Responder", at: 0, 250)
        for change in [{ $0.leftOut = true }, { $0.truncated = true }] as [@Sendable (inout StepScreen) -> Void] {
            let screen = StepScreen.page([Self.post([button])]).with(change)
            await screen.expectQuestion(Self.press(), "nobody asked again")
            await screen.with { $0.again = StepReread() }.expectQuestion(Self.press(), "a part did not answer")
            await screen.with { $0.again = StepReread(isSomethingWritten: true) }.expectQuestion(Self.press())
            await screen.with { $0.again = StepReread(isSomethingWritten: false) }.expectOnlyNear(Self.press())
            // What the screen shows is not forgotten.
            var written = screen.with { $0.again = StepReread(isSomethingWritten: false) }
            written.nodes[1].kids.append(StepScreen.box("box", "Resposta", "Que lindo", at: 0, 600))
            await written.expectQuestion(Self.press())
        }
    }

    @Test("sending, publishing and inviting always ask", arguments: [
        "Enviar", "Publicar", "Postar", "Tweetar", "Enviar resposta", "Responder e pagar", "Responder: Obrigado!", "Enviar convite", "Convidar", "Dar acesso",
        "Send", "Publish", "Post", "Tweet", "Send reply", "Reply and pay", "Reply: Thanks!", "Send invite", "Invite", "Give access",
        "Compartilhar tela", "Compartilhar agora", "Compartilhar com Ana", "Share screen", "Share now", "Share with Ana", "Share post",
    ])
    func alwaysAsks(name: String) async {
        let button = StepScreen.button("go", name, at: 0, 250)
        for screen in [StepScreen.page([Self.post([button])]), StepScreen(app: StepScreen.mail, title: "Entrada", nodes: [button])] {
            for speaker in [RequestSpeaker.caller, .anyone, .overheard, .loudspeaker] {
                #expect(await screen.answer(Self.press(), by: speaker, said: "clica em \(name)") != .runs, "\(speaker)")
            }
        }
    }

    // MARK: The menu that shares

    @Test("sharing, when it only opens the menu", arguments: ["Compartilhar", "Share", "Compartilhar…", "Compartilhar esta página", "Share this article"])
    func share(name: String) async {
        let button = StepScreen.button("go", name, at: 300, 250)
        for screen in [
            StepScreen.page([Self.post([button])]), StepScreen.page([StepScreen.text("t", "Uma notícia", at: 0, 100), button]),
            StepScreen.page([Self.post([button, StepScreen.box("box", "Adicione um comentário", "", at: 0, 280)])]),
            StepScreen.page([StepScreen.text("t", "Uma notícia")], bar: [button]),
            StepScreen(app: StepScreen.finder, title: "Documentos", nodes: [button]),
            StepScreen(app: StepScreen.other, title: "Mural", nodes: [button, StepScreen.text("t", "Um texto")]),
            // The text of the document itself is no caption.
            StepScreen.page([button, StepScreen.text("t", "Relatório", at: 0, 90),
                             StepScreen.box("doc", "Conteúdo do documento", "Um texto inventado", at: 0, 200, width: 1_000, height: 500)]),
        ] { await screen.expectOnlyNear(Self.press()) }
    }

    @Test("sharing what was chosen or written, or the screen, asks")
    func shareAsks() async {
        let button = StepScreen.button("go", "Compartilhar", at: 300, 250), chosen = StepScreen.text("who", "Ana Lima", at: 0, 200)
        func dialog(_ raw: String, _ subrole: String?) -> Node { StepScreen.group("dialog", raw, subrole: subrole, [chosen, button]) }
        await StepScreen.page([dialog("AXGroup", "AXApplicationDialog")]).expectQuestion(Self.press(), "a dialog of the page")
        for raw in ["AXSheet", "AXPopover"] {
            await StepScreen(app: StepScreen.notes, title: "Notas", nodes: [dialog(raw, nil)]).expectQuestion(Self.press(), "\(raw)")
        }
        await StepScreen.page([Self.post([button]), StepScreen.group("dialog", subrole: "AXApplicationDialog", [chosen])]).expectQuestion(Self.press(), "over it")
        await StepScreen.page([Self.post([button, StepScreen.box("box", "Adicione um comentário", "Que lindo", at: 0, 280)])]).expectQuestion(Self.press(), "written")
        // The box is still empty, and what goes is the picture beside it.
        for name in ["Diga algo sobre isso", "Escreva uma legenda", nil] as [String?] {
            await StepScreen.page([Self.post([button, StepScreen.box("box", name, "", at: 0, 280)])]).expectQuestion(Self.press(), "\(name ?? "no name")")
        }
        await StepScreen.page([Self.post([button]), StepScreen.box("box", "Write a caption", "", at: 0, 650)]).expectQuestion(Self.press(), "a caption far from it")
        for call in ["Desativar microfone", "Ligar câmera", "Sair da chamada", "Participantes", "Leave meeting"] {
            await StepScreen.page([Self.post([button]), StepScreen.button("call", call, at: 0, 600)]).expectQuestion(Self.press(), "\(call)")
            await StepScreen(app: StepScreen.finder, title: "Chamada", nodes: [button, StepScreen.button("call", call, at: 0, 600)]).expectQuestion(Self.press(), "\(call)")
        }
    }

    @Test("sharing where the screen was not read whole asks")
    func shareUnread() async {
        let button = StepScreen.button("go", "Compartilhar", at: 300, 250)
        await StepScreen.page([Self.post([button])]).with { $0.truncated = true }.expectQuestion(Self.press())
        for leftOut in [true, false] { await StepScreen.page([button]).with { $0.leftOut = leftOut }.expectQuestion(Self.press(), "only its controls were read") }
        await StepScreen.page([StepScreen.text("t", "Uma notícia"), StepScreen.group("frame", "AXWebArea", [StepScreen.text("who", "Ana Lima"), button])])
            .expectQuestion(Self.press(), "a page inside the page")
        // A browser whose page is not there: the button may be of the page.
        await StepScreen(app: StepScreen.safari, title: "Página", nodes: [button, StepScreen.text("t", "Uma notícia")]).expectQuestion(Self.press())
    }

    // MARK: A player

    private static func slider(_ name: String, raw: String = "AXSlider") -> Node {
        Node(id: "slider", role: .slider, raw: raw, name: name, value: "40", frame: Rect(x: 0, y: 600, width: 200, height: 20))
    }

    @Test("a little more and a little less of a player", arguments: [
        "Volume", "Controle deslizante de volume", "Seek slider", "Barra de progresso", "Volume slider", "Posição da música", "Linha do tempo",
    ])
    func player(name: String) async {
        for pause in ["Pausar", "Play"] {
            for screen in [StepScreen.page([Self.slider(name), StepScreen.button("pause", pause, at: 300, 600)]),
                           StepScreen(app: StepScreen.music, title: "Música", nodes: [Self.slider(name), StepScreen.button("pause", pause, at: 300, 600)])] {
                for action in ["AXIncrement", "AXDecrement"] { await screen.expectOnlyNear(.on("slider", action)) }
            }
        }
    }

    @Test("another slider asks as ever")
    func otherSliders() async {
        let pause = StepScreen.button("pause", "Pausar", at: 300, 600)
        for name in ["Brilho", "Volume de vendas", "Quantidade", "Tempo de entrega", "Zoom", "Volume máximo permitido", "Budget", "Sales volume"] {
            await StepScreen.page([Self.slider(name), pause]).expectQuestion(.on("slider", "AXIncrement"), "\(name)")
        }
        // "Volume" with no player around, and what is no slider.
        await StepScreen.page([Self.slider("Volume")]).expectQuestion(.on("slider", "AXIncrement"))
        await StepScreen.page([Self.slider("Volume", raw: "AXIncrementor"), pause]).expectQuestion(.on("slider", "AXIncrement"))
        let settings = AppRef(bundleID: "com.apple.systempreferences", name: "Ajustes", pid: 8)
        await StepScreen(app: settings, title: "Som", nodes: [Self.slider("Volume"), pause]).expectQuestion(.on("slider", "AXIncrement"))
    }

    // MARK: Return that sends nothing

    private static func document(_ name: String? = "Conteúdo do documento", width: Double = 700, height: Double = 560, beside others: [Node] = []) -> StepScreen {
        StepScreen.page([StepScreen.text("t", "Relatório", at: 0, 90),
                         StepScreen.box("doc", name, "Primeira linha", at: 0, 140, width: width, height: height).with { $0.isFocused = true }] + others)
    }
    private static let breaks: [Action] = [.pressing("return"), .typeText(text: "Um\nDois", into: nil)]

    @Test("a line in the document that fills the page")
    func documentLine() async {
        let comment = Self.post([StepScreen.button("answer", "Responder", at: 800, 620)], index: 9, at: 600)
        for screen in [Self.document(), Self.document(nil), Self.document(beside: [StepScreen.button("share", "Compartilhar", at: 900, 90)]), Self.document(beside: [comment])] {
            for action in Self.breaks { await screen.expectOnlyNear(action) }
        }
    }

    @Test("a box that writes to somebody, or a page with what sends, buys or accepts, asks")
    func notADocument() async {
        for screen in [Self.document(height: 120), Self.document("Mensagem"), Self.document("Write a comment"), Self.document("Terminal"),
                       Self.document().with { $0.truncated = true }, Self.document().with { $0.flows = [.messaging] },
                       Self.document().with { $0.again = StepReread(selectedText: .something("Primeira")) },
                       Self.document(beside: [StepScreen.group("dialog", subrole: "AXApplicationDialog", [StepScreen.text("ask", "Substituir?")])])] {
            for action in Self.breaks { await screen.expectQuestion(action, "\(screen.nodes[1].kids[1].name ?? "")") }
        }
        for button in ["Enviar", "Publicar", "Comentar", "Comprar agora", "Pagar", "Aceitar", "Confirmar pedido", "Send", "Submit", "Buy now", "I agree"] {
            for action in Self.breaks { await Self.document(beside: [StepScreen.button("go", button, at: 900, 90)]).expectQuestion(action, "\(button)") }
        }
        // With only its controls read, nobody knows of a dialog. A page read whole that has nothing else has none.
        var controls = Self.document()
        controls.nodes[1].kids.removeFirst()
        for action in Self.breaks {
            await controls.with { $0.leftOut = true }.expectQuestion(action)
            await controls.expectOnlyNear(action)
        }
    }

    @Test("a name in the Finder, and only on its list")
    func renaming() async {
        func folder(_ focus: Node, title: String = "Documentos") -> StepScreen { StepScreen(app: StepScreen.finder, title: title, nodes: [focus.with { $0.isFocused = true }]) }
        let list = StepScreen.group("files", "AXOutline", [])
        await folder(list).expectOnlyNear(.pressing("return"), said: "renomeia para contrato")
        await folder(StepScreen.button("trash", "Mover para o Lixo")).expectQuestion(.pressing("return"))
        await folder(list, title: "Conectar ao Servidor").expectQuestion(.pressing("return"))
        #expect(await folder(list).with { $0.app = StepScreen.other }.answer(.pressing("return")).asks)
    }

    // MARK: What stays

    @Test("buying, paying, accepting, installing, erasing and removing are not made easier", arguments: [
        "Remover do carrinho", "Comprar", "Pagar", "Aceitar", "Instalar", "Excluir para sempre", "Apagar", "Sair da conta",
        "Remove from cart", "Buy", "Pay", "Accept", "Install", "Delete forever", "Delete", "Sign out",
    ])
    func stays(name: String) async {
        for screen in [StepScreen.page([Self.post([StepScreen.button("go", name, at: 0, 250)])]), StepScreen.page([StepScreen.text("t", "Um texto"), StepScreen.button("go", name)])] {
            for speaker in [RequestSpeaker.anyone, .overheard, .loudspeaker] { #expect(await screen.answer(Self.press(), by: speaker) != .runs, "\(speaker)") }
        }
    }
}
