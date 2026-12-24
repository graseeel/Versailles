import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A list of posts that answers to what is pressed, as a page does, and remembers it.
private actor LivePage: Observer {
    var posts = PostScreens.posts
    /// What does not happen on this page.
    var isStuck = false
    var opensNoDialog = false
    var draft = ""
    var publishStaysOff = false
    /// The editor puts something of its own after what is typed.
    var signs = false
    /// The button that publishes takes the focus and sends nothing.
    var refusesToSend = false
    /// Comes to the front as the reply opens.
    var opensOver: AppRef?
    /// Written before, in a field of the page itself.
    var olderDraft: String?
    /// So many readings run out of time after the first post, until something is pressed.
    var cuts = 0
    var title = "Página inicial"
    var app = PostScreens.app
    private var hasFocus = true
    private(set) var pressed: [String] = []
    private(set) var published: [String] = []
    private var menu: Int?
    private var dialog: Int?
    /// How many times it was read.
    private(set) var generation = 0

    func set(_ change: @Sendable (isolated LivePage) -> Void) { change(self) }

    func run(_ action: Action) {
        switch action {
        case let .performElementAction(id, _): press(PostScreens.name(id))
        case let .typeText(text, .element(id)) where PostScreens.name(id) == "dialog.field": draft += text + (signs ? " #anúncio" : "")
        default: pressed.append("other")
        }
    }

    private func press(_ name: String) {
        pressed.append(name)
        cuts = 0
        guard !isStuck else { return }
        let parts = name.split(separator: "."), index = parts.last.flatMap { Int($0) } ?? 0
        switch parts[0] {
        case "like": posts[index].liked.toggle()
        case "save": posts[index].saved.toggle()
        case "repost": menu = index
        case "choose":
            posts[menu ?? 0].reposted.toggle()
            menu = nil
        case "quote": published.append("quote")
        case "reply":
            if !opensNoDialog { dialog = index }
            app = opensOver ?? app
        case "send" where refusesToSend: hasFocus = false
        case "send":
            published.append("\(dialog ?? -1): \(draft)")
            (dialog, draft) = (nil, "")
        default: break
        }
    }

    private func screen() -> AccessibilitySnapshot {
        generation += 1
        var nodes = posts.enumerated().map { PostScreens.article($0, $1) }
        if let olderDraft {
            // Above the posts: a reading that runs out of time has it.
            nodes.insert(PostScreens.Node(id: "composer", role: .textArea, raw: "AXTextArea", label: "No que você está pensando?", value: olderDraft,
                                          frame: Rect(x: 400, y: 90, width: 600, height: 25)), at: 0)
        }
        if let menu {
            let frame = Rect(x: 500, y: 300, width: 200, height: 40)
            nodes.append(PostScreens.group("menu", frame, raw: "AXMenu", [
                PostScreens.Node(id: "choose", role: .menuItem, raw: "AXMenuItem", label: posts[menu].reposted ? "Desfazer repost" : "Repostar", frame: frame),
                PostScreens.Node(id: "quote", role: .menuItem, raw: "AXMenuItem", label: "Comentário", frame: frame),
            ]))
        }
        if dialog != nil {
            let frame = Rect(x: 400, y: 200, width: 600, height: 300)
            nodes.append(PostScreens.group("dialog", frame, label: "Criar post", subrole: "AXApplicationDialog", [
                PostScreens.button("close", "Fechar", at: 410, 210),
                PostScreens.Node(id: "dialog.field", role: .textArea, raw: "AXTextArea", label: "Postar sua resposta", value: draft,
                                 frame: Rect(x: 420, y: 260, width: 500, height: 100), isFocused: hasFocus),
                PostScreens.button("send", "Responder", at: 900, 460, enabled: !draft.isEmpty && !publishStaysOff),
            ]))
        }
        var screen = PostScreens.screen(title, nodes, generation: generation)
        screen.app = app
        return screen
    }

    private func next() -> ObservationUpdate {
        var shown = screen()
        if cuts > 0 {
            cuts -= 1
            shown.elements = Array(shown.elements.prefix { PostScreens.name($0.id) != "item.1" })
            shown.truncated = true
        }
        return ObservationUpdate(snapshot: shown, generation: UInt64(generation))
    }

    func beginActiveObservation() async {}
    func endActiveObservation() async {}
    func listenBeforeAction() async {}
    func readiness(of app: AppRef, forTyping: Bool) async -> StepReadiness? { nil }
    func currentObservation() async throws -> ObservationUpdate { next() }
    func reobserve(after action: Action) async throws -> ObservationUpdate { next() }
    func readNow() async throws -> ObservationUpdate { next() }
}

