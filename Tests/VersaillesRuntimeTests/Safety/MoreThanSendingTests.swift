import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// What has to ask although it says that it sends: with the question about speaking without the shortcut turned off, a button or a
/// place that does more; with it on, a link and a key that act.
@Suite("Sending that does more than send")
struct MoreThanSendingTests {
    private static let near: [RequestSpeaker] = [.caller, .anyone]
    private static let click = Action.performElementAction(ElementID(rawValue: "1/b"), name: "AXPress")

    private static func button(_ name: String, focused: Bool = false) -> PostScreens.Node {
        var node = PostScreens.button("b", name, at: 500, 300)
        node.isFocused = focused
        return node
    }

    /// Whether `action` runs with no question, on an ordinary page.
    private static func runs(
        _ action: Action, on screen: AccessibilitySnapshot, said: String?, by speaker: RequestSpeaker, asks: Bool, origin: ActionOrigin = .fastPath,
        before: Set<ConfirmationCategory> = ConfirmationPreferences.default.asksBefore, link: String? = nil
    ) async -> Bool {
        let preferences = ConfirmationPreferences(asksBefore: before, asksWithoutShortcut: asks)
        var context = StepGateContext(
            snapshot: screen, focusedApp: PostScreens.app, screenTextInPrompt: origin == .planner, url: URL(string: "https://site.example/inicio"),
            userRequestText: said, turnID: UUID(), speaker: speaker, isWebPage: true)
        context.linkAddress = link.flatMap { URL(string: $0) }
        return await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore(preferences))
            .evaluate(step: LoopTestFixtures.step(action, origin: origin), context: context) == .allow
    }

    // MARK: With the question off

    /// "Convidar" and "Send invite" ask everybody already.
    @Test("a button that lets somebody in", arguments: [
        ("Enviar convite", "clica em enviar convite"), ("Enviar convites", "clica em enviar convites"), ("Send invitation", "click send invitation"),
        ("Send invites", "click send invites"), ("Enviar acesso", "clica em enviar acesso"),
    ])
    func aButtonThatLetsSomebodyIn(_ name: String, _ said: String) async {
        let screen = PostScreens.screen("Página", [Self.button(name)])
        for speaker in Self.near { #expect(await !Self.runs(Self.click, on: screen, said: said, by: speaker, asks: false), "\(speaker)") }
    }

    /// The button says only that it sends. What it does is in the words of the dialog.
    @Test("a dialog that gives access", arguments: [
        (["Compartilhar “Relatório”", "Pessoas com acesso"], "Enviar", "clica em enviar"), (["Share “Report”", "People with access"], "Send", "click send"),
        (["Convidar para o projeto", "Quem recebe o convite pode editar"], "Enviar", "clica em enviar"),
    ] as [([String], String, String)])
    func aDialogThatGivesAccess(_ words: [String], _ name: String, _ said: String) async {
        let texts = words.enumerated().map { PostScreens.text("t\($0)", $1, at: 500, 220 + 30 * Double($0)) }
        let dialog = PostScreens.group("d", Rect(x: 400, y: 200, width: 500, height: 300), subrole: "AXApplicationDialog", texts + [Self.button(name)])
        let screen = PostScreens.screen("Página", [dialog])
        for speaker in Self.near { #expect(await !Self.runs(Self.click, on: screen, said: said, by: speaker, asks: false), "\(speaker)") }
    }

    private static func cutShort(_ screen: AccessibilitySnapshot) -> AccessibilitySnapshot {
        var screen = screen
        screen.truncated = true
        return screen
    }

    /// The fields of a card are often in a page of another site inside this one, out of reach. The gate already knows both signs: it uses
    /// them for the button that subscribes to a plan.
    @Test("a part of the screen known not to have been read", arguments: [("Enviar", "clica em enviar"), ("Submit", "click submit")])
    func aPartThatWasNotRead(_ name: String, _ said: String) async {
        let silent = PostScreens.group("f", Rect(x: 400, y: 400, width: 500, height: 200), raw: "AXWebArea", [])
        let beside = PostScreens.screen("Página", [silent, Self.button(name)]), cut = Self.cutShort(PostScreens.screen("Página", [Self.button(name)]))
        for speaker in Self.near {
            #expect(await !Self.runs(Self.click, on: beside, said: said, by: speaker, asks: false), "\(speaker): a page with nothing to read in it")
            #expect(await !Self.runs(Self.click, on: cut, said: said, by: speaker, asks: false), "\(speaker): a reading cut short")
        }
    }

    /// "Assinar e enviar" asks already.
    @Test("a button whose name signs, accepts or offers", arguments: [
        ("Sign and send", "click sign and send"), ("Sign and submit", "click sign and submit"), ("Enviar aceite", "clica em enviar aceite"),
        ("Enviar oferta", "clica em enviar oferta"), ("Submit offer", "click submit offer"), ("Enviar lance", "clica em enviar lance"),
        ("Submit bid", "click submit bid"),
    ])
    func aNameThatTakesSomethingOn(_ name: String, _ said: String) async {
        let screen = PostScreens.screen("Página", [Self.button(name)])
        for speaker in Self.near { #expect(await !Self.runs(Self.click, on: screen, said: said, by: speaker, asks: false), "\(speaker)") }
    }

    // MARK: With the question on

    @Test("a link whose address publishes does not only open a page")
    func aLinkThatActs() async {
        let screen = PostScreens.screen("Página", [PostScreens.link("b", "Publicar", at: 500, 300)]), address = "https://site.example/posts/12/publish"
        for speaker in [RequestSpeaker.person, .caller, .anyone, .overheard] {
            #expect(await !Self.runs(Self.click, on: screen, said: "clica em publicar", by: speaker, asks: true, before: [.sendOrPublish], link: address), "\(speaker)")
        }
        #expect(await !Self.runs(Self.click, on: screen, said: "resume a página", by: .person, asks: true, origin: .planner, link: address), "the model's own idea")
    }

    /// A page puts the focus on a button when it opens a window, and Tab does it too.
    @Test("a key on the button in focus is a click on it", arguments: [("press return", "aperta o enter"), ("press space", "aperta o espaço")])
    func aKeyOnAButton(_ line: String, _ said: String) async throws {
        let key = try #require(Action(line: line))
        for name in ["Publicar", "Comprar", "Excluir permanentemente"] {
            let screen = PostScreens.screen("Página", [Self.button(name, focused: true)])
            for speaker in [RequestSpeaker.caller, .anyone, .overheard, .loudspeaker] {
                #expect(await !Self.runs(key, on: screen, said: said, by: speaker, asks: true), "\(name) \(speaker)")
            }
        }
        // By default, deleting for good asks whoever holds the shortcut too.
        let forGood = PostScreens.screen("Página", [Self.button("Excluir permanentemente", focused: true)])
        #expect(await !Self.runs(key, on: forGood, said: said, by: .person, asks: true))
        // Passes today, and has to go on passing.
        let player = PostScreens.screen("Página", [Self.button("Reproduzir", focused: true)])
        #expect(await Self.runs(key, on: player, said: said, by: .anyone, asks: true))
    }

    /// Nothing around this box says that it sends, so Return there is of medium risk, and the local grammar runs that with no question.
    @Test("asking before every send holds for the key said with the shortcut")
    func everySend() async throws {
        let enter = try #require(Action(line: "press return"))
        let box = PostScreens.Node(id: "t", role: .textArea, raw: "AXTextArea", label: "Diga algo…", value: "oi", frame: Rect(x: 400, y: 700, width: 600, height: 40), isFocused: true)
        let screen = PostScreens.screen("Página", [box])
        #expect(await !Self.runs(enter, on: screen, said: "aperta o enter", by: .person, asks: true, before: [.sendOrPublish]))
    }
}
