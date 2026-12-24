import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

private struct Sound: MediaPlaybackProbing {
    let playing: Bool?
    func isAudioPlaying() async -> Bool? { playing }
    func isAnySoundPlaying() async -> Bool? { playing }
}

private struct Apps: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        name.lowercased() == "mail" ? FastPathApplication(displayName: "Mail", bundleID: "com.apple.mail") : nil
    }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
}

/// A request over a made-up screen. `revealed`: what shows once the pointer moved over the player.
private struct Scene {
    let coordinator: SessionCoordinator
    let executor: FakeStepExecutor
    let overlay = LoopFakeOverlay()
    let recent = RecentRequest()
    let time = ManualTimeSource()

    static let window = Screens.element("w", .window, "Vídeo", Rect(x: 0, y: 0, width: 960, height: 540))
    static let time0 = Screens.element("t", .staticText, "1:00 / 10:00", Rect(x: 100, y: 580, width: 80, height: 14))
    static let picture = Screens.element("pic", .image, "Praia", Rect(x: 0, y: 80, width: 960, height: 540))
    static let page = [Screens.element("a", .link, "Notícias", Rect(x: 20, y: 90, width: 100, height: 20)),
                       Screens.button("next", "Avançar")]

    init(_ elements: [ScreenElement], revealed: [ScreenElement]? = nil, router: any TurnRouter = TurnRouterEngine(),
         apps: (any FastPathApplicationResolving)? = nil) {
        let observer = FakeObserver(snapshot: Screens.snapshot(elements))
        let after = revealed.map { Screens.snapshot($0) }
        executor = FakeStepExecutor(customHandler: { step in
            if case .moveMouse = step.action, let after { await observer.setSnapshot(after) }
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
        })
        coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: router, gate: FakeStepGate(), executor: executor, observer: observer, voice: FakeVoiceIO(), overlay: overlay,
                journal: ActionJournal(), eventBus: EventBus(), mediaPlayback: Sound(playing: false), recentRequest: recent),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)), applicationResolver: apps, timeSource: time.source)
    }

    func say(_ text: String, origin: RequestOrigin = .shortcut, soundWhileSaid: Bool? = false, measured: MeasuredVoice? = nil) async {
        let now = Date()
        var said = Transcript(
            id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "apple-speech", origin: origin,
            soundWhileSaid: soundWhileSaid)
        said.measured = measured
        await coordinator.runTurn(transcript: said)
    }

    var clicks: [Point] {
        get async { await executor.executedSteps.compactMap { if case let .click(.point(point), _, _) = $0.action { point } else { nil } } }
    }
}

@Suite("Words for a player, on a screen with one and without", .timeLimit(.minutes(5)))
struct PlayerRequestLoopTests {
    private static let player = [Screens.player, Screens.bar, Scene.time0]

    private static func model() -> FakeTurnRouter { FakeTurnRouter { _, _ in .local(steps: []) } }

    @Test(arguments: ["Vai pro meio.", "vai pra metade", "coloca no meio", "go to the middle"])
    func theMiddleIsAClickOnTheBar(text: String) async {
        let scene = Scene(Self.player)
        await scene.say(text)
        #expect(await scene.clicks == [Point(x: 470, y: 593)])
    }

    @Test(arguments: [("Pula 10.", 124.5), ("skip 10", 124.5), ("volta 15", 87.5), ("avança 30", 155)])
    func aNumberIsSeconds(text: String, x: Double) async {
        let scene = Scene(Self.player)
        await scene.say(text)
        let clicks = await scene.clicks
        #expect(clicks.count == 1)
        // 900 points of bar for 600 seconds, from second 60.
        #expect(abs((clicks.first?.x ?? 0) - x) < 1.6, "\(clicks)")
    }

    @Test func hiddenControlsAreBroughtBackFirst() async {
        let scene = Scene([Screens.player], revealed: Self.player)
        await scene.say("vai pro meio")
        #expect(await scene.clicks == [Point(x: 470, y: 593)])
    }

