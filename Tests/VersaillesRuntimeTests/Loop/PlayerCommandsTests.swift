import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// What the system would say about sound being played: set by the test, nothing is heard.
private struct FixedPlayback: MediaPlaybackProbing {
    let playing: Bool?
    func isAudioPlaying() async -> Bool? { playing }
    func isAnySoundPlaying() async -> Bool? { await isAudioPlaying() }
}

enum Screens {
    static let app = AppRef(bundleID: "dev.test.browser", name: "Browser", pid: 77)

    static func element(_ id: String, _ role: ElementRole, _ label: String?, _ frame: Rect,
                        selected: Bool = false) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: "AX" + role.rawValue, label: label,
                      frame: frame, isEnabled: true, isSelected: selected, actions: ["AXPress"], app: app)
    }

    static func button(_ id: String, _ label: String) -> ScreenElement {
        element(id, .button, label, Rect(x: 20, y: 610, width: 40, height: 40))
    }

    static let player = element("player", .group, "Player de vídeo", Rect(x: 0, y: 80, width: 960, height: 540))
    static let bar = element("bar", .slider, "Barra de progresso", Rect(x: 20, y: 590, width: 900, height: 6))
    static let playlist = element("list", .group, "Playlist", Rect(x: 980, y: 80, width: 300, height: 700))

    static func snapshot(_ elements: [ScreenElement]) -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: app, windowTitle: "Video", elements: elements,
                              capturedAt: Date(timeIntervalSince1970: 1_000))
    }
}

/// A session over fakes. `revealed`: what the screen shows once the pointer has moved.
private struct PlayerSession {
    let coordinator: SessionCoordinator
    let executor: FakeStepExecutor
    let voice: FakeVoiceIO
    let eventBus: EventBus
    let journal = ActionJournal()

    init(_ elements: [ScreenElement], revealed: [ScreenElement]? = nil, playing: Bool? = nil,
         router: any TurnRouter = TurnRouterEngine(), stepDelay: Duration = .zero, stopAfterStepWindow: TimeInterval = 2) {
        let observer = FakeObserver(snapshot: Screens.snapshot(elements))
        let after = revealed.map { Screens.snapshot($0) }
        let time = ManualTimeSource()
        let executor = stepDelay > .zero
            ? FakeStepExecutor(stepDelay: stepDelay, time: time)
            : FakeStepExecutor(customHandler: { step in
                if case .moveMouse = step.action, let after { await observer.setSnapshot(after) }
                return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            })
        let voice = FakeVoiceIO()
        let eventBus = EventBus()
        self.executor = executor
        self.voice = voice
        self.eventBus = eventBus
        var configuration = SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80))
        configuration.stopAfterStepWindow = stopAfterStepWindow
        coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: router, gate: FakeStepGate(), executor: executor, observer: observer, voice: voice,
                overlay: FakeOverlay(), journal: journal, eventBus: eventBus,
                mediaPlayback: FixedPlayback(playing: playing)),
            configuration: configuration,
            timeSource: time.source)
    }

    var actions: [Action] {
        get async { await executor.executedSteps.map(\.action) }
    }

    func say(_ text: String, providerID: String = FastPathEngine.typedProviderID) async {
        await coordinator.runTurn(transcript: Self.transcript(text, providerID: providerID))
    }

    static func transcript(_ text: String, providerID: String = FastPathEngine.typedProviderID) -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                          providerID: providerID)
    }
}

private let mediaKey = Action(line: "press media-play-pause")!

private func press(_ id: String) -> Action { .performElementAction(ElementID(rawValue: id), name: "AXPress") }

private func clicks(_ actions: [Action]) -> [Point] {
    actions.compactMap { if case let .click(.point(point), _, _) = $0 { point } else { nil } }
}

private func moves(_ actions: [Action]) -> Int {
    actions.count { if case .moveMouse = $0 { true } else { false } }
}

@Suite("Music commands: the field test's table", .timeLimit(.minutes(5)))
struct PlayerCommandsTableTests {
    // Rows 1 and 2.

    @Test func pauseWithTheControlsOnScreenPressesTheButton() async {
        let session = PlayerSession([Screens.player, Screens.button("pause", "Pausar (k)")], playing: true)
        await session.say("pausa o vídeo")
        #expect(await session.actions == [press("pause")])
    }