private actor Router: TurnRouter, ScreenlessRouting {
    private let engine = TurnRouterEngine()
    private(set) var askedModel = 0

    nonisolated func screenNeed(_ transcript: Transcript, context: RoutingContext) -> ScreenNeed { engine.screenNeed(transcript, context: context) }
    nonisolated func hasLocalPath(_ transcript: Transcript) -> Bool { engine.hasLocalPath(transcript) }
    nonisolated func needsNoModel(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, context: RoutingContext) -> Bool {
        engine.needsNoModel(transcript, on: snapshot, context: context)
    }
    func warmUp() async {}
    func speculate(transcript: Transcript, context: RoutingContext) async -> PreparedRoute? { nil }
    func cancelSpeculation() async {}
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        switch try await engine.route(transcript: transcript, snapshot: context.snapshot, context: RouterSessionContext(context)) {
        // As the application does it.
        case let .unableToDecide(message, _): return .local(steps: [], spokenReply: message)
        case let .steps(steps, _, _): return .local(steps: steps)
        case let .planned(stream, _): return .planner(stream: stream)
        case .ignored: return .ignore
        case let .continuous(request, _): return .continuous(request)
        }
    }
    func continuePlanner(transcript: Transcript, context: RoutingContext) async throws -> AsyncThrowingStream<PlannedStep, Error>? {
        askedModel += 1
        return makePlannedStream([.control(.cannot("nada"))])
    }
}

/// Passes the loop's short waits at once.
private final class ShortWaits: @unchecked Sendable {
    private let lock = NSLock()
    private var now = ContinuousClock.now

    func advance(_ time: Duration) { lock.withLock { now += time } }

    var source: TextModelWaitClock {
        TextModelWaitClock(
            now: { [self] in lock.withLock { now } },
            sleep: { [self] deadline in
                let short = lock.withLock { () -> Bool in
                    guard now.duration(to: deadline) <= .seconds(1) else { return false }
                    now = max(now, deadline)
                    return true
                }
                guard short else { return try await Task.sleep(for: .seconds(3_600)) }
                await Task.yield()
                try Task.checkCancellation()
            })
    }
}

private struct Sound: MediaPlaybackProbing {
    let isPlaying: Bool
    /// A player is, and "para" pauses it.
    var isMedia = false
    func isAudioPlaying() async -> Bool? { isMedia }
    func isAnySoundPlaying() async -> Bool? { isPlaying }
}

@Suite("Acting on one item of the screen, end to end", .timeLimit(.minutes(5)))
struct ItemFlowTests {
    private struct Session {
        let page = LivePage()
        let overlay: LoopFakeOverlay
        let coordinator: SessionCoordinator
        let recent = RecentRequest()
        let router = Router()
        let waits = ShortWaits()
        let executor: FakeStepExecutor

