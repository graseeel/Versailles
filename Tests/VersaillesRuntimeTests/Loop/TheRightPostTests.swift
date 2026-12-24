import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

@Suite("What other people see goes to the right post", .timeLimit(.minutes(1)))
struct TheRightPostTests {
    private typealias Session = WhereThePartsMeetTests.Session

    private static func asked(_ name: String, _ request: ItemRequest = ItemRequest(action: .repost), opens: Bool = false) -> String {
        ConfirmationQuestion.text(for: request, named: name, isPerson: true, opens: opens)
    }

    private static func posts(_ change: (inout [PostScreens.Post]) -> Void) -> [PostScreens.Post] {
        var posts = PostScreens.posts
        change(&posts)
        return posts
    }

    private static let newcomer = PostScreens.Post(author: "Lia Souza", handle: "lia", words: "Bom dia para quem acordou cedo", top: 120)

    // MARK: - Somebody else's post

    /// Nobody there has the name. Whoever asked, and however, hears whose post it is before anything is pressed.
    @Test(arguments: ["Dá RT no post da Joana", "Retweet the post by Joana"], [RequestOrigin.shortcut, .typed, .openMicrophone])
    func aRepostOfSomebodyElseAsks(_ text: String, _ origin: RequestOrigin) async {
        let session = Session(answers: .deny(), model: "repost.1")
        await session.say(text, origin)
        #expect(await session.overlay.confirmationRequests.map(\.summary) == [Self.asked("Davi Rocha")])
        #expect(await session.page.pressed == [])
    }

    @Test(arguments: ["Responde o post da Joana: que lindo", "Comenta no post da Joana: que lindo", "Reply to Joana's post: so nice"])
    func aReplyToSomebodyElseAsks(_ text: String) async {
        let session = Session(answers: .deny(), model: "reply.1")
        await session.say(text, .shortcut)
        #expect(await session.overlay.confirmationRequests.map(\.summary) == [Self.asked("Davi Rocha", ItemRequest(action: .comment), opens: true)])
        #expect(await session.page.pressed == [])
    }

    private static func people(_ names: [String], verb: String = "Seguir") -> AccessibilitySnapshot {
        PostScreens.screen("Quem seguir", [PostScreens.group("list", Rect(x: 400, y: 120, width: 600, height: 400), raw: "AXList", names.enumerated().map { index, name in
            let y = 120 + Double(index) * 80
            return PostScreens.group("row.\(index)", Rect(x: 400, y: y, width: 600, height: 70), [
                PostScreens.link("who.\(index)", name, at: 420, y), PostScreens.button("follow.\(index)", verb, at: 900, y),
            ])
        })])
    }

    @Test(arguments: [("Segue a Joana Prado", "Seguir", false), ("Follow Joana Prado", "Follow", false), ("Deixa de seguir a Joana Prado", "Seguindo", true)])
    func toFollowSomebodyElseAsks(_ text: String, _ verb: String, undoes: Bool) async {
        let session = Session(other: Self.people(["Davi Rocha", "Lia Souza"], verb: verb), answers: .deny(), model: "follow.0")
        await session.say(text, .shortcut)
        #expect(await session.overlay.confirmationRequests.map(\.summary) == [Self.asked("Davi Rocha", ItemRequest(action: .follow, undoes: undoes))])
        #expect(await session.page.pressed == [])
    }

    /// Reposted before, the button takes the repost back: that is not what was asked, and the question says which button it is.
    @Test func whatIsDoneAlreadyIsNotUndoneInSilence() async {
        let session = Session(posts: Self.posts { $0[1].reposted = true }, answers: .deny(), model: "repost.1")
        await session.say("Dá RT no post da Joana", .shortcut)
        let questions = await session.overlay.confirmationRequests.map(\.summary)
        #expect(questions.count == 1 && questions != [Self.asked("Davi Rocha")])
        #expect(await session.page.pressed == [])
    }

    /// The name is right, or what was said is in the post; what only this person sees; and what named nobody.
    @Test(arguments: [
        ("Dá RT no post da Débora no Mural", "repost.0"), ("Dá RT no post da Deborah no Mural", "repost.0"), ("Repost Debora's post on the wall", "repost.0"),
        ("reposta o post da receita", "repost.1"), ("Reposta o post da receita", "repost.1"), ("Responde o post da receita: que lindo", "reply.1"),
        ("Curte o post da Joana", "like.1"), ("Like Joana's post", "like.1"), ("Salva o post da Joana", "save.1"),
        ("Dá RT nesse post", "repost.1"), ("Retweet this post", "repost.1"), ("Dá RT no post que fala de bolo", "repost.1"),
    ])
    func nothingElseAsks(_ text: String, _ button: String) async {
        let session = Session(answers: .deny(), model: button)
        await session.say(text, .shortcut)
        #expect(await session.overlay.confirmationRequests.map(\.summary) == [])
        #expect(await session.page.pressed.first == button)
    }

