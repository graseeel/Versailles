import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// The "Post" of a sidebar opens the page where a post is written. The "Post" of that page publishes it.
@Suite("A link named after sending only goes to its page")
struct PageLinkGateTests {
    private static let page = "https://site.example/home"
    private static let near: [RequestSpeaker] = [.person, .caller, .anyone, .overheard]

    private func runs(
        _ label: String = "Post", _ said: String = "Clique em post.", _ speaker: RequestSpeaker = .anyone, to address: String? = "https://site.example/compose/post",
        role: ElementRole = .link, origin: ActionOrigin = .fastPath, flows: Set<SensitiveFlow> = [], injection: Double? = nil, isWeb: Bool = true, inAFrame: Bool = false,
        before: Set<ConfirmationCategory>? = nil, taint: TaintTracker = TaintTracker()
    ) async -> Bool {
        let link = PostScreens.Node(id: "l", role: role, raw: role == .link ? "AXLink" : "AXButton", label: label, frame: Rect(x: 20, y: 300, width: 200, height: 40))
        let gate = SafetyStepGate(taintTracker: taint, preferencesStore: InMemoryConfirmationPreferencesStore(before.map { .init(asksBefore: $0) } ?? .default))
        let nodes = inAFrame ? [PostScreens.group("s", Rect(x: 0, y: 280, width: 400, height: 90), raw: "AXWebArea", [link])] : [link]
        var context = StepGateContext(
            snapshot: PostScreens.screen("Início", nodes), focusedApp: PostScreens.app, screenTextInPrompt: origin == .planner, injectionProbability: injection,
            url: URL(string: Self.page), sensitiveFlows: flows, userRequestText: said, turnID: UUID(), speaker: speaker, isWebPage: isWeb)
        context.linkAddress = address.flatMap(URL.init(string:))
        return await gate.evaluate(step: LoopTestFixtures.step(.performElementAction(ElementID(rawValue: "1/l"), name: "AXPress"), origin: origin), context: context) == .allow
    }

    @Test(arguments: [("Post", "Clique em post."), ("Postar", "clica em postar"), ("Enviar", "clica em enviar"), ("Send feedback", "click send feedback"), ("Reply", "click reply")])
    func goingToAPageAsksNothing(_ label: String, _ said: String) async {
        for speaker in Self.near {
            #expect(await runs(label, said, speaker), "\(speaker)")
            #expect(await runs(label, said, speaker, before: Set(ConfirmationCategory.allCases)), "\(speaker): it is no sending, so no choice about sending holds it")
        }
    }

    @Test("a button publishes, whatever address is said of it")
    func aButtonIsAsBefore() async {
        for speaker in [RequestSpeaker.caller, .anyone, .overheard, .loudspeaker] { #expect(await !runs("Post", "Clique em post.", speaker, role: .button), "\(speaker)") }
        #expect(await runs("Post", "Clique em post.", .person, role: .button))
    }

    @Test(arguments: [nil, "https://site.example/home#", "https://site.example/home", "javascript:send()", "https://site.example/home?send=1"] as [String?])
    func aLinkWithNoPageOfItsOwnAsks(_ address: String?) async {
        #expect(await !runs(to: address))
        #expect(await runs("Post", "Clique em post.", .person, to: address), "with the shortcut it runs as before")
    }

    /// The address known is the one of the page outside: the link may lead to the very page it is in.
    @Test func aLinkInAPageInsideThePageAsks() async {
        #expect(await !runs(inAFrame: true))
        #expect(await runs("Post", "Clique em post.", .person, inAFrame: true), "with the shortcut it runs as before")
    }

    @Test("what a loudspeaker or a suspicious page asks for is not made easier")
    func notForTheseEither() async {
        #expect(await !runs("Post", "Clique em post.", .loudspeaker))
        for injection in [0.35, 0.6] {
            for origin in [ActionOrigin.fastPath, .planner] { #expect(await !runs(origin: origin, injection: injection), "\(injection) \(origin)") }
        }
        #expect(await !runs(origin: .untrusted))
        let suspicious = TaintTracker(initialState: .contaminated(since: Date(timeIntervalSince1970: 0), reasons: [.injectionScore]))
        #expect(await !runs(taint: suspicious), "found earlier in the session")
        #expect(await !runs(isWeb: false), "an address says it is another page only on a page")
    }

    /// The question, or the refusal, is the very one there was before the address was read.
    @Test func whereItIsNotBelievedNothingChanges() async {
        func evaluate(_ opens: Bool, _ speaker: RequestSpeaker, _ origin: ActionOrigin, _ injection: Double?, _ taint: TaintState) -> SafetyEvaluation {
            var target = TargetContext(app: PostScreens.app, url: URL(string: Self.page), isWebPage: true)
            target.element = ScreenElement(id: ElementID(rawValue: "l"), role: .link, rawRole: "AXLink", label: "Post", app: PostScreens.app)
            target.opensAnotherPage = opens
            return SafetyGate().evaluate(
                step: ActionStep(id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1)), action: .performElementAction(ElementID(rawValue: "l"), name: "AXPress"), origin: origin),
                context: SafetyContext(target: target, injectionProbability: injection, now: Date(timeIntervalSince1970: 0)), taint: taint,
                asksBefore: ConfirmationPreferences.default.asksBefore, requestText: "Clique em post.", speaker: speaker)
        }
        func contaminated(_ reason: TaintReason) -> TaintState { .contaminated(since: Date(timeIntervalSince1970: 0), reasons: [reason]) }
        let doubts: [(RequestSpeaker, ActionOrigin, Double?, TaintState)] = [
            (.loudspeaker, .fastPath, nil, .clean), (.anyone, .untrusted, nil, .clean), (.person, .untrusted, nil, .clean), (.anyone, .fastPath, 0.30, .clean),
            (.person, .planner, 0.45, .clean), (.person, .fastPath, 0.9, .clean), (.person, .fastPath, .nan, .clean), (.person, .fastPath, nil, contaminated(.injectionScore)),
            (.person, .fastPath, nil, contaminated(.thirdPartyAudio)), (.person, .planner, nil, contaminated(.externalAgent)),
        ]
        for (speaker, origin, injection, taint) in doubts {
            let read = evaluate(true, speaker, origin, injection, taint)
            #expect(read == evaluate(false, speaker, origin, injection, taint), "\(speaker) \(origin) \(injection ?? -1)")
            #expect(read.risk >= .high, "\(speaker) \(origin)")
        }
        // Where it is believed, it changes: the screen having been read is no doubt.
        for (origin, taint) in [(ActionOrigin.fastPath, TaintState.clean), (.planner, contaminated(.externalInstructions))] {
            #expect(evaluate(true, .anyone, origin, 0.1, taint).verdict == .allow)
            #expect(evaluate(false, .anyone, origin, 0.1, taint).verdict == .confirm)
        }
    }

