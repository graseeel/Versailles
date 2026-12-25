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
    /// A stopped one keeps its buttons in sight, and only one that plays puts them away, as the player of the browser does.
    var showsWhenStopped = false
    /// Its buttons are about to go: they are read, and no longer there for the press.
    var leaving: Int?
    /// Those that are no longer on the page, as when it is scrolled.
    var gone: Set<Int> = []
    /// Those whose buttons are always there, as those of a picture that moves, and those that never show them away from the pointer.
    var alwaysShown: Set<Int> = []
    var shyOnes: Set<Int> = []
    /// Those that show no button at all, also under the pointer.
    var bareOnes: Set<Int> = []
    /// Another tab says that it sounds.
    var tabSounds = false
    /// The pointer rests there and the buttons went away, until it moves.
    var resting: Int?
    /// Those that play only while the pointer is on them, and the second that each one says it is at.
    var playsUnderThePointer: Set<Int> = []
    var seconds: [Int: Int] = [:]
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

    /// Whether what it acts on is still there.
    func run(_ action: Action) -> Bool {
        if case let .performElementAction(id, _) = action, let index = leaving, PostScreens.name(id).hasSuffix(".\(index)") {
            leaving = nil
            return false
        }
        act(action)
        return true
    }

    private func act(_ action: Action) {
        switch action {
        case let .moveMouse(point):
            (hover, resting) = (video(at: point), nil)
            playing.subtract(playsUnderThePointer)
            if let hover, playsUnderThePointer.contains(hover) { playing.insert(hover) }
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
        case ScreenIntentResolver.mediaKey: done.append("key")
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
        let nodes = posts.enumerated().filter { !gone.contains($0.offset) }.map { index, post -> PostScreens.Node in
            var node = PostScreens.article(index, post)
            guard videos.contains(index) else { return node }
            let frame = Self.frame(post)
            var kids = [PostScreens.group("video.\(index)", frame, label: "Vídeo incorporado", subrole: "AXEmptyGroup", [])]
            let isShown = hover == index && resting != index || leaving == index || alwaysShown.contains(index)
                || showsWhenStopped && !playing.contains(index) && !shyOnes.contains(index)
            if isShown, let second = seconds[index] {
                kids.append(PostScreens.text("time.\(index)", "0:0\(second) / 0:30", at: 560, frame.maxY - 35))
            }
            if isShown, !isBare, !bareOnes.contains(index) {
                kids += [
                    PostScreens.button("play.\(index)", playing.contains(index) ? "Pausar" : "Reproduzir", at: 430, frame.maxY - 35),
                    PostScreens.button("sound.\(index)", silent.contains(index) ? "Ativar som" : "Desativar som", at: 500, frame.maxY - 35),
                    PostScreens.button("full.\(index)", "Tela cheia", at: 700, frame.maxY - 35),
                ]
            }
            node.kids.append(PostScreens.group("player.\(index)", frame, kids))
            return node
        }
        var screen = PostScreens.screen("Página inicial", nodes, generation: generation)
        if tabSounds { screen.elements.append(Screens.element("tab", .tab, "Rádio - Reproduzindo áudio", Rect(x: 0, y: 0, width: 200, height: 30))) }
        return screen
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
    private final class Mouse: @unchecked Sendable { weak var executor: FakeStepExecutor? }

    private struct Sound: MediaPlaybackProbing {
        let playing: Bool?
        func isAudioPlaying() async -> Bool? { playing }
        func isAnySoundPlaying() async -> Bool? { playing }
    }

    private struct Session {
        let feed = Feed()
        let overlay = LoopFakeOverlay(confirmationBehavior: .approve())
        let router = Router()
        let recent = RecentRequest()
        let waits = ShortWaits()
        let executor: FakeStepExecutor
        let coordinator: SessionCoordinator

        init(sound: Bool? = nil) {
            let feed = feed, mouse = Mouse()
            executor = FakeStepExecutor(customHandler: { step in
                guard await feed.run(step.action) else {
                    return ActionExecutionResult(step: step, outcome: .failed(reason: "it is no longer there"), duration: .zero, effectApplied: false, targetChanged: true)
                }
                if case let .moveMouse(point) = step.action { await mouse.executor?.setPointer(point) }
                return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            })
            coordinator = SessionCoordinator(
                dependencies: SessionCoordinator.Dependencies(
                    router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor,
                    observer: feed, voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(), mediaPlayback: Sound(playing: sound), recentRequest: recent),
                configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)),
                timeSource: waits.source)
            mouse.executor = executor
        }

        func say(_ text: String) async { await coordinator.runTurn(transcript: LoopTestFixtures.asked(text)) }
        /// The person leaves the mouse on the video of a post.
        func leaveTheMouse(on index: Int) async {
            await feed.set { $0.hover = index }
            await executor.setPointer(Feed.frame(feed.posts[index]).center)
        }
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
        ("Coloca o vídeo do Caio", "play 2"), ("Bota o vídeo da Débora aí pra mim", "play 0"), ("Põe o vídeo de baixo", "play 2"), ("Ei, coloca aí o vídeo do Caio Prado", "play 2"),
        ("Você pode colocar o vídeo que fala do telescópio?", "play 2"), ("Bote o segundo vídeo, por favor", "play 2"), ("Put on the video by Caio", "play 2"),
        ("Can you put Débora's video on?", "play 0"), ("Put on the bottom video", "play 2"),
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

    /// The one that plays put its buttons away, and those in sight are of the ones that are stopped, one of them with the mouse on it: it is
    /// looked at first, and its own button is pressed.
    @Test(arguments: [
        "Coloque esse vídeo em tela cheia.", "Coloca em tela cheia", "Põe esse vídeo na tela toda", "Bota o vídeo em tela cheia aí pra mim", "Make this video full screen",
    ], [Int?.none, 0, 2])
    func theOneThatPlaysWithItsButtonsAway(_ said: String, _ mouse: Int?) async {
        for index in [0, 2] {
            let session = Session()
            await session.feed.set { ($0.showsWhenStopped, $0.playing) = (true, [index]) }
            if let mouse { await session.leaveTheMouse(on: mouse) }
            await session.say(said)
            #expect(await session.feed.done == ["full \(index)"], "\(said) \(index)")
            #expect(await session.router.askedModel == 0, "\(said)")
            #expect(await session.clicks == 1, "\(said)")
        }
    }

    @Test func itsSoundAndItsPauseToo() async {
        let session = Session()
        await session.feed.set { ($0.showsWhenStopped, $0.playing) = (true, [2]) }
        await session.say("Liga o som desse vídeo")
        await session.say("Pausa esse vídeo")
        #expect(await session.feed.done == ["unmute 2", "pause 2"])
        #expect(await session.router.askedModel == 0)
    }

    /// The buttons went away between the reading and the press: the pointer brings them back, and nobody asks a model.
    @Test(arguments: [("Pausa o vídeo de baixo", "pause 2"), ("Pausa esse vídeo", "pause 2"), ("Coloca o vídeo do Caio em tela cheia", "full 2"), ("Put this video in full screen", "full 2")])
    func theButtonsThatWereLeaving(_ said: String, _ done: String) async {
        let session = Session()
        await session.feed.set { ($0.showsWhenStopped, $0.playing, $0.leaving) = (true, [2], 2) }
        await session.say(said)
        #expect(await session.feed.done == [done], "\(said)")
        #expect(await session.router.askedModel == 0, "\(said)")
    }

    /// Looked at, it does not play: the page shows the buttons only under the mouse. Then it is the one the person pointed at, or the most in sight.
    @Test func oneThatOnlySeemedToPlay() async {
        for (said, mouse, done) in [("Coloca esse vídeo em tela cheia", 0, "full 0"), ("Coloca esse vídeo em tela cheia", 2, "full 2"), ("Coloca o vídeo em tela cheia", 2, "full 0")] {
            let session = Session()
            await session.leaveTheMouse(on: mouse)
            await session.say(said)
            #expect(await session.feed.done == [done], "\(said) \(mouse)")
            #expect(await session.router.askedModel == 0, "\(said)")
        }
    }

    /// The mouse rests on a video that plays, its buttons gone, and beside it a picture that moves shows its own all the time.
    @Test(arguments: [
        ("Pausa esse vídeo", "pause 0"), ("Para esse vídeo", "pause 0"), ("Pause this video", "pause 0"), ("Coloca esse vídeo em tela cheia", "full 0"),
        ("Tira o som desse vídeo", "mute 0"),
    ])
    func theOneUnderTheMouseComesBeforeOneThatAlwaysShowsItsButtons(_ said: String, _ done: String) async {
        let session = Session()
        await session.leaveTheMouse(on: 0)
        await session.feed.set { ($0.playing, $0.silent, $0.alwaysShown, $0.resting) = ([0, 2], [2], [2], 0) }
        await session.say(said)
        #expect(await session.feed.done == [done], "\(said)")
        #expect(await session.router.askedModel == 0, "\(said)")
    }

    /// With the mouse on none of them and nothing heard, the one that tells that it plays is the one.
    @Test(arguments: [false, nil] as [Bool?])
    func withTheMouseElsewhereTheOneThatTellsIsTheOne(sound: Bool?) async {
        let session = Session(sound: sound)
        await session.feed.set { ($0.playing, $0.alwaysShown) = ([0, 2], [2]) }
        await session.say("Pausa esse vídeo")
        #expect(await session.feed.done == ["pause 2"])
    }

    /// One is heard, its buttons gone, and beside it a picture that moves in silence offers to stop all the time: what is heard stops.
    @Test(arguments: ["Pausa o vídeo", "Para o vídeo", "Dá pause no vídeo", "Pausa o vídeo aí, por favor", "Pause the video", "Pausa esse vídeo", "Para esse vídeo aí", "Pause this video"])
    func whatIsHeardIsWhatStops(_ said: String) async {
        for (heard, silent, isAllInSight) in [(0, 2, false), (2, 0, false), (0, 2, true), (2, 0, true)] {
            let session = Session(sound: true)
            await session.feed.set { ($0.playing, $0.silent, $0.alwaysShown) = ([0, 2], [silent], isAllInSight ? [0, 2] : [silent]) }
            await session.say(said)
            #expect(await session.feed.done == ["pause \(heard)"], "\(said) \(isAllInSight)")
            #expect(await session.router.askedModel == 0, "\(said)")
        }
    }

    /// What is heard is of none of the others: the silent one is all there is to stop.
    @Test(arguments: ["Pausa o vídeo", "Pausa esse vídeo", "Pause the video"])
    func theSilentOneStopsWhenItIsAllThereIs(_ said: String) async {
        for isAlone in [true, false] {
            let session = Session(sound: true)
            await session.feed.set {
                ($0.playing, $0.silent, $0.alwaysShown) = ([2], [2], [2])
                if isAlone { $0.videos = [2] }
            }
            await session.say(said)
            #expect(await session.feed.done == ["pause 2"], "\(said) \(isAlone)")
            #expect(await session.router.askedModel == 0, "\(said)")
        }
    }

    /// "Esse", with the mouse on the picture that moves, is that one, whatever is heard. "O vídeo" points at nothing.
    @Test(arguments: [("Pausa esse vídeo", "pause 2"), ("Pause this video", "pause 2"), ("Pausa o vídeo", "pause 0")])
    func theSilentOneUnderTheMouse(_ said: String, _ done: String) async {
        let session = Session(sound: true)
        await session.leaveTheMouse(on: 2)
        await session.feed.set { ($0.playing, $0.silent, $0.alwaysShown) = ([0, 2], [2], [2]) }
        await session.say(said)
        #expect(await session.feed.done == [done], "\(said)")
    }

    /// It shows no button even with the pointer on it: the media key reaches what is heard, unless that is another tab.
    @Test(arguments: [(false, "key"), (true, "pause 2")])
    func theKeyReachesTheOneThatNeverShowsItsButtons(tabSounds: Bool, done: String) async {
        for said in ["Pausa o vídeo", "Pausa esse vídeo"] {
            let session = Session(sound: true)
            await session.feed.set { ($0.playing, $0.silent, $0.alwaysShown, $0.bareOnes, $0.tabSounds) = ([0, 2], [2], [2], [0], tabSounds) }
            await session.say(said)
            #expect(await session.feed.done == [done], "\(said)")
            #expect(await session.router.askedModel == 0, "\(said)")
        }
    }

    /// Looked at, it plays only because the pointer was brought to it: the one the person pointed at is still the one. One that was playing
    /// already says a later time.
    @Test(arguments: [("Coloca esse vídeo em tela cheia", 0), ("Put this video in full screen", 0), ("Coloca esse vídeo em tela cheia", 9)])
    func whatThePointerBroughtToLifeWasNotPlaying(_ said: String, _ second: Int) async {
        let session = Session()
        await session.leaveTheMouse(on: 0)
        await session.feed.set {
            ($0.showsWhenStopped, $0.shyOnes, $0.seconds) = (true, [2], [2: second])
            if second == 0 { $0.playsUnderThePointer = [2] } else { $0.playing = [2] }
        }
        await session.say(said)
        #expect(await session.feed.done == [second == 0 ? "full 0" : "full 2"], "\(said) \(second)")
        #expect(await session.router.askedModel == 0, "\(said)")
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
    @Test(arguments: ["Dá play no vídeo da Marina", "Toca o vídeo do Davi", "Coloca o vídeo da Marina", "Bota o vídeo do Davi", "Put on the video by Marina"])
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

    /// The other one was so already, by the person's own hand: nothing is pressed there, what the wrong one got comes off all the same, and both are said.
    @Test(arguments: [
        ("Curte o post do Davi", "Não, o de baixo"), ("Dá um like no post do Davi", "Não, era o do Caio"), ("Curte o do Davi", "Não, o que fala do telescópio"),
        ("Like the post by Davi", "No, the bottom one"), ("Give the post by Davi a like", "No, I meant Caio's"),
        ("Salva o post do Davi", "Não, o terceiro"), ("Guarda o post do Davi nos favoritos", "Não, eu queria o do Caio"), ("Bookmark the post by Davi", "No, the third one"),
    ])
    func theWrongOneIsTakenBackAllTheSame(_ first: String, _ said: String) async {
        let session = Session()
        await session.feed.set { ($0.posts[2].liked, $0.posts[2].saved) = (true, true) }
        await session.say(first)
        let isALike = await session.feed.posts[1].liked
        await session.say(said)
        #expect(await session.feed.done == (isALike ? ["like 1", "unlike 1"] : ["save 1", "unsave 1"]), "\(said)")
        #expect(await session.shown.last == localizedText(
            "O post de Caio Prado já estava \(isALike ? "curtido" : "salvo"). Desfiz no de Davi Rocha.",
            "The post by Caio Prado was already \(isALike ? "liked" : "saved"). I undid the one by Davi Rocha."), "\(said)")
        #expect(await session.router.askedModel == 0)
    }

    /// The same for what was taken off: the like of the wrong one is given back.
    @Test func aLikeTakenOffTheWrongOneIsGivenBack() async {
        let session = Session()
        await session.feed.set { $0.posts[1].liked = true }
        await session.say("Descurte o post do Davi")
        await session.say("Não, o de baixo")
        #expect(await session.feed.done == ["unlike 1", "like 1"])
        #expect(await session.shown.last == localizedText(
            "O post de Caio Prado não estava curtido. Desfiz no de Davi Rocha.", "The post by Caio Prado wasn't liked. I undid the one by Davi Rocha."))
    }

    /// Both had it from the person: nothing is pressed, in either. The one the correction left alone is not taken from by the next one.
    @Test func whatThePersonLikedIsNeverTakenBack() async {
        let both = Session()
        await both.feed.set { ($0.posts[1].liked, $0.posts[2].liked) = (true, true) }
        await both.say("Curte o post do Davi")
        await both.say("Não, o de baixo")
        #expect(await both.feed.done.isEmpty)
        let back = Session()
        await back.feed.set { $0.posts[2].liked = true }
        await back.say("Curte o post do Davi")
        await back.say("Não, o de baixo")
        await back.say("Não, o de cima")
        #expect(await back.feed.done == ["like 1", "unlike 1", "like 1"])
        #expect(await back.router.askedModel == 0)
    }

    /// The wrong one left the page, and what it got may still be there: that is said, since nobody else would.
    @Test(arguments: [true, false])
    func whatCouldNotBeTakenBackIsSaid(_ isSoAlready: Bool) async {
        let session = Session()
        await session.feed.set { $0.posts[2].liked = isSoAlready }
        await session.say("Curte o post do Davi")
        await session.feed.set { $0.gone = [1] }
        await session.say("Não, o do Caio")
        #expect(await session.feed.done == (isSoAlready ? ["like 1"] : ["like 1", "like 2"]))
        let told = await session.shown.last
        #expect(told?.hasSuffix(localizedText("Não consegui desfazer no de Davi Rocha.", "I couldn't undo the one by Davi Rocha.")) == true)
        #expect(told?.contains("Caio Prado") == true)
    }

    /// The person took it off the wrong one meanwhile: there is nothing to take back, nor to tell of it.
    @Test func whatWasUndoneByHandIsNotDoneAgain() async {
        let session = Session()
        await session.feed.set { $0.posts[2].liked = true }
        await session.say("Curte o post do Davi")
        await session.feed.set { $0.posts[1].liked = false }
        await session.say("Não, o de baixo")
        #expect(await session.feed.done == ["like 1"])
        #expect(await !session.shown.contains { $0.lowercased().contains(localizedText("desf", "undo")) })
    }

    @Test func whatIsSaidOfBoth() throws {
        let like = ItemRequest(action: .like), unlike = ItemRequest(action: .like, undoes: true), photo = ItemRequest(action: .save, thing: .photo)
        func so(_ request: ItemRequest, _ language: String) -> String {
            SpokenMessages.itemWasAlreadySo(request, request.item(named: "Ana Prado", isPerson: true, portuguese: language == "pt-BR"), preferredLanguages: [language])
        }
        #expect(so(like, "pt-BR") == "O post de Ana Prado já estava curtido." && so(like, "en-US") == "The post by Ana Prado was already liked.")
        #expect(so(unlike, "pt-BR") == "O post de Ana Prado não estava curtido." && so(unlike, "en-US") == "The post by Ana Prado wasn't liked.")
        #expect(so(photo, "pt-BR") == "A foto de Ana Prado já estava salva." && so(photo, "en-US") == "The photo by Ana Prado was already saved.")
        func back(_ wrong: String, _ isUndone: Bool, _ language: String) -> String { SpokenMessages.itemTakenBack(from: wrong, isUndone: isUndone, preferredLanguages: [language]) }
        #expect(back("Davi", true, "pt-BR") == "Desfiz no de Davi." && back("Davi", true, "en-US") == "I undid the one by Davi.")
        #expect(back("", true, "pt-BR") == "Desfiz no outro." && back("", false, "en-US") == "I couldn't undo the other one.")
        #expect(back("Davi", false, "pt-BR") == "Não consegui desfazer no de Davi.")
    }

    /// Two of the others have what was said: that is a doubt, and which one is asked. The one that was denied loses it at once.
    @Test(arguments: [
        ("Não, o que fala do jogo", "o do Caio", 2), ("Não, era o sobre o jogo", "o de cima", 0), ("Não, o que tem o jogo", "o segundo", 2),
        ("No, the one about the jogo", "the first one", 0), ("No, I meant the one that mentions jogo", "Caio's", 2), ("Não, o outro", "o de baixo", 2),
    ])
    func twoThatFitAreAsked(_ said: String, _ answer: String, _ chosen: Int) async {
        let session = Session()
        await session.feed.set { ($0.posts[0].words, $0.posts[2].words) = ("O jogo de ontem só acabou nos pênaltis", "Quem mais ficou sem voz no jogo?") }
        await session.say("Curte o post do Davi")
        await session.say(said)
        #expect(await session.feed.done == ["like 1", "unlike 1"], "\(said)")
        #expect(await session.shown.last == localizedText(
            "Desfiz no de Davi Rocha. Qual: o de Débora Lima ou o de Caio Prado?", "I undid the one by Davi Rocha. Which one: the one by Débora Lima or the one by Caio Prado?"), "\(said)")
        await session.say(answer)
        #expect(await session.feed.done == ["like 1", "unlike 1", "like \(chosen)"], "\(said)")
        #expect(await session.router.askedModel == 0, "\(said)")
    }

    /// Two by the same person are told apart by their place, and with none chosen nothing more is pressed.
    @Test func twoByTheSamePersonAreAskedByTheirPlace() async {
        for (answer, done) in [("o segundo", ["like 1", "unlike 1", "like 2"]), ("nenhum", ["like 1", "unlike 1"])] {
            let session = Session()
            await session.feed.set { ($0.posts[0].author, $0.posts[0].handle) = ("Caio Prado", "caio") }
            await session.say("Curte o post do Davi")
            await session.say("Não, o do Caio")
            await session.say(answer)
            #expect(await session.feed.done == done, "\(answer)")
        }
    }

    /// Of two by the same person, the one that was not done is the only other one.
    @Test func theOtherByTheSamePersonIsNoDoubt() async {
        let session = Session()
        await session.feed.set { ($0.posts[1].author, $0.posts[1].handle) = ("Caio Prado", "caio") }
        await session.say("Curte o segundo post")
        await session.say("Não, o do Caio")
        #expect(await session.feed.done == ["like 1", "like 2", "unlike 1"])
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

    /// With two others, "não, o outro" is said of anything in the room. What a post talks about is not.
    @Test func aDoubtIsOnlyAskedOfWhatIsSurelyThePosts() async throws {
        let session = Session()
        await session.feed.set { ($0.posts[0].words, $0.posts[2].words) = ("O jogo de ontem só acabou nos pênaltis", "Quem mais ficou sem voz no jogo?") }
        await session.say("Curte o post do Davi")
        let kept = try #require(session.recent.question(now: session.waits.source.now()))
        for said in ["não, o que fala do jogo", "no, the one about the jogo"] { #expect(kept.isAnswered(by: said), "\(said)") }
        for said in ["não, o outro", "no, the other one", "o que fala do jogo", "não, o jogo", "não, o que fala da chuva"] { #expect(!kept.isAnswered(by: said), "\(said)") }
    }

    /// A repost has its question, where the correction already was; nothing is kept after it.
    @Test func nothingIsKeptAfterWhatOthersSee() async {
        let session = Session()
        await session.say("Reposta o post do Davi")
        #expect(session.recent.question(now: session.waits.source.now())?.done == nil)
    }
}
