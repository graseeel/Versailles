import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// What the browser shows, and how it was read: the glance, the tree with no picture, or whole.
private actor Page: Observer {
    private var screen: AccessibilitySnapshot
    private var generation: UInt64 = 0
    private(set) var trees = 0
    private(set) var whole = 0
    private let time: TextModelWaitClock
    /// How long the page takes to be read, and whether it is only its tree that is.
    private let takes: Duration, readsTrees: Bool

    init(_ screen: AccessibilitySnapshot, time: TextModelWaitClock, takes: Duration, readsTrees: Bool) {
        (self.screen, self.time, self.takes, self.readsTrees) = (screen, time, takes, readsTrees)
    }

    private func readSlowly() async throws { if takes > .zero { try await time.sleep(time.now().advanced(by: takes)) } }

    /// How many times the page was read, as a tree or whole, before the search.
    private(set) var readBefore: Int?

    func show(_ screen: AccessibilitySnapshot) {
        self.screen = screen
        readBefore = trees + whole
    }

    private func update() -> ObservationUpdate {
        generation += 1
        return ObservationUpdate(snapshot: screen, generation: generation)
    }

    func beginActiveObservation() async {}
    func endActiveObservation() async {}
    func listenBeforeAction() async {}
    func readiness(of app: AppRef, forTyping: Bool) async -> StepReadiness? { nil }
    func glance() async -> ObservationUpdate? {
        ObservationUpdate(snapshot: AccessibilitySnapshot(
            app: screen.app, windowTitle: screen.windowTitle, elements: screen.elements.filter { $0.rawRole == "AXWebArea" }, capturedAt: screen.capturedAt))
    }
    func tree() async -> ObservationUpdate? {
        trees += 1
        guard readsTrees, (try? await readSlowly()) != nil else { return nil }
        return update()
    }
    func currentObservation() async throws -> ObservationUpdate {
        whole += 1
        try await readSlowly()
        return update()
    }
    func reobserve(after action: Action) async throws -> ObservationUpdate { update() }
    func readNow() async throws -> ObservationUpdate { update() }
}

private actor Speakers: MediaPlaybackProbing {
    private var plays = false
    func start() { plays = true }
    func isAudioPlaying() async -> Bool? { plays }
    func isAnySoundPlaying() async -> Bool? { plays }
}

private struct Apps: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        ["notas", "notes"].contains(TextNormalizer.normalize(name)) ? FastPathApplication(displayName: "Notas", bundleID: "com.example.notes") : nil
    }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
    func isApplicationRunning(bundleID: String) -> Bool? { false }
}

/// The real router with no model, keeping what it would have asked of one.
private actor Router: TurnRouter, ScreenlessRouting {
    private let engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: Apps()))
    private(set) var notes: [String?] = []

    nonisolated func screenNeed(_ transcript: Transcript, context: RoutingContext) -> ScreenNeed { engine.screenNeed(transcript, context: context) }
    nonisolated func needsNoModel(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, context: RoutingContext) -> Bool {
        engine.needsNoModel(transcript, on: snapshot, context: context)
    }
    func warmUp() async {}
    func speculate(transcript: Transcript, context: RoutingContext) async -> PreparedRoute? { nil }
    func cancelSpeculation() async {}
    /// As the application hands it on: what cannot be decided comes with what to say.
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        let decision = try await engine.route(
            transcript: transcript, snapshot: context.snapshot, screenImage: context.screenImage, context: RouterSessionContext(context), speculated: nil)
        switch decision {
        case let .steps(steps, _, .decision): return .decision(steps: steps)
        case let .steps(steps, _, _): return .local(steps: steps)
        case let .planned(stream, _): return .planner(stream: stream)
        case let .unableToDecide(message, _): return .local(steps: [], spokenReply: message)
        case .ignored: return .ignore
        case let .continuous(request, _): return .continuous(request)
        }
    }
    func continuePlanner(transcript: Transcript, context: RoutingContext) async throws -> AsyncThrowingStream<PlannedStep, Error>? {
        notes.append(context.plannerNote)
        return makePlannedStream([.control(.cannot("nada"))])
    }
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    var all: [String] { lock.withLock { lines } }
    var append: @Sendable (String) -> Void { { line in self.lock.withLock { self.lines.append(line) } } }
}

