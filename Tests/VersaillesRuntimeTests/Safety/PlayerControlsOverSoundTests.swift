import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// The whole way of a player's command said with music on: the local grammar finds the control by its name, and the gate
/// reads the same name. Every name the grammar knows, as players write it, with the key at its end.
@Suite("Over sound, a player's control that is found by its name is pressed")
struct PlayerControlsOverSoundTests {
    struct Control: Sendable, CustomTestStringConvertible {
        var name: String
        var intent: ScreenIntent
        var role = ElementRole.button
        var testDescription: String { name }
    }

    private static let app = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 41)
    static let hints = [
        "", " (f)", " (SHIFT+n)", " (espaço)", " (Esc)", " (→)", " (F11)", " atalho do teclado f", " atalho do teclado SHIFT+n", " keyboard shortcut f",
        " keyboard shortcut Space", " ⌃⌘F", " (⌘→)",
    ]

    private static func each(_ names: some Collection<String>, _ intent: ScreenIntent, _ role: ElementRole = .button) -> [Control] {
        names.sorted().map { Control(name: $0, intent: intent, role: role) }
    }

    private typealias Names = ScreenControlVocabulary
    static let buttons = each(Names.enterFullScreen, .fullScreen(enter: true)) + each(Names.exitFullScreen, .fullScreen(enter: false))
        + each(Names.pause, .media(.pause)) + each(Names.play, .media(.play)) + each(Names.back, .leaveMedia)
        + each(Names.next.union(Names.nextMedia), .media(.next)) + each(Names.previous.union(Names.previousMedia), .media(.previous))
    static let links = each(Names.next.union(Names.nextMedia), .media(.next), .link) + each(Names.previous.union(Names.previousMedia), .media(.previous), .link)

    private static func screen(_ control: Control, hint: String) -> AccessibilitySnapshot {
        let page = ScreenElement(id: ElementID(rawValue: "p"), role: .group, rawRole: "AXWebArea", frame: Rect(x: 0, y: 0, width: 900, height: 700), app: app)
        let element = ScreenElement(
            id: ElementID(rawValue: "c"), role: control.role, rawRole: control.role == .link ? "AXLink" : "AXButton",
            title: control.name.prefix(1).uppercased() + control.name.dropFirst() + hint, frame: Rect(x: 20, y: 600, width: 36, height: 20),
            isEnabled: true, actions: ["AXPress"], parent: page.id, depth: 1, app: app)
        return AccessibilitySnapshot(app: app, windowTitle: "Vídeo", elements: [page, element], capturedAt: Date(timeIntervalSince1970: 1_000))
    }

    private static func runs(_ action: Action, on screen: AccessibilitySnapshot, askedBy speaker: RequestSpeaker) async -> Bool {
        await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(
            step: LoopTestFixtures.step(action, origin: .fastPath),
            context: StepGateContext(snapshot: screen, focusedApp: app, url: URL(string: "https://site.example/"), userRequestText: "coloque em tela cheia",
                                     turnID: UUID(), speaker: speaker, isWebPage: true)) == .allow
    }

    @Test(arguments: buttons + links, hints)
    func isPressedWithoutAQuestion(control: Control, hint: String) async throws {
        let screen = Self.screen(control, hint: hint)
        guard case let .actions(actions) = ScreenIntentResolver().resolve(control.intent, on: screen, audioPlaying: false) else {
            Issue.record("\(control.name)\(hint) was not found")
            return
        }
        let pressed = actions.contains { action in
            switch action {
            case .performElementAction(ElementID(rawValue: "c"), _): true
            default: false
            }
        }
        #expect(pressed, "\(control.name)\(hint) was not found")
        for action in actions {
            #expect(await Self.runs(action, on: screen, askedBy: .loudspeaker), "\(control.name)\(hint)")
        }
    }

    /// In a meeting it opens the microphone.
    @Test(arguments: each(Names.unmute, .mute), hints)
    func turningTheSoundOnStillAsks(control: Control, hint: String) async {
        let screen = Self.screen(control, hint: hint), press = Action.performElementAction(ElementID(rawValue: "c"), name: "AXPress")
        #expect(await !Self.runs(press, on: screen, askedBy: .loudspeaker))
        #expect(await Self.runs(press, on: screen, askedBy: .person))
    }

    /// The button is found by a name that says more than a key: what it says is for the person to read.
    @Test(arguments: ["Reproduzir (pago)", "Play (buy)", "Próximo (e enviar)", "Pausar (assinar)", "Tela cheia (comprar)", "Voltar ($)"])
    func whatSaysMoreThanAKeyStillAsks(name: String) async {
        let screen = Self.screen(Control(name: name, intent: .media(.play)), hint: "")
        #expect(await !Self.runs(.performElementAction(ElementID(rawValue: "c"), name: "AXPress"), on: screen, askedBy: .loudspeaker))
    }

    // MARK: - The request, from the words to the gate

    /// The page of a video as it was read when the three questions came up, with the names the player gave.
    private static func video(button: String = "Tela inteira (f)", bar: String? = "Botão deslizante de busca", pause: String = "Pausar (k)") -> AccessibilitySnapshot {
        func element(_ id: String, _ role: ElementRole, _ raw: String, _ name: String?, _ frame: Rect, value: String? = nil) -> ScreenElement {
            var element = ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: raw, title: name, frame: frame, isEnabled: true,
                                        actions: ["AXPress"], parent: id == "p" ? nil : ElementID(rawValue: "p"), depth: id == "p" ? 0 : 1, app: app)
            element.valueDescription = value
            return element
        }
        return AccessibilitySnapshot(app: app, windowTitle: "Vídeo", elements: [
            element("p", .group, "AXWebArea", nil, Rect(x: 0, y: 0, width: 1200, height: 800)),
            element("bar", .slider, "AXSlider", bar, Rect(x: 20, y: 580, width: 900, height: 5), value: "1 minuto e 12 segundos de 4 minutos e 3 segundos"),
            element("k", .button, "AXButton", pause, Rect(x: 20, y: 600, width: 36, height: 36)),
            element("c", .button, "AXButton", "Legendas/legendas ocultas (c)", Rect(x: 800, y: 600, width: 36, height: 36)),
            element("f", .button, "AXButton", button, Rect(x: 880, y: 600, width: 36, height: 36)),
        ], capturedAt: Date(timeIntervalSince1970: 1_000))
    }

    /// The steps the local grammar makes of the words.
    private static func steps(for words: String, on screen: AccessibilitySnapshot) async throws -> [ActionStep] {
        let now = Date()
        let route = try await TurnRouterEngine().route(
            transcript: Transcript(id: UUID(), text: words, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: FastPathEngine.typedProviderID),
            context: RoutingContext(snapshot: screen, sessionOpen: true))
        guard case let .local(steps, _) = route else {
            Issue.record("\(words): expected steps, got \(route)")
            return []
        }
        return steps
    }

    /// `hit`: what is at the point it clicks now, if not what was read there.
    private static func runs(_ step: ActionStep, on screen: AccessibilitySnapshot, hit: ScreenElement? = nil, askedBy speaker: RequestSpeaker, words: String) async -> Bool {
        var resolved = hit
        if hit == nil, case let .click(.point(point), _, _) = step.action { resolved = screen.elements.last { $0.frame?.contains(point) == true } }
        return await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(
            step: step, context: StepGateContext(snapshot: screen, focusedApp: app, resolvedElement: resolved, url: URL(string: "https://site.example/"),
                                                 userRequestText: words, turnID: UUID(), speaker: speaker, isWebPage: true)) == .allow
    }

    static let requests = [
        "Coloca em tela cheia", "Coloque em tela cheia", "Avança 10 segundos", "Volta 10 segundos", "Pula pro meio da música", "Pula pra metade",
        "Vai para 1:30", "Pausa o vídeo", "Coloca legenda", "Turn on captions", "Tira a legenda", "Subtitles off",
    ]

    @Test(arguments: requests, [RequestSpeaker.person, .caller, .anyone, .loudspeaker])
    func aRequestAboutTheMediaRuns(words: String, speaker: RequestSpeaker) async throws {
        let screen = Self.video(), steps = try await Self.steps(for: words, on: screen)
        #expect(!steps.isEmpty)
        for step in steps { #expect(await Self.runs(step, on: screen, askedBy: speaker, words: words), "\(step.action)") }
    }

    @Test("whatever the bar is called, also with no name", arguments: ["Linha do tempo do clipe", "Seek slider", nil] as [String?])
    func theBarIsNotJudgedByItsName(bar: String?) async throws {
        let screen = Self.video(bar: bar)
        for step in try await Self.steps(for: "Pula pra metade", on: screen) {
            #expect(await Self.runs(step, on: screen, askedBy: .loudspeaker, words: "Pula pra metade"))
        }
    }

    @Test("the same click from the model asks as before, and so does one whose bar is now under something else")
    func onlyTheLocalGrammarAndOnlyTheBar() async throws {
        let screen = Self.video(), words = "Pula pra metade"
        let step = try #require(try await Self.steps(for: words, on: screen).first)
        #expect(step.movesThePlayer)
        var fromTheModel = step
        fromTheModel.origin = .planner
        #expect(await !Self.runs(fromTheModel, on: screen, askedBy: .loudspeaker, words: words))
        let decoded = try JSONDecoder().decode(ActionStep.self, from: JSONEncoder().encode(step))
        #expect(!decoded.movesThePlayer, "nothing written can grant it")
        var cover = try #require(screen.elements.last)
        cover.title = "Assinar"
        #expect(await !Self.runs(step, on: screen, hit: cover, askedBy: .loudspeaker, words: words))
    }

    @Test(arguments: ["Tela inteira (assinar)", "Tela cheia (comprar)"])
    func aButtonThatSaysMoreThanAKeyStillAsks(button: String) async throws {
        let screen = Self.video(button: button), words = "Coloca em tela cheia"
        for step in try await Self.steps(for: words, on: screen) {
            #expect(!step.movesThePlayer)
            #expect(await !Self.runs(step, on: screen, askedBy: .loudspeaker, words: words))
        }
    }
}