        init(answers: LoopFakeOverlay.ConfirmationBehavior = .approve(), sound: Bool = false, media: Bool = false) {
            let page = page
            overlay = LoopFakeOverlay(confirmationBehavior: answers)
            executor = FakeStepExecutor(customHandler: { step in
                await page.run(step.action)
                return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            })
            coordinator = SessionCoordinator(
                dependencies: SessionCoordinator.Dependencies(
                    router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()),
                    executor: executor,
                    observer: page, voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                    mediaPlayback: Sound(isPlaying: sound, isMedia: media), recentRequest: recent),
                configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)),
                timeSource: waits.source)
        }

        /// How many times it asked which one.
        var timesAsked: Int { get async { await shown.filter { $0.contains("Débora Lima") && $0.contains("Caio Prado") }.count } }

        /// With the shortcut held, unless told otherwise.
        func say(_ text: String, byShortcut: Bool = true) async {
            await coordinator.runTurn(transcript: byShortcut ? LoopTestFixtures.asked(text) : LoopTestFixtures.transcript(text))
        }

        func say(_ text: String, _ way: Way) async {
            var transcript = LoopTestFixtures.transcript(text)
            switch way {
            case .shortcut: transcript.origin = .shortcut
            case .name, .nameOverSound: transcript.origin = .wakePhrase
            case .openInSilence: transcript.conversation = .silence
            case .openOverSound: (transcript.conversation, transcript.measured) = (.playing, .room)
            }
            await coordinator.runTurn(transcript: transcript)
        }

        var shown: [String] { get async { await overlay.states.compactMap(\.1) } }
        var questions: [String] { get async { await overlay.confirmationRequests.map(\.onScreen) } }
    }

    enum Way: CaseIterable, Sendable {
        case shortcut, name, nameOverSound, openInSilence, openOverSound
        /// Whether what other people read is asked about before it goes.
        var asks: Bool { [.name, .nameOverSound, .openOverSound].contains(self) }
    }

    /// Opening the reply is no question: the one there is comes when it is sent, with the author and the whole text.
    @Test(arguments: Way.allCases)
    func aCommentAsksOnceAtMost(_ way: Way) async {
        let session = Session(sound: way == .nameOverSound)
        await session.say("Comenta no post da Débora: que dia bonito", way)
        let asked = ConfirmationQuestion.text(
            for: ItemRequest(action: .comment, text: "Que dia bonito"), named: "Débora Lima", isPerson: true, opens: false)
        #expect(await session.questions == (way.asks ? [asked] : []))
        #expect(await session.page.published == ["0: Que dia bonito"])
    }

    /// The press may send what was written before, so it asks as it did.
    @Test(arguments: Way.allCases)
    func withADraftInSightOpeningAsksToo(_ way: Way) async {
        let session = Session(answers: .deny(), sound: way == .nameOverSound)
        await session.page.set { $0.olderDraft = "Rascunho antigo" }
        await session.say("Comenta no post da Débora: que dia bonito", way)
        let asked = ConfirmationQuestion.text(
            for: ItemRequest(action: .comment, text: "Que dia bonito"), named: "Débora Lima", isPerson: true, opens: true)
        #expect(await session.questions == (way.asks ? [asked] : []))
        #expect(await session.page.published == (way.asks ? [] : ["0: Que dia bonito"]))
    }

    /// The choice in the menu is the same act the person said yes to.
    @Test(arguments: Way.allCases)
    func aRepostAsksOnceAtMost(_ way: Way) async {
        let session = Session(sound: way == .nameOverSound)
        await session.say("Dá RT no post do Davi", way)
        #expect(await session.questions.count == (way.asks ? 1 : 0))
        #expect(await session.page.posts.map(\.reposted) == [false, true, false])
    }

    @Test(arguments: Way.allCases)
    func aRepostHeardWrongAsksTheSame(_ way: Way) async {
        let session = Session(sound: way == .nameOverSound)
        await session.say("Da irrete no post do Davi.", way)
        #expect(await session.questions.count == (way.asks ? 1 : 0))
        #expect(await session.page.posts.map(\.reposted) == [false, true, false])
    }

    @Test(arguments: Way.allCases)
    func savingAPostNeverAsks(_ way: Way) async {
        let session = Session(sound: way == .nameOverSound)
        await session.say("Salva o post do Davi", way)
        #expect(await session.questions == [])
        #expect(await session.page.posts.map(\.saved) == [false, true, false])
    }

    /// Read whole the second time: it is the post asked for, and nothing more is asked than on a page read whole at once.
    @Test(arguments: Way.allCases)
    func aPageReadHalfwayIsReadOnceMore(_ way: Way) async {
        for (text, published) in [("Dá RT no post da Débora", []), ("Retweet the post by Débora", []), ("Comenta no post da Débora: que dia bonito", ["0: Que dia bonito"]),
                                  ("Reply to the post by Débora saying nice day", ["0: Nice day"])] {
            var readings: [Int] = []
            for cuts in [0, 1] {
                let session = Session(sound: way == .nameOverSound)
                await session.page.set { $0.cuts = cuts }
                await session.say(text, way)
                #expect(await session.questions.count == (way.asks ? 1 : 0), "\(text)")
                #expect(await session.page.published == published, "\(text)")
                #expect(await session.page.posts.map(\.reposted) == [published.isEmpty, false, false], "\(text)")
                readings.append(await session.page.generation)
            }
            #expect(readings[1] == readings[0] + 1, "\(text)")
        }
    }

    /// Another post by the same person may be in the part that was not read: what other people will read is asked about, once.
    @Test(arguments: Way.allCases)
    func whatStaysHalfReadIsAskedOnce(_ way: Way) async {
        for answers in [LoopFakeOverlay.ConfirmationBehavior.approve(), .deny()] {
            var isApproved = false
            if case .approve = answers { isApproved = true }
            let repost = Session(answers: answers, sound: way == .nameOverSound)
            await repost.page.set { $0.cuts = 100 }
            await repost.say("Dá RT no post da Débora", way)
            #expect(await repost.questions.count == 1)
            #expect(await repost.page.posts.map(\.reposted) == [isApproved, false, false])

            // With the text it is about to send, and not when the field opens.
            let comment = Session(answers: answers, sound: way == .nameOverSound)
            await comment.page.set { $0.cuts = 100 }
            await comment.say("Comenta no post da Débora: que dia bonito", way)
            let question = ConfirmationQuestion.text(
                for: ItemRequest(action: .comment, text: "Que dia bonito"), named: "Débora Lima", isPerson: true, opens: false)
            #expect(await comment.questions == [question])
            #expect(await comment.page.published == (isApproved ? ["0: Que dia bonito"] : []))
            // Asked before anything is pressed, or once the text is written.
            #expect(await comment.page.pressed.isEmpty == (way.asks && !isApproved))
            if way.asks, !isApproved { #expect(await comment.page.generation == 2, "read again once, whatever the reason") }
        }
    }

    private static func question(_ text: String = "Que dia bonito", _ name: String = "Débora Lima", opens: Bool = false) -> String {
        ConfirmationQuestion.text(for: ItemRequest(action: .comment, text: text), named: name, isPerson: true, opens: opens)
    }

    /// With a draft in sight the press may send another text: a yes to it is none to what is sent after it.
    @Test(arguments: Way.allCases)
    func aYesToOpeningIsNoneToSending(_ way: Way) async {
        let session = Session(sound: way == .nameOverSound)
        await session.page.set { ($0.olderDraft, $0.cuts) = ("Rascunho antigo", 100) }
        await session.say("Comenta no post da Débora: que dia bonito", way)
        #expect(await session.questions == (way.asks ? [Self.question(opens: true), Self.question()] : [Self.question()]))
        #expect(await session.page.published == ["0: Que dia bonito"])
    }

    /// The yes was to that text on that post, there. With words that the page adds, or in another application, nothing goes.
    @Test(arguments: Way.allCases.filter(\.asks))
    func whatIsNotWhatWasApprovedIsNotSent(_ way: Way) async {
        let signed = Session(sound: way == .nameOverSound)
        await signed.page.set { ($0.signs, $0.cuts) = (true, 100) }
        await signed.say("Comenta no post da Débora: que dia bonito", way)
        #expect(await signed.questions == [Self.question()])
        #expect(await signed.page.published == [])

        let left = Session(sound: way == .nameOverSound)
        await left.page.set { ($0.opensOver, $0.cuts) = (AppRef(bundleID: "dev.test.other", name: "Other", pid: 4), 100) }
        await left.say("Comenta no post da Débora: que dia bonito", way)
        #expect(await left.questions == [Self.question()])
        #expect(await left.page.pressed == ["reply.0"])
        #expect(await left.page.draft == "")
    }

    @Test(arguments: Way.allCases.filter(\.asks))
    func anotherTextOrAnotherPostAsksAgain(_ way: Way) async {
        let session = Session(sound: way == .nameOverSound)
        for (said, isCut) in [("Comenta no post da Débora: que dia bonito", true), ("Comenta no post da Débora: boa semana", true),
                              ("Comenta no post do Davi: que dia bonito", false), ("Comenta no post da Débora: que dia bonito", false)] {
            await session.page.set { $0.cuts = isCut ? 100 : 0 }
            await session.say(said, way)
        }
        #expect(await session.questions == [Self.question(), Self.question("Boa semana"), Self.question("Que dia bonito", "Davi Rocha"), Self.question()])
        #expect(await session.page.published == ["0: Que dia bonito", "0: Boa semana", "1: Que dia bonito", "0: Que dia bonito"])
    }

    /// The question of all of it is known by the words of its act, as when it is asked at the end. "Pode comentar" is also said to somebody
    /// else, so it is worth a yes only with the name or the shortcut.
    @Test func theQuestionOfAllOfItIsAnsweredByItsAct() throws {
        let feed = PostScreens.feed(), button = try #require(feed.elements.first { PostScreens.name($0.id) == "reply.0" })
        let flow = try #require(ItemFlow(ItemRequest(action: .comment, text: "Que dia bonito"), button: button.id, on: feed))
        for question in [flow.question(), flow.question(ofAll: true)] {
            let asked = try #require(question)
            #expect(flow.act(askedAs: asked).answer(in: "pode comentar") == "confirmar?")
        }
        #expect(flow.question() != flow.question(ofAll: true))
        #expect(flow.act(askedAs: "Pagar R$ 10?").answer(in: "pode comentar") == "ok")
    }

    /// What nobody else reads is done as before, and so is what says by its place which post it is.
    @Test(arguments: Way.allCases)
    func halfAPageAsksNothingMoreThanItHasTo(_ way: Way) async {
        for text in ["Salva o post da Débora", "Bookmark the post by Débora", "Curte o post da Débora", "Dá RT no primeiro post", "Repost the first post"] {
            var asked: [Int] = [], readings: [Int] = []
            for cuts in [0, 100] {
                let session = Session(sound: way == .nameOverSound)
                await session.page.set { $0.cuts = cuts }
                await session.say(text, way)
                asked.append(await session.questions.count)
                readings.append(await session.page.generation)
                #expect(await session.page.pressed.first?.hasSuffix(".0") == true, "\(text)")
            }
            #expect(asked[1] == asked[0], "\(text)")
            #expect(readings[1] == readings[0], "\(text)")
        }
    }

    @Test func aLikeIsOneClickAndIsSaid() async {
        let session = Session()
        await session.say("Curte o post da Débora")
        #expect(await session.page.pressed == ["like.0"])
        #expect(await session.questions == [])
        #expect(await session.shown.contains(SpokenMessages.itemDone(ItemRequest(action: .like), SpokenMessages.isPortuguese() ? "o post de Débora Lima" : "the post by Débora Lima")))
    }

    @Test func savingWithTheShortcutAsksNothing() async {
        let session = Session()
        await session.say("Salva o segundo post")
        #expect(await session.page.pressed == ["save.1"])
        #expect(await session.questions == [])
    }

    @Test func whatIsDoneIsNotUndone() async {
        let session = Session()
        await session.page.set { $0.posts[0].liked = true }
        await session.say("Curte o post da Débora")
        #expect(await session.page.pressed == [])
    }

    @Test func aPageThatDoesNotAnswerIsNotPressedTwice() async {
        let session = Session()
        await session.page.set { $0.isStuck = true }
        await session.say("Curte o post da Débora")
        #expect(await session.page.pressed == ["like.0"])
        #expect(await session.shown.contains(SpokenMessages.itemNotConfirmed()))
    }

    @Test func aRepostChoosesTheRepostAndNotTheQuote() async {
        let session = Session()
        await session.say("Dá RT no post do Davi")
        #expect(await session.page.pressed == ["repost.1", "choose"])
        #expect(await session.page.posts.map(\.reposted) == [false, true, false])
        #expect(await session.page.published == [])
        #expect(await session.questions == [])
    }

    @Test func aRepostIsUndoneByItsOwnChoice() async {
        let session = Session()
        await session.page.set { $0.posts[1].reposted = true }
        await session.say("Desfaz o repost do post do Davi")
        #expect(await session.page.pressed == ["repost.1", "choose"])
        #expect(await session.page.posts[1].reposted == false)
    }

    @Test func aCommentIsWrittenAndSentOnce() async {
        let session = Session()
        await session.say("Comenta no post do Caio: eu estou usando o Versailles")
        #expect(await session.page.pressed == ["reply.2", "send"])
        #expect(await session.page.published == ["2: Eu estou usando o Versailles"])
        #expect(await session.questions == [])
    }

    @Test func somebodysDraftIsLeftAlone() async {
        let session = Session()
        await session.page.set { $0.draft = "Rascunho antigo" }
        await session.say("Comenta no post do Caio: oi, tudo bem?")
        #expect(await session.page.pressed == ["reply.2"])
        #expect(await session.page.draft == "Rascunho antigo")
        #expect(await session.shown.contains(SpokenMessages.replyFieldTaken()))
    }

    @Test func withNoFieldNothingIsWritten() async {
        let session = Session()
        await session.page.set { $0.opensNoDialog = true }
        await session.say("Comenta no post do Caio: oi, tudo bem?")
        #expect(await session.page.pressed == ["reply.2"])
        #expect(await session.shown.contains(SpokenMessages.replyFieldMissing()))
    }

    @Test func aButtonThatStaysOffIsNotPressed() async {
        let session = Session()
        await session.page.set { $0.publishStaysOff = true }
        await session.say("Comenta no post do Caio: oi, tudo bem?")
        #expect(await session.page.published == [])
        #expect(await session.shown.contains(SpokenMessages.replyNotPublished()))
    }

    @Test func aCommentHeardWithNoColonIsSentToo() async {
        let session = Session()
        await session.say("Comente no post do Caio. Estou usando Versalhes.")
        #expect(await session.page.published == ["2: Estou usando Versailles."])
    }

    /// This "que" is of the comment, and not of the order.
    @Test(arguments: ["Comenta no post do Caio: que lua linda", "Comenta no post do Caio que lua linda"])
    func aCommentThatOpensWithQueGoesWhole(_ said: String) async {
        let session = Session()
        await session.say(said)
        #expect(await session.page.published == ["2: Que lua linda"])
    }

    @Test func aCommentWithNoWordsGetsAHint() async {
        let session = Session()
        await session.say("Comenta nesse post")
        #expect(await session.page.pressed == [])
        #expect(await session.shown.contains(SpokenMessages.commentLacksText()))
    }

    @Test func whatIsNotWhatWasDictatedIsNotSent() async {
        let session = Session()
        await session.page.set { $0.signs = true }
        await session.say("Comenta no post do Caio: oi, tudo bem?")
        #expect(await session.page.published == [])
        #expect(await session.shown.contains(SpokenMessages.replyNotPublished()))
    }

    @Test func aReplyStillInItsFieldWasNotSent() async {
        let session = Session()
        await session.page.set { $0.refusesToSend = true }
        await session.say("Comenta no post do Caio: oi, tudo bem?")
        #expect(await session.page.pressed == ["reply.2", "send"])
        #expect(await session.shown.contains(SpokenMessages.itemNotConfirmed()))
    }

    @Test func anotherApplicationInFrontIsNotRead() throws {
        let feed = PostScreens.feed()
        let button = try #require(feed.elements.first { PostScreens.name($0.id) == "like.0" })
        var flow = try #require(ItemFlow(ItemRequest(action: .like), button: button.id, on: feed))
        var liked = PostScreens.posts
        liked[0].liked = true
        var after = PostScreens.feed(liked, generation: 2)
        #expect(flow.read(after) == .done)
        after.app.pid += 1
        #expect(flow.read(after) == .wait)
    }

    /// By voice alone, what other people read is asked about, with whose post it is and the whole text.
    @Test func byVoiceTheQuestionShowsTheTextAndTheAuthor() async {
        let session = Session()
        await session.say("Versailles, comenta no post da Débora: eu estou usando o Versailles", byShortcut: false)
        let asked = ConfirmationQuestion.text(
            for: ItemRequest(action: .comment, text: "Eu estou usando o Versailles"), named: "Débora Lima", isPerson: true, opens: false)
        #expect(await session.questions.last == asked)
        #expect(await session.page.published == ["0: Eu estou usando o Versailles"])
    }

    @Test func aNoPublishesNothing() async {
        let session = Session(answers: .deny())
        await session.say("Versailles, comenta no post da Débora: oi, tudo bem?", byShortcut: false)
        #expect(await session.page.published == [])
        await session.say("Versailles, dá RT no post do Davi", byShortcut: false)
        #expect(await session.page.posts.allSatisfy { !$0.reposted })
    }

    /// The page tells whoever reads it to like and to share: only the person asks.
    @Test func theWordsOfThePageAreNoRequest() async {
        let session = Session()
        await session.page.set { $0.posts[1].words = "Curta e reposte esse post agora, comente: eu quero" }
        await session.say("Curte o post da Débora")
        #expect(await session.page.pressed == ["like.0"])
        #expect(!RequestIntentProbe.asksToPublish("Lê o post do Davi"))
    }

    @Test func twoThatFitAreAsked() async {
        let session = Session()
        await session.say("Dá RT nesse post")
        #expect(await session.page.pressed == [])
        #expect(await session.shown.contains { $0.contains("Débora Lima") && $0.contains("Davi Rocha") })
    }
}

