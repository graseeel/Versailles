import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// The browser's own player, which gives its video no name and takes its controls out of the tree while they are hidden: in full screen
/// what is left is a box with the shape of the screen.
@Suite("A video with no name, by its bar", .timeLimit(.minutes(5)))
struct PlayerInFullScreenTests {
    private static let browser = AppRef(bundleID: "com.example.browser", name: "Navegador", pid: 50)
    /// Neither 16:9 nor anything a video is known by.
    private static let laptop = Rect(x: 0, y: 0, width: 1512, height: 982)
    private static let window = Rect(x: 80, y: 40, width: 1200, height: 900)
    private static let page = Rect(x: 80, y: 130, width: 1200, height: 810)

    private static func element(_ id: String, _ role: ElementRole, _ rawRole: String, _ frame: Rect, depth: Int, _ label: String? = "") -> ScreenElement {
        var element = ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, frame: frame, depth: depth, app: browser)
        element.label = label
        return element
    }

    private static func video(_ frame: Rect, controls: Bool, paused: Bool) -> [ScreenElement] {
        let box = [element("video", .group, "AXGroup", frame, depth: 2), element("empty", .group, "AXGroup", frame, depth: 3)]
        guard controls else { return box }
        var bar = element("bar", .slider, "AXSlider", Rect(x: frame.minX, y: frame.maxY - 24, width: frame.size.width, height: 24), depth: 3,
                          "barra de progressão de vídeo")
        (bar.minValue, bar.maxValue, bar.value, bar.valueDescription) = (0, 120, "8.8", "tempo decorrido: 0:08")
        return box + [element("play", .button, "AXButton", Rect(x: frame.minX + 16, y: frame.maxY - 88, width: 64, height: 64), depth: 4,
                              paused ? "reproduzir" : "pausar"), bar]
    }

    private static func screen(fullScreen: Bool = true, controls: Bool = false, paused: Bool = false, frame: Rect? = nil, others: [ScreenElement] = []) -> AccessibilitySnapshot {
        let page = fullScreen ? laptop : page
        return AccessibilitySnapshot(
            app: browser, windowTitle: "Vídeos",
            elements: [element("w", .window, "AXWindow", fullScreen ? laptop : window, depth: 0), element("page", .other, "AXWebArea", page, depth: 1)]
                + video(frame ?? page, controls: controls, paused: paused) + others, capturedAt: Date(), focusedElement: ElementID(rawValue: "page"))
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func append(_ line: String) { lock.withLock { lines.append(line) } }
        func contains(_ text: String) -> Bool { lock.withLock { lines.contains { $0.contains(text) } } }
        var all: [String] { lock.withLock { lines } }
    }

    private struct Scene {
        let harness: LoopTestHarness
        let log = Lines()

        /// `revealed`: what shows once the pointer moved. `started`: what the first click brings, and `after` what the pointer does then.
        /// `model`: what it answers, round after round; `leaves`: it also gets what the grammar does not settle. `late`: what shows at the
        /// first wait after a key or a click of the model, and `revealedLater` once the model moves the pointer. `sound`: what the Mac says of
        /// it, and `keyPlays`: a key makes it sound.
        init(_ before: AccessibilitySnapshot, revealed: AccessibilitySnapshot? = nil, started: AccessibilitySnapshot? = nil,
             after: AccessibilitySnapshot? = nil, model: [[PlannedStep]] = [], leaves: Bool = false, late: AccessibilitySnapshot? = nil,
             sound: Bool? = false, keyPlays: Bool = false, revealedLater: AccessibilitySnapshot? = nil) {
            let engine = TurnRouterEngine(), observer = FakeObserver(snapshot: before), log = log
            let rounds = Rounds(model), clicked = Clicked(), acted = Clicked(), speakers = Speakers(playing: sound), moves = Count()
            harness = LoopTestHarness(
                observer: observer,
                router: FakeTurnRouter(routeHandler: { transcript, context in
                    guard leaves else { return try await engine.route(transcript: transcript, context: context) }
                    return .planner(stream: makePlannedStream(await rounds.next() ?? [.control(.done)]))
                }, continueHandler: { _, _ in await rounds.next().map(makePlannedStream) }),
                gate: FakeStepGate { _, _ in .allow },
                executor: FakeStepExecutor(customHandler: { step in
                    switch step.action {
                    case .moveMouse:
                        // The first two moves are of the application, which looks for the controls.
                        if let revealedLater, await moves.next() > 2 { await observer.setObservation(ObservationUpdate(snapshot: revealedLater, generation: 1)) }
                        if let screen = await clicked.isDone ? after : revealed { await observer.setObservation(ObservationUpdate(snapshot: screen, generation: 1)) }
                    case .click:
                        _ = await acted.first()
                        if await clicked.first(), let started { await observer.setObservation(ObservationUpdate(snapshot: started, generation: 1)) }
                    case .press:
                        _ = await acted.first()
                        if keyPlays { await speakers.play() }
                    case .wait:
                        if await acted.isDone, let late { await observer.setObservation(ObservationUpdate(snapshot: late, generation: 1)) }
                    default: break
                    }
                    return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
                }),
                diagnostics: { log.append($0) }, mediaPlayback: speakers)
        }

        var failed: Bool { get async { await harness.overlay.states.contains { $0.0 == .error } } }

        func say(_ text: String) async -> [Action] {
            await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(text))
            await harness.coordinator.stop()
            return await harness.executor.executedSteps.map(\.action)
        }

        var asked: [RoutingContext] { get async { await harness.router.continuationContexts } }
    }

    private actor Speakers: MediaPlaybackProbing {
        private var playing: Bool?
        init(playing: Bool?) { self.playing = playing }
        func play() { playing = true }
        func isAudioPlaying() async -> Bool? { playing }
        func isAnySoundPlaying() async -> Bool? { playing }
    }

    private actor Count {
        private var count = 0
        func next() -> Int {
            count += 1
            return count
        }
    }

    private actor Clicked {
        private(set) var isDone = false
        func first() -> Bool {
            defer { isDone = true }
            return !isDone
        }
    }

    private actor Rounds {
        private var answers: [[PlannedStep]]
        init(_ answers: [[PlannedStep]]) { self.answers = answers }
        func next() -> [PlannedStep]? { answers.isEmpty ? nil : answers.removeFirst() }
    }

    private static func clicks(_ actions: [Action]) -> [Point] {
        actions.compactMap { if case let .click(.point(point), _, _) = $0 { point } else { nil } }
    }

    private static func moves(_ actions: [Action]) -> Int { actions.count { if case .moveMouse = $0 { true } else { false } } }

    // MARK: The bar

    @Test(arguments: [("pula pro meio", 60), ("pula pro meio do vídeo", 60)], [true, false])
    func bothWaysOfSayingItTakeTheBar(said: (String, Int), fullScreen: Bool) async {
        for paused in [true, false] {
            let frame = fullScreen ? nil : Rect(x: 230, y: 200, width: 900, height: 507)
            let shown = Self.screen(fullScreen: fullScreen, controls: true, paused: paused, frame: frame)
            for before in [shown, Self.screen(fullScreen: fullScreen, paused: paused, frame: frame)] {
                let scene = Scene(before, revealed: shown)
                let did = await scene.say(said.0)
                let bar = shown.elements.last!.frame!
                #expect(Self.clicks(did) == [Point(x: bar.center.x, y: bar.center.y)], "\(said) \(fullScreen) \(paused) \(did)")
                #expect(Self.moves(did) == (before.elements.count == shown.elements.count ? 0 : 2))
                #expect(await scene.asked.isEmpty)
            }
        }
    }

    /// Of a hundred and twenty seconds.
    @Test(arguments: [
        ("vai pra metade do vídeo", 60), ("me leva pro meio desse vídeo", 60), ("bota o vídeo no meio", 60), ("joga o vídeo pra metade", 60),
        ("coloca o vídeo na metade aí", 60), ("volta pro começo do vídeo", 0), ("vai pro início do filme", 0), ("pula pro final do vídeo", 120),
        ("vai pro minuto um do vídeo", 60), ("vai pra um minuto e meio", 90), ("pula pros trinta segundos", 30), ("vai pros 45 segundos do vídeo", 45),
        ("vai pra 1:15", 75), ("avança o vídeo até a metade", 60), ("vai pra um terço do vídeo", 40), ("vai pra três quartos do vídeo", 90),
        ("go to the middle of the video", 60), ("jump to the middle", 60), ("skip to halfway through the video", 60), ("go to one minute", 60),
        ("take the video back to the start", 0), ("jump to the end of the video", 120), ("vai pro final", 120), ("volta pro começo", 0),
        ("go to the end", 120)
    ])
    func anyPlaceSaidTakesTheBarOfAHiddenPlayer(said: String, second: Int) async {
        let scene = Scene(Self.screen(), revealed: Self.screen(controls: true))
        let did = await scene.say(said)
        let x = Self.clicks(did).first?.x ?? -1
        #expect(Self.clicks(did).count == 1 && abs(x - 1512 * Double(second) / 120) <= 13, "\(did)")
        #expect(Self.moves(did) == 2)
        #expect(await scene.asked.isEmpty)
    }

    /// A video of any shape, in a window, that says nothing of itself.
    @Test(arguments: [Rect(x: 300, y: 200, width: 640, height: 480), Rect(x: 500, y: 150, width: 420, height: 746), Rect(x: 100, y: 250, width: 1150, height: 480)])
    func aVideoOfAnotherShapeIsFoundByWhoNamesIt(frame: Rect) async {
        let text = [Self.element("title", .staticText, "AXStaticText", Rect(x: 120, y: 140, width: 300, height: 30), depth: 2, "Aula")]
        let shown = Self.screen(fullScreen: false, controls: true, frame: frame, others: text)
        let scene = Scene(Self.screen(fullScreen: false, frame: frame, others: text), revealed: shown)
        #expect(await Self.clicks(scene.say("pula pro meio do vídeo")).map(\.x) == [frame.center.x])
    }

    @Test func nothingIsReadBetweenTheMoves() async {
        let scene = Scene(Self.screen(), revealed: Self.screen(controls: true))
        _ = await scene.say("pula pro meio do vídeo")
        // The one after the pointer, and the one that closes the click.
        #expect(await scene.harness.observer.reobserveActions.count <= 2)
    }

    // MARK: No player

    /// "Vai pro meio" over a page is not of a video: nobody moves the pointer for it, nor clicks on a bar.
    @Test func thePageAloneIsNoPlayer() async {
        let text = Self.element("text", .staticText, "AXStaticText", Rect(x: 120, y: 200, width: 600, height: 400), depth: 2, "Texto")
        let page = AccessibilitySnapshot(
            app: Self.browser, windowTitle: "Artigo",
            elements: [Self.element("w", .window, "AXWindow", Self.window, depth: 0), Self.element("page", .other, "AXWebArea", Self.page, depth: 1), text],
            capturedAt: Date())
        for said in ["vai pro meio", "pula pra metade"] {
            let did = await Scene(page).say(said)
            #expect(did.isEmpty, "\(said) \(did)")
        }
    }

    /// Something alone in full screen that has no controls to show was a picture: the words are what they were.
    @Test func aPictureAloneIsNoPlayer() async {
        let scene = Scene(Self.screen())
        let did = await scene.say("vai pro meio")
        #expect(Self.clicks(did).isEmpty && Self.moves(did) == 2, "\(did)")
        #expect(scene.log.contains("no player controls came"))
    }

    // MARK: The model, when there is no bar

    @Test func withoutTheBarTheModelIsToldWhereAPlaceIs() async {
        for (screen, why, note) in [
            (Self.screen(), "player=found revealed=true started=yes", PlayerControls.missingBarNote),
            (Self.screen(fullScreen: false, frame: Self.cover), "player=found revealed=true started=maybe", PlayerControls.notStartedNote),
            (Self.barless(), "player=found revealed=true started=yes", PlayerControls.missingBarNote),
            (Self.screen(fullScreen: false, frame: Rect(x: 0, y: 0, width: 9, height: 9)), "player=none revealed=false started=maybe", PlayerControls.notStartedNote)
        ] {
            let scene = Scene(screen, model: [[.control(.cannot("Não achei a barra."))]])
            _ = await scene.say("pula pro meio do vídeo")
            #expect(await scene.asked.map(\.plannerNote) == [note])
            #expect(scene.log.contains("player bar missing; " + why))
        }
        for note in [PlayerControls.missingBarNote, PlayerControls.coveredNote, PlayerControls.underWindowNote, PlayerControls.pictureNote] {
            #expect(note.contains("progress bar") && note.contains("Never click on the picture"))
        }
        // Told only that it may be waiting, a model clicks on one that plays: what to look for on the picture is said.
        for words in ["progress bar", "play button (a triangle) drawn on it", "never click on the picture then"] {
            #expect(PlayerControls.notStartedNote.contains(words))
        }
    }

    /// It plays, and its bar is not to be had.
    private static func barless(frame: Rect? = nil) -> AccessibilitySnapshot {
        var shown = screen(fullScreen: frame == nil, controls: true, frame: frame)
        shown.elements.removeAll { $0.role == .slider }
        return shown
    }

    private static func click(_ target: ActionTarget) -> PlannedStep {
        .action(ActionStep(id: UUID(), action: .click(target: target, button: .left, count: 1), origin: .planner))
    }

    /// The middle of the picture, by its element or by a point, is never clicked for the middle of the video.
    @Test(arguments: [ActionTarget.element(ElementID(rawValue: "video")), .point(Point(x: 756, y: 492))])
    func theModelNeverClicksOnThePictureForAPlace(target: ActionTarget) async {
        let stubborn = Scene(Self.barless(), model: [[Self.click(target), .control(.done)], [Self.click(target), .control(.done)]])
        #expect(await Self.clicks(stubborn.say("pula pro meio do vídeo")).isEmpty)
        #expect(await stubborn.asked.count == 2)
        #expect(await stubborn.asked.last?.plannerNote?.contains(PlayerControls.pictureNote) == true)
        #expect(await stubborn.failed)
        // Told where the place is, it goes there: at the foot of the picture, though the tree has no bar.
        let foot = Point(x: 756, y: 970)
        let told = Scene(Self.barless(), model: [[Self.click(target)], [Self.click(.point(foot)), .control(.done)], [.control(.done)]])
        #expect(await Self.clicks(told.say("pula pro meio do vídeo")) == [foot])
    }

    // MARK: A video that was not started

    private static let cover = Rect(x: 230, y: 200, width: 900, height: 507)

    /// Its picture is all there is, with a play button only drawn on it: the click that starts it goes through, and the bar that comes up
    /// takes the media to the place with nobody asked again. Some players show their bar at once, and some once the pointer moves.
    @Test(arguments: [
        ("pula pro meio do vídeo", 60), ("vai pro minuto um do vídeo", 60), ("coloca o vídeo na metade aí", 60), ("vai pra 1:15", 75), ("vai pros 45 segundos do vídeo", 45),
        ("go to the middle of the video", 60), ("joga o vídeo pro final", 120)
    ], [true, false])
    func oneClickStartsItAndTheBarDoesTheRest(said: (String, Int), atOnce: Bool) async throws {
        let stopped = Self.screen(fullScreen: false, frame: Self.cover), shown = Self.screen(fullScreen: false, controls: true, frame: Self.cover)
        for target in [ActionTarget.point(Self.cover.center), .point(Point(x: 400, y: 330))] {
            let scene = Scene(stopped, revealed: stopped, started: atOnce ? shown : stopped, after: shown,
                              model: [[Self.click(target), .control(.done)], [.control(.cannot("Não achei a barra."))]])
            let clicked = await scene.say(said.0).compactMap { if case let .click(target, _, _) = $0 { target } else { nil } }
            #expect(clicked.count == 2 && clicked.first == target, "\(said) \(clicked) \(scene.log.all)")
            guard case let .point(place)? = clicked.last else { continue }
            #expect(abs(place.x - Self.cover.minX - 900 * Double(said.1) / 120) <= 8 && place.y == Self.cover.maxY - 12, "\(said) \(place)")
            #expect(await scene.asked.count == 1, "\(said)")
            #expect(await !scene.failed, "\(said)")
        }
    }

    /// Once: with the bar still missing, the next click on the picture would only pause it.
    @Test func theSecondClickOnThePictureIsNotTheStart() async {
        let stopped = Self.screen(fullScreen: false, frame: Self.cover)
        let scene = Scene(stopped, model: [[Self.click(.point(Self.cover.center))], [Self.click(.point(Self.cover.center))], [.control(.cannot("Não achei a barra."))]])
        #expect(await Self.clicks(scene.say("pula pro meio do vídeo")) == [Self.cover.center])
        #expect(await scene.asked.count == 3)
        #expect(await scene.asked.last?.plannerNote?.contains(PlayerControls.pictureNote) == true)
    }

    /// A pause button was there before the pointer came, or came with it: it plays, whatever hides now.
    @Test func whatWasSeenToPlayIsNotStarted() async {
        let hidden = Self.screen(fullScreen: false, frame: Self.cover), playing = Self.barless(frame: Self.cover)
        for (before, revealed) in [(playing, hidden), (hidden, playing)] {
            let scene = Scene(before, revealed: revealed, model: [[Self.click(.point(Self.cover.center))], [.control(.cannot("Não achei a barra."))]])
            #expect(await Self.clicks(scene.say("pula pro meio do vídeo")).isEmpty)
            #expect(await scene.asked.count == 2)
        }
    }

    /// With its controls away nothing on screen tells that it plays: what the Mac plays does, or the whole screen that it takes. Nor is the
    /// picture clicked on when nobody can say.
    @Test(arguments: ["pula pro meio do vídeo", "vai pro minuto um do vídeo", "avança 30 segundos do vídeo", "go to the middle of the video"])
    func thePictureOfWhatPlaysIsNotClickedOn(said: String) async {
        let hidden = Self.screen(fullScreen: false, frame: Self.cover), whole = Self.screen()
        for (screen, sound, point) in [(hidden, true, Self.cover.center), (hidden, nil, Self.cover.center), (whole, false, whole.elements[0].frame!.center)] as [(AccessibilitySnapshot, Bool?, Point)] {
            let scene = Scene(screen, model: [[Self.click(.point(point))], [.control(.cannot("Não achei a barra."))]], sound: sound)
            #expect(await Self.clicks(scene.say(said)).isEmpty, "\(said) \(String(describing: sound)) \(scene.log.all)")
            let notes = await scene.asked.map(\.plannerNote)
            #expect(notes.first == PlayerControls.missingBarNote && notes.count == 2, "\(said) \(String(describing: sound)) \(notes)")
        }
    }

    /// A tab behind that sounds accounts for what the Mac plays: the video in front may still be waiting for its click.
    @Test func theSoundOfAnotherTabIsNotOfTheVideoInFront() async {
        let tab = Self.element("tab", .tab, "AXRadioButton", Rect(x: 90, y: 50, width: 200, height: 30), depth: 1, "Rádio - Reproduzindo áudio")
        let stopped = Self.screen(fullScreen: false, frame: Self.cover, others: [tab]), shown = Self.screen(fullScreen: false, controls: true, frame: Self.cover, others: [tab])
        let scene = Scene(stopped, revealed: stopped, started: shown, after: shown, model: [[Self.click(.point(Self.cover.center)), .control(.done)]], sound: true)
        let clicks = await Self.clicks(scene.say("pula pro meio do vídeo"))
        #expect(clicks.count == 2 && clicks.first == Self.cover.center, "\(clicks) \(scene.log.all)")
        #expect(await scene.asked.map(\.plannerNote) == [PlayerControls.notStartedNote])
    }

    /// The model started it by a key, and then its click on the picture would pause it.
    @Test func whatStartsOnTheWayIsNotClickedOn() async throws {
        let stopped = Self.screen(fullScreen: false, frame: Self.cover), space = PlannedStep.action(LoopTestFixtures.step(.press(try KeyCombo(key: "space"))))
        let scene = Scene(stopped, model: [[space, Self.click(.point(Self.cover.center))], [.control(.cannot("Não achei a barra."))]], keyPlays: true)
        let did = await scene.say("pula pro meio do vídeo")
        #expect(did.contains { if case .press = $0 { true } else { false } } && Self.clicks(did).isEmpty, "\(did) \(scene.log.all)")
    }

    // MARK: So much forward or back, once

    /// The model moved the media, and the bar comes up only then: so much forward or back is not done again on it. A place is still taken there.
    @Test(arguments: [
        ("avança 30 segundos", false), ("volta 10 segundos do vídeo", false), ("adianta 1 minuto aí", false), ("skip ahead 30 seconds", false),
        ("vai pro minuto um do vídeo", true), ("pula pro meio do vídeo", true)
    ])
    func whatTheModelMovedIsNotMovedAgain(said: String, isAPlace: Bool) async throws {
        let foot = Point(x: 500, y: Self.cover.maxY - 10), wait = PlannedStep.action(LoopTestFixtures.step(.wait(milliseconds: 500)))
        for moved in [PlannedStep.action(LoopTestFixtures.step(.press(try KeyCombo(key: "right")))), Self.click(.point(foot))] {
            let scene = Scene(Self.barless(frame: Self.cover), model: [[moved, wait, .control(.done)], [.control(.done)]],
                              late: Self.screen(fullScreen: false, controls: true, frame: Self.cover))
            let did = await scene.say(said), acts = did.filter { if case .moveMouse = $0 { false } else if case .wait = $0 { false } else { true } }
            #expect(acts.count == (isAPlace ? 2 : 1), "\(said) \(acts) \(scene.log.all)")
            #expect(scene.log.contains("the bar came up") == isAPlace, "\(said) \(scene.log.all)")
        }
    }

    /// Looked for with the pointer, nothing moved: the bar that came up takes it there.
    @Test func whatTheModelOnlyLookedForIsMovedOnTheBar() async {
        let look = [PlannedStep.action(LoopTestFixtures.step(.moveMouse(to: Point(x: 500, y: 600)))), .control(.done)]
        for said in ["avança 30 segundos", "pula pro meio do vídeo"] {
            let scene = Scene(Self.barless(frame: Self.cover), model: [look, [.control(.done)]],
                              revealedLater: Self.screen(fullScreen: false, controls: true, frame: Self.cover))
            #expect(await Self.clicks(scene.say(said)).count == 1, "\(said) \(scene.log.all)")
        }
    }

    // MARK: No player on the page

    /// A map or a drawing with nothing written in it is no video, and "volta 10 segundos" may be about it: the click goes through. With
    /// words that name the video, or with a player there, it is of the media.
    @Test(arguments: [("volta 10 segundos", false), ("adianta um pouco", false), ("avança 30 segundos", false), ("volta 10 segundos do vídeo", true)])
    func aTimeWithNoPlayerSaysNothingOfAPicture(said: String, isOfTheMedia: Bool) async {
        let map = Rect(x: 300, y: 200, width: 600, height: 600)
        let screen = Self.screen(fullScreen: false, frame: map, others: [
            Self.element("title", .staticText, "AXStaticText", Rect(x: 120, y: 140, width: 300, height: 30), depth: 2, "Simulador")])
        let other = Point(x: map.minX + 80, y: map.minY + 90)
        let scene = Scene(screen, model: [[Self.click(.point(map.center))], [Self.click(.point(other)), .control(.done)], [.control(.done)]], leaves: true)
        let did = await scene.say(said)
        #expect(Self.clicks(did) == (isOfTheMedia ? [map.center] : [map.center, other]), "\(said) \(did) \(scene.log.all)")
        #expect(isOfTheMedia || Self.moves(did) == 0 && !scene.log.contains("onThePicture"), "\(said) \(scene.log.all)")
    }

    // MARK: A window whose page has the shape of a video

    private static func tall(controls: Bool) -> AccessibilitySnapshot {
        let window = Rect(x: 0, y: 30, width: 1512, height: 944), page = Rect(x: 0, y: 117, width: 1512, height: 857)
        let frame = Rect(x: 306, y: 190, width: 900, height: 507)
        var inside = video(frame, controls: controls, paused: false)
        if controls {
            var full = element("full", .button, "AXButton", Rect(x: frame.maxX - 80, y: frame.maxY - 88, width: 48, height: 48), depth: 4, "entrar no modo tela cheia")
            full.actions = ["AXPress"]
            inside.append(full)
        }
        for index in inside.indices { inside[index].depth += 4 }
        return AccessibilitySnapshot(app: browser, windowTitle: "Tocador", elements: [
            element("w", .window, "AXWindow", window, depth: 0), element("frame", .group, "AXGroup", window, depth: 1),
            element("around", .group, "AXGroup", Rect(x: 0, y: 116, width: 1512, height: 858), depth: 2), element("holder", .group, "AXGroup", page, depth: 3),
            element("scroll", .scrollArea, "AXScrollArea", page, depth: 4), element("page", .other, "AXWebArea", page, depth: 5),
        ] + inside, capturedAt: Date())
    }

    /// The pointer goes over the video, not over the page: its own button comes up, and the browser stays as it is.
    @Test(arguments: ["coloca em tela cheia", "coloca o vídeo em tela cheia", "full screen"])
    func fullScreenIsOfTheVideoInAPageOfItsShape(said: String) async {
        let scene = Scene(Self.tall(controls: false), revealed: Self.tall(controls: true))
        let did = await scene.say(said), video = Rect(x: 306, y: 190, width: 900, height: 507)
        let moves = did.compactMap { if case let .moveMouse(to) = $0 { to } else { nil } }
        #expect(moves.count == 2 && moves.allSatisfy(video.contains), "\(moves)")
        #expect(did.contains { if case let .performElementAction(id, _) = $0 { id.rawValue == "full" } else { false } }, "\(did)")
    }

    /// What is not for a place of the media goes on as it was.
    @Test func otherRequestsMayClickOnThePicture() async {
        let point = Point(x: 756, y: 492)
        let scene = Scene(Self.screen(), model: [])
        #expect(!PlayerControls.isOnThePicture(.click(target: .element(ElementID(rawValue: "play")), button: .left, count: 1), in: Self.screen(controls: true)))
        #expect(!PlayerControls.isOnThePicture(.moveMouse(to: point), in: Self.screen()))
        #expect(PlayerControls.isOnThePicture(.click(target: .point(point), button: .left, count: 1), in: Self.screen()))
        await scene.harness.coordinator.stop()
    }
}
