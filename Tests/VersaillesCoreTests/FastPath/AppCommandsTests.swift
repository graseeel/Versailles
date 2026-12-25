import Foundation
import Testing
@testable import VersaillesCore

private struct Apps: FastPathApplicationResolving {
    static let calculator = FastPathApplication(displayName: "Calculadora", bundleID: "com.apple.calculator")
    static let notes = FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes")
    static let safari = FastPathApplication(displayName: "Safari", bundleID: "com.apple.Safari")
    static let settings = FastPathApplication(displayName: "Ajustes do Sistema", bundleID: "com.apple.systempreferences")
    static let notion = FastPathApplication(displayName: "Notion", bundleID: "notion.id")

    var apps: [String: FastPathApplication] = [
        "calculadora": calculator, "calculator": calculator, "notas": notes, "notes": notes, "safari": safari,
        "ajustes": settings, "settings": settings, "notion": notion,
        "youtube": FastPathApplication(displayName: "YouTube", bundleID: "dev.test.youtube"),
        "finder": FastPathApplication(displayName: "Finder", bundleID: "com.apple.finder"),
    ]
    var running: Set<String>? = [calculator.bundleID, notes.bundleID, safari.bundleID, settings.bundleID, notion.bundleID]

    func resolveApplication(named name: String) -> FastPathApplication? { apps[TextNormalizer.normalize(name)] }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
    func similarApplications(to name: String) -> [FastPathApplication] { name == "notchon" ? [Self.notion] : [] }
    func tiedApplications(for name: String) -> [FastPathApplication] {
        name == "sistema" ? [Self.settings, Self.notes] : []
    }
    func isApplicationRunning(bundleID: String) -> Bool? { running.map { $0.contains(bundleID) } }
}

