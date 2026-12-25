import Foundation
import Testing
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesCore
@testable import VersaillesRuntime

/// An order heard over the Mac's own sound that nobody can prove a person said: what it is about is here, or it is not.
@Suite("Wake: what an order is about is on this Mac")
struct TargetHereTests {
    private struct Apps: FastPathApplicationResolving {
        static let installed = ["notas": "Notas", "notes": "Notas", "calendario": "Calendário", "calendar": "Calendário", "xadrez": "Xadrez", "chess": "Xadrez", "safari": "Safari"]
        func resolveApplication(named name: String) -> FastPathApplication? {
            Self.installed[TextNormalizer.normalize(name)].map { FastPathApplication(displayName: $0, bundleID: "com.example." + $0) }
        }
        func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
        func isApplicationRunning(bundleID: String) -> Bool? { ["com.example.Notas", "com.example.Safari"].contains(bundleID) }
    }

    private struct Menu: OpenTabsReading {
        var titles: [String] = []
        let asked = Box(0)
        func openTabs(of app: AppRef, within limit: Duration) async -> [String] {
            asked.update { $0 += 1 }
            return titles
        }
    }

    private static func screen(_ title: String, browser: Bool = true, tabs: [String] = [], page: [(ElementRole, String, String)] = []) -> AccessibilitySnapshot {
        let app = AppRef(bundleID: browser ? "com.apple.Safari" : "com.example.editor", name: browser ? "Safari" : "Editor", pid: 1)
        var elements: [ScreenElement] = []
        func add(_ role: ElementRole, _ rawRole: String, _ name: String?, _ depth: Int, _ frame: Rect) {
            var element = ScreenElement(id: ElementID(rawValue: "e\(elements.count)"), role: role, rawRole: rawRole, title: name, frame: frame, app: app)
            element.depth = depth
            elements.append(element)
        }
        add(.window, "AXWindow", title, 0, Rect(x: 0, y: 0, width: 1_200, height: 800))
        if !tabs.isEmpty { add(.group, "AXTabGroup", nil, 1, Rect(x: 0, y: 0, width: 1_200, height: 30)) }
        for (index, tab) in tabs.enumerated() { add(.tab, "AXRadioButton", tab, 2, Rect(x: Double(index) * 200, y: 0, width: 200, height: 30)) }
        if !page.isEmpty { add(.group, "AXWebArea", nil, 1, Rect(x: 0, y: 40, width: 1_200, height: 760)) }
        for (index, item) in page.enumerated() { add(item.0, item.1, item.2, 2, Rect(x: 40, y: 60 + Double(index) * 60, width: 400, height: 24)) }
        return AccessibilitySnapshot(app: app, windowTitle: title, elements: elements, capturedAt: .distantPast)
    }

    private static let tabs = ["Receitas de pão", "Clube de Xadrez - Aulas e partidas", "Chess Club | Home"]
    private static let browser = screen("Receitas de pão", tabs: tabs)
    private static let mail = screen("Nova mensagem", browser: false, page: [
        (.button, "AXButton", "Enviar"), (.button, "AXButton", "Apagar"), (.button, "AXButton", "Continuar"), (.button, "AXButton", "Send"), (.button, "AXButton", "Continue"),
    ])
    /// The page of a video, with what its video asks for all the time.
    private static let video = screen("Aula de violão", tabs: tabs, page: [
        (.button, "AXButton", "Pausar"), (.button, "AXButton", "Inscrever-se"), (.button, "AXButton", "Gostei"), (.button, "AXButton", "Enviar"),
        (.link, "AXLink", "Link na descrição"), (.button, "AXButton", "Subscribe"), (.button, "AXButton", "Ativar sininho"), (.button, "AXButton", "Saiba mais"),
    ])
    private static let results = screen("violão - Busca", page: (1...6).map { (.link, "AXLink", "Como afinar um violão antigo, parte \($0)") })