    @Test("with no player the request goes on as it was said", arguments: ["vai pro meio", "pula 10", "volta 15", "go to the middle"])
    func withNoPlayer(text: String) async {
        let router = Self.model(), scene = Scene(Scene.page, router: router)
        await scene.say(text)
        #expect(await router.routedTranscripts.map(\.text) == [text])
    }

    @Test("a picture has the shape of a video, and no controls", arguments: ["vai pro meio", "pula 10"])
    func aPictureIsNoPlayer(text: String) async {
        let router = Self.model(), scene = Scene([Scene.picture], router: router)
        await scene.say(text)
        #expect(await router.routedTranscripts.map(\.text) == [text])
        #expect(await router.continuationContexts.isEmpty)
    }

    @Test("a bare number under 5 and talk are not touched by the player", arguments: ["pula 2", "vai pro meio da página", "vai pro meio da sala"])
    func otherWordsWithAPlayer(text: String) async {
        let router = Self.model(), scene = Scene(Self.player, router: router)
        await scene.say(text)
        #expect(await router.routedTranscripts.map(\.text) == [text])
    }

    // MARK: The ends, which a page has too

    @Test(arguments: ["vai pro final", "vai pro começo", "go to the end"])
    func theEndsAreThePagesUnlessThePlayerIsInUse(text: String) async {
        let scene = Scene(Self.player)
        await scene.say(text)
        #expect(await scene.clicks.isEmpty)
        #expect(await scene.executor.executedSteps.count == 1)
    }

    @Test(arguments: [("vai pro final", 919.0), ("vai pro começo", 21.0), ("go to the end", 919.0)])
    func rightAfterTheMediaTheyAreItsOwn(text: String, x: Double) async {
        let scene = Scene(Self.player)
        await scene.say("vai pro meio do vídeo")
        await scene.say(text)
        #expect(await scene.clicks.map(\.x) == [470, x])
    }

    @Test func afterSomethingElseOrTooLateTheyAreThePagesAgain() async {
        let scene = Scene(Self.player)
        await scene.say("vai pro meio do vídeo")
        await scene.say("aumenta o volume")
        await scene.say("vai pro final")
        #expect(await scene.clicks.count == 1)
        await scene.say("vai pro meio do vídeo")
        scene.time.advance(by: .seconds(11))
        await scene.say("vai pro final")
        #expect(await scene.clicks.count == 2)
    }

    @Test func inFullScreenTheyAreThePlayers() async {
        let whole = Screens.element("player", .group, "Player de vídeo", Rect(x: 0, y: 0, width: 960, height: 540))
        let bar = Screens.element("bar", .slider, "Barra de progresso", Rect(x: 20, y: 510, width: 900, height: 6))
        for screen in [[Scene.window, whole, bar], [Screens.player, Screens.bar, Screens.button("x", "Sair da tela cheia (f)")]] {
            let scene = Scene(screen)
            await scene.say("vai pro final")
            #expect(await scene.clicks.map(\.x) == [919])
        }
    }

    @Test func aPageInsideAWindowIsToldFromFullScreen() {
        func screen(_ window: Rect, page: Rect?) -> AccessibilitySnapshot {
            Screens.snapshot([Screens.element("w", .window, "Vídeo", window)] + (page.map {
                [ScreenElement(id: ElementID(rawValue: "web"), role: .group, rawRole: "AXWebArea", frame: $0, app: Screens.app)]
            } ?? []))
        }
        let whole = Rect(x: 0, y: 37, width: 1512, height: 945)
        #expect(PlayerControls.isAPageInAWindow(screen(whole, page: Rect(x: 0, y: 124, width: 1512, height: 858))), "maximized, with its bars")
        #expect(!PlayerControls.isAPageInAWindow(screen(whole, page: whole)), "full screen, under the camera")
        #expect(!PlayerControls.isAPageInAWindow(screen(whole, page: nil)))
        #expect(PlayerControls.isAPageInAWindow(screen(Rect(x: 80, y: 60, width: 900, height: 800), page: nil)))
        #expect(!PlayerControls.isAPageInAWindow(Screens.snapshot([])))
    }

    // MARK: Over the sound of this Mac

