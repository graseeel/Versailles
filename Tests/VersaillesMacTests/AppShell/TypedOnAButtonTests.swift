import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesMac

/// A text sent to what is no text field is preceded by a click there: what is read for the gate is what that click needs, and the
/// answer is the one of the click. Most places ask nothing, and go on asking nothing.
@Suite("A text sent to a button, from the reading to the gate")
struct TypedOnAButtonTests {
    private typealias Node = GateScreen.Node
    private static let everybody: [RequestSpeaker] = [.person, .caller, .anyone, .overheard, .loudspeaker]

    /// The step composed as the app does it: at a point, the element there is found first.
    private static func decide(
        _ line: String, _ app: GateScreen.App, _ nodes: [Node], said: String = "escreve oi", by speaker: RequestSpeaker = .anyone, clipboard: String? = "texto comum"
    ) async throws -> String {
        let snapshot = GateScreen.snapshot(app, nodes), action = try #require(Action(line: line), "\(line)")
        var hit: ScreenElement?
        switch action {
        case let .click(.point(point), _, _), let .typeText(_, .point(point)?): hit = snapshot.elements.last { $0.frame?.contains(point) == true }
        default: break
        }
        let step = ActionStep(id: UUID(), action: action, origin: .planner), page = WebPageFacts(url: app.url.flatMap(URL.init(string:)))
        let extra = await SessionGateEnrichment(
            readClipboard: { clipboard }, readPage: { _ in page }, readDeclaration: { _ in ApplicationDeclaration(category: app.category, editsDocuments: app.edits) }
        ).enrichment(for: step, snapshot: snapshot)
        var context = StepGateContext(
            snapshot: snapshot, focusedApp: snapshot.app, screenTextInPrompt: true, clipboard: extra.clipboard, resolvedElement: hit, url: extra.url,
            sensitiveFlows: extra.sensitiveFlows, userRequestText: said, turnID: UUID(), speaker: speaker, isWebPage: extra.isWebPage)
        context.again = extra.again
        switch await GateScreen.gate().evaluate(step: step, context: context) {
        case .allow: return "allow"
        case let .confirm(request, _, _, _): return "ASK[\(request.summary)]"
        case .block: return "BLOCK"
        }
    }

    private static let window = Node("w", .window, "AXWindow", "Janela", at: (0, 0, 900, 700))
    private static func inWindow(_ nodes: [Node]) -> [Node] { [window] + nodes }
    private static let sheet = Node("s", .group, "AXSheet", in: "w", at: (100, 100, 400, 300))

    private static let native = GateScreen.App(id: "com.example.mural", name: "Mural", title: "Mural"), page = GateScreen.App(id: "com.google.Chrome", name: "Chrome", title: "Página", url: "https://site.example/inicio")

    /// Each with the element that takes the text, called "x".
    private static let places: [(String, GateScreen.App, [Node])] = [
        ("a notice to close", native, inWindow([sheet, Node("t", .staticText, "AXStaticText", "Arquivo salvo", in: "s", at: (120, 120, 200, 20)), Node("x", .button, "AXButton", "Fechar", in: "s", at: (120, 200, 80, 30))])),
        ("a window to close", native, inWindow([Node("x", .button, "AXButton", "Fechar", in: "w", at: (120, 200, 80, 30))])),
        ("a paste", native, inWindow([Node("m", .menu, "AXMenu", in: "w", at: (100, 100, 200, 200)), Node("x", .menuItem, "AXMenuItem", "Colar", in: "m", at: (100, 120, 200, 20))])),
        ("an icon beside a message", GateScreen.App(id: "net.whatsapp.WhatsApp", name: "WhatsApp", title: "Ana"), inWindow([
            Node("f", .textArea, "AXTextArea", "Mensagem", in: "w", at: (100, 600, 500, 40)), Node("x", .button, "AXButton", in: "w", at: (610, 600, 40, 40)),
        ])),
        ("a link that publishes", page, inWindow([Node("p", .other, "AXWebArea", "Página", in: "w", at: (0, 80, 900, 620)), Node("x", .link, "AXLink", "Publicar", in: "p", at: (100, 200, 100, 20))])),
        ("a button that buys", page, inWindow([Node("p", .other, "AXWebArea", "Página", in: "w", at: (0, 80, 900, 620)), Node("x", .button, "AXButton", "Comprar", in: "p", at: (100, 200, 100, 30))])),
        ("a row", GateScreen.App(id: "com.apple.Notes", name: "Notas", title: "Notas"), inWindow([Node("x", .row, "AXRow", "Lista do mercado", in: "w", at: (0, 100, 200, 40))])),
    ]