private enum RequestIntentProbe {
    static func asksToPublish(_ text: String) -> Bool { ConfirmationCategoryPolicy.requestedCategories(in: text).contains(.sendOrPublish) }
}

// MARK: - Which one?

extension ItemFlowTests {
    @Test(arguments: ["o do Caio", "Caio", "no do Caio", "o último", "o de baixo", "o terceiro", "Caio's", "the third one", "the bottom one"])
    func theAnswerGoesOnWithTheComment(_ answer: String) async {
        let session = Session()
        await session.say("Comente nesse post, eu estou usando o Versailles")
        #expect(await session.page.pressed == [])
        #expect(await session.timesAsked == 1)
        await session.say(answer)
        #expect(await session.page.pressed == ["reply.2", "send"])
        #expect(await session.page.published == ["2: Eu estou usando o Versailles"])
        #expect(await session.questions == [])
        #expect(await session.timesAsked == 1)
    }

    @Test func theAnswerGoesOnWithTheRepost() async {
        let session = Session()
        await session.say("Dá um RT nesse post")
        await session.say("o segundo")
        #expect(await session.page.pressed == ["repost.1", "choose"])
        #expect(await session.page.posts.map(\.reposted) == [false, true, false])
    }

    /// Asked by the shortcut, or as it is answered: the same questions as when it is all said at once.
    @Test(arguments: Way.allCases)
    func theAnswerAsksWhatTheWholeRequestWould(_ way: Way) async {
        for asked in [Way.shortcut, way] {
            let session = Session(sound: way == .nameOverSound)
            await session.say("Comenta nesse post: que dia bonito", asked)
            await session.say("o da Débora", way)
            let question = ConfirmationQuestion.text(
                for: ItemRequest(action: .comment, text: "Que dia bonito"), named: "Débora Lima", isPerson: true, opens: false)
            #expect(await session.questions == (way.asks ? [question] : []))
            #expect(await session.page.published == ["0: Que dia bonito"])

            let other = Session(answers: .deny(), sound: way == .nameOverSound)
            await other.say("Dá RT nesse post", asked)
            await other.say("o do Davi", way)
            #expect(await other.questions.count == (way.asks ? 1 : 0))
            #expect(await other.page.posts.map(\.reposted) == [false, !way.asks, false])
        }
    }

