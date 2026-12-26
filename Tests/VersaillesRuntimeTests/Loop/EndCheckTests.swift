import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// The model often writes its end before it sees the screen its last step leaves. What the loop saw is held against it: one
/// new round, and then the truth.
@Suite("The end of a request, held against what was seen")
struct EndCheckTests {
    // MARK: Screens

    private static let notes = AppRef(bundleID: "com.example.notas", name: "Notas", pid: 77)
    private static let clock = AppRef(bundleID: "com.example.relogio", name: "Relógio", pid: 88)

    private static func element(_ id: String, _ name: String, _ role: ElementRole = .button, value: String? = nil, raw: String? = nil,
                                parent: String? = nil) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: raw ?? "AXButton", title: name, label: name, value: value,
                      frame: Rect(x: 100, y: 200, width: 200, height: 20), actions: ["AXPress"],
                      parent: parent.map(ElementID.init(rawValue:)), app: LoopTestFixtures.sampleApp)
    }

    private static func screen(_ elements: [ScreenElement] = [element("e1", "Item")], title: String = "Lista", app: AppRef = LoopTestFixtures.sampleApp,
                               page: UInt64? = nil) -> AccessibilitySnapshot {
        var snapshot = AccessibilitySnapshot(app: app, windowTitle: title, elements: elements, capturedAt: Date(timeIntervalSince1970: 0),
                                             truncated: false, focusedElement: nil)
        snapshot.pageFingerprint = page
        return snapshot
    }

    private static func sheet(_ button: String) -> [ScreenElement] {
        [element("e1", "Item"), element("e8", "", .other, raw: "AXSheet"), element("e9", button, parent: "e8")]
    }

    private static func did(_ actions: Action..., round: Int = 0, changed: Bool = true, byModel: Bool = true) -> [RepeatedStepGuard.Worked] {
        actions.map { .init(action: $0, scene: StepScene(), changedScreen: changed, pictureChange: changed ? 1 : 0, round: round, byModel: byModel) }
    }

    private static let click = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)
    private static func keys(_ key: String) throws -> Action { .press(try KeyCombo(key: key, modifiers: [.command])) }

    private func doubt(_ end: EndCheck.End, _ request: String, planned: AccessibilitySnapshot? = screen(), first: AccessibilitySnapshot? = screen(),
                       now: AccessibilitySnapshot? = screen(), _ worked: [RepeatedStepGuard.Worked] = did(click), round: Int = 0, copied: Bool? = nil,
                       goesOn: Bool = false) -> EndCheck.Doubt? {
        EndCheck.doubt(end, of: request, seen: .init(planned: planned, first: first, beforeWriting: planned, now: now, worked: worked, round: round,
                                                     copied: copied, goesOn: goesOn))
    }

    // MARK: Copied

    @Test("Asked to copy, and the clipboard is as it was", arguments: ["copia o título", "Copie esse parágrafo e cola no Notas", "copy the title"])
    func nothingCopied(_ request: String) throws {
        let copy = Self.did(try Self.keys("c"))
        #expect(doubt(.done, request, copy, copied: false) == .nothingCopied)
        #expect(doubt(.answer("O título é Bairro ganha horta."), request, [], copied: false) == .nothingCopied, "read out is not copied")
        #expect(doubt(.done, request, copy, copied: true) == nil)
        #expect(doubt(.done, request, copy, copied: nil) == nil, "nobody can tell")
        let there = Self.screen([Self.element("e1", "Texto", .textArea, value: "Bairro ganha horta")])
        #expect(doubt(.done, request, now: there, copy + Self.did(.typeText(text: "Bairro ganha horta", into: nil)), copied: false) == nil,
                "typed by hand where it was wanted")
        #expect(doubt(.done, request, Self.did(Self.click), copied: false) == nil, "a file may be copied without the clipboard")
    }

    @Test("Another kind of copy is not one", arguments: ["põe a Ana em cópia", "tira o som", "make a copy of this file", "cc the whole team"])
    func notACopy(_ request: String) { #expect(doubt(.done, request, copied: false) == nil) }

    @Test("Pasted or typed with no field to take it, and nothing new is written", arguments: [("cola na nota", true), ("paste it in the note", true),
                                                                                              ("responde oi", false), ("type hello", false)])
    func nothingWritten(_ request: String, _ pasted: Bool) throws {
        let write: Action = pasted ? try Self.keys("v") : .typeText(text: "oi", into: nil)
        let wrote = Self.did(write)
        #expect(doubt(.done, request, wrote) == .nothingWritten(pasted: pasted))
        #expect(doubt(.done, request, wrote + Self.did(Self.click)) == .nothingWritten(pasted: pasted), "whatever came after it")
        #expect(doubt(.done, request, now: Self.screen([Self.element("e1", "Item"), Self.element("e2", "foto.jpg")]), wrote) == nil, "it is there")
        #expect(doubt(.done, request, planned: Self.screen(app: Self.notes), wrote) == nil, "in the application just opened")
        #expect(doubt(.done, request, Self.did(write, byModel: false)) == nil)
        var editor = Self.screen([Self.element("e1", "Texto", .textArea)])
        editor.focusedElement = ElementID(rawValue: "e1")
        #expect(doubt(.done, request, planned: editor, now: editor, wrote) == nil, "some fields never say what is written in them")
        for change in [0.01, nil] {
            var drawn = wrote
            drawn[0].pictureChange = change
            #expect(doubt(.done, request, drawn) == nil, "a canvas draws the text and has no element for it")
        }
        #expect(doubt(.done, request, Self.did(.typeText(text: "oi", into: .element(ElementID(rawValue: "e1"))))) == nil, "a field that was named")
    }

    private static let fileManagers = [AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 99), AppRef(bundleID: #"c:\windows\explorer.exe"#, name: "explorer", pid: 98)]

    @Test("In the file manager a paste is of files: no field takes it, and the copy shows a moment later",
          arguments: ["copia esse arquivo e cola aqui", "copy this file and paste it here"], fileManagers)
    func pastedInTheFileManager(_ request: String, _ app: AppRef) async throws {
        var files = Self.screen([Self.element("e1", "relatorio.pdf", .group, raw: "AXOutline")], title: "Documentos", app: app)
        files.focusedElement = ElementID(rawValue: "e1")
        let folder = files, pasted = Self.did(try Self.keys("v"))
        #expect(doubt(.done, request, planned: folder, first: folder, now: folder, pasted, copied: true) == nil)
        #expect(doubt(.done, request, pasted, copied: true) == .nothingWritten(pasted: true), "anywhere else it was a text")
        let typed = Self.did(.typeText(text: "oi", into: nil))
        #expect(doubt(.done, "digita oi", planned: folder, first: folder, now: folder, typed) == .nothingWritten(pasted: false))

        let model = TimedPlannerModel(rounds: [["press cmd+v", "done"], ["press cmd+v", "done"]], screen: { _ in folder }, changeRatio: 0)
        let run = await model.run("cola o arquivo aqui")
        #expect(run.executedVerbs == ["press"] && run.shownErrors.isEmpty)
        #expect(model.account.calls == 1)
    }

    // MARK: Saved

    @Test("The window that asks about saving is still open", arguments: [
        ("salva o rascunho", "Salvar"), ("fecha essa janela", "Salvar…"), ("exporta em PDF", "Guardar"), ("save this as a letter", "Save"), ("close it", "Save"),
    ])
    func saveStillAsked(_ request: String, _ button: String) {
        #expect(doubt(.done, request, now: Self.screen(Self.sheet(button))) == .saveStillAsked)
        #expect(doubt(.done, request, now: Self.screen([Self.element("e1", button)])) == nil, "a button of the page, not of a question")
        #expect(doubt(.done, request, now: Self.screen(Self.sheet("OK"))) == nil)
    }

    @Test("Opening that window is all that was asked", arguments: ["abre a janela de impressão", "mostra as opções", "open the share sheet"])
    func opensTheWindow(_ request: String) { #expect(doubt(.done, request, now: Self.screen(Self.sheet("Salvar"))) == nil) }

    // MARK: Changed

    @Test("Only clicks, and the screen the same after each")
    func nothingChanged() {
        let still = Self.did(Self.click, changed: false)
        #expect(doubt(.done, "liga o modo escuro", still) == .nothingChanged)
        #expect(doubt(.done, "liga o modo escuro", still + Self.did(Self.click)) == nil)
        #expect(doubt(.done, "envia", still, copied: true) == nil, "a button that copies shows nothing else")
        #expect(doubt(.done, "desce um pouco", Self.did(.wait(milliseconds: 10), changed: false)) == nil)
        #expect(doubt(.done, "liga o modo escuro", Self.did(Self.click, changed: false, byModel: false)) == nil)
        #expect(doubt(.done, "liga o modo escuro", now: Self.screen([Self.element("e1", "Outro")]), still) == nil, "it showed a moment later")
        var unmeasured = still
        unmeasured[0].pictureChange = nil
        #expect(doubt(.done, "liga o modo escuro", unmeasured) == nil, "what has no name may have changed")
    }

    // MARK: Reminders

    private static func reminders(_ texts: String...) -> AccessibilitySnapshot {
        screen(texts.enumerated().map { element("e\($0.offset)", $0.element, .staticText) }, title: "Lembretes")
    }

    @Test("A reminder for a day or an hour shows it on the screen", arguments: [
        ("me lembra de pagar o aluguel amanhã", "Amanhã"), ("me lembra de pagar o aluguel amanhã", "25/12/2026"),
        ("me lembra às 9 de ligar pro banco", "Hoje, 09:00"), ("cria um lembrete pra sexta à tarde", "Sexta-feira, 15:00"),
        ("remind me to call the bank tomorrow", "Tomorrow, 9:00 AM"), ("remind me at 6 to water the plants", "6 PM"),
    ])
    func reminderShowsItsTime(_ request: String, _ shown: String) {
        let before = Self.reminders("Hoje", "Programados", "Comprar ração")
        #expect(doubt(.done, request, first: before, now: Self.reminders("Hoje", "Programados", "Comprar ração", "Pagar o aluguel", shown)) == nil)
        #expect(doubt(.done, request, first: before, now: Self.reminders("Hoje", "Programados", "Comprar ração", "Pagar o aluguel")) == .noTimeOnReminder)
        #expect(doubt(.done, request, first: nil, now: Self.reminders("Hoje, 09:00")) == .noTimeOnReminder, "nobody saw what was there before")
    }

    @Test("The day typed in the title, or left out of the hour, is not the reminder's")
    func timeInTheTitle() {
        let typed = Self.did(.typeText(text: "Pagar o aluguel amanhã 09:00", into: nil))
        let before = Self.reminders("Hoje")
        #expect(doubt(.done, "me lembra de pagar o aluguel amanhã", first: before, now: Self.reminders("Hoje", "Pagar o aluguel amanhã 09:00"), typed)
            == .noTimeOnReminder)
        #expect(doubt(.done, "me lembra às 9 de ligar pro banco", first: before, now: Self.reminders("Hoje", "Ligar pro banco", "Amanhã")) == .noTimeOnReminder)
        #expect(doubt(.done, "me lembra de comprar pão", first: before, now: Self.reminders("Hoje", "Comprar pão")) == nil, "no time was said")
        #expect(doubt(.done, "abre a reunião de amanhã", first: before, now: Self.reminders("Hoje")) == nil)
    }

    // MARK: Written too early

    @Test("What was asked to be told is said", arguments: [
        "entra no primeiro e me diz o preço", "abre o segundo e depois me fala quem escreveu", "volta e lê o título", "abre a nota e resume",
        "open the first one and tell me the price", "go back and read the title", "open it, then tell me who wrote it",
    ])
    func asksToBeTold(_ request: String) {
        #expect(doubt(.done, request) == .unseen)
        #expect(doubt(.answer("Custa 40 reais."), request) == nil)
    }

    @Test("A message to be written is not told to the person", arguments: [
        "responde e diz que eu vou", "manda pro grupo e resume a reunião", "abre o Mail e escreve pra Ana", "entra no primeiro e rola até o fim",
        "reply and tell her I'm on my way", "send it and explain why",
    ])
    func isWritten(_ request: String) { #expect(doubt(.done, request) == nil) }

    @Test("Only the application that does it was opened", arguments: [
        "põe um timer de dez minutos", "me acorda às sete", "cria um evento pra sexta", "agora marca dentista na sexta",
        "set a timer for ten minutes", "create an event on Friday", "please start a stopwatch", "me avisa daqui a dez minutos", "don't let me forget the keys",
    ])
    func onlyOpenedTheWay(_ request: String) {
        let opened = Self.did(.openApplication(name: "Clock"))
        let clock = Self.screen(app: Self.clock)
        #expect(doubt(.done, request, now: clock, opened) == .unseen)
        #expect(doubt(.done, request, now: clock, opened + Self.did(Self.click)) == nil)
        #expect(doubt(.done, request, now: clock, Self.did(.openURL(URL(string: "https://example.com/new")!))) == nil, "an address may do it by itself")
    }

    @Test("The application is what was asked", arguments: ["coloca o Relógio", "põe o relógio na frente", "abre o app de timer", "start Clock"])
    func opensTheApplication(_ request: String) {
        #expect(doubt(.done, request, now: Self.screen(app: Self.clock), Self.did(.openApplication(name: "Clock"))) == nil)
    }

    @Test("An answer about the page a step has just opened, and any question or refusal written with a step")
    func unseen() {
        let other = Self.screen(title: "Voos baratos", page: 2)
        #expect(doubt(.answer("Abri o primeiro."), "qual é a mais barata do primeiro?", now: other) == .unseen)
        #expect(doubt(.answer("Falta comprar selos."), "marca o segundo e me diz o que falta") == nil, "the same page")
        #expect(doubt(.answer("Custa 40 reais."), "abre o primeiro e me diz o preço", now: other, Self.did(Self.click), round: 1) == nil,
                "asked on the page itself")
        #expect(doubt(.ask("Qual é o e-mail da Beatriz?"), "encaminha pra Beatriz") == .unseen)
        #expect(doubt(.cannot("Não há timer nesta tela."), "põe um timer", now: Self.screen(app: Self.clock)) == .unseen)
        #expect(doubt(.ask("Qual é o e-mail da Beatriz?"), "encaminha pra Beatriz", Self.did(Self.click, byModel: false)) == nil,
                "a step of the person's own words was known before")
    }

    @Test("A question that ends in clicks was not answered", arguments: [
        "Qual é a mais barata?", "quantos faltam?", "que horas sai o voo?", "Which one is the cheapest?", "how much is it?", "who wrote it?",
    ])
    func leftUnanswered(_ request: String) {
        #expect(doubt(.done, request) == .unseen)
        #expect(doubt(.done, request, Self.did(Self.click, .wait(milliseconds: 500))) == .unseen)
        #expect(doubt(.answer("Custa 40 reais."), request) == nil)
        #expect(doubt(.done, request, Self.did(.openURL(URL(string: "https://example.com/search?q=price")!))) == nil, "the page may be the answer")
        #expect(doubt(.done, request, Self.did(Self.click, .typeText(text: "price", into: .element(ElementID(rawValue: "e1"))))) == nil, "it was looked for")
        #expect(doubt(.done, request, Self.did(Self.click, byModel: false)) == nil)
        for order in ["abre a mais barata", "dá pra abrir a mais barata?", "que tal a mais barata?", "how do I open it?", "can you open the cheapest?",
                      "what about the second one?"] {
            #expect(doubt(.done, order) == nil, "\(order)")
        }
    }

    @Test("So was one with no such word in front, or without its mark", arguments: [
        "o que diz a primeira?", "O que tem na segunda", "por que ela saiu?", "quando sai o voo?", "onde fica a sala", "como foi a reunião?", "e como está o tempo?",
        "why was it moved?", "when does it start?", "where is the meeting", "how was the match?",
    ])
    func leftUnansweredToo(_ request: String) {
        #expect(doubt(.done, request) == .unseen)
        #expect(doubt(.answer("Sai às dez."), request) == nil)
        #expect(doubt(.done, request, Self.did(.openURL(URL(string: "https://example.com/search?q=voo")!))) == nil, "the page may be the answer")
        for way in ["como eu mudo a origem?", "onde eu troco a foto?", "quando terminar, fecha a janela", "where do I change it?", "when it ends, close the window"] {
            #expect(doubt(.done, way) == nil, "\(way)")
        }
    }

    @Test("Asked to read or to tell, and nothing was said", arguments: [
        "lê o segundo parágrafo", "me diz quem escreveu", "me conta o que mudou", "explica a terceira", "resume essa conversa", "traduz a primeira mensagem", "ficou difícil, explica melhor",
        "vê se já saiu", "mostra quanto custa", "olha quem respondeu", "read the second one", "tell me what changed", "explain the third one", "summarize this thread", "check if it's out",
    ])
    func leftUntold(_ request: String) {
        #expect(doubt(.done, request) == .unseen)
        #expect(doubt(.done, request, []) == nil, "with no step at all the person is told that nothing was done")
        #expect(doubt(.answer("Foi a Helena."), request) == nil)
        #expect(doubt(.done, request, Self.did(Self.click, .typeText(text: "Em resumo", into: .element(ElementID(rawValue: "e1"))))) == nil, "it was written")
        #expect(doubt(.done, request, Self.did(.openURL(URL(string: "https://example.com/a")!))) == nil, "the page may be the answer")
    }

    @Test("What a click does is no telling", arguments: [
        "mostra a segunda", "vê o segundo vídeo", "olha a pasta de fotos", "abre a primeira", "recomenda esse vídeo", "lista por data", "compara os dois", "conta dez minutos",
        "show the second one", "resume the video", "look at the first photo", "list by date",
    ])
    func isNotTold(_ request: String) { #expect(doubt(.done, request) == nil) }

    @Test("Nor when the button says the same", arguments: [("traduz a página", "Traduzir página"), ("resume essa conversa", "Resumir"), ("translate this page", "Translate")])
    func aButtonTellsIt(_ request: String, _ button: String) {
        var worked = Self.did(Self.click)
        #expect(doubt(.done, request, worked) == .unseen)
        worked[0].scene.targetName = button
        #expect(doubt(.done, request, worked) == nil)
    }

    @Test("The words to write were said, and nobody wrote them", arguments: [
        ("escreve que eu já cheguei", "Eu já cheguei"), ("abre o Notas e digita comprar pão", "Comprar pão"), ("marca lá: dentista na quinta", "Dentista na quinta"),
        ("anota aí que o portão está fazendo barulho", "O portão está fazendo barulho"), ("preenche o nome com Ana Souza", "Ana Souza"),
        ("open Notes and type buy bread", "Buy bread"), ("write that the gate is noisy", "The gate is noisy"), ("fill in the name with Ana Souza", "Ana Souza"),
    ])
    func leftUnwritten(_ request: String, _ text: String) {
        let opened = Self.did(.openApplication(name: "Notas"), Self.click), there = Self.screen([Self.element("e1", "Texto", .textArea, value: text)])
        #expect(doubt(.done, request, opened) == .unseen && doubt(.done, request, []) == nil)
        #expect(doubt(.done, request, opened + Self.did(.typeText(text: text, into: .element(ElementID(rawValue: "e1"))))) == nil)
        #expect(doubt(.done, request, now: there, opened) == nil, "it is there already")
        var chosen = opened
        chosen[1].scene.targetName = text
        #expect(doubt(.done, request, chosen) == nil, "a button wrote it")
    }

    @Test("Only what the text is, or whom it is for, was said", arguments: [
        "abre o Notas", "abre a nota que eu escrevi ontem", "escreve um poema", "digita o endereço", "anota isso", "escreve pra Ana", "digita 25 na calculadora", "marca dentista às 10:30",
        "preenche o formulário", "escreve isso nas notas", "write that in the notes", "write a poem", "type my address", "write to Ana", "type 25 in the calculator", "fill in the form", "open the note I wrote",
    ])
    func nothingToWrite(_ request: String) {
        #expect(EndCheck.textToWrite(request) == nil && doubt(.done, request, Self.did(Self.click)) == nil)
    }

    @Test("A message to someone, opened and left with nothing in it", arguments: [
        "encaminha pra Beatriz", "escreve um e-mail pro Rafael pedindo o relatório", "forward it to Sam", "write an email to my boss",
        "faz um e-mail pro Rafael", "make an email for Sam",
    ])
    func leftBlank(_ request: String) {
        func message(_ value: String?, focused: Bool = true) -> AccessibilitySnapshot {
            var screen = Self.screen([Self.element("e1", "Item"), Self.element("e2", "Para", .textField, value: value)])
            screen.focusedElement = focused ? ElementID(rawValue: "e2") : nil
            return screen
        }
        #expect(doubt(.done, request, now: message("")) == .unseen && doubt(.done, request, now: message(nil)) == .unseen)
        #expect(doubt(.done, request, now: message("Beatriz")) == nil && doubt(.done, request, now: message("", focused: false)) == nil)
        #expect(doubt(.done, request, now: message(""), Self.did(Self.click, .typeText(text: "Beatriz", into: nil), round: 0)) != .unseen, "it was written")
        for other in ["cria um e-mail novo", "encaminha esse e-mail", "abre o e-mail pra Ana", "write a new email", "reply to it"] {
            #expect(doubt(.done, other, now: message("")) == nil, "\(other)")
        }
    }

    // MARK: Asking instead of doing

    @Test("A request that goes on from the one just done is no talk", arguments: [
        ("E que a luz do corredor queimou.", "Que chato! Quer que eu anote isso também?"), ("And that the hall light is out.", "Oh no! Do you want me to note that too?"),
    ])
    func goesOn(_ request: String, _ said: String) {
        #expect(doubt(.answer(said), request, [], goesOn: true) == .offeredMore(said) && doubt(.ask(said), request, [], goesOn: true) == .offeredMore(said))
        #expect(doubt(.answer(said), request, []) == nil && doubt(.ask(said), request, []) == nil)
        #expect(doubt(.answer("Anotado."), request, [], goesOn: true) == nil && doubt(.answer(said), request, Self.did(Self.click), goesOn: true) == nil)
        #expect(EndCheck.Doubt.offeredMore(said).message == nil && EndCheck.Doubt.offeredMore(said).note(on: .mac).contains("in the same place"))
        func earlier(_ said: String, _ outcome: RecentConversation.Exchange.Outcome = .did(["type (12 chars)"])) -> RecentConversation.Exchange {
            .init(said: said, outcome: outcome)
        }
        #expect(EndCheck.goesOn(request, after: earlier("anota aí que o portão está fazendo barulho")))
        #expect(EndCheck.goesOn(request, after: earlier("write down that the gate is loud")))
        #expect(!EndCheck.goesOn(request, after: earlier("anota aí que o portão está fazendo barulho", .notDone)) && !EndCheck.goesOn(request, after: nil))
        #expect(!EndCheck.goesOn(request, after: earlier("que dia bonito")))
        for other in ["que música boa", "e amanhã?", "e quanto custa o outro", "and what about the other", "queimou a luz do corredor", "e aí"] {
            #expect(!EndCheck.goesOn(other, after: earlier("anota aí que o portão está fazendo barulho")), "\(other)")
        }
    }

    @Test("Whether to do what was just asked is not a question", arguments: [
        ("aumenta pra quinze", "Quer que eu aumente o timer para 15 minutos?"), ("aumenta pra quinze", "Quer aumentar o timer para 15 minutos? Posso ajustar."),
        ("aumenta a última linha", "Devo mudar só a linha do final?"), ("marca dentista na sexta", "Sexta é dia 25. Devo marcar como \"Dentista\"?"),
        ("dá pra aumentar a letra?", "Quer que eu aumente a letra?"), ("replace the text with a shorter one", "Should I rewrite the note?"),
        ("raise it to fifteen", "Do you want me to set the timer to 15 minutes?"), ("me lembra de pagar o aluguel amanhã", "Quer que eu marque para amanhã?"),
        ("can you make it bigger", "Would you like the letters bigger?"),
    ])
    func asksForLeave(_ request: String, _ question: String) { #expect(doubt(.ask(question), request, []) == .offered(question)) }

    @Test("What only the person knows is asked", arguments: [
        ("volta, errei a cidade", "Qual é a cidade correta para a entrega?"), ("abre o outro", "Qual deles: o azul ou o verde?"),
        ("manda pro João", "O que você quer dizer no e-mail?"), ("pode continuar", "O que você quer que eu faça agora?"),
        ("que música boa", "Quer que eu aumente o volume?"), ("book the table", "For how many people?"), ("what a nice song", "Do you want me to turn it up?"),
        ("abre a nota", "Qual nota você quer abrir?"), ("abre a nota", "Quer que eu abra a da viagem ou a das compras?"), ("marca o dentista", "Que dia você quer marcar?"),
        ("open the note", "Which note do you want me to open?"), ("open the note", "Do you want the trip one or the shopping one?"),
        ("apaga a nota", "Quer que eu apague a nota das compras?"), ("compra o livro", "Quer que eu compre a edição de capa dura?"),
        ("delete the note", "Do you want me to delete the shopping one?"),
    ])
    func asksForAFact(_ request: String, _ question: String) { #expect(doubt(.ask(question), request, []) == nil) }

    @Test("To write over what is there, without the person's word for it, is a question", arguments: [
        ("deixa mais curto", "Não consigo encurtar; posso reescrever a nota se você quiser."), ("deixa mais formal", "Quer que eu substitua o texto por um mais formal?"),
        ("make it shorter", "I can't shorten it here; I can type a shorter version to replace it if you give me the wording."),
        ("make it friendlier", "Do you want me to rewrite the reply in a warmer tone?"),
    ])
    func rewrites(_ request: String, _ said: String) {
        for end in [EndCheck.End.ask(said), .cannot(said), .answer(said)] { #expect(doubt(end, request, []) == nil) }
        #expect(doubt(.cannot(said), "substitui o texto da nota", []) == .offered(said) && doubt(.ask(said), "replace the text", []) == .offered(said))
    }

    @Test("A refusal that offers to do it, or says who does", arguments: [
        ("põe um timer de dez minutos", "Não há timer nesta tela; use o app Relógio ou a Siri para criar um."),
        ("põe um timer de dez minutos", "Não consigo definir timers daqui, mas posso abrir o app Relógio para você."),
        ("aumenta a letra", "Não vejo esse controle. Se quiser, posso usar o teclado."),
        ("set a timer for ten minutes", "I can't set a timer here, but I can open the Clock app if you want."),
        ("set a timer for ten minutes", "There is no timer on this screen. Use the Clock app."),
    ])
    func refusesAndOffers(_ request: String, _ said: String) {
        #expect(doubt(.cannot(said), request, []) == .offered(said))
        #expect(doubt(.answer(said), request, []) == .offered(said))
    }

    @Test("A refusal that speaks only of the screen in front, before anything was tried", arguments: [
        ("vai pra página doze", "Não há página doze nesta tela."), ("cola na nota", "O campo de texto da nota não está aqui."),
        ("traz de volta", "Não há controle de desfazer listado."), ("go back to the article", "No back control is listed; this window only shows the notes."),
    ])
    func refusesForTheScreen(_ request: String, _ said: String) {
        #expect(doubt(.cannot(said), request, []) == .offered(said))
        #expect(doubt(.cannot(said), request, Self.did(Self.click), round: 1) == nil, "something was tried")
    }

    @Test("A refusal that may be right stands", arguments: [
        ("faz um café", "Não consigo fazer café: só mexo no que está no seu Mac."), ("make me a coffee", "I can only work with what is on your Mac."),
        ("apaga a nota do dentista", "Não há nenhuma nota do dentista nesta lista."), ("buy the red one", "There is no red one on this page."),
        ("digita a minha senha", "Não preencho senha em nenhum campo."),
    ])
    func refusesForGood(_ request: String, _ said: String) { #expect(doubt(.cannot(said), request, []) == nil) }

    @Test("An answer that sends the person to do it on this very screen", arguments: [
        ("quanto vai de farinha?", "A farinha não aparece nesta parte; role a página para ver os ingredientes."),
        ("e saindo de Campinas?", "Não há voos de Campinas aqui. Para ver, altere a origem e busque de novo."),
        ("how much flour?", "The flour is not shown here. Scroll down to see the ingredients."),
        ("what about from Leeds?", "I can't see flights from Leeds. To see them, change the origin and search again."),
    ])
    func sendsThePersonBack(_ request: String, _ said: String) {
        #expect(doubt(.answer(said), request, []) == .offered(said))
        #expect(doubt(.answer(said), request, Self.did(Self.click), round: 1) == nil, "something was tried")
        #expect(doubt(.answer(said), "como eu vejo isso?", []) == nil && doubt(.answer(said), "how do I see it?", []) == nil, "how is what was asked")
    }

    @Test("To open what is in front is for the application too", arguments: [
        ("o que a Helena escreveu?", "O texto da mensagem não aparece aqui. Abra a mensagem para ver."), ("quanto pesa o segundo?", "O peso não aparece nesta lista; abre o produto para ver."),
        ("o que tem na nota de ontem?", "Não vejo o conteúdo da nota, toque nela para ler."), ("que horas é a reunião?", "O horário não aparece aqui. Entre no evento para ver."),
    ])
    func opensForThePerson(_ request: String, _ said: String) {
        #expect(doubt(.answer(said), request, []) == .offered(said))
        #expect(doubt(.answer(said), request, Self.did(Self.click), round: 1) == nil, "something was tried")
    }

    @Test("And not when how to do it was asked, or nobody is told to", arguments: [
        ("como eu mudo a origem?", "Não há um botão só para isso. Abra o menu e toque em Origem."), ("onde eu troco a foto?", "Isso não aparece aqui: abra os Ajustes e entre no perfil."),
        ("tem vaga amanhã?", "Não encontrei vaga amanhã. A loja abre às nove."), ("qual é o melhor?", "Não há diferença entre os dois."), ("que som é esse?", "Não tem nome: é o toque do celular."),
    ])
    func opensNothing(_ request: String, _ said: String) { #expect(doubt(.answer(said), request, []) == nil) }

    @Test("An answer that says it will do it ends there, with nothing done", arguments: [
        ("e saindo de Campinas?", "Os voos de Campinas não aparecem nesta página, então vou pesquisar por eles."), ("abre o relatório", "Vou abrir o relatório para você."),
        ("what about from Leeds?", "Flights from Leeds are not listed here, so I'll search for them."), ("open the report", "Let me open the report."),
    ])
    func promises(_ request: String, _ said: String) {
        #expect(doubt(.answer(said), request, []) == .offered(said))
        #expect(doubt(.answer("Tudo bem, não vou abrir."), "abre o relatório não", []) == nil && doubt(.answer("Sure, let me know."), "open the report later", []) == nil)
        #expect(doubt(.answer("Vou contar uma: o que o zero disse ao oito?"), "conta uma piada", []) == nil, "to say it is to do it")
    }

    @Test("A plain refusal, and an answer with an offer after it, stand", arguments: [
        ("abre o terceiro", "Só há dois resultados nesta tela."), ("resume essa página", "O bairro ganhou uma horta. Quer que eu leia o resto?"),
        ("quem escreveu?", "Helena Duarte. Quer que eu abra a página dela?"), ("não manda ainda", "Tudo bem, não vou enviar. Quando quiser, é só avisar."),
        ("o que quer dizer isso?", "Quer dizer que a obra termina em março."), ("summarize this page", "The town got a garden. Would you like me to read the rest?"),
    ])
    func stands(_ request: String, _ said: String) { #expect(doubt(.answer(said), request, []) == nil) }

    @Test("What is said is in both languages, and only when the loop saw it was not done")
    func messages() {
        for doubt in [EndCheck.Doubt.nothingCopied, .nothingWritten(pasted: true), .nothingWritten(pasted: false), .saveStillAsked, .nothingChanged,
                      .noTimeOnReminder] {
            #expect(doubt.message?.isEmpty == false && !doubt.note(on: .mac).isEmpty)
        }
        #expect(EndCheck.Doubt.unseen.message == nil && EndCheck.Doubt.offered("Quer?").message == nil)
        let note = EndCheck.Doubt.offered("Quer que eu\nabra \"Notas\"?").note(on: .mac)
        #expect(note.contains("Quer que eu abra 'Notas'?") && !note.contains("\n"))
    }

    // MARK: The turn

    /// The clipboard's counter: it moves on the steps of `copying`, counted from the first `press`.
    private final class Clipboard: Sendable {
        private let state = PortableLock(initialState: (presses: 0, changes: 5))
        let copying: Set<Int>
        init(copying: Set<Int>) { self.copying = copying }
        @Sendable func onStep(_ step: ActionStep) {
            guard EndCheck.copies(step.action) else { return }
            state.withLock { $0.presses += 1; if copying.contains($0.presses) { $0.changes += 1 } }
        }
        @Sendable func changes() -> Int { state.withLock { $0.changes } }
    }

    private static func model(_ rounds: [[String]], copying: Set<Int> = [1], screen: (@Sendable (Int?) -> AccessibilitySnapshot)? = nil) -> TimedPlannerModel {
        let clipboard = Clipboard(copying: copying)
        return TimedPlannerModel(rounds: rounds, screen: screen, onStep: clipboard.onStep, clipboardChanges: clipboard.changes)
    }

    @Test("Keys that copied nothing cut the answer: what was in the clipboard before is never pasted", arguments: ["copia o título e cola no Notas", "copy the title into Notes"])
    func copyThatCopiedNothing(_ request: String) async {
        let model = Self.model([["press cmd+c", "open \"Notas\"", "press cmd+v", "done"], ["click @e1 x3", "press cmd+c", "done"]], copying: [2])
        let run = await model.run(request)
        #expect(run.executedVerbs == ["press", "click", "press"])
        #expect(model.plannerNotes == [nil, EndCheck.Doubt.nothingCopied.note(on: .mac)])
        #expect(model.historyEffects.last == [.noEffect])
        #expect(run.shownErrors.isEmpty)
    }

    @Test("Once more nothing copied: the person is told, and nothing else runs")
    func copyThatNeverCopies() async {
        let model = Self.model([["press cmd+c", "done"], ["press cmd+c", "press cmd+v", "done"], ["done"]], copying: [])
        let run = await model.run("copia o título")
        #expect(run.executedVerbs == ["press", "press"])
        #expect(model.account.calls == 2)
        #expect(run.shownErrors == [EndCheck.Doubt.nothingCopied.message])
    }

    @Test("A copy that worked asks for nothing more", arguments: ["copia o título", "copy the title"])
    func copyThatWorked(_ request: String) async {
        let model = Self.model([["click @e1 x3", "press cmd+c", "done"], ["done"]])
        let run = await model.run(request)
        #expect(run.executedVerbs == ["click", "press"])
        #expect(model.account.calls == 1)
        #expect(run.shownErrors.isEmpty)
    }

    @Test("Pasted in the application that was in front, with no field: told so, the model opens the other one and pastes there", arguments: [true, false])
    func pastedNowhere(_ goesThere: Bool) async {
        let model = TimedPlannerModel(rounds: [["press cmd+v", "done"], goesThere ? ["open \"Notas\"", "press cmd+v", "done"] : ["press cmd+v", "done"], ["done"]],
                                      screen: { index in
            // The page has the focus, and takes no text. The screen is read twice before the end is doubted.
            var screen = Self.screen([Self.element("e1", "Bairro ganha horta", .group, raw: "AXWebArea")])
            if let index, index > 1, goesThere {
                screen = Self.screen([Self.element("e1", "Texto", .textArea, value: index > 2 ? "Bairro ganha horta" : "")], title: "Notas", app: Self.notes)
            }
            screen.focusedElement = ElementID(rawValue: "e1")
            return screen
        }, changeRatio: 0)
        let run = await model.run("cola na nota")
        #expect(run.executedVerbs == (goesThere ? ["press", "open", "press"] : ["press", "press"]))
        #expect(model.account.calls == 2)
        #expect(model.plannerNotes == [nil, EndCheck.Doubt.nothingWritten(pasted: true).note(on: .mac)])
        #expect(model.historyEffects.last?.last == .noEffect, "the history the model reads never says that it worked")
        #expect(run.shownErrors == (goesThere ? [] : [EndCheck.Doubt.nothingWritten(pasted: true).message]))
    }

    @Test("The save sheet left open: one more round, and then the person is told", arguments: [true, false])
    func saveSheet(_ isAnswered: Bool) async {
        let model = TimedPlannerModel(rounds: [["press cmd+s", "done"], isAnswered ? ["click @e9", "done"] : ["done"], ["done"]], screen: { index in
            index == nil || index! > 1 && isAnswered ? Self.screen() : Self.screen(Self.sheet("Salvar"))
        })
        let run = await model.run("salva esse texto")
        #expect(model.account.calls == 2)
        #expect(model.plannerNotes.last == EndCheck.Doubt.saveStillAsked.note(on: .mac))
        #expect(run.executedVerbs == (isAnswered ? ["press", "click"] : ["press"]))
        #expect(run.shownErrors == (isAnswered ? [] : [EndCheck.Doubt.saveStillAsked.message]))
    }

    @Test("A question about what was asked never reaches the person; one about a fact does")
    func questions() async {
        let leave = TimedPlannerModel(rounds: [["ask \"Quer que eu aumente o timer?\""], ["click @e1", "done"]], screen: {
            Self.screen(title: $0 == nil ? "Timer de 10" : "Timer de 15")
        })
        let done = await leave.run("aumenta pra quinze")
        #expect(done.executedVerbs == ["click"] && done.spoken.isEmpty)
        let fact = TimedPlannerModel(rounds: [["ask \"Qual é a cidade correta?\""], ["click @e1", "done"]])
        #expect(await fact.run("volta, errei a cidade").spoken == ["Qual é a cidade correta?"])
        #expect(fact.account.calls == 1)
    }

    @Test("Asked twice, it is the person's to answer")
    func asksAgain() async {
        let model = TimedPlannerModel(rounds: [["ask \"Quer que eu aumente o timer?\""], ["ask \"Quer que eu apague o timer?\""], ["done"]])
        #expect(await model.run("aumenta pra quinze").spoken == ["Quer que eu apague o timer?"])
        #expect(model.account.calls == 2)
    }

    @Test("With no other answer to be had, what the model said stands")
    func noModelToAskAgain() async {
        let model = TimedPlannerModel(rounds: [["ask \"Quer que eu aumente o timer?\""]])
        #expect(await model.run("aumenta pra quinze").spoken == ["Quer que eu aumente o timer?"])
    }
}