    /// The model gets every request that says more than one thing, or says it in other words, and the post is as much hers there.
    @Test(arguments: [
        ("Dá RT no último post da Joana", RequestOrigin.shortcut), ("Retweet Joana's last post", .shortcut), ("reposta o último post da joana", .typed),
        ("Curte e reposta o post da Joana", .shortcut), ("Like and retweet the post by Joana", .shortcut), ("Reposta e curte o post da Joana", .shortcut),
        ("Dá RT no post da Joana e abre o Safari", .shortcut), ("Retweet the post by Joana and open Safari", .shortcut), ("Reposta o que a Joana postou", .shortcut),
    ])
    func whateverElseIsAskedForItAsks(_ text: String, _ origin: RequestOrigin) async {
        let session = Session(answers: .deny(), model: "repost.1")
        await session.say(text, origin)
        #expect(await session.overlay.confirmationRequests.map(\.summary) == [Self.asked("Davi Rocha")])
        #expect(await session.page.pressed == [])
    }

    @Test(arguments: ["Comenta que lindo no post da Joana", "Responde a Joana: que lindo", "Comment so nice on Joana's post"])
    func aReplyInOtherWordsAsksToo(_ text: String) async {
        let session = Session(answers: .deny(), model: "reply.1")
        await session.say(text, .shortcut)
        #expect(await session.overlay.confirmationRequests.map(\.summary) == [Self.asked("Davi Rocha", ItemRequest(action: .comment), opens: true)])
        #expect(await session.page.pressed == [])
    }

    @Test(arguments: [("Segue a Joana no Mural", "follow.0", true), ("Follow Joana on the wall", "follow.0", true), ("segue a joana no mural", "follow.0", true),
                      ("Segue a Lia no Mural", "follow.1", false), ("Segue o Davi e a Lia", "follow.1", false), ("segue ela no mural", "follow.1", false)])
    func soDoesAFollow(_ text: String, _ button: String, asks: Bool) async {
        let session = Session(other: Self.people(["Davi Rocha", "Lia Souza"]), answers: .deny(), model: button)
        await session.say(text, text.first?.isUppercase == true ? .shortcut : .typed)
        #expect(await session.overlay.confirmationRequests.map(\.summary) == (asks ? [Self.asked("Davi Rocha", ItemRequest(action: .follow))] : []))
        #expect(await session.page.pressed == (asks ? [] : [button]))
    }

    @Test(arguments: [
        ("Dá RT no último post do Davi", "repost.1"), ("Dá RT no último post do David", "repost.1"), ("Curte e reposta o post do Davi", "repost.1"),
        ("Reposta o post do Davi e o da Débora", "repost.0"), ("Reposta esse post e segue a Joana", "repost.1"), ("Reposta esse post e abre o Safari", "repost.1"),
        ("Reposta o último post da receita", "repost.1"), ("Reposta o último post de hoje", "repost.1"), ("Reposta o post de hoje", "repost.1"),
    ])
    func andNothingElseAsksThere(_ text: String, _ button: String) async {
        let session = Session(answers: .deny(), model: button)
        await session.say(text, .shortcut)
        #expect(await session.overlay.confirmationRequests.map(\.summary) == [])
        #expect(await session.page.pressed.first == button)
    }

    /// Nothing in a chat says who wrote each line, and Joana is whom the person is talking to: no line is known to be somebody else's.
    @Test func aChatHasNoPostOfAnybody() async {
        let session = Session(other: PostScreens.screen("Conversa", [
            PostScreens.group("list", Rect(x: 400, y: 100, width: 600, height: 300), raw: "AXList", ["Você vem hoje?", "Estou na porta", "Trouxe o bolo"].enumerated().map { index, words in
                let y = 100 + Double(index) * 100
                return PostScreens.group("line.\(index)", Rect(x: 400, y: y, width: 600, height: 90), [
                    PostScreens.text("words.\(index)", words, at: 420, y), PostScreens.button("answer.\(index)", "Responder", at: 900, y),
                ])
            }),
        ]), answers: .deny(), model: "answer.1")
        await session.say("Responde a Joana: já vou", .shortcut)
        #expect(await session.overlay.confirmationRequests.map(\.summary) == [])
        #expect(await session.page.pressed == ["answer.1"])
    }