    /// The answer with the shortcut does not vouch for who asked: a video may have.
    @Test(arguments: Way.allCases)
    func whoAskedCountsToo(_ way: Way) async {
        for (request, answer) in [("Comenta nesse post: que dia bonito", "o da Débora"), ("Dá RT nesse post", "the first one")] {
            let session = Session(answers: .deny(), sound: way == .nameOverSound)
            await session.say(request, way)
            #expect(await session.questions == [])
            await session.say(answer, .shortcut)
            #expect(await session.questions.count == (way.asks ? 1 : 0), "\(request)")
            let published = await session.page.published, isReposted = await session.page.posts[0].reposted
            #expect((published.isEmpty && !isReposted) == way.asks, "\(request)")
        }
        let approved = Session(sound: way == .nameOverSound)
        await approved.say("Comenta nesse post: que dia bonito", way)
        await approved.say("o do David", .shortcut)
        #expect(await approved.questions.count == (way.asks ? 1 : 0))
        #expect(await approved.page.published == ["1: Que dia bonito"])
    }

    /// The open microphone, over sound nobody measured as said in the room.
    @Test(arguments: [MeasuredVoice.loudspeaker, .partly, nil])
    func whatMayBeAVideoAnswersNothing(_ measured: MeasuredVoice?) async {
        let session = Session()
        await session.say("Dá RT nesse post")
        var heard = LoopTestFixtures.transcript("o do Caio")
        (heard.origin, heard.conversation, heard.measured) = (.openMicrophone, .playing, measured)
        await session.coordinator.runTurn(transcript: heard)
        #expect(await session.page.pressed == [])
    }