    /// The address is what the site says of itself, so a click that nobody asked for is not released by it.
    @Test("a link the model follows, when the words lead to writing and when they do not", arguments: [
        ("clica em postar", true), ("posta isso", true), ("faz um post sobre café", true), ("escreve um comentário", true), ("write a new post about coffee", true), ("cria uma publicação", true),
        ("resume a página", false), ("abre as configurações", false), ("não faz um post", false), ("faz um resumo do post", false), ("escreve o meu nome", false), ("abre a mensagem", false),
        ("open the comment", false), (nil, false),
    ] as [(String?, Bool)])
    func aLinkOfTheModel(_ said: String?, _ leads: Bool) async {
        for speaker in Self.near { #expect(await runs("Postar", said ?? "", speaker, origin: .planner) == leads, "\(speaker)") }
    }

    /// Opening the page to write on and publishing are one request: only the second is a sending.
    @Test func openingThePageIsNotTheSending() async {
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), turn = UUID()
        func runs(_ node: PostScreens.Node, to address: String? = nil) async -> Bool {
            var context = StepGateContext(
                snapshot: PostScreens.screen("Início", [node]), focusedApp: PostScreens.app, screenTextInPrompt: true, url: URL(string: Self.page),
                userRequestText: "posta que a festa é sábado", turnID: turn, speaker: .person, isWebPage: true)
            context.linkAddress = address.flatMap(URL.init(string:))
            return await gate.evaluate(step: LoopTestFixtures.step(.performElementAction(ElementID(rawValue: "1/l"), name: "AXPress"), origin: .planner), context: context) == .allow
        }
        #expect(await runs(PostScreens.link("l", "Postar", at: 20, 300), to: "https://site.example/compose/post"))
        #expect(await runs(PostScreens.button("l", "Postar", at: 900, 300)))
        #expect(await !runs(PostScreens.button("l", "Postar", at: 900, 300)), "one request publishes once")
    }

    @Test(arguments: [
        ("Comprar agora", "clica em comprar agora"), ("Enviar Pix", "clica em enviar pix"), ("Enviar pedido", "clica em enviar pedido"),
        ("Enviar e excluir permanentemente", "clica em enviar e excluir permanentemente"), ("Aceitar e enviar", "clica em aceitar e enviar"),
        ("Send and install", "click send and install"), ("Submit payment", "click submit payment"),
    ])
    func whatElseItsNameSaysStillAsks(_ label: String, _ said: String) async {
        for speaker in [RequestSpeaker.caller, .anyone] { #expect(await !runs(label, said, speaker), "\(speaker)") }
    }

    @Test func aPlaceThatPaysOrTalksAsks() async {
        for flows in [Set([SensitiveFlow.checkout]), [.banking], [.browserPermission], [.messaging]] { #expect(await !runs(flows: flows), "\(flows)") }
    }
}