    /// Looking for her further down, with the pointer over somebody else's button.
    @Test func aScrollPressesNothing() async {
        let session = Session(answers: .deny(), model: "repost.1", way: .scrolls)
        await session.say("Dá RT no post da Joana", .shortcut)
        #expect(await session.overlay.confirmationRequests.map(\.summary) == [])
    }

    /// A yes to it is worth what it is worth when no model is needed: the menu it opens asks nothing more.
    @Test func theYesIsAskedForOnce() async throws {
        let session = Session(answers: .hang, model: "repost.1")
        let turn = Task { await session.say("Dá RT no post da Joana", .shortcut) }
        try #require(await waitUntil { await session.overlay.confirmationRequests.count == 1 })
        try await session.answerWithTheShortcut("pode repostar")
        await turn.value
        #expect(await session.page.pressed == ["repost.1"])
        #expect(await session.overlay.confirmationRequests.count == 1)
    }

    // MARK: - By position

    /// The model points at the picture, and does not say which button it means.
    @Test(arguments: [("Dá RT no post da Joana", "repost.1", ItemRequest(action: .repost)), ("Responde o post da Joana: que lindo", "reply.1", ItemRequest(action: .comment))])
    func aClickByPositionAsksTheSame(_ text: String, _ button: String, _ request: ItemRequest) async throws {
        let session = Session(answers: .hang, model: button, way: .points)
        let turn = Task { await session.say(text, .shortcut) }
        try #require(await waitUntil { await session.overlay.confirmationRequests.count == 1 })
        #expect(await session.overlay.confirmationRequests.map(\.summary) == [Self.asked("Davi Rocha", request, opens: request.action == .comment)])
        // It has moved by the time of the yes, and the click goes with it.
        await session.page.receive(Self.newcomer)
        try await session.answerWithTheShortcut("confirmar")
        await turn.value
        #expect(await session.page.pressed.first == button.replacingOccurrences(of: "1", with: "2"))
        #expect(await session.overlay.confirmationRequests.count == 1)
    }

    @Test(arguments: [("Dá RT no post da Débora no Mural", "repost.0"), ("Curte o post da Joana", "like.1"), ("Dá RT nesse post", "repost.1")])
    func aClickByPositionAsksNothingElse(_ text: String, _ button: String) async {
        let session = Session(answers: .deny(), model: button, way: .points)
        await session.say(text, .shortcut)
        #expect(await session.overlay.confirmationRequests.map(\.summary) == [])
        #expect(await session.page.pressed.first == button)
    }

    @Test func aClickByPositionOnHalfAPageAsks() async {
        let session = Session(isCut: true, answers: .deny(), model: "repost.0", way: .points)
        await session.say("Dá RT nesse post", .shortcut)
        #expect(await session.overlay.confirmationRequests.map(\.summary) == [Self.asked("Débora Lima")])
        #expect(await session.page.pressed == [])
    }

    // MARK: - A yes, after the page changed

    /// Asks, changes the page behind the question and says yes.
    private func approve(_ text: String, model: String? = nil, posts: [PostScreens.Post] = PostScreens.posts,
                         _ change: @Sendable (ThreePosts) async -> Void) async throws -> Session {
        let session = Session(posts: posts, answers: .hang, model: model)
        let turn = Task { await session.say(text, .wakePhrase) }
        try #require(await waitUntil { await session.overlay.confirmationRequests.count == 1 })
        await change(session.page)
        try await session.answerWithTheShortcut("confirmar")
        await turn.value
        return session
    }