    @Test func overSoundTheyRunWithAPlayerAndAreDroppedWithoutOne() async {
        let scene = Scene(Self.player)
        await scene.say("vai pro meio", origin: .openMicrophone, soundWhileSaid: true)
        #expect(await scene.clicks.count == 1)
        let router = Self.model(), page = Scene(Scene.page, router: router)
        await page.say("vai pro meio", origin: .openMicrophone, soundWhileSaid: true)
        #expect(await router.routedTranscripts.isEmpty)
        #expect(await router.continuationContexts.isEmpty)
        #expect(await page.coordinator.state == .idle)
        #expect(await page.overlay.states.filter { $0.0 == .error }.isEmpty)
    }

    @Test func wordsHeardWrongAreThePlayersOrNobodys() async {
        let scene = Scene([Screens.player, Screens.bar, Scene.time0])
        await scene.say("Sip 10 seconds.", origin: .openMicrophone)
        #expect(await scene.clicks.count == 1)
        // With no player it is talk, even in silence; called for, it goes on as it was said.
        let router = Self.model(), page = Scene(Scene.page, router: router)
        await page.say("Ela é cheia.", origin: .openMicrophone)
        #expect(await router.routedTranscripts.isEmpty)
        #expect(await page.coordinator.state == .idle)
        await page.say("Ela é cheia.")
        #expect(await router.routedTranscripts.map(\.text) == ["Ela é cheia."])
    }

    /// "Mail" with a capital is the installed app, over a video in full screen and right after a request about the media; as the
    /// recognizer writes "meio", it is the middle. Where no such app is installed, both are.
    @Test func anAppsNameWrittenAsOneIsTheApp() async {
        let whole = Screens.element("player", .group, "Player de vídeo", Rect(x: 0, y: 0, width: 960, height: 540))
        let bar = Screens.element("bar", .slider, "Barra de progresso", Rect(x: 20, y: 510, width: 900, height: 6))
        let mail = TurnRouterEngine(fastPath: FastPathEngine(appResolver: Apps()))
        for (screen, isAfterMedia) in [([Scene.window, whole, bar], false), (Self.player, true)] {
            for origin in [RequestOrigin.shortcut, .openMicrophone] {
                let scene = Scene(screen, router: mail, apps: Apps())
                if isAfterMedia { await scene.say("vai pro meio do vídeo") }
                let before = await scene.clicks.count
                await scene.say("Vai para o Mail.", origin: origin)
                #expect(await scene.clicks.count == before)
                #expect(await scene.executor.executedSteps.contains { if case .openApplication("Mail") = $0.action { true } else { false } })
                let middle = Scene(screen, router: mail, apps: Apps())
                if isAfterMedia { await middle.say("vai pro meio do vídeo") }
                await middle.say("Vai para o mail.", origin: origin)
                #expect(await middle.clicks.count == before + 1)
                let without = Scene(screen, router: mail)
                if isAfterMedia { await without.say("vai pro meio do vídeo") }
                await without.say("Vai para o Mail.", origin: origin)
                #expect(await without.clicks.count == before + 1)
            }
        }
    }

    @Test("the ends, too, are dropped when the video may have said them", arguments: ["pula pro final", "avança pro fim", "jump to the end"])
    func theEndsOverSound(text: String) async {
        let router = Self.model(), page = Scene(Scene.page, router: router)
        await page.say(text, origin: .openMicrophone, soundWhileSaid: true)
        #expect(await router.routedTranscripts.isEmpty)
        #expect(await page.executor.executedSteps.isEmpty)
        for (sound, measured) in [(false, nil), (true, .room)] as [(Bool, MeasuredVoice?)] {
            let router = Self.model(), page = Scene(Scene.page, router: router)
            await page.say(text, origin: .openMicrophone, soundWhileSaid: sound, measured: measured)
            #expect(await router.routedTranscripts.map(\.text) == [text])
        }
    }

    @Test("\"vai pro final\" still scrolls the page, in silence or from a voice in the room", arguments: [false, true])
    func theEndOfThePage(sound: Bool) async {
        let router = Self.model(), page = Scene(Scene.page, router: router)
        await page.say("vai pro final", origin: .openMicrophone, soundWhileSaid: sound, measured: sound ? .room : nil)
        #expect(await router.routedTranscripts.map(\.text) == ["vai pro final"])
    }

