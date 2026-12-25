import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesMac

/// Return in a field does what the button of that field does, so it asks when a click on that button would. The gate as the app
/// composes it: the reading, the facts about the page, and who may have spoken.
@Suite("Return beside a button that does more than send")
struct ReturnBesideAnotherButtonTests {
    typealias Node = GateScreen.Node

    /// Neither the address nor the title says that something is sold here.
    private static let page = GateScreen.App(id: "com.apple.Safari", name: "Safari", title: "Página", url: "https://site.example/item/7")
    /// The person chose not to be asked when somebody near the Mac sends or publishes.
    private static let notAsked = ConfirmationPreferences(asksBefore: ConfirmationPreferences.default.asksBefore, asksWithoutShortcut: false)

    private static let around = [
        Node("w", .window, "AXWindow", "Página", at: (0, 0, 1440, 900)), Node("p", .other, "AXWebArea", "Página", in: "w", at: (0, 80, 1440, 820)),
    ]

    /// A field in focus with a button right after it, in one group.
    private static func form(_ field: String, _ button: String) -> [Node] {
        around + [
            Node("g", .group, "AXGroup", in: "p", at: (300, 700, 1000, 180)),
            Node("t", .textField, "AXTextField", field, in: "g", at: (400, 800, 700, 40), value: "1", focused: true),
            Node("b", .button, "AXButton", button, in: "g", at: (1110, 805, 60, 30)),
        ]
    }

    /// `GateScreen` gives each node its parent. The gate reads the depth too, to know what is inside the page.
    private static func reading(_ nodes: [Node]) -> AccessibilitySnapshot {
        var screen = GateScreen.snapshot(page, nodes)
        var depths: [ElementID: Int] = [:]
        for index in screen.elements.indices {
            let depth = screen.elements[index].parent.flatMap { depths[$0] }.map { $0 + 1 } ?? 0
            screen.elements[index].depth = depth
            depths[screen.elements[index].id] = depth
        }
        return screen
    }

    private static func runs(
        _ line: String, _ nodes: [Node], said: String, by speaker: RequestSpeaker, origin: ActionOrigin = .fastPath, _ preferences: ConfirmationPreferences,
        link: String? = nil
    ) async throws -> Bool {
        let screen = reading(nodes), step = ActionStep(id: UUID(), action: try #require(Action(line: line), "\(line)"), origin: origin)
        let facts = WebPageFacts(url: page.url.flatMap { URL(string: $0) }), address = link.flatMap { URL(string: $0) }
        let extra = await SessionGateEnrichment(
            readClipboard: { nil }, readPage: { _ in facts }, readDeclaration: { _ in nil }, readAddress: { _ in address }
        ).enrichment(for: step, snapshot: screen)
        var context = StepGateContext(
            snapshot: screen, focusedApp: screen.app, screenTextInPrompt: origin == .planner, url: extra.url, sensitiveFlows: extra.sensitiveFlows,
            userRequestText: said, turnID: UUID(), speaker: speaker, isWebPage: extra.isWebPage)
        context.linkAddress = extra.linkAddress
        return await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore(preferences)).evaluate(step: step, context: context) == .allow
    }

    @Test("said out loud, with no model", arguments: [
        ("Quantidade", "Comprar"), ("Placa", "Pagar"), ("Nome", "Doar"), ("Digite EXCLUIR para confirmar", "Excluir minha conta"), ("E-mail", "Convidar"),
        ("Digite seu nome completo", "Aceitar contrato"),
    ])
    func saidOutLoud(_ field: String, _ button: String) async throws {
        for speaker in [RequestSpeaker.caller, .anyone] {
            #expect(try await !Self.runs("press return", Self.form(field, button), said: "aperta o enter", by: speaker, Self.notAsked), "\(speaker)")
        }
    }

    @Test("pressed by the model", arguments: [
        ("Quantidade", "Comprar", "envia"), ("Digite EXCLUIR para confirmar", "Excluir minha conta", "aperta enter"), ("E-mail", "Convidar", "aperta enter"),
        ("Digite seu nome completo", "Aceitar contrato", "aperta enter"),
    ])
    func pressedByTheModel(_ field: String, _ button: String, _ said: String) async throws {
        for speaker in [RequestSpeaker.caller, .anyone] {
            #expect(try await !Self.runs("press return", Self.form(field, button), said: said, by: speaker, origin: .planner, Self.notAsked), "\(speaker)")
        }
    }

    /// Passes today, and has to go on passing: this is what the choice is for.
    @Test("beside a button that only sends it runs", arguments: [("Comentário", "Comentar"), ("Diga algo…", "Enviar"), ("Nome", "Cadastrar")])
    func besideAButtonThatOnlySends(_ field: String, _ button: String) async throws {
        for speaker in [RequestSpeaker.caller, .anyone] {
            #expect(try await Self.runs("press return", Self.form(field, button), said: "aperta o enter", by: speaker, Self.notAsked), "\(speaker)")
        }
    }

    /// With the shortcut held too: the key beside "Pagar" counts as a sending, and the choice about paying never sees it.
    @Test("who asked to be asked before paying is asked about the key")
    func beforePaying() async throws {
        let choice = ConfirmationPreferences(asksBefore: [.payOrBuy])
        #expect(try await !Self.runs("press return", Self.form("Placa", "Pagar"), said: "aperta o enter", by: .person, choice))
    }

    /// The frame shows `https://chat.example/c/1`. The address of the link is that same page with other words after the "?", which may be
    /// how it sends; only next to the address of the outer page does it look like another one.
    @Test("a link in a page inside the page is not compared with the outer one")
    func aLinkInsideAFrame() async throws {
        let nodes = Self.around + [
            Node("f", .other, "AXWebArea", "Atendimento", in: "p", at: (900, 400, 500, 480)), Node("l", .link, "AXLink", "Enviar", in: "f", at: (1300, 840, 80, 30)),
        ]
        #expect(try await !Self.runs("click @l", nodes, said: "clica em enviar", by: .anyone, .default, link: "https://chat.example/c/1?send=1"))
    }
}