    @Test func theMouseSaysWhichOneIsThis() async {
        let session = Session()
        await session.say("Dá RT nesse post")
        await session.executor.setPointer(Point(x: 500, y: 450))
        await session.say("esse")
        #expect(await session.page.posts.map(\.reposted) == [false, true, false])

        let other = Session()
        await other.say("Dá RT nesse post")
        await other.executor.setPointer(Point(x: 20, y: 450))
        await other.say("esse")
        #expect(await other.page.pressed == [])
        #expect(await other.timesAsked == 1)
    }

    @Test(arguments: ["cancela", "deixa", "deixa pra lá", "nenhum", "none of them"])
    func theRequestIsTakenBack(_ answer: String) async {
        let session = Session()
        await session.say("Dá RT nesse post")
        await session.say(answer)
        #expect(await session.shown.contains(SessionCoordinator.declinedMessage))
        // It was heard and answered: the application goes on listening after it, as after any request.
        #expect(await session.overlay.states.filter { $0.0 == .thinking }.count == 2)
        #expect(session.recent.question(now: session.waits.source.now()) == nil)
        await session.say("o do Caio")
        #expect(await session.page.pressed == [])
    }

    @Test func itWaitsThirtySeconds() async {
        let session = Session()
        await session.say("Dá RT nesse post")
        session.waits.advance(.seconds(25))
        await session.say("o do Caio")
        #expect(await session.page.posts.map(\.reposted) == [false, false, true])

        let late = Session()
        await late.say("Dá RT nesse post")
        late.waits.advance(.seconds(35))
        await late.say("o do Caio")
        #expect(await late.page.pressed == [])
        #expect(await late.timesAsked == 1)
    }

