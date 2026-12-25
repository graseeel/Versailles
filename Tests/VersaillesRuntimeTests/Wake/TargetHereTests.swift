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
        static let installed = ["notas": "Notas", "notes": "Notas", "calendario": "Calendário", "calendar": "Calendário", "xadrez": "Xadrez", "chess": "Xadrez"]
        func resolveApplication(named name: String) -> FastPathApplication? {
            Self.installed[TextNormalizer.normalize(name)].map { FastPathApplication(displayName: $0, bundleID: "com.example." + $0) }
        }
        func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
        func isApplicationRunning(bundleID: String) -> Bool? { bundleID == "com.example.Notas" }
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

    private func isHere(_ said: String, _ measured: MeasuredVoice = .partly, on screen: AccessibilitySnapshot, menu: Menu? = nil,
                        reader: FakeAccessibilityReader? = nil) async -> Bool {
        let target = TargetHere(applications: Apps(), reader: reader ?? FakeAccessibilityReader(snapshots: [screen]), tabs: menu)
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
        ("abre o Notas", true), ("open Notes", true), ("fecha o Notas", true), ("esconde o Notas", true), ("hide Notes", true),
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
    func frontmostApplication() async throws -> AppRef? { nil }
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