    @Test("the answer is the click's, whoever speaks", arguments: places.indices)
    func asTheClick(_ index: Int) async throws {
        let (name, app, nodes) = Self.places[index], frame = try #require(nodes.first { $0.id == "x" }?.frame)
        let point = "\(Int(frame.center.x)),\(Int(frame.center.y))"
        for place in ["@x", point] {
            for speaker in Self.everybody {
                for said in ["escreve oi", "clica em comprar", "fecha isso", "cola aqui"] {
                    for clipboard in ["texto comum", nil] as [String?] {
                        let typed = try await Self.decide(#"type "oi" \#(place)"#, app, nodes, said: said, by: speaker, clipboard: clipboard)
                        #expect(try await typed == Self.decide("click \(place)", app, nodes, said: said, by: speaker, clipboard: clipboard), "\(name) \(place) \(speaker) \(said)")
                    }
                }
            }
        }
    }

    /// The application draws its own screen: only the window, or a group with no name, is there to be found.
    @Test("writing in a game, a drawing or a document that the application draws asks nothing new", arguments: [
        GateScreen.App(id: "com.example.game", name: "Jogo", title: "Jogo"), GateScreen.App(id: "com.example.draw", name: "Desenho", title: "Planta", edits: true),
        GateScreen.App(id: "com.google.Chrome", name: "Chrome", title: "Documento", url: "https://site.example/doc"),
    ])
    func whereNothingIsNamed(_ app: GateScreen.App) async throws {
        for nodes in [Self.inWindow([]), Self.inWindow([Node("x", .group, "AXGroup", in: "w", at: (0, 80, 900, 620))]), Self.inWindow([Node("x", .image, "AXImage", in: "w", at: (0, 80, 900, 620))])] {
            for speaker in [RequestSpeaker.person, .caller, .anyone, .overheard] {
                #expect(try await Self.decide(#"type "oi" 400,400"#, app, nodes, by: speaker) == "allow", "\(app.name) \(nodes.last?.raw ?? "") \(speaker)")
            }
            // Over the sound of the Mac, what the click would ask.
            #expect(try await Self.decide(#"type "oi" 400,400"#, app, nodes, by: .loudspeaker) == Self.decide("click 400,400", app, nodes, by: .loudspeaker), "\(app.name)")
        }
    }

    @Test("a text field takes the text as ever", arguments: [ElementRole.textField, .textArea, .comboBox])
    func aTextField(_ role: ElementRole) async throws {
        for (app, name) in [(Self.native, "Comentar"), (Self.page, "Pesquisar"), (Self.page, "Nome"), (GateScreen.App(id: "net.whatsapp.WhatsApp", name: "WhatsApp", title: "Ana"), "Mensagem")] {
            let nodes = Self.inWindow([Node("x", role, role == .textArea ? "AXTextArea" : "AXTextField", name, in: "w", at: (100, 600, 500, 40), value: "")])
            for place in ["@x", "300,620"] {
                for speaker in Self.everybody { #expect(try await Self.decide(#"type "oi, tudo bem" \#(place)"#, app, nodes, by: speaker) == "allow", "\(name) \(place) \(speaker)") }
            }
        }
    }
}