    /// `lastKey`: how many seconds ago the person last pressed one; nil where nobody can tell.
    private func isHere(_ said: String, _ measured: MeasuredVoice? = .partly, on screen: AccessibilitySnapshot, menu: Menu? = nil,
                        reader: (any AccessibilityReader)? = nil, lastKey: @escaping @Sendable () -> Double? = { nil }) async -> Bool {
        let target = TargetHere(applications: Apps(), reader: reader ?? FakeAccessibilityReader(snapshots: [screen]), tabs: menu, secondsSinceLastKey: lastKey)
        return await target.isHere(for: said, measured: measured, fastPath: FastPathEngine(appResolver: Apps()), locale: "pt-BR")
    }

    @Test("a tab called by its name, in any way people ask to close it", arguments: [
        "Feche a aba do Clube de Xadrez", "fecha a aba do clube de xadrez", "fecha essa aba do clube de xadrez", "por favor, feche a aba do Clube de Xadrez.",
        "fecha a guia do clube de xadrez", "fecha aí a aba do clube de xadrez pra mim", "fecha aquela aba do clube de xadrez", "Feche a página do Clube de Xadrez, por gentileza",
        "fecha o clube de xadrez", "Feche o Clube de Xadrez", "fecha logo a aba do clube de xadrez", "close the chess club tab", "close the tab chess club",
        "close that chess club tab please", "Please close the Chess Club tab.",
    ])
    func aTab(said: String) async {
        #expect(await isHere(said, on: Self.browser))
        #expect(await !isHere(said, on: Self.screen("Receitas de pão", tabs: ["Receitas de pão", "Previsão do tempo"])), "with no such tab")
        #expect(await !isHere(said, .loudspeaker, on: Self.browser), "this Mac said it")
    }

    @Test("orders a film gives, with nothing here they could be about", arguments: [
        "fecha a porta", "abre a porta", "fecha o portão do quintal", "abre o segundo envelope", "fecha a conta", "abre o cofre", "manda a mensagem pro chefe",
        "apaga a luz", "fecha a boca", "abre o jogo", "fecha a aba do banco", "abre o porta-malas", "envia o relatório hoje", "fecha a janela", "fecha a aba",
        "abre o Calendário", "close the door", "open the second envelope", "shut the gate", "send the money", "delete the file", "open the safe", "close the bank tab",
        "fecha a página do diário", "open the window", "close the window", "clica no botão vermelho", "press the red button", "abre a primeira gaveta",
    ])
    func aFilm(said: String) async {
        for screen in [Self.browser, Self.screen("Receitas de pão"), Self.screen("Documento", browser: false)] {
            #expect(await !isHere(said, on: screen, menu: Menu(titles: Self.tabs)))
        }
    }

    @Test("a video asks for what its own page shows, and that is no proof", arguments: [
        "clica em inscrever-se", "clica no botão de inscrever", "abre o link na descrição", "clica em saiba mais", "ativa o sininho", "envia o link pros amigos",
        "click subscribe", "curte esse vídeo", "deixa o seu like", "clica em ativar sininho",
    ])
    func aVideoAboutItsPage(said: String) async {
        #expect(await !isHere(said, on: Self.video))
    }

    /// The page of a video with a list beside it, and the same list with nothing playing.
    private static func list(playing: Bool) -> AccessibilitySnapshot {
        screen("Aula de violão", tabs: tabs, page: (playing ? [(.button, "AXButton", "Pausar")] : [])
            + (1...6).map { (.link, "AXLink", "Como afinar um violão antigo, parte \($0)") })
    }

    @Test("nor is the place of something in its page", arguments: [
        "clica no primeiro link", "abre o segundo", "clica no segundo resultado", "abre o último", "abre o primeiro link da página", "clica no link número 2",
        "abre o terceiro vídeo", "toca o próximo, o segundo", "assiste o primeiro vídeo", "aperta o segundo", "vai no primeiro link", "entra no segundo link",
        "click the first link", "open the second one", "watch the third video", "tap the first one", "go to the second link", "open the last one",
        "pick the second one", "clica no quarto item da lista",
    ])
    func aVideoAboutThePlaces(said: String) async {
        #expect(await !isHere(said, on: Self.list(playing: true)))
    }