    @Test("measured as somebody's in the room, they go on as they were said", arguments: ["vai pro meio", "pula 10", "go to the middle"])
    func provenWordsAreNotDropped(text: String) async {
        for measured in [MeasuredVoice.room, .silence] {
            let router = Self.model(), page = Scene(Scene.page, router: router)
            await page.say(text, origin: .openMicrophone, soundWhileSaid: true, measured: measured)
            #expect(await router.routedTranscripts.map(\.text) == [text])
        }
    }

    // MARK: Captions

    private static func captions(_ name: String) -> [ScreenElement] {
        [Screens.player, Screens.button("k", "Pausar (k)"), Screens.button("c", name)]
    }

    @Test(arguments: [("Coloca a legenda.", "Legendas/legendas ocultas indisponíveis"), ("turn on the captions", "Subtitles/closed captions unavailable")])
    func aVideoWithoutCaptionsSaysSoWithNoModel(text: String, name: String) async {
        for scene in [Scene(Self.captions(name)), Scene([Screens.player], revealed: Self.captions(name))] {
            await scene.say(text)
            #expect(await scene.overlay.answers.map(\.text) == [SpokenMessages.noCaptions()])
            #expect(await scene.executor.executedSteps.allSatisfy { if case .performElementAction = $0.action { false } else { true } })
        }
        #expect(SpokenMessages.noCaptions(preferredLanguages: ["pt-BR"]) == "Este vídeo não tem legenda.")
        #expect(SpokenMessages.noCaptions(preferredLanguages: ["en-US"]) == "This video has no captions.")
    }

    @Test func theButtonOfAnotherVideoSaysNothingOfThisOne() async {
        let small = [Screens.element("k2", .button, "Pausar", Rect(x: 1_060, y: 700, width: 30, height: 20)),
                     Screens.element("c2", .button, "Legendas indisponíveis", Rect(x: 1_100, y: 700, width: 30, height: 20))]
        let hidden = Screens.snapshot([Screens.player] + small), shown = Screens.snapshot(Self.captions("Ativar legendas (c)") + small)
        #expect(PlayerControls.isMissing(.captions(on: true), in: hidden), "its own controls are looked for first")
        #expect(ScreenIntentResolver().resolve(.captions(on: true), on: shown)
            == .actions([.performElementAction(ElementID(rawValue: "c"), name: "AXPress")]))
        let scene = Scene([Screens.player] + small, revealed: Self.captions("Ativar legendas (c)") + small)
        await scene.say("coloca a legenda")
        #expect(await scene.overlay.answers.isEmpty)
    }

    @Test("with no button to be found, the model has one try", arguments: ["Coloca a legenda.", "turn on the captions"])
    func theModelHasOneTry(text: String) async {
        let wait = LoopTestFixtures.step(.wait(milliseconds: 500), origin: .planner)
        let router = FakeTurnRouter(routeHandler: { _, _ in .local(steps: []) }, continueHandler: { _, _ in makePlannedStream([.action(wait)]) })
        let scene = Scene([Screens.player], revealed: [Screens.player, Screens.button("k", "Pausar (k)")], router: router)
        await scene.say(text)
        #expect(await router.continuationContexts.count == 1)
        #expect(await router.routedTranscripts.isEmpty)
        #expect(await scene.overlay.states.filter { $0.0 == .error }.compactMap(\.1) == [SpokenMessages.captionsButtonNotFound()])
    }

    @Test func aModelThatFindsItIsBelieved() async {
        let press = LoopTestFixtures.step(.click(target: .point(Point(x: 700, y: 600)), button: .left, count: 1), origin: .planner)
        let router = FakeTurnRouter(routeHandler: { _, _ in .local(steps: []) },
                                    continueHandler: { _, _ in makePlannedStream([.action(press), .control(.done)]) })
        let scene = Scene([Screens.player], revealed: [Screens.player, Screens.button("k", "Pausar (k)")], router: router)
        await scene.say("coloca a legenda")
        #expect(await router.continuationContexts.count == 1)
        let errors = await scene.overlay.states.filter { $0.0 == .error }.compactMap(\.1)
        #expect(errors == [])
    }
}