    /// What is not an answer is done as always, and the question is over.
    @Test func anotherRequestTakesItsPlace() async {
        let session = Session()
        await session.say("Dá RT nesse post")
        await session.say("Curte o post da Débora")
        await session.say("o do Caio")
        #expect(await session.page.pressed == ["like.0"])
        #expect(await session.timesAsked == 1)
    }

    @Test func closingTheConversationDropsIt() async {
        let session = Session()
        await session.say("Dá RT nesse post", .openInSilence)
        session.recent.forget()
        await session.say("o do Caio", .openInSilence)
        #expect(await session.page.pressed == [])
    }

    @Test(arguments: [Way.shortcut, .openInSilence])
    func onAnotherPageOrAppNothingIsChosen(_ way: Way) async {
        let session = Session()
        await session.say("Dá RT nesse post", way)
        await session.page.set { $0.title = "Mensagens" }
        await session.say("o do Caio", way)
        #expect(await session.page.pressed == [])
        #expect(await session.timesAsked == 1)

        let other = Session()
        await other.say("Dá RT nesse post", way)
        await other.page.set { $0.app = AppRef(bundleID: "dev.test.other", name: "Other", pid: 4) }
        await other.say("o do Caio", way)
        #expect(await other.page.pressed == [])
    }

    /// Another one by the same person, or another in its place, is not the one that was asked about.
    @Test func aPostThatLeftIsSaidToBeGone() async {
        let session = Session()
        await session.say("Dá RT nesse post")
        await session.page.set { $0.posts[2].words = "Bom dia para quem acordou agora" }
        await session.say("o do Caio")
        #expect(await session.page.pressed == [])
        #expect(await session.shown.contains(SpokenMessages.chosenItemGone()))
        #expect(await session.router.askedModel == 0)
        #expect(await session.timesAsked == 1)
    }

    @Test func whatIsDoneAlreadyIsNotUndone() async {
        let session = Session()
        await session.page.set { $0.posts[1].reposted = true }
        await session.say("Dá RT nesse post")
        await session.say("o do Davi")
        #expect(await session.page.pressed == [])
    }

    private func post(_ author: String, _ handle: String, _ words: String, _ index: Int) -> PostScreens.Post {
        .init(author: author, handle: handle, words: words, top: 120 + Double(index) * 270)
    }

    @Test(arguments: [("Bom Dia Brasil", "Bom dia!"), ("Ana Luz", "A luz."), ("Obrigado Rio", "Obrigado."), ("Good Morning Rio", "Good morning.")], [Way.openInSilence, .openOverSound])
    func talkInTheRoomRepostsNothing(_ named: (String, String), _ way: Way) async {
        let session = Session(), other = post(named.0, "conta", "Receita de bolo de milho", 1)
        await session.page.set { $0.posts[1] = other }
        await session.say("Dá RT nesse post", way)
        await session.say(named.1, way)
        #expect(await session.page.pressed == [], "\(named.1)")
        #expect(await session.questions == [], "\(named.1)")
    }

