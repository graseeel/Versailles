import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// Three posts, the first and the last with a video whose buttons are there only while the pointer is over it, as most pages have them.
private actor Feed: Observer {
    var posts = PostScreens.posts
    /// Whose video plays, and whose is silent.
    var playing: Set<Int> = []
    var silent: Set<Int> = [0, 2]
    var videos: Set<Int> = [0, 2]
    var hover: Int?
    /// The controls never show up.
    var isBare = false
    /// What was done on the page, by the name of the post.
    private(set) var done: [String] = []
    private var generation = 0
    /// How many times the screen was read with its picture, which only a model looks at.
    private(set) var pictures = 0

    init() {
        (posts[0].top, posts[0].height) = (90, 330)
        (posts[1].top, posts[1].height) = (425, 130)
        (posts[2].top, posts[2].height) = (560, 330)
    }

    func set(_ change: @Sendable (isolated Feed) -> Void) { change(self) }

    static func frame(_ post: PostScreens.Post) -> Rect { Rect(x: 420, y: post.top + 80, width: 360, height: 202) }

    func run(_ action: Action) {
        switch action {
        case let .moveMouse(point): hover = video(at: point)
        case let .click(.point(point), _, _):
            guard let index = video(at: point) else { return done.append("click elsewhere") }
            toggle(index)
        case let .performElementAction(id, _):
            let parts = PostScreens.name(id).split(separator: ".").map(String.init), index = parts.last.flatMap(Int.init) ?? 0
            switch parts[0] {
            case "play": toggle(index)
            case "sound":
                silent.formSymmetricDifference([index])
                done.append("\(silent.contains(index) ? "mute" : "unmute") \(index)")
            case "full": done.append("full \(index)")
            case "like":
                posts[index].liked.toggle()
                done.append("\(posts[index].liked ? "like" : "unlike") \(index)")
            case "save":
                posts[index].saved.toggle()
                done.append("\(posts[index].saved ? "save" : "unsave") \(index)")
            default: done.append(PostScreens.name(id))
            }
        case .wait: break
        default: done.append("other")
        }
    }

    private func video(at point: Point) -> Int? { videos.first { Self.frame(posts[$0]).contains(point) } }

    private func toggle(_ index: Int) {
        playing.formSymmetricDifference([index])
        done.append("\(playing.contains(index) ? "play" : "pause") \(index)")
    }

    func snapshot() -> AccessibilitySnapshot {
        generation += 1
        let nodes = posts.enumerated().map { index, post -> PostScreens.Node in
            var node = PostScreens.article(index, post)
            guard videos.contains(index) else { return node }
            let frame = Self.frame(post)
            var kids = [PostScreens.group("video.\(index)", frame, label: "Vídeo incorporado", subrole: "AXEmptyGroup", [])]
            if hover == index, !isBare {
                kids += [
                    PostScreens.button("play.\(index)", playing.contains(index) ? "Pausar" : "Reproduzir", at: 430, frame.maxY - 35),
                    PostScreens.button("sound.\(index)", silent.contains(index) ? "Ativar som" : "Desativar som", at: 500, frame.maxY - 35),
                    PostScreens.button("full.\(index)", "Tela cheia", at: 700, frame.maxY - 35),
                ]
            }
            node.kids.append(PostScreens.group("player.\(index)", frame, kids))
            return node
        }
        return PostScreens.screen("Página inicial", nodes, generation: generation)
    }

    private func next() -> ObservationUpdate { ObservationUpdate(snapshot: snapshot(), generation: UInt64(generation)) }

    func beginActiveObservation() async {}
    func endActiveObservation() async {}
    func listenBeforeAction() async {}
    func readiness(of app: AppRef, forTyping: Bool) async -> StepReadiness? { nil }
    func currentObservation() async throws -> ObservationUpdate {
        pictures += 1
        return next()
    }
    func reobserve(after action: Action) async throws -> ObservationUpdate { next() }
    func readNow() async throws -> ObservationUpdate { next() }
}

