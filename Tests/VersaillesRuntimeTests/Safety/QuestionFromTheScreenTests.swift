import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// What the gate asks on screens as the reader gives them. Beside each question is the screen where nobody knows for certain: there
/// it says less, and never something wrong.
@Suite("The question says what the screen shows will happen")
struct QuestionFromTheScreenTests {
    private typealias Node = StepScreen.Node

    private static func asks(_ portuguese: String, _ english: String) -> StepScreen.Answer {
        .asks(localizedText(portuguese, english), drawn: localizedText(portuguese, english))
    }
    /// What was read from the screen is only drawn.
    private static func asks(_ said: (String, String), drawn: (String, String)) -> StepScreen.Answer {
        .asks(localizedText(said.0, said.1), drawn: localizedText(drawn.0, drawn.1))
    }

    // MARK: Items of a list

    private static let names = ["contrato.pdf", "convite.png", "lista.txt", "manual.pdf", "planilha.xlsx", "video.mov"]

    /// As the list of the Finder has it: the name in a field, the date in a text, which is how the reader calls the row.
    private static func file(_ index: Int, isSelected: Bool, isHidden: Bool) -> Node {
        let y = 100 + Double(index) * 20, name = names[index]
        return StepScreen.group("row\(index)", "AXRow", frame: Rect(x: 0, y: y, width: 600, height: 20), [
            StepScreen.group("name\(index)", "AXCell", frame: Rect(x: 0, y: y, width: 290, height: 20), [
                StepScreen.line("field\(index)", nil, isHidden ? "<hidden len=\(name.count)>" : name, at: 20, y),
            ]),
            StepScreen.group("date\(index)", "AXCell", frame: Rect(x: 300, y: y, width: 290, height: 20), [StepScreen.text("day\(index)", "Hoje 10:32", at: 300, y)]),
        ]).with { ($0.name, $0.isSelected) = ("Hoje 10:32", isSelected) }
    }

    private static func folder(_ selected: Set<Int>, isHidden: Bool = false, on system: HostSystem, change: (inout StepScreen) -> Void = { _ in }) -> StepScreen {
        let rows = names.indices.map { file($0, isSelected: selected.contains($0), isHidden: isHidden) }
        return StepScreen(app: system == .mac ? StepScreen.finder : StepScreen.explorer, title: "Documentos", nodes: [StepScreen.group("scroll", "AXScrollArea", [
            StepScreen.group("files", "AXOutline", rows).with { ($0.name, $0.isFocused) = ("visualização como lista", true) },
        ])], system: system).with(change)
    }

    private static let trash = Action.pressing("cmd+delete")
    private static func nobodyCounted(_ words: SystemNames) -> StepScreen.Answer {
        asks("Mover os itens selecionados \(words.toTheBin)?", "Move the selected items to \(words.englishTheBin)?")
    }