    /// Another came in on top, and somebody else reposted it meanwhile: it is the same post, and the yes is asked for once.
    @Test(arguments: [("Dá RT no post do Davi", nil), ("Dá RT no post da Joana", "repost.1")] as [(String, String?)])
    func theYesGoesWithThePost(_ text: String, _ model: String?) async throws {
        let session = try await approve(text, model: model) { page in
            await page.change { $0[1].reposts = 7 }
            await page.receive(Self.newcomer)
        }
        #expect(await session.page.pressed.first == "repost.2")
        #expect(await session.overlay.confirmationRequests.count == 1)
        if model == nil { #expect(await session.reposted == [false, false, true, false]) }
    }

    /// It is gone, or another one by the same person took its place: nothing is pressed, and the pill says so.
    @Test(arguments: [("Dá RT no post do Davi", nil), ("Dá RT no post da Joana", "repost.1")] as [(String, String?)], [true, false])
    func aPostThatIsGoneIsNotPressed(_ said: (String, String?), isReplaced: Bool) async throws {
        let session = try await approve(said.0, model: said.1) { page in
            await page.change { posts in
                if isReplaced { posts[1].words = "Bolo de cenoura da minha avó" } else { posts.remove(at: 1) }
            }
        }
        #expect(await session.page.pressed == [])
        #expect(await session.overlay.states.contains { $0.1 == SpokenMessages.chosenItemGone() })
    }

    /// Read in the middle of being drawn, the page is read once more before anybody says that the post is gone.
    @Test func aPageBeingDrawnIsReadOnceMore() async throws {
        let session = try await approve("Dá RT no post do Davi") { page in await page.draw() }
        #expect(await session.page.log.prefix(3) == ["now", "now", "repost.1"])
        #expect(await session.reposted == [false, true, false])
    }

    /// Reposted by hand while the question waited: pressed again, it would be taken back.
    @Test func whatWasDoneMeanwhileIsNotUndone() async throws {
        let session = try await approve("Dá RT no post do Davi") { page in await page.change { $0[1].reposted = true } }
        #expect(await session.page.pressed == [])
        #expect(await session.overlay.states.contains { $0.1 == SpokenMessages.itemAlreadySo(ItemRequest(action: .repost), "") })
    }

    /// The application's gate, that finds something else to ask about when it judges the step again.
    private struct StricterThen: StepGate {
        enum Change: CaseIterable { case nothing, reason, risk, voice }
        var change: Change
        private let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), questions = Box(0)

        init(_ change: Change) { self.change = change }

        func evaluate(step: ActionStep, context: StepGateContext) async -> StepGateDecision {
            let decision = await gate.evaluate(step: step, context: context)
            guard case .confirm(let request, var evaluation?, var voiceAllowed, let terms) = decision else { return decision }
            questions.update { $0 += 1 }
            if questions.value > 1 {
                switch change {
                case .nothing: break
                case .reason: evaluation.reasons.append(.send)
                case .risk: evaluation.risk = .high
                case .voice: (evaluation.voiceConfirmationAllowed, voiceAllowed) = (false, false)
                }
            }
            return .confirm(request: request, evaluation: evaluation, voiceConfirmationAllowed: voiceAllowed, expectedTerms: terms)
        }
    }

    /// The yes was for what was known when it was asked for: anything else that the new reading brings is asked about, once.
    @Test(arguments: [("Dá RT no post do Davi", nil), ("Dá RT no post da Joana", "repost.1")] as [(String, String?)], StricterThen.Change.allCases)
    private func theYesIsWorthWhatWasAsked(_ said: (String, String?), _ change: StricterThen.Change) async {
        let session = Session(model: said.1, gate: StricterThen(change))
        await session.say(said.0, .wakePhrase)
        #expect(await session.overlay.confirmationRequests.count == (change == .nothing ? 1 : 2))
        #expect(await session.page.pressed.first == "repost.1")
    }

    /// The page is read once more after a question, and only then.
    @Test func onlyAQuestionCostsAReading() async throws {
        let quick = Session()
        await quick.say("Dá RT no post do Davi", .shortcut)
        #expect(await quick.overlay.confirmationRequests.isEmpty)
        #expect(await quick.page.log.first == "repost.1")

        let asked = try await approve("Dá RT no post do Davi") { _ in }
        #expect(await asked.page.log.prefix(2) == ["now", "repost.1"])
        #expect(await asked.reposted == [false, true, false])
    }

    // MARK: - The steps after the first

    private static func feed(_ kids: [PostScreens.Node], generation: Int) -> AccessibilitySnapshot {
        PostScreens.screen("Página inicial", PostScreens.posts.enumerated().map { PostScreens.article($0, $1) } + kids, generation: generation)
    }

    private static func flow(_ request: ItemRequest, _ button: String) throws -> ItemFlow {
        let screen = feed([], generation: 1), own = try #require(screen.elements.first { PostScreens.name($0.id) == button })
        return try #require(ItemFlow(request, button: own.id, on: screen))
    }

    private static func pressed(_ asked: ItemFlow.Asked) -> String? {
        guard case let .press(button) = asked else { return nil }
        return button.id.rawValue
    }