/// Closing, going back to an app and the ends of a page name their target in words: none of them goes to the
/// choice of a screen item.
@Suite("Close, quit, switch and page ends")
struct AppCommandsTests {
    private static let browser = AppRef(bundleID: "com.example.browser", name: "Browser", pid: 3)
    private static let files = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 4)

    private func evaluate(
        _ text: String, apps: Apps = Apps(), front: AppRef? = browser, last: String? = nil
    ) -> FastPathDecision {
        let now = Date()
        return FastPathEngine(appResolver: apps, system: .mac).evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now,
                                   updatedAt: now, providerID: FastPathEngine.typedProviderID),
            sessionOpen: true,
            snapshot: front.map { AccessibilitySnapshot(app: $0, elements: [], capturedAt: now) },
            lastActionLine: last
        )
    }

    private func lines(_ decision: FastPathDecision) -> [String] {
        decision.actions.compactMap { try? $0.line }
    }

    private func opening(_ app: String) throws -> String {
        try Action.openApplication(name: app).line
    }

    @Test("closing or quitting a running app brings it forward and sends Cmd+Q", arguments: [
        ("fecha a calculadora", "Calculadora"), ("fecha os ajustes", "Ajustes do Sistema"), ("fecha o Notas", "Notas"),
        ("sai do Safari", "Safari"), ("encerra o Safari", "Safari"), ("pode encerrar o Notas", "Notas"),
        ("sair do Safari", "Safari"), ("fechar o Safari, por favor", "Safari"), ("fecha o app Notas", "Notas"),
        ("quit Safari", "Safari"), ("close the calculator", "Calculadora"), ("quit the Notes app", "Notas"),
        ("sai do Notchon", "Notion"), ("quit Notchon", "Notion"),
    ])
    func quit(text: String, app: String) throws {
        let decision = evaluate(text)
        #expect(decision.route == .local, "\(text): \(decision.route)")
        #expect(lines(decision) == [try opening(app), "press cmd+q"], "\(text): \(decision.actions)")
    }

    @Test("an app that is not running is reported, never opened", arguments: [
        "fecha a calculadora", "sai do Safari", "quit Notes", "close Safari",
    ])
    func notRunning(text: String) {
        var apps = Apps()
        apps.running = []
        // Over a browser, "fecha" first looks for a tab of that name (`NamedClose`); the answer then is the same.
        let overABrowser = evaluate(text, apps: apps)
        #expect(overABrowser.route == .local && overABrowser.actions.isEmpty, "\(text): \(overABrowser.actions)")
        if case let .close(asked)? = overABrowser.intent {
            #expect(asked.application?.isRunning == false, "\(text)")
        }
        let decision = evaluate(text, apps: apps, front: Self.files)
        #expect(decision.route == .local && decision.actions.isEmpty, "\(text): \(decision.actions)")
        guard case .applicationNotRunning? = decision.clarification else {
            Issue.record("\(text): \(String(describing: decision.clarification))")
            return
        }
    }

    @Test("without knowing what runs, nothing is opened to be closed")
    func runningUnknown() {
        var apps = Apps()
        apps.running = nil
        #expect(evaluate("fecha o Safari", apps: apps).route == .decision)
    }

    @Test("windows and tabs are Cmd+W", arguments: [
        "fecha a janela", "fecha essa janela", "fecha esta janela por favor", "close the window", "close this window",
        "fecha essa aba", "fecha a aba", "fecha a guia", "close the tab", "close this tab",
    ])
    func windowAndTab(text: String) {
        #expect(lines(evaluate(text)) == ["press cmd+w"], "\(text): \(evaluate(text).actions)")
    }

    @Test("a thing on the screen still goes to the screen", arguments: [
        "fecha o aviso", "fecha a mensagem", "fecha o menu", "fecha isso", "fecha a caixa de diálogo",
        "close the message", "close the popup", "close this",
    ])
    func screenThings(text: String) {
        let decision = evaluate(text)
        #expect(decision.route == .decision, "\(text): \(decision.route) \(decision.actions)")
    }

    @Test("a name that is no app is left as it was; fecha never guesses one by ear")
    func unknownName() {
        #expect(evaluate("fecha o Notchon", front: nil).route == .decision)
        guard case let .close(asked)? = evaluate("fecha o Notchon").intent else {
            Issue.record("looked for on the screen by the name that was said")
            return
        }
        #expect(asked.application == nil && asked.words == ["notchon"])
        #expect(!lines(evaluate("sai da conta")).contains("press cmd+q"))
        #expect(!lines(evaluate("encerra a chamada")).contains("press cmd+q"))
    }

    @Test("two apps that answer to the name are asked about, and two named apps go to the planner")
    func ambiguous() {
        guard case .chooseApplication? = evaluate("fecha o sistema").clarification else {
            Issue.record("no question")
            return
        }
        let both = evaluate("fecha o Safari e o Notas")
        #expect(both.route == .planner && both.actions.isEmpty)
    }

    @Test("going back to an app brings it forward, and the app wins over a site of the same name", arguments: [
        ("volta para o Safari", "Safari"), ("volta pro Notas", "Notas"), ("vai para o Safari", "Safari"),
        ("vai pro Safari", "Safari"),
        ("muda para o Notas", "Notas"), ("muda pro Safari", "Safari"), ("troca para o Notas", "Notas"),
        ("volta para os ajustes", "Ajustes do Sistema"), ("volta para o YouTube", "YouTube"),
        ("volta para o Notchon", "Notion"), ("switch to Safari", "Safari"), ("go back to Notes", "Notas"),
        ("switch back to the calculator", "Calculadora"),
    ])
    func switching(text: String, app: String) throws {
        let decision = evaluate(text)
        #expect(decision.route == .local, "\(text): \(decision.route)")
        #expect(lines(decision) == [try opening(app)], "\(text): \(decision.actions)")
    }

    @Test("a system key after the app closes with it", arguments: [
        ("volta pro Safari e pausa a música", "Safari"), ("switch to Safari and pause the music", "Safari"),
        ("vai pro Safari e pausa o vídeo", "Safari"),
    ])
    func switchingAndPausing(text: String, app: String) throws {
        let decision = evaluate(text)
        #expect(decision.route == .local, "\(text): \(decision.route)")
        #expect(lines(decision) == [try opening(app)], "\(text): \(decision.actions)")
        #expect(decision.intent == .media(.pause), "\(text)")
        #expect(decision.remainder == nil, "\(text)")
    }

    @Test("more after the app goes on as after an opening", arguments: [
        ("volta para o Notas e escreve uma lista", "Notas"), ("go back to Notes and write a list", "Notas"),
        ("muda pro Safari e rola pra baixo", "Safari"), ("volta pro Safari e coloca em tela cheia", "Safari"),
    ])
    func switchingThenMore(text: String, app: String) throws {
        let decision = evaluate(text)
        #expect(decision.route == .planner, "\(text): \(decision.route)")
        #expect(lines(decision) == [try opening(app)], "\(text): \(decision.actions)")
        #expect(decision.remainder != nil, "\(text)")
    }

    @Test("bare 'volta' and the previous page stay as they were", arguments: [
        "volta", "volta para a página anterior", "go back",
    ])
    func back(text: String) {
        #expect(lines(evaluate(text)) == ["press cmd+left-bracket"], "\(text)")
    }

    @Test("the top and the bottom of a page are Cmd and an arrow", arguments: [
        ("vai para o fim da página", "press cmd+down"), ("vai para o final da página", "press cmd+down"),
        ("vai para o topo", "press cmd+up"), ("vai para o começo", "press cmd+up"),
        ("vai para o início da página", "press cmd+up"), ("volta para o topo", "press cmd+up"),
        ("desce até o fim", "press cmd+down"), ("desce até o fim da página", "press cmd+down"),
        ("desce a página até o fim", ""), ("sobe até o topo, por favor", "press cmd+up"),
        ("go to the top", "press cmd+up"), ("go to the bottom of the page", "press cmd+down"),
        ("scroll to the bottom", "press cmd+down"), ("go back to the top", "press cmd+up"),
    ])
    func pageEnds(text: String, line: String) {
        let decision = evaluate(text)
        if line.isEmpty {
            // Not one of the fixed shapes: it must not become one short scroll pretending to be the end.
            #expect(!lines(decision).contains("scroll focused 0 -400"), "\(text): \(decision.actions)")
        } else {
            #expect(decision.route == .local && lines(decision) == [line], "\(text): \(decision.actions)")
        }
    }

    @Test("a system folder opens in the file manager by its own shortcut", arguments: [
        ("abre a pasta Downloads", "press option+cmd+l"), ("abre a pasta de downloads", "press option+cmd+l"),
        ("abre a pasta Documentos", "press shift+cmd+o"), ("abre a pasta Mesa", "press shift+cmd+d"),
        ("abre a pasta da área de trabalho", "press shift+cmd+d"), ("abre a pasta Aplicativos", "press shift+cmd+a"),
        ("open the Downloads folder", "press option+cmd+l"), ("open the documents folder", "press shift+cmd+o"),
        ("open the desktop folder", "press shift+cmd+d"), ("open the applications folder", "press shift+cmd+a"),
        ("vai para a pasta Downloads", "press option+cmd+l"), ("abre a pasta Downloads no meu Mac", "press option+cmd+l"),
    ])
    func systemFolder(text: String, shortcut: String) throws {
        let decision = evaluate(text)
        let expected = [try opening("com.apple.finder"), try #require(Action(line: shortcut)).line]
        #expect(decision.route == .local, "\(text): \(decision.route)")
        #expect(lines(decision) == expected, "\(text): \(decision.actions)")
    }

    @Test("any other folder goes to the planner, never to a screen item or an app of that name", arguments: [
        "abre a pasta Imagens", "open the pictures folder", "abre a pasta Projetos", "abre a pasta Notas",
        "open the taxes folder", "abre a pasta do projeto",
    ])
    func otherFolder(text: String) {
        let decision = evaluate(text)
        #expect(decision.route == .planner, "\(text): \(decision.route)")
        #expect(decision.actions.isEmpty, "\(text): \(decision.actions)")
    }

    @Test("in the file manager the ends of a list are Home and End, which open nothing", arguments: [
        ("vai para o fim da página", "press end"), ("desce até o fim", "press end"),
        ("vai para o final", "press end"), ("go to the bottom", "press end"),
        ("vai para o topo", "press home"), ("volta para o topo", "press home"), ("go to the top", "press home"),
    ])
    func pageEndsInTheFileManager(text: String, line: String) {
        #expect(lines(evaluate(text, front: Self.files)) == [line], "\(text)")
        #expect(lines(evaluate(text, front: nil)) == [line], "\(text), app unknown")
    }

    @Test("repeating a page end in the file manager does not bring Cmd and an arrow into it")
    func repeatedPageEnd() {
        #expect(lines(evaluate("de novo", front: Self.files, last: "press cmd+down")) == ["press end"])
        #expect(lines(evaluate("de novo", last: "press cmd+down")) == ["press cmd+down"])
    }

    @Test("the file manager is never told to quit", arguments: ["fecha o Finder", "sai do Finder", "quit Finder"])
    func theFileManagerDoesNotQuit(text: String) {
        var apps = Apps()
        apps.running?.insert("com.apple.finder")
        #expect(!lines(evaluate(text, apps: apps)).contains("press cmd+q"), "\(text)")
    }
}
