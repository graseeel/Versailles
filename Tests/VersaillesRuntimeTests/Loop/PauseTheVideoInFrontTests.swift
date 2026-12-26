import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A page with one video, whose buttons are in sight only while it is stopped or the pointer is on it, and what else sounds on the Mac.
/// The media key goes to one of them, as the system decides.
private actor VideoPage {
    enum KeyGoes: Sendable { case toTheVideo, elsewhere }

    var plays: Bool
    let key: KeyGoes
    /// A stopped one shows its button by itself.
    let comesBack: Bool
    /// How many readings its button takes to change its name.
    private var late: Int
    let others: [ScreenElement]
    private var hovers: Bool
    private(set) var done: [String] = []

    init(plays: Bool, key: KeyGoes, comesBack: Bool, late: Int, hovers: Bool, others: [ScreenElement]) {
        (self.plays, self.key, self.comesBack, self.late, self.hovers, self.others) = (plays, key, comesBack, late, hovers, others)
    }

    func act(_ action: Action) {
        switch action {
        case .moveMouse: hovers = true
        case .wait: late = max(late - 1, 0)
        case ScreenIntentResolver.mediaKey:
            if key == .toTheVideo { plays.toggle() }
            done.append("key")
        case let .performElementAction(id, _):
            if id.rawValue == "button" { plays.toggle() }
            done.append(id.rawValue)
        default: break
        }
    }

    var snapshot: AccessibilitySnapshot {
        let shows = hovers || !plays && comesBack
        return Screens.snapshot(others + [Screens.player] + (shows ? [Screens.button("button", plays || late > 0 ? "Pausar" : "Reproduzir")] : []))
    }
}

/// "O vídeo" is the one of the page in front, whatever else the media key may reach.
@Suite("Pausing the video in front", .timeLimit(.minutes(5)))
struct PauseTheVideoInFrontTests {
    private static let tabBehind = Screens.element("tab", .tab, "Rádio - Reproduzindo áudio", Rect(x: 0, y: 0, width: 200, height: 30))
    private static let floating: ScreenElement = {
        var button = Screens.button("floating", "Pausar")
        button.subrole = ScreenElement.floatingPlayerSubrole
        return button
    }()

    private struct Sound: MediaPlaybackProbing {
        let playing: Bool?
        func isAudioPlaying() async -> Bool? { playing }
        func isAnySoundPlaying() async -> Bool? { playing }
    }