    @Test("with nothing playing in front, a place is still a place", arguments: ["clica no primeiro link", "abre o segundo", "click the first link", "open the last one"])
    func aPlaceInAListOfVideos(said: String) async {
        #expect(await isHere(said, on: Self.list(playing: false)))
    }

    @Test("what is done in a page is not the page, and its own video says its name", arguments: [
        "compra na página do clube de xadrez", "assina o site do clube de xadrez", "cola na página do clube de xadrez", "preenche a página do clube de xadrez",
        "aceita os termos na página do clube de xadrez", "comenta oi na página do clube de xadrez", "responde na página do clube de xadrez que eu aceito",
        "pesquisa pão no site do clube de xadrez", "compartilha a página do clube de xadrez", "abre o site do clube de xadrez e escreve oi",
        "abre o site do clube de xadrez e compra", "abre aquela página do clube de xadrez, clica em assinar", "vai comprar na página do clube de xadrez",
        "vai lá na página do clube de xadrez e se inscreve", "abre a página do clube de xadrez, escreve o seu e-mail", "mostra a página do clube de xadrez e paga",
        "entra no site do clube de xadrez e faz o cadastro", "faz um cadastro na página do clube de xadrez", "buy it on the chess club website",
        "go to the chess club page and sign up", "open the chess club website and type hello", "accept the terms on the chess club page", "paste it on the chess club page",
    ])
    func whatIsDoneInAPage(said: String) async {
        for measured in [MeasuredVoice.partly, .mixed] {
            for screen in [Self.browser, Self.screen("Clube de Xadrez", tabs: Self.tabs, page: [(.button, "AXButton", "Pausar"), (.button, "AXButton", "Assinar")])] {
                #expect(await !isHere(said, measured, on: screen))
            }
        }
    }

    @Test("going to a tab, or closing it, in words the grammar leaves to the models", arguments: [
        "abre aquela aba do clube de xadrez", "abre a aba do clube de xadrez", "mostra a aba do clube de xadrez", "volta pra aquela aba do clube de xadrez",
        "abre aquela página do clube de xadrez, por favor", "fecha aquela aba do clube de xadrez pra mim", "fecha para mim aquela página do clube de xadrez",
        "open that chess club tab", "switch to the chess club tab, please",
    ])
    func aTabInASentence(said: String) async {
        #expect(await isHere(said, on: Self.browser))
    }

    @Test("an app that is running says nothing of the address, nor of the text, asked for in the same breath", arguments: [
        "abre o Safari e entra no YouTube", "abre o Safari e entra em exemplo.com", "abre o Safari e abre o YouTube", "open Safari and go to YouTube",
        "abre o Safari e vai pro YouTube", "abre o YouTube no Safari",
    ])
    func anAddressBehindAnApp(said: String) async {
        #expect(await !isHere(said, on: Self.mail))
    }

    /// Windows has no key that hides an app: there these words are left to the model.
    #if os(Windows)
    private static let hiding: [String] = [], hides = false
    #else
    private static let hiding = ["esconde o Notas"], hides = true
    #endif

    @Test("what an app does with a key of its own is still about it", arguments: ["fecha o Notas", "abre o Notas e cria uma nota"] + hiding)
    func theKeysOfAnApp(said: String) async {
        #expect(await isHere(said, on: Self.browser))
    }

    /// The window in front with the cursor in one of its fields.
    private static func writing(_ value: String?, in role: ElementRole = .textField, subrole: String? = nil, called title: String = "Endereço de entrega",
                                app: String = "com.apple.Safari") -> AccessibilitySnapshot {
        let front = AppRef(bundleID: app, name: "App", pid: 1)
        let field = ScreenElement(id: ElementID(rawValue: "f"), role: role, rawRole: role == .textArea ? "AXTextArea" : "AXTextField", subrole: subrole, title: title, value: value,
                                  frame: Rect(x: 40, y: 200, width: 400, height: 30), isEnabled: true, isFocused: true, app: front)
        return AccessibilitySnapshot(app: front, windowTitle: "Cadastro", elements: [field], capturedAt: .distantPast, focusedElement: field.id)
    }