private struct Session {
    let coordinator: SessionCoordinator
    let page: Page
    let router = Router()
    let executor: FakeStepExecutor
    let overlay = LoopFakeOverlay()
    let log = Lines()
    let time = ManualTimeSource()
    let speakers = Speakers()
    let bus = EventBus()

    /// `results`: what the search opens on. `takes`: how long the page before it takes to be read.
    init(_ screen: AccessibilitySnapshot, results: AccessibilitySnapshot? = nil, takes: Duration = .zero, readsTrees: Bool = true) {
        let page = Page(screen, time: time.source, takes: takes, readsTrees: readsTrees), speakers = speakers
        self.page = page
        let executor = FakeStepExecutor(customHandler: { step in
            if case .openURL = step.action { if let results { await page.show(results) } } else { await speakers.start() }
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
        })
        self.executor = executor
        coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: router, gate: FakeStepGate(), executor: executor, observer: page, voice: FakeVoiceIO(), overlay: overlay,
                journal: ActionJournal(), eventBus: bus, diagnostics: log.append, mediaPlayback: speakers),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)), applicationResolver: Apps(),
            timeSource: time.source)
    }

    func say(_ text: String, _ origin: RequestOrigin = .openMicrophone) async {
        let clock = Task { [time] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1))
                time.advance(by: .milliseconds(20))
            }
        }
        var said = LoopTestFixtures.transcript(text)
        said.origin = origin
        await coordinator.runTurn(transcript: said)
        clock.cancel()
    }

    var done: [String] {
        get async {
            await executor.executedSteps.map { step in
                switch step.action {
                case .openURL: "open"
                case let .click(.element(id), _, _): "click " + id.rawValue
                default: "other"
                }
            }
        }
    }
    func shown(_ text: String) async -> Bool { await overlay.states.contains { $0.1 == text } }
}

@Suite("Play by name: what the page already lists", .timeLimit(.minutes(5)))
struct ShownByNameLoopTests {
    @Test("the video in view is pressed: no search, no model, one reading", arguments: [
        ("coloca a música Oceano do Djavan", "click t2", 1, 0), ("coloque esse vídeo do Came Kit ali", "click t0", 1, 0), ("play that KamiKit video", "click t0", 1, 0),
    ])
    func theOneInViewIsPressed(_ text: String, _ step: String, _ trees: Int, _ whole: Int) async {
        let session = Session(Shelf.page())
        await session.say(text)
        #expect(await session.done == [step])
        #expect(await session.router.notes.isEmpty)
        #expect(await session.page.trees == trees)
        #expect(await session.page.whole == whole)
        #expect(await session.overlay.states.filter { $0.0 == .error }.isEmpty)
        #expect(await session.coordinator.state == .idle)
        #expect(session.log.all.contains("play by name chosen=shown"))
        #expect(!session.log.all.contains { $0.contains("KamiKit") || $0.contains("Oceano") || $0.contains("Came") })
        await session.coordinator.stop()
    }

    @Test("asked in another way, or politely, it is pressed at once too", arguments: [
        ("coloca a música Oceano do Djavan, por gentileza", "click t2"), ("Por gentileza, toca o segundo vídeo se não for incômodo.", "click t1"), ("quero ver o vídeo do KamiKit", "click t0"),
        ("se puder, roda o vídeo do KamiKit", "click t0"), ("dá play no segundo", "click t1"), ("deixa eu ver o do KamiKit", "click t0"), ("deixa eu ver o segundo vídeo", "click t1"), ("quero ver o segundo vídeo, obrigado", "click t1"),
        ("abre o vídeo do KamiKit", "click t0"), ("I want to watch the second video, if you don't mind", "click t1"),
    ])
    func askedInAnotherWay(_ text: String, _ step: String) async {
        let session = Session(Shelf.page())
        await session.say(text, .shortcut)
        #expect(await session.done == [step])
        #expect(await session.router.notes.isEmpty)
        #expect(await session.page.trees == 1)
        #expect(await session.page.whole == 0)
        #expect(await session.overlay.states.filter { $0.0 == .error }.isEmpty)
        await session.coordinator.stop()
    }