    @Test("the Trash: how many, and one name alone only when there is one", arguments: HostSystem.allCases)
    func trash(_ system: HostSystem) async {
        let words = SystemNames.on(system)
        for speaker in [RequestSpeaker.caller, .anyone, .loudspeaker] {
            #expect(await Self.folder([1], on: system).answer(Self.trash, by: speaker) == Self.asks("Mover “convite.png” \(words.toTheBin)?", "Move “convite.png” to \(words.englishTheBin)?"))
            #expect(await Self.folder([1, 2, 3, 4, 5], on: system).answer(Self.trash, by: speaker)
                == Self.asks("Mover “convite.png” e mais 4 itens \(words.toTheBin)?", "Move “convite.png” and 4 more items to \(words.englishTheBin)?"))
        }
        // The cells of a selected row are the same item.
        let cells = Self.folder([1, 2], on: system).with { screen in
            for row in [1, 2] {
                for cell in 0..<2 { screen.nodes[0].kids[0].kids[row].kids[cell].isSelected = true }
            }
        }
        #expect(await cells.answer(Self.trash) == Self.asks("Mover “convite.png” e mais 1 item \(words.toTheBin)?", "Move “convite.png” and 1 more item to \(words.englishTheBin)?"))
        // The header of the column that sorts them is no item.
        let sorted = Self.folder([1, 2, 3], on: system).with { $0.nodes[0].kids[0].kids.insert(StepScreen.button("header", "Data de Modificação").with { $0.isSelected = true }, at: 0) }
        #expect(await sorted.answer(Self.trash) == Self.asks("Mover “convite.png” e mais 2 itens \(words.toTheBin)?", "Move “convite.png” and 2 more items to \(words.englishTheBin)?"))
        #expect(await Self.folder([], on: system).answer(Self.trash) == Self.nobodyCounted(words))
    }

    @Test("a part that was not read may have more of them", arguments: HostSystem.allCases)
    func unread(_ system: HostSystem) async {
        let words = SystemNames.on(system)
        #expect(await Self.folder([1], on: system) { $0.truncated = true }.answer(Self.trash) == Self.nobodyCounted(words))
        #expect(await Self.folder([1], on: system) { $0.leftOut = true }.answer(Self.trash) == Self.nobodyCounted(words))
        // Unless the list itself says how many. What it calls the first is hidden in the reading, so it is only drawn.
        func told(_ count: Int, _ screen: StepScreen) async -> StepScreen.Answer {
            await screen.with { $0.again = StepReread(selectedItems: .init(count: count, firstName: "convite.png", isNameHidden: true)) }.answer(Self.trash)
        }
        for screen in [Self.folder([1], isHidden: true, on: system), Self.folder([1], isHidden: true, on: system) { $0.truncated = true }, Self.folder([], isHidden: true, on: system)] {
            #expect(await told(5, screen) == Self.asks(
                ("Mover os 5 itens selecionados \(words.toTheBin)?", "Move the 5 selected items to \(words.englishTheBin)?"),
                drawn: ("Mover “convite.png” e mais 4 itens \(words.toTheBin)?", "Move “convite.png” and 4 more items to \(words.englishTheBin)?")))
        }
        #expect(await told(5, Self.folder([2], on: system)) == Self.asks("Mover “lista.txt” e mais 4 itens \(words.toTheBin)?", "Move “lista.txt” and 4 more items to \(words.englishTheBin)?"))
        // Fewer than the screen shows, it speaks of something else.
        #expect(await told(1, Self.folder([1, 2], on: system)) == Self.nobodyCounted(words))
        #expect(await told(0, Self.folder([], on: system)) == Self.nobodyCounted(words))
    }

    @Test("the date beside a file is never its name", arguments: HostSystem.allCases)
    func hiddenName(_ system: HostSystem) async {
        let words = SystemNames.on(system)
        #expect(await Self.folder([1], isHidden: true, on: system).answer(Self.trash) == Self.asks("Mover o item selecionado \(words.toTheBin)?", "Move the selected item to \(words.englishTheBin)?"))
        #expect(await Self.folder([1, 2], isHidden: true, on: system).answer(Self.trash)
            == Self.asks("Mover os 2 itens selecionados \(words.toTheBin)?", "Move the 2 selected items to \(words.englishTheBin)?"))
    }

    private static func list(_ app: AppRef, _ names: [String], raw: String = "AXTable", selected: Set<Int>) -> StepScreen {
        StepScreen(app: app, title: app.name, nodes: [StepScreen.group("list", raw, names.enumerated().map { index, name in
            let y = 100 + Double(index) * 50
            return StepScreen.group("row\(index)", "AXRow", frame: Rect(x: 0, y: y, width: 300, height: 50), [
                StepScreen.text("preview\(index)", "Texto da linha de baixo", at: 10, y + 25), StepScreen.text("title\(index)", name, at: 10, y),
            ]).with { $0.isSelected = selected.contains(index) }
        }).with { $0.isFocused = true }])
    }

    @Test("Delete in the list of any application")
    func rows() async {
        let delete = Action.pressing("delete"), shared = AppRef(bundleID: "com.example.fotos", name: "Fotos", pid: 9)
        #expect(await Self.list(StepScreen.notes, ["Compras", "Viagem", "Medidas"], selected: [0]).answer(delete)
            == Self.asks("Apagar a nota “Compras”?", "Delete the note “Compras”?"))
        #expect(await Self.list(StepScreen.notes, ["Compras", "Viagem", "Medidas"], selected: [0, 1, 2]).answer(delete)
            == Self.asks("Apagar a nota “Compras” e mais 2 itens?", "Delete the note “Compras” and 2 more items?"))
        #expect(await Self.list(StepScreen.mail, ["Orçamento", "Convite"], selected: [1]).answer(delete)
            == Self.asks("Apagar a mensagem “Convite”?", "Delete the message “Convite”?"))
        #expect(await Self.list(shared, ["Praia", "Serra", "Lago"], selected: [1, 2]).answer(delete)
            == Self.asks("Apagar “Serra” e mais 1 item em Fotos?", "Delete “Serra” and 1 more item in Fotos?"))
        #expect(await Self.list(StepScreen.notes, ["Compras"], selected: [0]).with { $0.truncated = true }.answer(delete)
            == Self.asks("Apagar os itens selecionados em Notas?", "Delete the selected items in Notas?"))
    }

    @Test("a list in groups, and the boxes ticked in a page, are not counted")
    func groups() async {
        let delete = Action.pressing("delete"), unknown = Self.asks("Apagar os itens selecionados em Notas?", "Delete the selected items in Notas?")
        func section(_ index: Int, isSelected: Bool, isFocused: Bool) -> Node {
            var list = Self.list(StepScreen.notes, ["Nota \(index)"], raw: "AXList", selected: isSelected ? [0] : []).nodes[0]
            (list.id, list.isFocused, list.kids[0].id) = ("section\(index)", isFocused, "note\(index)")
            list.kids[0].kids[0].id = "below\(index)"
            list.kids[0].kids[1].id = "above\(index)"
            return list
        }
        func notes(_ others: Bool) -> StepScreen {
            StepScreen(app: StepScreen.notes, title: "Notas", nodes: [
                StepScreen.group("all", "AXList", [section(1, isSelected: true, isFocused: true), section(2, isSelected: others, isFocused: false)]),
            ])
        }
        #expect(await notes(true).answer(delete) == unknown)
        #expect(await notes(false).answer(delete) == Self.asks("Apagar a nota “Nota 1”?", "Delete the note “Nota 1”?"))

        var inbox = StepScreen.page([Self.list(StepScreen.safari, ["Orçamento", "Convite"], raw: "AXList", selected: [0]).nodes[0]])
        #expect(await inbox.answer(delete).asks)
        inbox.nodes[1].kids[0].kids[1].kids.append(Node(id: "tick", role: .checkbox, raw: "AXCheckBox", name: "Selecionar", value: "1"))
        guard case let .asks(said, _) = await inbox.answer(delete) else { Issue.record("no question"); return }
        #expect(said.contains(localizedText("os itens selecionados", "the selected items")))
    }

    // MARK: What is sent, and to whom

    private static func conversation(
        _ written: String?, title: String? = "Pedro", open row: String? = "Pedro, Vou sim, 10:32", height: Double = 40, on system: HostSystem = .mac
    ) -> StepScreen {
        let chats = row.map { name in [StepScreen.group("chats", "AXList", [StepScreen.group("chat", "AXCell", []).with { ($0.name, $0.isSelected) = (name, true) }])] } ?? []
        return StepScreen(app: StepScreen.messages, title: title, nodes: chats + [
            StepScreen.box("box", "Mensagem", written, at: 320, 600, height: height).with { $0.isFocused = true },
        ], flows: [.messaging], system: system)
    }

    private static let enter = Action.pressing("return")
    private static let sentToPedro = asks(("Enviar o texto escrito em Mensagens?", "Send the text written in Mensagens?"),
                                          drawn: ("Enviar “Vou sim” para Pedro?", "Send “Vou sim” to Pedro?"))
    private static let sentToNobodyKnown = asks(("Enviar o texto escrito em Mensagens?", "Send the text written in Mensagens?"),
                                                drawn: ("Enviar “Vou sim”? Não consegui ler para quem.", "Send “Vou sim”? I couldn't read who gets it."))

    @Test("Return in a conversation", arguments: HostSystem.allCases)
    func conversation(_ system: HostSystem) async {
        let key = SystemNames.on(system).returnKey
        let onlyTheKey = Self.asks("Apertar \(key) no campo “Mensagem” em Mensagens?", "Press \(key) in the “Mensagem” field in Mensagens?")
        for speaker in [RequestSpeaker.caller, .anyone, .overheard, .loudspeaker] {
            #expect(await Self.conversation("Vou sim", on: system).answer(Self.enter, by: speaker) == Self.sentToPedro, "\(speaker)")
        }
        #expect(await Self.conversation("Vou sim", open: "Pedro", on: system).answer(Self.enter) == Self.sentToPedro)
        // Nobody is better than somebody else.
        for (title, row) in [("Mensagens", "Pedro, Vou sim"), ("Pedro", nil), ("Pedro", "Ana, Vou sim"), ("Pedro", "Pedro Henrique, Vou sim"), ("Ped", "Pedro, Vou sim"), (nil, "Pedro"), ("3", "3, Oi")] as [(String?, String?)] {
            #expect(await Self.conversation("Vou sim", title: title, open: row, on: system).answer(Self.enter) == Self.sentToNobodyKnown, "\(title ?? "-") \(row ?? "-")")
        }
        // What the reading hides, or does not have, stays with the key. So does a Return that may only break the line.
        for value in ["<hidden len=7>", nil, "", "Mensagem"] as [String?] {
            #expect(await Self.conversation(value, on: system).answer(Self.enter) == onlyTheKey, "\(value ?? "-")")
        }
        #expect(await Self.conversation("Vou sim", height: 300, on: system).answer(Self.enter) == onlyTheKey)
    }

    /// The press of "Enviar" comes without the flow of a conversation: the name of the button is enough for the gate.
    @Test("the button that sends in a conversation")
    func sendButton() async {
        func asked(_ box: String, title: String = "Pedro") async -> StepScreen.Answer {
            await Self.conversation("Vou sim", title: title).with { screen in
                screen.flows = []
                screen.nodes[1].name = box
                screen.nodes.append(StepScreen.button("send", "Enviar", at: 700, 600))
            }.answer(.on("send"))
        }
        for box in ["Mensagem", "Digite uma mensagem", "iMessage", "Write a message"] { #expect(await asked(box) == Self.sentToPedro, "\(box)") }
        // Where nothing speaks of a message, the name in the title may be of anything.
        for box in ["Descrição", "Título"] { #expect(await asked(box) == Self.sentToNobodyKnown, "\(box)") }
        #expect(await asked("Mensagem", title: "Mensagens") == Self.sentToNobodyKnown)
    }

    @Test("a message the step types and sends", arguments: HostSystem.allCases)
    func typedMessage(_ system: HostSystem) async {
        let typed = Action.typeText(text: "Vou sim\n", into: nil)
        let whole = Self.asks(("Enviar “Vou sim” em Mensagens?", "Send “Vou sim” in Mensagens?"),
                              drawn: ("Enviar “Vou sim” para Pedro?", "Send “Vou sim” to Pedro?"))
        #expect(await Self.conversation("", on: system).answer(typed) == whole)
        #expect(await Self.conversation("Oi", on: system).answer(typed, replaces: true) == whole)
        // Beside something already written it is not the whole message, and with a line break inside it is more than one.
        let key = SystemNames.on(system).returnKey
        for (screen, action) in [
            (Self.conversation("Oi", on: system), typed), (Self.conversation(nil, on: system), typed), (Self.conversation("<hidden len=2>", on: system), typed),
            (Self.conversation("", on: system), .typeText(text: "Oi\nVou sim\n", into: nil)),
        ] {
            guard case let .asks(said, drawn) = await screen.answer(action) else { Issue.record("no question"); continue }
            #expect(said == drawn && said.contains(localizedText("e apertar \(key)", "and press \(key)")), "\(said)")
        }
    }

    private static func letter(
        to: String? = "Ana Lima", copy: String? = "", body: String? = "Segue o orçamento.", button: String = "Enviar"
    ) -> StepScreen {
        StepScreen(app: StepScreen.mail, title: "Orçamento", nodes: [
            StepScreen.button("send", button), StepScreen.line("to", "Para:", to, at: 0, 40), StepScreen.line("cc", "Cc:", copy, at: 0, 80),
            StepScreen.line("subject", "Assunto:", "Orçamento", at: 0, 120),
            StepScreen.box("body", "corpo da mensagem", body, at: 0, 160, width: 800, height: 400).with { $0.isFocused = true },
        ])
    }

    @Test("an e-mail, by the button and by its key")
    func letter() async {
        func sent(_ whom: String?) -> StepScreen.Answer {
            Self.asks(("Enviar o texto escrito em Mail?", "Send the text written in Mail?"),
                      drawn: ("Enviar o e-mail “Orçamento”\(whom.map { " para \($0)?" } ?? "? Não consegui ler para quem.")",
                              "Send the email “Orçamento”\(whom.map { " to \($0)?" } ?? "? I couldn't read who gets it.")"))
        }
        for step in [Action.on("send"), .click(target: .element(ElementID(rawValue: "send")), button: .left, count: 1), .pressing("cmd+shift+d")] {
            #expect(await Self.letter().answer(step) == sent("Ana Lima"))
            #expect(await Self.letter(copy: "Rui Sá").answer(step) == sent("Ana Lima, Rui Sá"))
            // Somebody else gets it, and nobody can tell who.
            for copy in ["<hidden len=6>", nil, "\u{FFFC}"] as [String?] { #expect(await Self.letter(copy: copy).answer(step) == sent(nil), "\(copy ?? "-")") }
            for to in ["", "<hidden len=8>", "\u{FFFC}", nil] as [String?] { #expect(await Self.letter(to: to).answer(step) == sent(nil), "\(to ?? "-")") }
        }
        // The subject and who gets it tell the letter, though its text cannot be read.
        #expect(await Self.letter(body: "<hidden len=20>").answer(.on("send")) == Self.asks(
            ("Clicar no botão “Enviar” em Mail?", "Click the “Enviar” button in Mail?"),
            drawn: ("Enviar o e-mail “Orçamento” para Ana Lima?", "Send the email “Orçamento” to Ana Lima?")))
        func about(_ subject: String?) async -> StepScreen.Answer {
            await Self.letter().with { screen in for index in screen.nodes.indices where screen.nodes[index].id == "subject" { screen.nodes[index].value = subject } }.answer(.on("send"))
        }
        let said = ("Enviar o texto escrito em Mail?", "Send the text written in Mail?")
        #expect(await about("") == Self.asks(said, drawn: ("Enviar “Segue o orçamento.” para Ana Lima, sem assunto?", "Send “Segue o orçamento.” to Ana Lima, with no subject?")))
        // One that cannot be read is not taken for none.
        for subject in ["<hidden len=9>", nil] as [String?] {
            #expect(await about(subject) == Self.asks(said, drawn: ("Enviar “Segue o orçamento.” para Ana Lima?", "Send “Segue o orçamento.” to Ana Lima?")), "\(subject ?? "-")")
        }
        #expect(await Self.letter(button: "Enviar depois").answer(.on("send")) == Self.asks("Clicar no botão “Enviar depois” em Mail?", "Click the “Enviar depois” button in Mail?"))
    }

    @Test("a comment on a page is published")
    func comment() async {
        func post(_ button: String, _ others: [Node] = []) -> StepScreen {
            StepScreen.page([StepScreen.group("post", subrole: "AXDocumentArticle", [
                StepScreen.text("words", "Um texto inventado", at: 0, 100), StepScreen.box("comment", "Adicione um comentário", "Que lindo", at: 0, 200),
                StepScreen.button("go", button, at: 320, 200),
            ] + others)])
        }
        for button in ["Comentar", "Publicar", "Post comment"] {
            guard case let .asks(said, drawn) = await post(button).answer(.on("go")) else { Issue.record("no question"); continue }
            #expect(drawn.hasPrefix(localizedText("Publicar “Que lindo” em ", "Publish “Que lindo” in ")), "\(drawn)")
            #expect(said.hasPrefix(localizedText("Publicar o texto escrito em ", "Publish the text written in ")), "\(said)")
        }
        // Two texts, and nobody knows which one goes. A button that says more than sending keeps its words.
        for screen in [post("Comentar", [StepScreen.box("title", "Título", "Outro texto", at: 0, 150)]), post("Enviar convite"), post("Enviar pedido"), post("Publicar e pagar")] {
            guard case let .asks(said, drawn) = await screen.answer(.on("go")) else { Issue.record("no question"); continue }
            #expect(said == drawn && said.contains("“\(screen.nodes[1].kids[0].kids[2].name ?? "")”"), "\(said)")
        }
        // "Responder" beside a button of its own that sends only opens the box.
        guard case let .asks(said, drawn) = await post("Responder", [StepScreen.button("send", "Enviar", at: 320, 240)]).answer(.on("go")) else { Issue.record("no question"); return }
        #expect(said == drawn && said.contains("“Responder”"))
    }

    @Test("Return beside a button of the field says which button")
    func returnBesideAButton() async {
        func form(_ button: String) -> StepScreen {
            StepScreen.page([StepScreen.group("form", frame: Rect(x: 0, y: 90, width: 600, height: 60), [
                StepScreen.line("name", "Nome completo", "Ana Lima", at: 0, 100).with { $0.isFocused = true }, StepScreen.button("go", button, at: 320, 100),
            ])])
        }
        for name in ["Aceitar contrato", "Excluir", "Enviar convite", "Sign document"] {
            for action in [Self.enter, .typeText(text: "Ana Lima\n", into: nil)] {
                guard case let .asks(said, drawn) = await form(name).answer(action, by: .caller) else { Issue.record("no question: \(name)"); continue }
                #expect(said == drawn && said.hasPrefix(localizedText("Clicar no botão “\(name)” em ", "Click the “\(name)” button in ")), "\(said)")
            }
        }
        // One that only sends keeps the question about what goes.
        guard case let .asks(said, _) = await form("Enviar").answer(Self.enter, by: .caller) else { Issue.record("no question"); return }
        #expect(!said.contains("“Enviar”"), "\(said)")
    }

    // MARK: Selected text

    private static func note(_ selected: StepSurroundings.SelectedText, value: String? = "Era uma vez um rei") -> StepScreen {
        StepScreen(app: StepScreen.notes, title: "Notas", nodes: [
            StepScreen.box("note", "Editor de nota", value, at: 300, 80, width: 600, height: 500).with { $0.isFocused = true },
        ], again: StepReread(selectedText: selected))
    }

    @Test("erasing says that it is the selected text, and how it starts")
    func erasing() async {
        for keys in ["delete", "cmd+delete", "alt+delete"] {
            #expect(await Self.note(.something("Era uma vez")).answer(.pressing(keys)) == Self.asks(
                ("Apagar o texto selecionado em Notas?", "Delete the selected text in Notas?"),
                drawn: ("Apagar o texto selecionado “Era uma vez” em Notas?", "Delete the selected text “Era uma vez” in Notas?")), "\(keys)")
            #expect(await Self.note(.something(nil), value: "<hidden len=18>").answer(.pressing(keys))
                == Self.asks("Apagar o texto selecionado em Notas?", "Delete the selected text in Notas?"), "\(keys)")
            for selected in [StepSurroundings.SelectedText.unknown, .nothing] {
                #expect(await Self.note(selected).answer(.pressing(keys))
                    == Self.asks("Apagar texto no campo “Editor de nota” em Notas?", "Delete text in the “Editor de nota” field in Notas?"), "\(keys)")
            }
        }
    }

    @Test("typing over a selection says so")
    func typingOver() async {
        // Over a field of a page the line break makes the gate ask.
        func document(_ selected: StepSurroundings.SelectedText) -> StepScreen {
            StepScreen.page([StepScreen.text("t", "Relatório", at: 0, 90), StepScreen.box("doc", "Conteúdo do documento", "Primeira frase", at: 0, 110, width: 1_000, height: 590)
                .with { $0.isFocused = true }]).with { $0.again = StepReread(selectedText: selected) }
        }
        let typed = Action.typeText(text: "Fim\n", into: nil)
        guard case let .asks(said, drawn) = await document(.something("Primeira")).answer(typed) else { Issue.record("no question"); return }
        #expect(said == drawn && said.hasPrefix(localizedText("Trocar o texto selecionado por “Fim” em ", "Replace the selected text with “Fim” in ")), "\(said)")
        for keys in ["return", "cmd+v"] {
            guard case let .asks(said, drawn) = await document(.something("Primeira")).answer(.pressing(keys)) else { Issue.record("no question"); continue }
            #expect(said == drawn && said.contains(localizedText("texto selecionado", "text selected")) || said.contains(localizedText("texto selecionado", "selected text")), "\(said)")
        }
        // Into another field than the one with the selection, it takes the place of nothing.
        let elsewhere = document(.something("Primeira")).with { $0.nodes[1].kids.append(StepScreen.line("name", "Nome", "", at: 600, 90)) }
        guard case let .asks(other, _) = await elsewhere.answer(.typeText(text: "Fim\n", into: .element(ElementID(rawValue: "name")))) else { Issue.record("no question"); return }
        #expect(!other.contains(localizedText("selecionado", "selected")), "\(other)")
    }

    @Test("a password, a card and a key are never in it")
    func hidden() async {
        let card = "4111 1111 1111 1111"
        guard case let .asks(said, drawn) = await Self.conversation("Paga com \(card) por favor").answer(Self.enter) else { Issue.record("no question"); return }
        #expect(!said.contains("4111") && !drawn.contains("4111") && drawn.contains("Paga com"), "\(drawn)")
        var secret = Self.note(.something("trecho inventado"))
        secret.nodes[0].subrole = "AXSecureTextField"
        if case let .asks(said, drawn) = await secret.answer(.pressing("delete")) { #expect(!said.contains("trecho") && !drawn.contains("trecho")) }
    }
}