    /// Live finding: the Pause on screen was a muted video's, not the music's.
    @Test func musicByNameWithSoundPlayingUsesTheMediaKeyBeforeTheButton() async {
        let session = PlayerSession([Screens.player, Screens.button("pause", "Pausar (k)")], playing: true)
        await session.say("pausa a música")
        #expect(await session.actions == [mediaKey])
    }

    /// The key toggles: a "pare" that arrives just after the step must not start the music again.
    @Test(arguments: ["pare", "para", "stop"])
    func aStopRightAfterAStepIsForTheAssistant(word: String) async {
        // The window is on the real clock: a stalled machine takes longer than it to get to the "pare".
        let session = PlayerSession([], playing: true, stopAfterStepWindow: 3_600)
        await session.say("pausa")
        // "Just after" is counted in real seconds: stamped ahead, the step stays recent however slow the machine is.
        if let step = await session.executor.executedSteps.last {
            await session.journal.record(
                step: step, outcome: .success, duration: .zero, recordedAt: Date().addingTimeInterval(3_600))
        }
        await session.say(word)
        #expect(await session.actions == [mediaKey])
    }

    @Test(arguments: [true, nil] as [Bool?])
    func pauseWithHiddenControlsUsesTheMediaKeyAndMovesNothing(playing: Bool?) async {
        let session = PlayerSession([Screens.player], playing: playing)
        await session.say("pausa a música")
        #expect(await session.actions == [mediaKey])
    }

    @Test func pauseWithNothingPlayingNeverPressesTheToggle() async {
        let session = PlayerSession([Screens.player], playing: false)
        await session.say("pausa a música")
        #expect(await session.actions == [])
        #expect(await session.coordinator.state == .idle)
    }

    // Row 3.

    @Test func theMiddleWithTheBarOnScreenClicksItsMiddle() async {
        let session = PlayerSession([Screens.player, Screens.bar])
        await session.say("vai para o meio da música")
        #expect(clicks(await session.actions) == [Point(x: 470, y: 593)])
        #expect(moves(await session.actions) == 0)
    }

    // Row 4.

    @Test(arguments: ["vai para o final da música", "vai para o fim do vídeo", "go to the end of the video"])
    func theEndWithHiddenControlsRevealsThemAndClicksTheBar(command: String) async {
        let session = PlayerSession([Screens.player, Screens.playlist],
                                    revealed: [Screens.player, Screens.playlist, Screens.bar])
        await session.say(command)
        let actions = await session.actions
        #expect(moves(actions) == 2)
        #expect(clicks(actions) == [Point(x: 919, y: 593)])
        // The pointer stays inside the player: nothing is pressed on the video.
        for case let .moveMouse(point) in actions {
            #expect(point.x > 0 && point.x < 960 && point.y > 80 && point.y < 620)
        }
    }