    @Test("what is done without the courtesy is shown as it was said")
    func shownAsSaid() async {
        let session = Session(Shelf.page()), events = await session.bus.subscribe()
        await session.say("toca o segundo vídeo, por gentileza", .shortcut)
        await session.bus.publish(.assistantSpeech("sentinel"))
        var shown: [String] = []
        for await event in events {
            if case let .transcript(said) = event { shown.append(said.text) }
            if case .assistantSpeech("sentinel") = event { break }
        }
        #expect(shown == ["toca o segundo vídeo, por gentileza"])
        #expect(await session.done == ["click t1"])
        await session.coordinator.stop()
    }

    @Test("asked which one, the short answer presses it with no model", arguments: [
        ("o segundo", "click t1"), ("o do Djavan", "click t2"), ("the first one", "click t0"), ("toca o segundo", "click t1"), ("a 3", "click t2"), ("número 2", "click t1"),
    ])
    func theAnswerGoesOn(_ answer: String, _ step: String) async {
        let session = Session(Shelf.page())
        await session.say("coloca esse vídeo do Astronauta ali")
        #expect(await session.done.isEmpty)
        #expect(await session.shown(SpokenMessages.whichToPlay(Shelf.cards.map(\.title), naming: 3)))
        await session.say(answer)
        #expect(await session.done == [step])
        #expect(await session.router.notes.isEmpty)
        await session.coordinator.stop()
    }

    @Test func anyOtherAnswerIsTheModelsWithoutTheWordsOfThePage() async {
        let session = Session(Shelf.page())
        await session.say("coloca esse vídeo do Astronauta ali")
        await session.say("aquele mais escuro no canto")
        #expect(await session.done.isEmpty)
        let note = await session.router.notes.first??.description ?? ""
        #expect(note.contains(ShownByName.Offer.neutralQuestion))
        #expect(!note.contains("geladeira"))
        await session.coordinator.stop()
    }

    @Test("a search whose first result says nothing like it is left open, and asked about")
    func aGuessIsNotPressed() async {
        let others = Shelf.results([("Receita de bolo de cenoura", "Cozinha da Lia"), ("Trilha na serra", "Pé na Estrada")], title: "Quimera Boreal - YouTube")
        let session = Session(Shelf.page(), results: others)
        await session.say("coloca a música Quimera Boreal")
        #expect(await session.done == ["open"])
        #expect(await session.shown(SpokenMessages.searchOpenedWhichOne()))
        #expect(await session.router.notes.isEmpty)
        #expect(session.log.all.contains { $0.hasPrefix("play by name chosen=ask") })
        await session.say("o segundo")
        #expect(await session.done == ["open", "click t1"])
        await session.coordinator.stop()
    }