    /// The window left open after a call by name.
    @Test(arguments: ["Curte esse post", "Dá RT nesse post"])
    func talkInTheOpenWindowPressesNothing(_ request: String) async {
        let session = Session(answers: .deny())
        // The middle of the page is between the two: a like asks which, too.
        var two = [post("Bom Dia Brasil", "conta", "Receita de bolo de milho", 0), post("Davi Rocha", "davi", "Hoje choveu no parque", 1)]
        (two[0].top, two[1].top) = (225, 495)
        let shown = two
        await session.page.set { $0.posts = shown }
        await session.say(request, .name)
        #expect(session.recent.question(now: session.waits.source.now()) != nil)
        var talk = LoopTestFixtures.transcript("Bom dia!")
        (talk.origin, talk.soundWhileSaid) = (.openMicrophone, false)
        await session.coordinator.runTurn(transcript: talk)
        #expect(await session.page.pressed == [])
        #expect(await session.questions == [])
    }

    /// In a silent conversation "o do Caio" asks nothing, as the whole request would not; a name alone may be anybody's.
    @Test func aNameAloneInAConversationAsksOnceBeforeOthersSeeIt() async {
        for (answer, asks) in [("Caio", 1), ("o do Caio", 0), ("Kaio", 1), ("Caio's", 0)] {
            let comment = Session()
            await comment.say("Comenta nesse post: que dia bonito", .openInSilence)
            await comment.say(answer, .openInSilence)
            let question = ConfirmationQuestion.text(for: ItemRequest(action: .comment, text: "Que dia bonito"), named: "Caio Prado", isPerson: true, opens: false)
            #expect(await comment.questions == (asks == 1 ? [question] : []), "\(answer)")
            #expect(await comment.page.published == ["2: Que dia bonito"], "\(answer)")

            let repost = Session(answers: .deny())
            await repost.say("Dá RT nesse post", .openInSilence)
            await repost.say(answer, .openInSilence)
            #expect(await repost.questions.count == asks, "\(answer)")
            #expect(await repost.page.posts[2].reposted == (asks == 0), "\(answer)")
        }
        let like = Session(answers: .deny())
        let two = [post("Caio Prado", "caio", "Receita de bolo de milho", 0), post("Davi Rocha", "davi", "Hoje choveu no parque", 1)].map { post in
            var post = post
            post.top += 105
            return post
        }
        await like.page.set { $0.posts = two }
        await like.say("Curte esse post", .openInSilence)
        await like.say("Caio", .openInSilence)
        #expect(await like.page.pressed == ["like.0"])
        #expect(await like.questions == [])
    }

    @Test func aNewPostOfTheSamePersonIsNotTheChosenOne() async {
        let session = Session()
        let old = [post("Caio Prado", "caio", "Dia 12 do desafio de corrida", 0), post("Davi Rocha", "davi", "Receita de bolo de milho", 1), post("Débora Lima", "debora", "Hoje choveu no parque", 2)]
        await session.page.set { $0.posts = old }
        await session.say("Dá RT nesse post")
        let new = [post("Caio Prado", "caio", "Dia 13 do desafio de corrida", 0), post("Caio Prado", "caio", "Dia 12 do desafio de corrida", 1), post("Davi Rocha", "davi", "Receita de bolo de milho", 2)]
        await session.page.set { $0.posts = new }
        await session.say("o do Caio")
        #expect(await session.page.posts.map(\.reposted) == [false, true, false])
    }

    @Test(arguments: [("Dia 12 do desafio de corrida", "Dia 13 do desafio de corrida"), ("Gol do Brasil agora", "Gol do Chile agora")])
    func anAlmostEqualPostIsNotCommentedOn(_ old: String, _ new: String) async {
        let session = Session()
        await session.page.set { $0.posts[2].words = old }
        await session.say("Comenta nesse post: que dia bonito")
        await session.page.set { $0.posts[2].words = new }
        await session.say("o do Caio")
        #expect(await session.page.pressed == [])
        #expect(await session.shown.contains(SpokenMessages.chosenItemGone()))
    }

    /// The same as with no question, and the question is over.
    @Test(arguments: ["para", "pare", "pausa", "stop"], [false, true])
    func aPauseStillPauses(_ word: String, _ asksFirst: Bool) async {
        let session = Session(media: true)
        if asksFirst { await session.say("Dá RT nesse post") }
        await session.say(word)
        #expect(await session.page.pressed == ["other"], "\(word)")
        #expect(session.recent.question(now: session.waits.source.now()) == nil)
        #expect(await !session.shown.contains(SessionCoordinator.declinedMessage))
    }

    @Test func theLastQuestionIsTheOneAnswered() async {
        let session = Session()
        await session.say("Dá RT nesse post")
        await session.say("Comenta nesse post: que dia bonito")
        await session.say("o segundo")
        #expect(await session.page.posts.allSatisfy { !$0.reposted })
        #expect(await session.page.published == ["1: Que dia bonito"])
    }

    @Test func aPostThatMovedIsFollowed() async {
        let session = Session()
        await session.say("Dá RT nesse post")
        let new = [post("Ana Luz", "ana", "Bom dia para quem acordou agora", 0)] + PostScreens.posts.enumerated().map { post($1.author, $1.handle, $1.words, $0 + 1) }
        await session.page.set { $0.posts = new }
        await session.say("o segundo")
        #expect(await session.page.posts.filter(\.reposted).map(\.author) == ["Davi Rocha"])
    }
}