/// Passes the loop's short waits at once.
private final class ShortWaits: @unchecked Sendable {
    private let lock = NSLock()
    private var now = ContinuousClock.now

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

/// The router of the application, and how many times the text model was asked.
private actor Router: TurnRouter, ScreenlessRouting {
    private let engine = TurnRouterEngine()
    private(set) var askedModel = 0
    /// Where a search of the web would have gone.
    private(set) var opened: [String] = []

    nonisolated func screenNeed(_ transcript: Transcript, context: RoutingContext) -> ScreenNeed { engine.screenNeed(transcript, context: context) }
    nonisolated func needsNoModel(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, context: RoutingContext) -> Bool {
        engine.needsNoModel(transcript, on: snapshot, context: context)
    }
    func warmUp() async {}
    func speculate(transcript: Transcript, context: RoutingContext) async -> PreparedRoute? { nil }
    func cancelSpeculation() async {}
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        switch try await engine.route(transcript: transcript, snapshot: context.snapshot, context: RouterSessionContext(context)) {
        case let .unableToDecide(message, _):
            // With no model connected this is where it would be asked.
            if context.snapshot.map({ VideosOnScreen($0).videos.isEmpty }) != false || VideosOnScreen.request(in: transcript) != nil { askedModel += 1 }
            return .local(steps: [], spokenReply: message)
        case let .steps(steps, _, _):
            opened += steps.compactMap { if case let .openURL(url) = $0.action { url.host } else { nil } }
            return .local(steps: steps)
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

@Suite("The video of a post, and the post that was meant", .timeLimit(.minutes(5)))
struct VideoInAPostTests {
    private struct Session {
        let feed = Feed()
        let overlay = LoopFakeOverlay(confirmationBehavior: .approve())
        let router = Router()
        let recent = RecentRequest()
        let waits = ShortWaits()
        let executor: FakeStepExecutor
        let coordinator: SessionCoordinator

        init() {
            let feed = feed
            executor = FakeStepExecutor(customHandler: { step in
                await feed.run(step.action)
                return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            })
            coordinator = SessionCoordinator(
                dependencies: SessionCoordinator.Dependencies(
                    router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor,
                    observer: feed, voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(), recentRequest: recent),
                configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)),
                timeSource: waits.source)
        }

        func say(_ text: String) async { await coordinator.runTurn(transcript: LoopTestFixtures.asked(text)) }
        var shown: [String] { get async { await overlay.states.compactMap(\.1) } }
        var clicks: Int {
            get async { await executor.executedSteps.count { step in if case .moveMouse = step.action { false } else if case .wait = step.action { false } else { true } } }
        }
    }

    /// The buttons are hidden, and the pointer brings those of the video that was said. One press, no model, and nobody's profile.
    @Test(arguments: [
        ("Dá play no vídeo do Caio", "play 2"), ("Dá play no vídeo de cima", "play 0"), ("Toca o vídeo de baixo", "play 2"), ("Coloca o vídeo do Caio em tela cheia", "full 2"),
        ("Põe o vídeo da Débora na tela toda", "full 0"), ("Deixa o vídeo de baixo em tela cheia", "full 2"), ("Liga o som do vídeo do Caio", "unmute 2"),
        ("Clica no vídeo da Débora", "play 0"), ("Clica no vídeo de baixo", "play 2"), ("Dá play no vídeo do post de baixo", "play 2"), ("Dá play no segundo vídeo", "play 2"),
        ("Dá play no vídeo que fala do telescópio", "play 2"), ("Dá play no do Caio", "play 2"), ("Play the bottom video", "play 2"), ("Put the video by Caio in full screen", "full 2"),
        ("Make the top video full screen", "full 0"), ("Dá play no post da Débora", "play 0"),
    ])
    func theVideoThatWasSaid(_ said: String, _ done: String) async {
        let session = Session()
        await session.say(said)
        #expect(await session.feed.done == [done], "\(said)")
        #expect(await session.router.askedModel == 0, "\(said)")
        #expect(await session.router.opened.isEmpty, "\(said)")
        #expect(await session.clicks == 1, "\(said)")
        #expect(await session.feed.pictures == 1, "\(said)")
    }

    /// The tree tells which video it is, and nobody waits for a model to see the page.
    @Test func theTreeIsEnough() async {
        let engine = TurnRouterEngine(), withVideos = await Feed().snapshot(), context = RoutingContext(sessionOpen: true)
        for said in ["Coloca o vídeo de baixo em tela cheia", "Dá um clique no vídeo", "Tira o som do vídeo do Caio"] {
            let asked = LoopTestFixtures.asked(said)
            #expect(engine.screenNeed(asked, context: context) == .tree, "\(said)")
            #expect(engine.needsNoModel(asked, on: withVideos, context: context), "\(said)")
            #expect(!engine.needsNoModel(asked, on: PostScreens.feed(), context: context), "\(said)")
        }
    }

    /// With none said, the one that takes up more of the screen; with the mouse on one, "esse vídeo" is that one.
    @Test(arguments: ["Coloque esse vídeo em tela cheia.", "Coloca em tela cheia", "Make that video full screen"])
    func theOneInFrontFillsTheScreen(_ said: String) async {
        let session = Session()
        await session.feed.set { $0.posts[0].top = -190 }
        await session.say(said)
        #expect(await session.feed.done == ["full 2"], "\(said)")
        #expect(await session.router.askedModel == 0)
    }

    @Test func whatPlaysAlreadyIsNotPaused() async {
        let session = Session()
        await session.feed.set { $0.playing = [2] }
        await session.say("Dá play no vídeo do Caio")
        #expect(await session.feed.done.isEmpty)
        await session.say("Pausa o vídeo do Caio")
        #expect(await session.feed.done == ["pause 2"])
    }

    /// With no button even under the pointer, a click plays it; nothing else is guessed.
    @Test func aVideoWithNoButtons() async {
        let session = Session()
        await session.feed.set { $0.isBare = true }
        await session.say("Dá play no vídeo do Caio")
        #expect(await session.feed.done == ["play 2"])
        await session.say("Coloca o vídeo do Caio em tela cheia")
        #expect(await session.feed.done == ["play 2"])
        #expect(await session.router.askedModel == 1)
        // The model that looks for its button gets the picture.
        #expect(await session.feed.pictures == 3)
    }

    /// Nobody in sight has it: the words are what they were, and the pointer stays where it is.
    @Test(arguments: ["Dá play no vídeo da Marina", "Toca o vídeo do Davi"])
    func aVideoThatIsNotThere(_ said: String) async {
        let session = Session()
        await session.say(said)
        #expect(await session.feed.done.isEmpty, "\(said)")
        #expect(await session.feed.hover == nil, "\(said)")
    }

    /// A page about one player has no posts, and is closed as it was.
    @Test func aPlayerInNoPostIsLeftAsItWas() {
        let alone = PostScreens.screen("Oficina", [PostScreens.group("player", Rect(x: 0, y: 80, width: 960, height: 540), label: "Player de vídeo", [
            PostScreens.button("play", "Reproduzir", at: 20, 580), PostScreens.button("full", "Tela cheia", at: 900, 580),
        ])])
        #expect(VideosOnScreen(alone).videos.isEmpty)
    }

    /// "Esse vídeo" is the one under the mouse, or of the post it is on. "O vídeo" is not: nobody pointed at it.
    @Test func theMouseSaysWhichOneIsThis() async throws {
        let screen = await Feed().snapshot(), posts = await Feed().posts
        func chosen(_ said: String, _ mouse: Point) throws -> String? {
            let request = try #require(VideosOnScreen.request(in: LoopTestFixtures.asked(said)))
            return VideosOnScreen(screen).find(request, pointer: mouse).map { PostScreens.name($0.surface.id) }
        }
        let onTheVideo = Feed.frame(posts[2]).center, onThePost = Point(x: 900, y: posts[2].top + 20)
        #expect(try chosen("Coloca esse vídeo em tela cheia", onTheVideo) == "video.2")
        #expect(try chosen("Dá play no vídeo desse post", onThePost) == "video.2")
        #expect(try chosen("Coloca o vídeo em tela cheia", onTheVideo) == "video.0")
    }

    /// One article may have more than one: by its name, the one more in sight.
    @Test func ofTwoInOneArticleTheOneMoreInSight() throws {
        var article = PostScreens.article(0, PostScreens.Post(author: "Caio Prado", handle: "caio", words: "O telescópio novo", top: -300, height: 1_000))
        for (name, top) in [("edge", -60.0), ("middle", 400.0)] {
            article.kids.append(PostScreens.group(name, Rect(x: 420, y: top, width: 360, height: 202), label: "Vídeo", []))
        }
        let videos = VideosOnScreen(PostScreens.screen("Notícia", [article]))
        #expect(videos.videos.count == 2)
        #expect(videos.find(VideoRequest(.play, .of(["caio"]))).map { PostScreens.name($0.surface.id) } == "middle")
    }

    /// Two of them in no post are chosen from all the same: by their place, or the one that plays.
    @Test func ofTwoPlayersInNoPostOneIsChosen() throws {
        func player(_ index: Int, _ top: Double, plays: Bool = false) -> PostScreens.Node {
            PostScreens.group("player.\(index)", Rect(x: 100, y: top, width: 600, height: 338), label: "Vídeo", [
                PostScreens.button("play.\(index)", plays ? "Pausar" : "Reproduzir", at: 110, top + 300), PostScreens.button("full.\(index)", "Tela cheia", at: 630, top + 300),
            ])
        }
        func pressed(_ said: String, _ nodes: [PostScreens.Node]) throws -> String? {
            let videos = VideosOnScreen(PostScreens.screen("Aula", nodes)), request = try #require(VideosOnScreen.request(in: LoopTestFixtures.asked(said)))
            guard let video = videos.find(request), case let .press(button) = videos.move(request.act, on: video) else { return nil }
            return PostScreens.name(button.id)
        }
        #expect(try pressed("Coloca o vídeo de baixo em tela cheia", [player(0, 100), player(1, 500)]) == "full.1")
        #expect(try pressed("Coloca em tela cheia", [player(0, 100), player(1, 500, plays: true)]) == "full.1")
        #expect(try pressed("Coloca em tela cheia", [player(0, 100), player(1, 800)]) == "full.0")
        #expect(try pressed("Coloca o vídeo do Caio em tela cheia", [player(0, 100), player(1, 500)]) == nil)
    }

    /// The names browsers and pages give the same buttons, with what they are of at the end.
    @Test func theButtonsByTheirNames() {
        func does(_ name: String, _ control: VideosOnScreen.Control) -> Bool {
            VideosOnScreen.does(ScreenElement(id: ElementID(rawValue: "b"), role: .button, rawRole: "AXButton", label: name, frame: Rect(x: 0, y: 0, width: 40, height: 40), app: PostScreens.app), control)
        }
        #expect(does("entrar no modo tela cheia", .fullScreen) && does("Tela cheia (f)", .fullScreen) && does("enter full screen", .fullScreen))
        #expect(does("Reproduzir este vídeo", .play) && does("Play this video", .play) && does("pausar", .pause) && does("ativar som", .unmute) && does("Mute", .mute))
        #expect(!does("Reproduzir anúncio", .play) && !does("Pausar notificações", .pause) && !does("sair do modo tela cheia", .fullScreen))
    }

    /// The pointer goes to a player that is there, not to a larger one scrolled out of the page.
    @Test func thePlayerInSightComesBeforeALargerOneOutOfIt() {
        let screen = PostScreens.screen("Aula", [
            PostScreens.group("gone", Rect(x: 100, y: -700, width: 960, height: 540), label: "Vídeo", []),
            PostScreens.group("here", Rect(x: 100, y: 200, width: 640, height: 360), label: "Vídeo", []),
        ])
        #expect(PlayerControls.player(in: screen).map { PostScreens.name($0.id) } == "here")
    }

    // MARK: - The post, and the one that was meant

    @Test func aLikeByItsPlaceIsOneClickAndSaysWhose() async {
        let session = Session()
        await session.say("Dá like no posto de baixo.")
        #expect(await session.feed.done == ["like 2"])
        #expect(await session.shown.contains { $0.contains("Caio Prado") })
        #expect(await session.router.askedModel == 0)
    }

    /// "Não, o de baixo" takes it from the one and does it on the other.
    @Test(arguments: [
        ("Não, o de baixo", ["like 1", "like 2", "unlike 1"]), ("Não, o da Débora", ["like 1", "like 0", "unlike 1"]), ("Não, o de cima.", ["like 1", "like 0", "unlike 1"]),
        ("Não, era o do Caio", ["like 1", "like 2", "unlike 1"]), ("No, the bottom one", ["like 1", "like 2", "unlike 1"]), ("Não, o terceiro", ["like 1", "like 2", "unlike 1"]),
        ("Não, o que fala do telescópio", ["like 1", "like 2", "unlike 1"]),
        ("Não, o outro de baixo", ["like 1", "like 2", "unlike 1"]),
    ])
    func anotherOneRightAfterIt(_ said: String, _ done: [String]) async {
        let session = Session()
        await session.say("Curte o post do Davi")
        await session.say(said)
        #expect(await session.feed.done == done, "\(said)")
        #expect(await session.shown.last { $0.contains("desfiz") || $0.contains("undid") }?.contains("Davi Rocha") == true, "\(said)")
        #expect(await session.router.askedModel == 0)
    }

    /// Below is below the one just done, and not at the foot of the page.
    @Test func belowIsBelowTheOneJustDone() async {
        let session = Session()
        await session.say("Curte o post da Débora")
        await session.say("Não, o de baixo")
        #expect(await session.feed.done == ["like 0", "like 1", "unlike 0"])
        await session.say("Não, o de baixo")
        #expect(await session.feed.done.suffix(2) == ["like 2", "unlike 1"])
    }

    @Test func savingIsCorrectedTheSameWay() async {
        let session = Session()
        await session.say("Salva o de cima")
        await session.say("Não, o do Caio")
        #expect(await session.feed.done == ["save 0", "save 2", "unsave 0"])
    }

    /// The one chosen was liked already, by the person: that like stays, and the other gets its own.
    @Test func whatWasAlreadyLikedIsNotTakenBack() async {
        let session = Session()
        await session.feed.set { $0.posts[1].liked = true }
        await session.say("Curte o post do Davi")
        #expect(await session.feed.done.isEmpty)
        await session.say("Não, o de baixo")
        #expect(await session.feed.done == ["like 2"])
        #expect(await session.router.askedModel == 0)
    }

    /// Without the "não" it is another request, and "o de baixo" of the last one is nobody.
    @Test(arguments: ["Curte o do Caio", "Não, obrigado", "Não", "Não, esse mesmo", "O de baixo"])
    func whatCorrectsNothing(_ said: String) async {
        let session = Session()
        await session.say("Curte o post do Davi")
        await session.say(said)
        #expect(await !session.feed.done.contains("unlike 1"), "\(said)")
    }

    /// Only the words that correct it are taken from a microphone left open, and nothing is being asked.
    @Test func theOpenMicrophoneTakesOnlyTheCorrection() async throws {
        let session = Session()
        await session.say("Curte o post do Davi")
        let kept = try #require(session.recent.question(now: session.waits.source.now()))
        for said in ["não, o de baixo", "não, o do Caio", "no, the top one"] { #expect(kept.isAnswered(by: said), "\(said)") }
        for said in ["o de baixo", "o do Caio", "não", "não, o jogo acabou", "não, amanhã eu vou", "não, Caio", "esse", "o segundo"] { #expect(!kept.isAnswered(by: said), "\(said)") }
        #expect(await session.coordinator.isAsking == false)
    }

    /// A repost has its question, where the correction already was; nothing is kept after it.
    @Test func nothingIsKeptAfterWhatOthersSee() async {
        let session = Session()
        await session.say("Reposta o post do Davi")
        #expect(session.recent.question(now: session.waits.source.now())?.done == nil)
    }
}