    @Test("asked which one, an order that says it all is done as if nothing had been asked, and the question is over", arguments: [
        "aumenta o volume", "abre o Notas", "próxima aba", "pausa", "volume up", "open Notes", "next tab", "tela cheia",
        "mais alto", "põe mais baixo", "pra baixo", "mais pra cima", "louder",
    ])
    func anOrderIsNoAnswer(_ order: String) async {
        let session = Session(Shelf.page()), alone = Session(Shelf.page())
        await alone.say(order)
        await session.say("coloca esse vídeo do Astronauta ali")
        let (trees, whole) = (await session.page.trees, await session.page.whole)
        await session.say(order)
        #expect(await session.done == alone.done)
        #expect(await session.page.trees - trees == alone.page.trees)
        // With nothing playing, "pausa" ends the listening that waited for the answer.
        if order != "pausa" { #expect(await session.page.whole - whole == alone.page.whole) }
        #expect(await session.router.notes.isEmpty)
        #expect(await session.overlay.states.allSatisfy { $0.1 != SessionCoordinator.declinedMessage })
        await session.say("o do Djavan")
        #expect(await !session.done.contains("click t2"))
        #expect(!session.log.all.contains("play which one answered"))
        await session.coordinator.stop()
        await alone.coordinator.stop()
    }

    @Test func askedWhichOnePausaPausesWhatPlays() async {
        let session = Session(Shelf.page()), alone = Session(Shelf.page())
        await session.speakers.start()
        await alone.speakers.start()
        await alone.say("pausa")
        await session.say("coloca esse vídeo do Astronauta ali")
        await session.say("pausa")
        let (done, expected) = (await session.done, await alone.done)
        #expect(done == expected)
        #expect(await session.router.notes.isEmpty)
        #expect(!session.log.all.contains("play which one answered"))
        await session.coordinator.stop()
        await alone.coordinator.stop()
    }

    @Test("asked which one, by where it is", arguments: [("o de baixo", "click t2"), ("the top one", "click t0"), ("o do meio", "click t1")])
    func thePlaceAnswers(_ answer: String, _ step: String) async {
        let session = Session(Shelf.results([("Gato tenta abrir a geladeira", "KamiKit"), ("Oceano", "Djavan"), ("Tour pela nave do jogo", "Nerd Cabuloso")], title: "VideoTube"))
        await session.say("coloca esse vídeo do Astronauta ali")
        await session.say(answer)
        #expect(await session.done == [step])
        #expect(await session.router.notes.isEmpty)
        await session.coordinator.stop()
    }

    @Test("a page that takes long to be read is not waited for: the search opens", arguments: [true, false])
    func aSlowPageIsNotWaitedFor(_ readsTrees: Bool) async {
        let found = Shelf.results([("Oceano", "Djavan")], title: "Oceano do Djavan - YouTube")
        for (takes, step) in [(Duration.milliseconds(200), "click t2"), (.seconds(3), "open")] {
            let session = Session(Shelf.page(), results: found, takes: takes, readsTrees: readsTrees)
            let start = session.time.elapsed
            await session.say("toca a música Oceano do Djavan")
            #expect(await session.done.first == step)
            #expect(await session.router.notes.isEmpty)
            if step == "open" { #expect(session.time.elapsed - start < .seconds(3), "the page was waited for") }
            await session.coordinator.stop()
        }
    }

    @Test func aNameNoneOfThemHasIsSearchedFor() async {
        let session = Session(Shelf.page(), results: Shelf.results([("Sozinho", "Caetano Veloso")], title: "Caetano Veloso - YouTube"))
        await session.say("coloca esse vídeo do Astronauta ali")
        await session.say("Toca Caetano Veloso")
        #expect(await session.done == ["open", "click t0"])
        #expect(await session.router.notes.isEmpty)
        await session.coordinator.stop()
    }

    @Test("with its search ready, a video is looked for in a page for no longer than that, and in no other window", arguments: [
        "coloca o vídeo do Came Kit", "toca o vídeo do Came Kit", "bota o clipe do Came Kit", "play the video by Came Kit",
    ])
    func itsSearchIsReady(_ text: String) async {
        let found = Shelf.results([("Gato dorme", "KamiKit")], title: "Came Kit - YouTube")
        let near = Session(Shelf.page(), results: found)
        await near.say(text)
        #expect(await near.done == ["click t0"])
        #expect(await near.page.trees == 1)
        #expect(await near.page.whole == 0)
        await near.coordinator.stop()

        let note = Shelf.element("note", .textField, "Lista", Rect(x: 0, y: 80, width: 900, height: 700))
        let notes = AccessibilitySnapshot(app: AppRef(bundleID: "dev.test.notes", name: "Notes", pid: 9), windowTitle: "Lista", elements: [note], capturedAt: Date(timeIntervalSince1970: 1_000))
        for (screen, reads) in [(Shelf.page(), 1), (notes, 0)] {
            let session = Session(screen, results: found, takes: .seconds(3))
            let start = session.time.elapsed
            await session.say(text)
            #expect(await session.done.first == "open")
            #expect(session.time.elapsed - start < .seconds(3), "the window was waited for")
            let read = await session.page.readBefore
            #expect(read == reads)
            #expect(await session.router.notes.isEmpty)
            await session.coordinator.stop()
        }
    }
}