    @Test(arguments: ["vai para o final da música", "volta 10 segundos", "adianta", "30 segundos"])
    func controlsThatNeverShowGoToThePlannerAndNeverToAGuess(command: String) async {
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .local(steps: [LoopTestFixtures.step(.click(target: .point(Point(x: 1100, y: 300)), button: .left, count: 1))]) },
            continueHandler: { _, _ in makePlannedStream([]) })
        let session = PlayerSession([Screens.player, Screens.playlist], router: router)
        await session.say(command)
        #expect(await router.routedTranscripts.isEmpty)
        #expect(await router.continuationContexts.isEmpty == false)
        #expect(clicks(await session.actions).isEmpty)
        #expect(moves(await session.actions) == 2)
    }

    @Test func aRequestAboutSomethingElseMovesNoPointer() async {
        let router = FakeTurnRouter { _, _ in .local(steps: []) }
        let session = PlayerSession([Screens.player], router: router)
        await session.say("abre o terminal")
        #expect(moves(await session.actions) == 0)
        #expect(await router.routedTranscripts.count == 1)
    }

    @Test func positionWordsWithNoPlayerOnScreenAreRoutedAsBefore() async {
        let router = FakeTurnRouter { _, _ in .local(steps: []) }
        let session = PlayerSession([Screens.button("next", "Avançar")], router: router)
        await session.say("volta 10 segundos")
        #expect(await router.routedTranscripts.count == 1)
        #expect(await router.continuationContexts.isEmpty)
        #expect(moves(await session.actions) == 0)
    }

    @Test func aPlayerPartlyOutOfThePageIsAimedAtWhereItShows() async {
        let page = ScreenElement(id: ElementID(rawValue: "web"), role: .group, rawRole: "AXWebArea",
                                 frame: Rect(x: 0, y: 80, width: 1280, height: 300), app: Screens.app)
        let session = PlayerSession([page, Screens.player], revealed: [page, Screens.player, Screens.bar])
        await session.say("vai para o meio da música")
        let points = await session.actions.compactMap { if case let .moveMouse(point) = $0 { point } else { nil } }
        #expect(points.count == 2)
        #expect(points.allSatisfy { $0.y > 80 && $0.y < 380 })
    }

    // Row 5.

    private static let feed: [ScreenElement] = [
        Screens.player, Screens.button("feedPause", "Pausar"), Screens.button("unmute", "Ativar o som (m)"),
    ]

    @Test func aMutedVideoInAFeedIsNotTheMusic() async {
        let session = PlayerSession(Self.feed, playing: true)
        await session.say("pausa a música")
        #expect(await session.actions == [mediaKey])
    }

    @Test func aMutedVideoAloneIsStillPaused() async {
        let session = PlayerSession(Self.feed, playing: false)
        await session.say("pausa o vídeo")
        #expect(await session.actions == [press("feedPause")])
    }

    @Test func aTabBehindThatIsSoundingWinsOverTheVideoInFront() async {
        let front = Screens.element("t1", .tab, "Feed", Rect(x: 0, y: 0, width: 200, height: 30), selected: true)
        let behind = Screens.element("t2", .tab, "Song – Audio playing", Rect(x: 200, y: 0, width: 200, height: 30))
        let session = PlayerSession([front, behind, Screens.player, Screens.button("feedPause", "Pause")], playing: true)
        await session.say("pausa a música")
        #expect(await session.actions == [mediaKey])
    }

    // Row 6.

    @Test(arguments: ["pausa", "para", "pare", "Pausa.", "para, por favor", "pause", "stop"],
          [FastPathEngine.typedProviderID, "apple"])
    func aBareWordWithNothingRunningPausesThePlayer(word: String, providerID: String) async {
        let session = PlayerSession([Screens.player, Screens.button("pause", "Pausar")], playing: true)
        await session.say(word, providerID: providerID)
        #expect(await session.actions == [press("pause")])
        #expect(await session.coordinator.state == .idle)
    }

    @Test func aBareWordWithThePlayerOnlyHeardUsesTheMediaKey() async {
        let session = PlayerSession([], playing: true)
        await session.say("pausa")
        #expect(await session.actions == [mediaKey])
    }

    /// The test mode waits for the session to say it came to rest: every one of these must.
    @Test(arguments: ["pausa", "para", "pare", "cancela", "espera", "pode parar", "para tudo"], [true, false])
    func withNoPlayerTheRequestEndsAtOnce(word: String, paused: Bool) async {
        let session = PlayerSession(paused ? [Screens.player, Screens.button("play", "Reproduzir")] : [],
                                    playing: paused ? nil : false)
        let events = await session.eventBus.subscribe()
        await session.say(word)
        await session.eventBus.publish(.assistantSpeech("sentinel"))
        var rested = false
        for await event in events {
            if case .stateChanged(.idle) = event { rested = true }
            if case .assistantSpeech("sentinel") = event { break }
        }
        #expect(rested)
        #expect(await session.actions == [])
        #expect(await session.coordinator.state == .idle)
    }

    @Test(arguments: ["pausa", "para", "pare"])
    func withTheAssistantAtWorkTheWordStopsItAndLeavesThePlayerAlone(word: String) async {
        let router = FakeTurnRouter { _, _ in .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 20))]) }
        let session = PlayerSession([Screens.player, Screens.button("pause", "Pausar")], playing: true,
                                    router: router, stepDelay: .seconds(600))
        await session.coordinator.handleTranscript(PlayerSession.transcript("devagar"))
        // The step has to be at the executor: `.acting` shows a moment before it gets there, and a stop said in
        // between ends the turn with no step at all.
        #expect(await waitUntil { await !session.actions.isEmpty })
        #expect(await session.coordinator.state == .acting)
        await session.coordinator.handleTranscript(PlayerSession.transcript(word))
        #expect(await session.coordinator.state == .interrupted)
        // Said again while it shows as stopped: still for the assistant.
        await session.coordinator.handleTranscript(PlayerSession.transcript(word))
        #expect(await session.actions == [.wait(milliseconds: 20)])
        await session.coordinator.stop()
    }
}