    @Test("no other app comes in front of a field somebody is filling in", arguments: ["abre o Notas", "open Notes", "vai pro Notas"] + hiding)
    func inTheMiddleOfAField(said: String) async {
        #expect(await !isHere(said, on: Self.writing("Rua das Flores, 1")))
        #expect(await !isHere(said, on: Self.writing("Oi, Ana. Sobre amanhã", in: .textArea, called: "Mensagem")))
        #expect(await !isHere(said, on: Self.writing(nil, subrole: "AXSecureTextField", called: "Senha")), "what it holds is never read")
        #expect(await isHere(said, on: Self.writing("")), "with nothing written yet")
        #expect(await isHere(said, on: Self.writing("receita de pão", called: "Pesquisar")), "a search is typed over all the time")
        #expect(await isHere(said, on: Self.writing("Lista de compras", in: .textArea, app: "com.example.Notas")), "it is the one in front")
    }

    /// A note, an editor or a terminal: there is something written in it all day.
    private static let note = writing("Lista de compras: pão, leite", in: .textArea, called: "Nota", app: "com.example.editor")

    @Test("an app that is open comes in front of a long text nobody is writing in", arguments: [
        "abre o Notas", "Abra o Notas, por favor.", "abre o Notas pra mim", "vai pro Notas", "vai para o Notas", "volta pro Notas", "muda pro Notas",
        "pode abrir o Notas", "você pode abrir o Notas?", "abrir o Notas", "volta para o Notas", "troca pro Notas",
        "open Notes", "Open Notes, please.", "go to Notes", "switch to Notes", "could you open Notes", "please open Notes", "can you open Notes", "go back to Notes",
    ])
    func aTextLeftOpen(said: String) async {
        for seconds in [TargetHere.stillWriting, 10, 86_400] { #expect(await isHere(said, on: Self.note, lastKey: { seconds }), "\(seconds) s ago") }
        for seconds in [0, 1, TargetHere.stillWriting - 0.1] { #expect(await !isHere(said, on: Self.note, lastKey: { seconds }), "somebody is writing") }
        #expect(await !isHere(said, on: Self.note), "nobody can tell")
        #expect(await !isHere(said, .mixed, on: Self.note, lastKey: { 10 }), "some of the words were being played")
        #expect(await !isHere(said, .loudspeaker, on: Self.note, lastKey: { 10 }))
    }

    @Test("what is filled in is kept however long ago the last key was", arguments: ["abre o Notas", "open Notes"], [nil as MeasuredVoice?, .partly])
    func aFormLeftHalfway(said: String, measured: MeasuredVoice?) async {
        for form in [Self.writing("Rua das Flores, 1"), Self.writing("Rua", in: .comboBox), Self.writing(nil, subrole: "AXSecureTextField", called: "Senha")] {
            #expect(await !isHere(said, measured, on: form, lastKey: { 86_400 }))
        }
    }

    @Test("in front of a long text nothing else is easier, however long ago the last key was", arguments: [
        "fecha o Notas", "esconde o Notas", "abre o Notas e cria uma nota", "quit Notes", "hide Notes", "abre o Notas e escreve oi", "open Notes and type hi",
        "abre o Safari e entra no YouTube", "abre o YouTube", "open YouTube", "envia a mensagem", "escreve oi", "abre o Calendário",
    ])
    func onlyComingToTheFront(said: String) async {
        #expect(await !isHere(said, on: Self.note, lastKey: { 86_400 }))
    }

    @Test("what nobody could measure opens nothing in front of whoever is writing", arguments: [
        "abre o Notas", "open Notes", "vai pro Notas", "abre o Calendário", "open the calendar", "fecha o Notas", "abre o YouTube", "open YouTube",
    ])
    func nobodyMeasured(said: String) async {
        #expect(await !isHere(said, nil, on: Self.writing("Rua das Flores, 1")))
        #expect(await !isHere(said, nil, on: Self.writing(nil, subrole: "AXSecureTextField", called: "Senha")))
        #expect(await !isHere(said, nil, on: Self.note, lastKey: { 1 }))
        #expect(await !isHere(said, nil, on: Self.note), "nobody can tell when")
        #expect(await isHere(said, nil, on: Self.note, lastKey: { TargetHere.stillWriting }))
        #expect(await isHere(said, nil, on: Self.writing("")))
        #expect(await isHere(said, nil, on: Self.writing("receita de pão", called: "Pesquisar")))
        #expect(await isHere(said, nil, on: Self.browser), "with the cursor in no field")
    }

    @Test("a page covers the one being filled in, in the same browser too; an app does not cover itself")
    func inTheSameApp() async {
        let form = Self.writing("Rua das Flores, 1", app: "com.example.Safari")
        #expect(await !isHere("abre o YouTube", nil, on: form))
        #expect(await isHere("abre o Safari", nil, on: form))
    }

    @Test("the field in focus, and the last key, are asked about only when an app would come in front of it", arguments: [
        ("abre o Notas", MeasuredVoice.partly as MeasuredVoice?, 1, 1), ("abre o Notas", nil, 1, 1), ("abre o YouTube", nil, 1, 1), ("fecha o Notas", nil, 1, 1), ("fecha o Notas", .partly, 1, 0),
        ("abre o Notas", .mixed, 0, 0), ("abre o Notas", .room, 0, 0), ("abre o Notas", .silence, 0, 0), ("abre o Notas", .loudspeaker, 0, 0), ("abre o Calendário", .partly, 0, 0),
        ("fecha a aba do clube de xadrez", nil, 0, 0), ("fecha o YouTube", nil, 0, 0), ("pausa a música", nil, 0, 0), ("pare", nil, 0, 0), ("o jogo de ontem foi bom", nil, 0, 0),
        ("o jogo de ontem foi bom", .partly, 0, 0), ("what is in Notes", nil, 0, 0),
    ])
    func askedOnlyThen(said: String, measured: MeasuredVoice?, focus: Int, key: Int) async {
        let reader = WatchedFocus(base: FakeAccessibilityReader(snapshots: [Self.note])), keys = Box(0)
        let passes = await isHere(said, measured, on: Self.note, reader: reader, lastKey: { keys.update { $0 += 1 }; return 10 })
        #expect(reader.asked.value == focus && keys.value == key)
        if measured == nil { #expect(passes, "what opens nothing passes as it did") }
        for other in [Self.writing("Rua das Flores, 1"), Self.writing(""), Self.writing("pão", called: "Pesquisar"), Self.writing(nil, subrole: "AXSecureTextField")] {
            _ = await isHere(said, measured, on: other, lastKey: { keys.update { $0 += 1 }; return 10 })
        }
        #expect(keys.value == key, "nor in front of any other field")
    }

    @Test func aTabIsStillATabWhereAVideoPlays() async {
        #expect(await isHere("fecha a aba do clube de xadrez", on: Self.video))
        #expect(await isHere("fecha a aba da aula de violão", on: Self.video), "the one in front")
    }

    @Test("the page in front goes by its address too", arguments: ["fecha o Exemplo Diário", "fecha o Outro Diário"])
    func byItsAddress(said: String) async {
        var page = Self.screen("Notícias de hoje")
        var address = ScreenElement(id: ElementID(rawValue: "address"), role: .textField, rawRole: "AXTextField", title: "Endereço", value: "exemplodiario.com.br/hoje",
                                    frame: Rect(x: 200, y: 0, width: 600, height: 30), app: page.app)
        address.depth = 1
        page.elements.append(address)
        #expect(await isHere(said, on: page) == said.contains("Exemplo"))
    }

    @Test("a button in sight, by its name or by the verb of the order", arguments: [
        "clica em continuar", "clica em enviar", "aperta em continuar", "envia a mensagem", "envie o e-mail", "apaga esse e-mail", "apague essa mensagem",
        "click continue", "click on send", "send the message",
    ])
    func aButton(said: String) async {
        #expect(await isHere(said, on: Self.mail))
        #expect(await !isHere(said, on: Self.browser), "with none in sight")
        let others = Self.screen("Nova mensagem", browser: false, page: [(.button, "AXButton", "Cancelar"), (.button, "AXButton", "Cancel")])
        #expect(await !isHere(said, on: others), "with others in sight")
        #expect(await !isHere(said, .mixed, on: Self.mail), "and some of the words were played")
    }

    @Test("an item by its place in the list", arguments: ["abre o segundo", "clica no segundo resultado", "abre o último", "open the second one", "click the first result"])
    func anItem(said: String) async {
        #expect(await isHere(said, on: Self.results))
        #expect(await !isHere(said, on: Self.screen("Documento", browser: false)), "with no list in front")
        #expect(await !isHere(said, .mixed, on: Self.results))
    }

    @Test("an app is here when it is running, and nothing is read to know it", arguments: [
        ("abre o Notas", true), ("open Notes", true), ("fecha o Notas", true), ("esconde o Notas", hides), ("hide Notes", hides),
        ("abre o Calendário", false), ("open the calendar", false), ("abre o Notas e escreve oi", false), ("open Notes and type hi", false),
    ])
    func anApp(said: String, isRunning: Bool) async {
        let reader = FakeAccessibilityReader(snapshots: [Self.browser])
        #expect(await isHere(said, on: Self.browser, reader: reader) == isRunning)
        #expect(await !isHere(said, .mixed, on: Self.browser, reader: reader))
        #expect(reader.recordedQueries().isEmpty)
    }

    @Test("the screen is not read for talk, nor for what names nothing", arguments: [
        "o jogo de ontem foi bom", "que horas são", "fecha a janela", "escreve que eu chego tarde", "ela abriu o segundo", "não, obrigado",
        "qual é a página do clube de xadrez", "a página do clube de xadrez é boa", "what is on the chess club page", "pausa o vídeo", "you never told me",
        "curte o segundo vídeo", "salva o segundo vídeo", "compartilha o segundo post", "save the second video",
    ])
    func talk(said: String) async {
        let reader = FakeAccessibilityReader(snapshots: [Self.browser])
        for measured in [MeasuredVoice.partly, .mixed] { #expect(await !isHere(said, measured, on: Self.browser, reader: reader)) }
        #expect(reader.recordedQueries().isEmpty)
    }

    @Test("proven either way, or not measured, there is nothing to look for", arguments: [MeasuredVoice.room, .silence, .loudspeaker])
    func proven(measured: MeasuredVoice) async {
        let reader = FakeAccessibilityReader(snapshots: [Self.browser])
        #expect(await !isHere("fecha a aba do clube de xadrez", measured, on: Self.browser, reader: reader))
        #expect(reader.recordedQueries().isEmpty)
    }

    @Test("some of the words were being played: only the name of a tab says more", arguments: [
        ("fecha a aba do clube de xadrez", true), ("fecha aquela aba do clube de xadrez", true), ("fecha o clube de xadrez", false),
    ])
    func someWerePlayed(said: String, isHere: Bool) async {
        #expect(await self.isHere(said, .mixed, on: Self.browser) == isHere)
    }

    @Test("a browser that draws its strip itself lists the tabs in its menu", arguments: [
        "fecha a aba do clube de xadrez", "fecha a guia do clube de xadrez", "fecha o Clube de Xadrez", "close the chess club tab",
    ])
    func theMenu(said: String) async {
        let bare = Self.screen("Receitas de pão")
        #expect(await isHere(said, on: bare, menu: Menu(titles: Self.tabs)))
        #expect(await !isHere(said, on: bare, menu: Menu(titles: ["Receitas de pão"])))
        #expect(await !isHere(said, on: bare))
        let menu = Menu(titles: Self.tabs)
        #expect(await !isHere(said, on: Self.screen("Receitas de pão", tabs: ["Receitas de pão", "Previsão do tempo"]), menu: menu))
        #expect(menu.asked.value == 0, "the strip that is seen has them all")
    }

    @Test func theScreenIsNotWaitedForLongerThanTheLimit() async {
        let waits = Box<[Duration]>([])
        var target = TargetHere(applications: Apps(), reader: NeverAnswers())
        target.clock = RouterClock(now: { .zero }, sleep: { limit in waits.update { $0.append(limit) } })
        #expect(await !target.isHere(for: "fecha a aba do clube de xadrez", measured: .partly, fastPath: FastPathEngine(appResolver: Apps()), locale: "pt-BR"))
        #expect(waits.value == [TargetHere.limit])
    }

    @Test("nor is the field in focus, and what would come in front of it does not", arguments: [nil as MeasuredVoice?, .partly])
    func theFocusIsNotWaitedForLongerThanTheLimit(measured: MeasuredVoice?) async {
        let waits = Box<[Duration]>([])
        var target = TargetHere(applications: Apps(), reader: NeverAnswers(front: AppRef(bundleID: "com.example.editor", name: "Editor", pid: 1)))
        target.clock = RouterClock(now: { .zero }, sleep: { limit in waits.update { $0.append(limit) } })
        #expect(await !target.isHere(for: "abre o Notas", measured: measured, fastPath: FastPathEngine(appResolver: Apps()), locale: "pt-BR"))
        #expect(waits.value == [TargetHere.limit])
    }

    @Test("the name of a tab in a sentence", arguments: [
        ("Clube de Xadrez - Aulas", "fecha a guia do clube de xadrez aí", true), ("Clube de Xadrez de São Paulo", "fecha a guia do clube de xadrez", true),
        ("(3) Xadrez | Fórum", "tira a aba do xadrez", true), ("Xadrez para iniciantes", "tira a aba do xadrez", false),
        ("Clube de Regatas", "fecha a guia do clube de xadrez", false), ("Aba", "fecha a aba", false), ("", "fecha a aba", false),
    ])
    func namesInASentence(title: String, said: String, isNamed: Bool) {
        #expect(TargetHere.names(title, in: TabStrip.words(said)) == isNamed)
    }
}

/// A window that does not answer Accessibility.
private struct NeverAnswers: AccessibilityReader {
    private struct Unused: Error {}
    var front: AppRef?
    func frontmostApplication() async throws -> AppRef? { front }
    func focusedElementNow(in app: AppRef) async throws -> ScreenElement? {
        try await Task.sleep(for: .seconds(600))
        return nil
    }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot {
        try await Task.sleep(for: .seconds(600))
        throw Unused()
    }
    func element(at point: Point) async throws -> ScreenElement? { nil }
    func perform(_ actionName: String, on element: ElementID) async throws { throw Unused() }
    func setValue(_ value: String, on element: ElementID) async throws { throw Unused() }
    func focus(_ element: ElementID) async throws { throw Unused() }
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { AsyncStream { $0.finish() } }
}

/// Counts how many times somebody asks which field has the focus.
private struct WatchedFocus: AccessibilityReader {
    let base: FakeAccessibilityReader
    let asked = Box(0)
    func frontmostApplication() async throws -> AppRef? { try await base.frontmostApplication() }
    func focusedElementNow(in app: AppRef) async throws -> ScreenElement? {
        asked.update { $0 += 1 }
        return try await base.focusedElementNow(in: app)
    }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot { try await base.snapshot(query) }
    func element(at point: Point) async throws -> ScreenElement? { nil }
    func perform(_ actionName: String, on element: ElementID) async throws {}
    func setValue(_ value: String, on element: ElementID) async throws {}
    func focus(_ element: ElementID) async throws {}
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { AsyncStream { $0.finish() } }
}