    /// The answer may take the focus from the field, and the words in it tell which one it is.
    @Test func theReplyIsSentFromTheFieldWithItsWords() throws {
        func reply(_ value: String, isFocused: Bool = true, isReady: Bool = true, generation: Int) -> AccessibilitySnapshot {
            Self.feed([PostScreens.group("dialog", Rect(x: 400, y: 200, width: 600, height: 300), subrole: "AXApplicationDialog", [
                PostScreens.Node(id: "field", role: .textArea, raw: "AXTextArea", label: "Postar sua resposta", value: value,
                                 frame: Rect(x: 420, y: 260, width: 500, height: 100), isFocused: isFocused),
                PostScreens.button("send", "Responder", at: 900, 460, enabled: isReady && !value.isEmpty),
            ])], generation: generation)
        }
        var flow = try Self.flow(ItemRequest(action: .comment, text: "Que lindo"), "reply.1")
        guard case .run(.typeText) = flow.read(reply("", generation: 2)), case .run(.performElementAction) = flow.read(reply("Que lindo", generation: 3)) else {
            Issue.record("the reply was not written")
            return
        }
        #expect(Self.pressed(flow.buttonAskedAbout(on: reply("Que lindo", isFocused: false, generation: 4))) == "4/send")
        // Changed by hand, not ready, or closed: what was asked about is not what would be sent.
        for screen in [reply("Que lindo mesmo", generation: 5), reply("Que lindo", isReady: false, generation: 6), Self.feed([], generation: 7)] {
            #expect(Self.pressed(flow.buttonAskedAbout(on: screen)) == nil)
        }
        #expect(flow.goneMessage() == SpokenMessages.replyNotPublished())
    }

    /// The page with the menu that a button of repost opens.
    private static func menu(generation: Int) -> AccessibilitySnapshot {
        let frame = Rect(x: 500, y: 300, width: 200, height: 40)
        return feed([PostScreens.group("menu", frame, raw: "AXMenu", [
            PostScreens.Node(id: "choose", role: .menuItem, raw: "AXMenuItem", label: "Repostar", frame: frame),
        ])], generation: generation)
    }

    /// The person opened the menu of another post while the question waited: what is in it is for that one.
    @Test func aMenuOpenedMeanwhileIsNotPressed() async throws {
        let session = try await approve("Dá RT no post do Davi") { page in await page.show(Self.menu(generation: 9)) }
        #expect(await session.page.pressed == ["repost.1"])
    }

    @Test func theChoiceIsLookedForInTheMenuAgain() throws {
        var flow = try Self.flow(ItemRequest(action: .repost), "repost.1")
        guard case .run = flow.read(Self.menu(generation: 2)) else {
            Issue.record("the menu was not read")
            return
        }
        #expect(Self.pressed(flow.buttonAskedAbout(on: Self.menu(generation: 3))) == "3/choose")
        #expect(Self.pressed(flow.buttonAskedAbout(on: Self.feed([], generation: 4))) == nil)
    }