    /// What was pressed, whether the pointer moved, whether the video plays in the end, and whether the screen was read behind the key.
    private func say(
        _ text: String, plays: Bool = true, sound: Bool? = true, key: VideoPage.KeyGoes = .toTheVideo, comesBack: Bool = true, late: Int = 0,
        hovers: Bool = false, others: [ScreenElement] = [], leavesAReading: Bool = false
    ) async -> (done: [String], moved: Bool, plays: Bool, asked: Int, readBehind: Bool) {
        let page = VideoPage(plays: plays, key: key, comesBack: comesBack, late: late, hovers: hovers, others: others)
        let engine = TurnRouterEngine(), observer = FakeObserver(snapshot: await page.snapshot)
        let harness = LoopTestHarness(
            observer: observer, router: FakeTurnRouter(routeHandler: { try await engine.route(transcript: $0, context: $1) }, continueHandler: { _, _ in nil }),
            executor: FakeStepExecutor(customHandler: { step in
                await page.act(step.action)
                await observer.setObservation(ObservationUpdate(snapshot: page.snapshot, generation: 1))
                return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            }), mediaPlayback: Sound(playing: sound))
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(text))
        // The reading left behind runs on its own: stopping at once can end it before it reads.
        if leavesAReading { _ = await waitUntil { await observer.reobserveActions.contains(ScreenIntentResolver.mediaKey) } }
        await harness.coordinator.stop()
        let moved = await harness.executor.executedSteps.contains { if case .moveMouse = $0.action { true } else { false } }
        return await (page.done, moved, page.plays, harness.router.continuationContexts.count, observer.reobserveActions.contains(ScreenIntentResolver.mediaKey))
    }

    /// One player only: the key, at once, and nothing else but a look at the button that comes back.
    @Test(arguments: ["pausa o vídeo", "pausa esse vídeo", "pausa o filme", "pause the video", "dá pause no vídeo"])
    func theKeyIsEnoughForTheOnlyPlayer(said: String) async {
        let did = await say(said)
        #expect(did.done == ["key"] && !did.moved && !did.plays, "\(said) \(did)")
        // It is looked at here: a reading left behind would put an end to this one.
        #expect(!did.readBehind, "\(said)")
    }

    /// The key went to something else, and the video goes on: its own button.
    @Test(arguments: ["pausa o vídeo", "para o vídeo", "pausa esse vídeo aí", "pausa o episódio", "pause the movie"])
    func theVideoThatGoesOnIsPausedByItsOwnButton(said: String) async {
        let did = await say(said, key: .elsewhere)
        #expect(did.done == ["key", "button"] && did.moved && !did.plays, "\(said) \(did)")
    }

    /// One that shows nothing when it stops is looked at, and not started again.
    @Test func theOneThatStoppedIsNotStartedAgain() async {
        let did = await say("pausa o vídeo", comesBack: false)
        #expect(did.done == ["key"] && !did.plays, "\(did)")
    }

    /// Its button still says Pause for a moment: pressed then, it would play again.
    @Test func aButtonThatIsLateIsNotPressed() async {
        let did = await say("pausa o vídeo", late: 2)
        #expect(did.done == ["key"] && !did.moved && !did.plays, "\(did)")
    }

    /// Among the controls alone nothing tells the video of the page from the one that floats: the page is read whole.
    @Test(arguments: [("pausa o vídeo", false), ("pause the video", false), ("pausa a música", true), ("pause the music", true)])
    func theControlsAloneDoNotTellWhichVideo(said: String, isSettled: Bool) {
        let router = TurnRouterEngine(), context = RoutingContext(sessionOpen: true), transcript = LoopTestFixtures.transcript(said)
        #expect(router.settles(transcript, on: Screens.snapshot([Self.floating]), context: context) == isSettled, "\(said)")
        #expect(router.settles(transcript, on: Screens.snapshot([Screens.button("button", "Pausar")]), context: context), "\(said)")
    }

    /// Of the controls alone, a button to stop with nothing beside it that says it is heard may be of a picture that moves in silence.
    @Test(arguments: ["pausa o vídeo", "pausa esse vídeo", "pause the video"])
    func theControlsAloneDoNotTellWhichIsHeard(said: String) {
        let router = TurnRouterEngine(), transcript = LoopTestFixtures.transcript(said), pause = Screens.button("button", "Pausar")
        func settles(_ buttons: [ScreenElement], sound: Bool?) -> Bool {
            var context = RoutingContext(sessionOpen: true)
            context.audioPlaying = sound
            return router.settles(transcript, on: Screens.snapshot(buttons), context: context)
        }
        #expect(!settles([pause], sound: true) && !settles([pause, Screens.button("sound", "Ativar som")], sound: true), "\(said)")
        #expect(settles([pause], sound: false) && settles([pause], sound: nil) && settles([pause, Screens.button("sound", "Desativar som")], sound: true), "\(said)")
    }

    /// Beside the player, which plays with its buttons away, a picture that moves offers to stop: the player stops, and the picture goes on.
    @Test(arguments: ["pausa o vídeo", "pausa esse vídeo", "para o vídeo", "pausa", "pause the video"])
    func aPictureThatMovesBesideThePlayerGoesOn(said: String) async {
        var moving = Screens.button("moving", "Pausar")
        moving.frame = Rect(x: 1_150, y: 860, width: 32, height: 32)
        let did = await say(said, others: [moving])
        #expect(!did.plays && !did.done.contains("moving"), "\(said) \(did)")
        // Alone in silence, it is what there is to stop.
        let silent = await say(said, plays: false, sound: false, others: [moving])
        #expect(!silent.done.contains("key"), "\(said) \(silent)")
    }

    /// Nothing is heard, or something else is: the key would do nothing, or stop that.
    @Test(arguments: [false, true])
    func withoutItsSoundItsOwnButtonComesFirst(isAnother: Bool) async {
        for other in isAnother ? [Self.tabBehind, Self.floating] : [] as [ScreenElement] {
            let did = await say("pausa o vídeo", sound: true, key: .elsewhere, others: [other])
            #expect(did.done == ["button"] && !did.plays, "\(other.id) \(did)")
        }
        if !isAnother {
            let did = await say("pausa o vídeo", sound: false, key: .elsewhere)
            #expect(did.done == ["button"] && !did.plays, "\(did)")
        }
    }

    @Test func toGoOnItIsLookedAtFirst() async {
        for sound in [true, false] {
            let did = await say("continua o vídeo", plays: false, sound: sound, key: .elsewhere, comesBack: false)
            #expect(did.done == ["button"] && did.plays, "\(sound) \(did)")
            // With its button in sight nothing moves.
            let shown = await say("continua o vídeo", plays: false, sound: sound, key: .elsewhere)
            #expect(shown.done == ["button"] && !shown.moved && shown.plays, "\(sound) \(shown)")
        }
    }

    /// The music is what is heard: the key, and the page is left as it is.
    @Test(arguments: ["pausa a música", "pausa o som", "pause the music"])
    func theMusicIsStillTheKeys(said: String) async {
        for other in [nil, Self.tabBehind] {
            let did = await say(said, key: .elsewhere, others: [other].compactMap(\.self), leavesAReading: true)
            #expect(did.done == ["key"] && !did.moved && did.plays && did.readBehind, "\(said) \(did)")
        }
    }

    /// Both offer to stop: the one of the page.
    @Test(arguments: [("pausa o vídeo", "button"), ("pausa", "floating")])
    func theOneOfThePageComesBeforeWhatFloats(said: String, button: String) async {
        let did = await say(said, plays: true, key: .elsewhere, hovers: true, others: [Self.floating])
        #expect(did.done == [button] && !did.moved, "\(said) \(did)")
    }

    /// The page shows that its video is stopped: what floats is the one that plays.
    @Test func theFloatingOneWhenThePageIsStopped() async {
        let did = await say("pausa o vídeo", plays: false, key: .elsewhere, others: [Self.floating])
        #expect(did.done == ["floating"], "\(did)")
    }
}