    /// What a follow charges was in the question: with another price it is not what the yes was for.
    @Test(arguments: [("Inscrever-se (R$ 9,90/mês)", "Inscrever-se (R$ 99,90/mês)"), ("Subscribe ($9.99/month)", "Subscribe ($99.99/month)")])
    func theYesWasForThePrice(_ label: String, _ other: String) throws {
        func channel(_ label: String) throws -> AccessibilitySnapshot {
            var screen = PostScreens.video()
            screen.elements[try #require(screen.elements.firstIndex { PostScreens.name($0.id) == "follow" })].label = label
            return screen
        }
        let before = try channel(label), button = try #require(before.elements.first { PostScreens.name($0.id) == "follow" })
        var flow = try #require(ItemFlow(ItemRequest(action: .follow), button: button.id, on: before))
        #expect(Self.pressed(flow.buttonAskedAbout(on: before)) != nil)
        #expect(Self.pressed(flow.buttonAskedAbout(on: try channel(other))) == nil)
    }

    @Test func anotherApplicationInFrontHasNoneOfIt() throws {
        var flow = try Self.flow(ItemRequest(action: .repost), "repost.1"), screen = Self.feed([], generation: 2)
        #expect(Self.pressed(flow.buttonAskedAbout(on: screen)) == "2/repost.1")
        screen.app = AppRef(bundleID: "dev.test.other", name: "Other", pid: 99)
        #expect(Self.pressed(flow.buttonAskedAbout(on: screen)) == nil)
    }

    // MARK: - A no

    /// With no "do" and no "'s", only the name of who wrote one of them chooses it. What a post is about needs the mark.
    @Test(arguments: [("não, Débora", true), ("não, o do foguete", true), ("no, Débora", true), ("não, foguete", false), ("não, parque", false), ("não, valeu", false),
                      ("não reposta o do Davi", false), ("don't retweet it", false), ("não, o outro", false), ("no, another one", false), ("não, esse", false)])
    func aWordAloneIsOnlyTheNameOfSomebody(_ answer: String, choosesHers: Bool) async throws {
        let session = Session(answers: .hang)
        let turn = Task { await session.say("Dá RT no post do Davi", .wakePhrase) }
        try #require(await waitUntil { await session.overlay.confirmationRequests.count == 1 })
        await session.overlay.setConfirmationBehavior(.deny())
        try await session.answerWithTheShortcut(answer)
        await turn.value
        #expect(await session.overlay.confirmationRequests.map(\.summary) == [Self.asked("Davi Rocha")] + (choosesHers ? [Self.asked("Débora Lima")] : []))
        #expect(await session.page.pressed == [])
    }

    /// Only a no: it ends there, and is not run as a request of its own.
    @Test(arguments: ["não, obrigado", "no, thanks", "não reposta", "não, outro", "don't repost it"])
    func aNoIsNoRequest(_ answer: String) async throws {
        let session = Session(answers: .hang)
        let turn = Task { await session.say("Dá RT no post do Davi", .wakePhrase) }
        try #require(await waitUntil { await session.overlay.confirmationRequests.count == 1 })
        let question = try #require(await session.coordinator.beginHeldAnswer())
        #expect(await session.coordinator.answer(session.transcript(answer, .shortcut), to: question) == .taken)
        await session.coordinator.endHeldAnswer()
        await turn.value
        #expect(await session.page.pressed == [])
    }

    /// Nor in a conversation left open.
    @Test(arguments: ["não, obrigado", "não reposta", "no, thanks", "don't repost it"])
    func norInAnOpenConversation(_ answer: String) async throws {
        let session = Session(answers: .hang)
        let turn = Task { await session.say("Dá RT no post do Davi", .wakePhrase) }
        try #require(await waitUntil { await session.overlay.confirmationRequests.count == 1 })
        await session.coordinator.runTurn(transcript: session.transcript(answer, .openMicrophone))
        await turn.value
        #expect(session.router.routed.value == ["Dá RT no post do Davi"])
        #expect(await session.page.pressed == [])
    }

    /// Thanks are thanks, whatever somebody there is called.
    @Test func thanksNameNobody() async throws {
        let session = Session(posts: Self.posts { $0[2].author = "Obrigado Brasil" }, answers: .hang)
        let turn = Task { await session.say("Dá RT no post do Davi", .wakePhrase) }
        try #require(await waitUntil { await session.overlay.confirmationRequests.count == 1 })
        await session.overlay.setConfirmationBehavior(.deny())
        try await session.answerWithTheShortcut("não, obrigado")
        await turn.value
        #expect(await session.overlay.confirmationRequests.count == 1)
    }

    /// Nobody knows whom those words are for: they go on as any others, and are no answer about a post.
    @Test(arguments: [(GoingOn.perhaps, 1), (.surely, 2)] as [(GoingOn, Int)])
    func uncertainWordsChooseNoPost(_ goesOn: GoingOn, _ questions: Int) async throws {
        let session = Session(answers: .hang)
        let turn = Task { await session.say("Dá RT no post do Davi", .wakePhrase) }
        try #require(await waitUntil { await session.overlay.confirmationRequests.count == 1 })
        await session.overlay.setConfirmationBehavior(.deny())
        var heard = session.transcript("não, o da Débora", .openMicrophone)
        heard.goesOn = goesOn
        await session.coordinator.runTurn(transcript: heard)
        await turn.value
        #expect(await session.overlay.confirmationRequests.count == questions)
        #expect(session.router.routed.value.last == (goesOn == .perhaps ? "não, o da Débora" : "Dá RT no post do Davi"))
        #expect(await session.page.pressed == [])
    }

    /// Of more than one thing asked for, a correction is a request of its own: what else was asked for is not run again with her post.
    @Test func aCorrectionOfALongerRequestIsReadAsItWasSaid() async throws {
        let session = Session(answers: .hang, model: "repost.1")
        let turn = Task { await session.say("Dá RT no post da Joana e abre o Safari", .shortcut) }
        try #require(await waitUntil { await session.overlay.confirmationRequests.count == 1 })
        await session.overlay.setConfirmationBehavior(.deny())
        try await session.answerWithTheShortcut("não, o da Débora")
        await turn.value
        #expect(session.router.routed.value.last == "não, o da Débora")
    }

    // MARK: - Said after the name

    /// Asks by name and waits for the question, with the microphone that hears the answer open. `voice`: whose voice that microphone measures.
    private func asking(_ text: String = "Dá RT no post do Davi", voice: MeasuredVoice? = nil) async throws -> (Session, Task<Void, Never>) {
        let session = Session(answers: .hang, hears: true, voice: voice)
        let turn = Task { await session.say(text, .wakePhrase) }
        try #require(await waitUntil { await session.overlay.confirmationRequests.count == 1 })
        try #require(await waitUntil { await session.microphone.isListening })
        return (session, turn)
    }

    @Test(arguments: ["Versailles, não, o da Débora", "Versailles, não, reposta o da Débora", "Versailles, no, the one by Débora", "Versailles, no, the first one"])
    func whoAskedByNameCorrectsIt(_ said: String) async throws {
        let (session, turn) = try await asking()
        await session.microphone.hear(said, at: session.waits.time)
        try #require(await waitUntil { await session.overlay.confirmationRequests.count == 2 })
        #expect(await session.overlay.confirmationRequests.map(\.summary) == [Self.asked("Davi Rocha"), Self.asked("Débora Lima")])
        #expect(await session.page.pressed == [])
        try await session.answerWithTheShortcut("confirmar")
        await turn.value
        #expect(await waitUntil { await session.reposted == [true, false, false] })
    }

    @Test(arguments: ["Versailles, não reposta", "Versailles, não, obrigado", "Versailles, no, thanks", "Versailles, don't retweet it", "Versailles, não, outro",
                      "Versailles, não, o do João"])
    func whoAskedByNameRefusesIt(_ said: String) async throws {
        let (session, turn) = try await asking()
        await session.microphone.hear(said, at: session.waits.time)
        await turn.value
        #expect(await session.overlay.confirmationRequests.count == 1)
        #expect(await session.page.pressed == [])
    }

    /// Heard, and even handed over as said after the name, it leaves the question as it was.
    @Test(arguments: ["não, o jogo acabou", "no, the game is over", "não é da França", "não abre às segundas"])
    func talkAfterTheNameLeavesTheQuestion(_ talk: String) async throws {
        let (session, turn) = try await asking()
        await session.microphone.hear("Versailles, \(talk)", at: session.waits.time)
        #expect(session.microphone.lines.value.allSatisfy { !$0.contains("reason=noAnswer") })
        await session.microphone.give(SpokenAnswer(words: talk, isByName: true, began: session.waits.time))
        try #require(await waitUntil { session.microphone.lines.value.contains { $0.contains("reason=noAnswer") } })
        #expect(await session.coordinator.hasPendingConfirmation)
        try await session.answerWithTheShortcut("confirmar")
        await turn.value
        #expect(await session.reposted == [false, true, false])
    }

    /// A video that says the name corrects nothing.
    @Test(arguments: [(MeasuredVoice.loudspeaker, 1), (.room, 2)])
    func theLoudspeakerCorrectsNothing(_ voice: MeasuredVoice, _ questions: Int) async throws {
        let (session, turn) = try await asking(voice: voice)
        await session.microphone.give(SpokenAnswer(words: "não, o da Débora", isByName: true, began: session.waits.time, wordTimes: [1, 2, 3, 4]))
        try #require(await waitUntil {
            if questions == 2 { return await session.overlay.confirmationRequests.count == 2 }
            return session.microphone.lines.value.contains { $0.contains("reason=loudspeaker") }
        })
        #expect(await session.overlay.confirmationRequests.count == questions)
        #expect(await session.coordinator.hasPendingConfirmation)
        await session.coordinator.interrupt(source: .escapeKey)
        await turn.value
        #expect(await session.page.pressed == [])
    }

    /// The same words with no name before them, in the microphone that waits for an answer, are said to somebody else.
    @Test func withoutTheNameItCorrectsNothing() async throws {
        let (session, turn) = try await asking()
        await session.microphone.give(SpokenAnswer(words: "não, o da Débora", isByName: false, began: session.waits.time))
        try #require(await waitUntil { session.microphone.lines.value.contains { $0.contains("reason=noAnswer") } })
        #expect(await session.overlay.confirmationRequests.count == 1)
        await session.coordinator.interrupt(source: .escapeKey)
        await turn.value
        #expect(await session.page.pressed == [])
    }

    /// In a conversation left open the name may come first, too.
    @Test(arguments: [("Versailles, não, o da Débora", 2), ("Versailles, não reposta", 1)])
    func inAnOpenConversationToo(_ said: String, _ questions: Int) async throws {
        let session = Session(answers: .hang)
        let turn = Task { await session.say("Dá RT no post do Davi", .wakePhrase) }
        try #require(await waitUntil { await session.overlay.confirmationRequests.count == 1 })
        await session.overlay.setConfirmationBehavior(.deny())
        await session.coordinator.runTurn(transcript: session.transcript(said, .openMicrophone))
        await turn.value
        #expect(await session.overlay.confirmationRequests.count == questions)
        #expect(await session.page.pressed == [])
    }

    // MARK: - Said in the room

    /// People tell each other to answer somebody: without the name or the shortcut, that is no yes.
    @Test(arguments: [("pode responder", true), ("yes, reply", true), ("Versailles, pode responder", false), ("Versailles, yes, reply", false), ("pode mandar", false)])
    func whatPeopleSayToEachOtherIsNoYes(_ answer: String, staysAsked: Bool) async {
        let session = Session(answers: .hang, model: "reply.1")
        #expect(await session.ask("Responde o post da Joana: que lindo", thenHear: answer, from: .openMicrophone, over: .silence) == staysAsked)
        #expect(await session.page.pressed.first == (staysAsked ? nil : "reply.1"))
    }

    /// And to follow somebody no more.
    @Test(arguments: [("pode deixar de seguir", true), ("yes, unfollow", true), ("Versailles, pode deixar de seguir", false), ("confirmar", false)])
    func norToFollowNoMore(_ answer: String, staysAsked: Bool) async {
        let session = Session(other: Self.people(["Davi Rocha", "Lia Souza"], verb: "Seguindo"), answers: .hang, model: "follow.0")
        #expect(await session.ask("Deixa de seguir a Joana Prado", thenHear: answer, from: .openMicrophone, over: .silence) == staysAsked)
        #expect(await session.page.pressed == (staysAsked ? [] : ["follow.0"]))
    }

    // MARK: - Done already

    /// Of a page read halfway, it says whose post it saw.
    @Test(arguments: [("Dá RT no post da Débora", ItemRequest(action: .repost), true), ("Desfaz o repost do post da Débora", ItemRequest(action: .repost, undoes: true), false)])
    func halfAPageSaysWhoseItSaw(_ text: String, _ request: ItemRequest, isReposted: Bool) async {
        let posts = Self.posts { $0[0].reposted = isReposted }
        let whole = Session(posts: posts), halfway = Session(posts: posts, isCut: true)
        for session in [whole, halfway] {
            await session.say(text, .shortcut)
            #expect(await session.page.pressed == [])
        }
        #expect(await whole.overlay.answers.last?.text == SpokenMessages.itemAlreadySo(request, ""))
        let item = request.item(named: "Débora Lima", isPerson: true, portuguese: SpokenMessages.isPortuguese())
        #expect(await halfway.overlay.answers.last?.text == SpokenMessages.itemSeenAlreadySo(request, item))
    }

    @Test func itSaysSoInBothLanguages() {
        let request = ItemRequest(action: .repost), undo = ItemRequest(action: .repost, undoes: true)
        #expect(SpokenMessages.itemSeenAlreadySo(request, "o post de Débora Lima", preferredLanguages: ["pt-BR"]) == "Você já repostou o post de Débora Lima. Pode haver outro.")
        #expect(SpokenMessages.itemSeenAlreadySo(undo, "o post de Débora Lima", preferredLanguages: ["pt-BR"]) == "Você não repostou o post de Débora Lima. Pode haver outro.")
        #expect(SpokenMessages.itemSeenAlreadySo(request, "the post by Débora Lima", preferredLanguages: ["en"]) == "You already reposted the post by Débora Lima. There may be another one.")
        #expect(SpokenMessages.itemSeenAlreadySo(undo, "the post by Débora Lima", preferredLanguages: ["en"]) == "You haven't reposted the post by Débora Lima. There may be another one.")
    }
}
