import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// Silent until `starts`, a click of the request.
private actor SoundOfAClick: MediaPlaybackProbing {
    private(set) var isPlaying: Bool
    init(playing: Bool = false) { isPlaying = playing }
    func start() { isPlaying = true }
    func isAudioPlaying() async -> Bool? { isPlaying }
    func isAnySoundPlaying() async -> Bool? { isPlaying }
}

/// Runs the test's time while `body` runs: the loop's polls sleep on it.
private func withTimePassing(_ time: ManualTimeSource, _ body: () async -> Void) async {
    let clock = Task {
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(1))
            time.advance(by: .milliseconds(50))
        }
    }
    await body()
    clock.cancel()
}

private func item(_ id: String, _ role: ElementRole, _ label: String, y: Double = 200) -> ScreenElement {
    ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: role == .link ? "AXLink" : "AX" + role.rawValue, label: label,
                  frame: Rect(x: 20, y: y, width: 400, height: 30), isEnabled: true, actions: ["AXPress"])
}

@Suite("A request to play ends when it plays", .timeLimit(.minutes(5)))
struct PlaysAndEndsTests {
    private static let screen = LoopTestFixtures.snapshot(elements: [item("video", .link, "Debussy - Suite Bergamasque"), item("other", .link, "Outro"),
                                                                     item("field", .textField, "Pesquisar")])

    private static func click(_ id: String) -> PlannedStep {
        .action(LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: id)), button: .left, count: 1), origin: .planner))
    }

    /// The page the click on `video` opens, playing.
    private static let opened = LoopTestFixtures.snapshot(elements: [item("pause", .button, "Pausar"), item("title", .staticText, "Debussy - Suite Bergamasque")])

    /// `first`: the model's first answer. The click on `video` starts the sound when `starts`, or `late`: only while the next
    /// one is tried; with `opens`, it brings the page of the video. The one on `other` always fails.
    private func run(
        _ request: String, first: [PlannedStep], starts: Bool = true, late: Bool = false, before: Bool = false, opens: Bool = false,
        on screen: AccessibilitySnapshot = screen
    ) async -> (LoopTestHarness, rounds: Int) {
        let sound = SoundOfAClick(playing: before), observer = FakeObserver(snapshot: screen)
        let executor = FakeStepExecutor(customHandler: { step in
            if case .click(.element(ElementID(rawValue: "other")), _, _) = step.action {
                if late { await sound.start() }
                return ActionExecutionResult(step: step, outcome: .failed(reason: "Approved element is no longer on screen"), duration: .zero,
                                             effectApplied: false)
            }
            if starts, !late, case .click(.element(ElementID(rawValue: "video")), _, _) = step.action { await sound.start() }
            if opens { await observer.setSnapshot(Self.opened) }
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
        })
        let router = FakeTurnRouter(routeHandler: { _, _ in .planner(stream: makePlannedStream(first)) },
                                    continueHandler: { _, _ in makePlannedStream([Self.click("other")]) })
        let harness = LoopTestHarness(observer: observer, router: router, executor: executor, mediaPlayback: sound)
        await withTimePassing(harness.time) { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(request)) }
        let rounds = await router.continuationContexts.count
        return (harness, rounds)
    }

    @Test("the click that starts it is the last step", arguments: ["toca Claire Deloon", "play Claire Deloon", "Abre o YouTube e toca Claire Deloon."])
    func theClickThatPlaysEndsIt(request: String) async {
        for first in [[Self.click("video")], [Self.click("video"), Self.click("other")]] {
            let (harness, rounds) = await run(request, first: first)
            #expect(rounds == 0)
            #expect(await harness.executor.executedSteps.count == 1)
            #expect(await harness.overlay.states.filter { $0.0 == .error }.isEmpty)
            #expect(await harness.coordinator.state == .idle)
        }
    }

    @Test("the second click fails because the first one opened the video, whose sound came late", arguments: [
        "Abre o YouTube e toca Claire Deloon.", "play Claire Deloon",
    ])
    func aFailureOverTheSoundIsNoFailure(request: String) async {
        let (harness, rounds) = await run(request, first: [Self.click("video"), Self.click("other")], late: true)
        #expect(rounds == 0)
        #expect(await harness.overlay.states.filter { $0.0 == .error }.isEmpty)
        #expect(await harness.coordinator.state == .idle)
    }

    @Test("over another sound, what was pressed is open and plays: no other click, no other question, no error", arguments: [
        "Coloque essa música.", "toca essa música aí", "play that song", "coloca esse vídeo",
    ])
    func whatOpenedOverAnotherSoundEndsIt(request: String) async {
        for first in [[Self.click("video")], [Self.click("video"), Self.click("other")]] {
            let (harness, rounds) = await run(request, first: first, before: true, opens: true)
            #expect(rounds == 0)
            #expect(await harness.executor.executedSteps.count == 1)
            #expect(await harness.overlay.states.filter { $0.0 == .error }.isEmpty)
            #expect(await harness.coordinator.state == .idle)
        }
    }

    @Test("a click too many is no error when the video is open and plays, though nothing is heard yet", arguments: ["Coloque essa música.", "play that song"])
    func aClickTooManyOverAVideoThatPlays(request: String) async {
        let (harness, rounds) = await run(request, first: [Self.click("video"), Self.click("other")], starts: false, opens: true)
        #expect(rounds == 0)
        #expect(await harness.overlay.states.filter { $0.0 == .error }.isEmpty)
    }

    @Test("a player that was there before proves nothing")
    func thePauseButtonOfAnotherPlayer() async {
        let bar = LoopTestFixtures.snapshot(elements: [item("video", .link, "Debussy - Suite Bergamasque"), item("other", .link, "Outro"), item("pause", .button, "Pausar")])
        let (_, rounds) = await run("Coloque essa música.", first: [Self.click("video")], before: true, on: bar)
        #expect(rounds > 0)
    }

    @Test func aClickThatPlaysNothingGoesOnAsBefore() async {
        let (harness, rounds) = await run("toca Claire Deloon", first: [Self.click("video")], starts: false)
        #expect(rounds > 0)
        #expect(await harness.overlay.states.contains { $0.0 == .error })
    }

    @Test("sound that was there before proves nothing, and another request is not about sound",
          arguments: [("toca Claire Deloon", true), ("clica em Debussy", false)])
    func otherwiseTheModelIsAsked(request: String, before: Bool) async {
        let (_, rounds) = await run(request, first: [Self.click("video")], before: before)
        #expect(rounds > 0)
    }
}

@Suite("A request to play with another one after it", .timeLimit(.minutes(5)))
struct PlaysAndGoesOnTests {
    @Test(arguments: [
        ("Toca Clair de Lune no YouTube e abre o Notas.", "abre o Notas."), ("Coloca uma música do Queen e vai pro meio.", "vai pro meio."),
        ("Toca Queen, depois minimiza a janela.", "minimiza a janela."), ("Play Queen and open Notes.", "open Notes."),
        ("Play Queen, then skip 30 seconds.", "skip 30 seconds."), ("Toca Queen. Abre o Notas.", "Abre o Notas."),
        ("Toca Queen e em seguida abre o Notas", "abre o Notas"), ("Play Queen and after that open Notes", "open Notes"),
        ("Toca Queen e me avisa quando acabar", "avisa quando acabar"), ("Abre o YouTube, toca Queen e fecha o Notas", "fecha o Notas"),
        ("Toca Simon e Garfunkel e abre o Notas", "abre o Notas"), ("Toca Queen e minimiza", "minimiza"),
        ("Toca Queen e repete", "repete"), ("Toca Queen e pausa", "pausa"),
        ("Coloca uma música pra tocar e manda um e-mail pra Ana", "manda um e-mail pra Ana"), ("play Queen and pause the other tab", "pause the other tab"),
    ])
    func somethingIsLeft(request: String, rest: String) {
        #expect(PlaybackRequest.orderAfterPlaying(request) == rest)
        #expect(PlayByName.read(LoopTestFixtures.transcript(request), front: nil) == nil, "the whole of it would be the name")
    }

    @Test(arguments: [
        "Abre o YouTube e toca Claire Deloon.", "Pesquisa Queen e toca a primeira.", "Toca Simon e Garfunkel.", "Toca Sandy e Junior.",
        "Play Hall and Oates.", "Toca Eduardo e Mônica.", "Toca Claire Deloon", "Toca Chitãozinho e Xororó, por favor.", "Play Simon and Garfunkel, please",
        "Toca Romeu e Julieta no YouTube", "Coloca uma música do Queen e toca", "Coloca uma música do Queen e dá o play", "Open YouTube and play Queen",
        "Play Earth, Wind and Fire", "Toca Tom, Vinicius e Toquinho", "Abre o Notas e depois toca Queen", "Toca Queen para mim", "abre o Notas e fecha o Mail",
        "Toca Vai e Volta", "Toca Abre e Fecha", "Play Twist and Shout",
    ])
    func nothingIsLeft(request: String) {
        #expect(PlaybackRequest.orderAfterPlaying(request) == nil)
    }

    @Test("only a name and where to play it: the sound is all there is to wait for", arguments: [
        "Toca Claire Deloon", "Abre o YouTube e toca Claire Deloon", "Toca Simon e Garfunkel", "Toca Evidências, do Chitãozinho e Xororó, por favor",
        "Play Mr. Brightside", "Play Bob Marley and the Wailers on YouTube", "Coloca uma música do Queen e dá o play", "Toca Enquanto Houver Sol",
    ])
    func onlyToPlay(request: String) {
        #expect(PlaybackRequest.asksOnlyToPlay(request))
    }

    @Test("in doubt, the request goes on after the sound", arguments: [
        "Toca Queen e já abre o Notas", "Toca Queen a partir do minuto 2", "Toca Queen desde o começo", "Toca Queen enquanto abre o Notas",
        "Toca Queen e em seguida Beatles", "Toca Queen e quero a letra também", "Toca Queen e curte o vídeo", "Play Queen and like it",
        "Toca Queen no Spotify, e o Notas também abre",
    ])
    func inDoubt(request: String) async {
        #expect(!PlaybackRequest.asksOnlyToPlay(request))
        let notes = PlannedStep.action(LoopTestFixtures.step(.openApplication(name: "Notas"), origin: .planner))
        let (harness, _, _) = await run(request, first: [Self.click("video"), notes, .control(.done)])
        #expect(await harness.executor.executedSteps.last?.action == .openApplication(name: "Notas"))
    }

    @Test("only a click that may play something is waited on", arguments: [("video", 1), ("play", 1), ("row", 1), ("cookies", 2)])
    func whatStartsTheMedia(clicked: String, steps: Int) async {
        let (harness, _, _) = await run("Toca Queen", first: [Self.click(clicked), Self.click("video"), .control(.done)])
        #expect(await harness.executor.executedSteps.count == steps)
    }

    private static let screen = LoopTestFixtures.snapshot(elements: [
        item("video", .link, "Queen - Radio Ga Ga"), item("other", .link, "Outro"), item("cookies", .button, "Aceitar cookies"),
        item("play", .button, "Reproduzir Queen"), item("row", .row, "Radio Ga Ga"),
    ])
    private static func click(_ id: String) -> PlannedStep {
        .action(LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: id)), button: .left, count: 1), origin: .planner))
    }

    /// The first answer is `first`; the second, `second` (or opens Notes and says it is done).
    private func run(_ request: String, first: [PlannedStep], second: [PlannedStep]? = nil) async -> (LoopTestHarness, FakeTurnRouter, waited: Duration) {
        let sound = SoundOfAClick(), asked = Instants(), harnessTime = ManualTimeSource()
        let executor = FakeStepExecutor(customHandler: { step in
            if case .click(.element(ElementID(rawValue: "other")), _, _) = step.action {
                return ActionExecutionResult(step: step, outcome: .failed(reason: "Approved element is no longer on screen"), duration: .zero,
                                             effectApplied: false)
            }
            if case .click = step.action {
                asked.note(harnessTime.source.now())
                await sound.start()
            }
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
        })
        let notes = PlannedStep.action(LoopTestFixtures.step(.openApplication(name: "Notas"), origin: .planner))
        let router = FakeTurnRouter(routeHandler: { _, _ in .planner(stream: makePlannedStream(first)) }, continueHandler: { _, _ in
            asked.note(harnessTime.source.now())
            return makePlannedStream(second ?? [notes, .control(.done)])
        })
        let harness = LoopTestHarness(time: harnessTime, observer: FakeObserver(snapshot: Self.screen), router: router, executor: executor, mediaPlayback: sound)
        await withTimePassing(harnessTime) { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(request)) }
        return (harness, router, asked.elapsed)
    }

    @Test(arguments: ["Toca Queen no YouTube e abre o Notas.", "Play Queen, then open Notes."])
    func theRestIsDone(request: String) async {
        let (harness, router, _) = await run(request, first: [Self.click("video")])
        #expect(await router.continuationContexts.count == 1)
        #expect(await harness.executor.executedSteps.last?.action == .openApplication(name: "Notas"))
        #expect(await harness.overlay.states.filter { $0.0 == .error }.isEmpty)
    }

    @Test("a click left over from before the media opened is no error, and the model is told what is left", arguments: [
        "Toca Queen no YouTube e abre o Notas.", "Play Queen, then open Notes.",
    ])
    func aLeftoverClickIsForgiven(request: String) async throws {
        let (harness, router, _) = await run(request, first: [Self.click("video"), Self.click("other")])
        let context = try #require(await router.continuationContexts.first)
        let rest = try #require(PlaybackRequest.orderAfterPlaying(request))
        #expect("\(context)".contains(PlaybackRequest.playsNote(rest: rest)))
        #expect(await harness.executor.executedSteps.last?.action == .openApplication(name: "Notas"))
        #expect(await harness.overlay.states.filter { $0.0 == .error }.isEmpty)
        // Nothing else to do: the click forgiven does not come back as an error.
        let (done, _, _) = await run(request, first: [Self.click("video"), Self.click("other")], second: [.control(.done)])
        #expect(await done.overlay.states.filter { $0.0 == .error }.isEmpty)
    }

    @Test func onlyOneIsForgiven() async {
        let (harness, router, _) = await run("Toca Queen e abre o Notas", first: [Self.click("video"), Self.click("other")],
                                             second: [Self.click("video"), Self.click("other")])
        #expect(await router.continuationContexts.count == 2)
        #expect(await harness.overlay.states.contains { $0.0 == .error })
    }
}

@Suite("The results of a page, whatever was heard", .timeLimit(.minutes(5)))
struct ResultsByAnotherNameTests {
    private static let search = URL(string: "https://videos.example/results?search_query=Claire+Deloon")!
    private static let header = [item("h1", .link, "Início"), item("h2", .link, "Shorts"), item("h3", .link, "Página inicial"), item("h4", .link, "Você")]
    private static let results = [item("r1", .link, "Debussy - Clair de Lune"), item("r2", .link, "Clair de Lune (Extended)"),
                                  item("r3", .link, "Clair de Lune, 1 hour")]

    /// How long the wait took, on the clock of the test, and the readings, when the results come at reading `arrivesAt`.
    private func wait(arrivesAt: Int?) async -> (elapsed: Duration, line: String?, settled: Int) {
        let time = ManualTimeSource()
        let lines = Lines()
        let observer = FakeObserver(snapshot: LoopTestFixtures.snapshot(elements: []), reobserveHandler: { _, index in
            ObservationUpdate(snapshot: LoopTestFixtures.snapshot(elements: Self.header + (arrivesAt.map { index >= $0 } == true ? Self.results : [])),
                              generation: UInt64(index + 2))
        })
        let asked = Instants()
        let open = LoopTestFixtures.step(.openURL(Self.search), origin: .planner)
        let router = FakeTurnRouter(routeHandler: { _, _ in
            asked.note(time.source.now())
            return .planner(stream: makePlannedStream([.action(open)]))
        }, continueHandler: { _, _ in
            asked.note(time.source.now())
            return makePlannedStream([.control(.cannot("fim"))])
        })
        let harness = LoopTestHarness(time: time, observer: observer, router: router, diagnostics: { lines.add($0) }, mediaPlayback: SoundOfAClick())
        await withTimePassing(time) { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("toca Claire Deloon")) }
        return (asked.elapsed, lines.all.last { $0.contains("page results=") }, await observer.pictures.count)
    }

    @Test func aNameHeardWrongDoesNotSpendTheWholeWait() async {
        let (elapsed, line, settled) = await wait(arrivesAt: 1)
        #expect(line?.hasSuffix("page results=7") == true, "\(line ?? "")")
        #expect(elapsed < .seconds(2), "\(elapsed)")
        #expect(settled <= 1, "only the page that opened is waited for to settle, not each look at it")
    }

    @Test func theHeaderAloneIsNoList() async {
        let (elapsed, line, _) = await wait(arrivesAt: nil)
        #expect(line?.hasSuffix("page results=0") == true, "\(line ?? "")")
        #expect(elapsed >= PlaybackRequest.pageWait)
    }

    @Test func aListNeedsTitles() {
        func list(_ elements: [ScreenElement], before: [ScreenElement] = []) -> Int {
            PlaybackRequest.newList(in: LoopTestFixtures.snapshot(elements: elements), before: LoopTestFixtures.snapshot(elements: before)).count
        }
        #expect(list(Self.results) == 3)
        #expect(list(Self.header) == 0)
        #expect(list(Self.results, before: Self.results) == 0)
        #expect(list(Array(Self.results.prefix(2))) == 0)
    }
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [String] = []
    func add(_ line: String) { lock.withLock { kept.append(line) } }
    var all: [String] { lock.withLock { kept } }
}

private final class Instants: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [ContinuousClock.Instant] = []
    func note(_ instant: ContinuousClock.Instant) { lock.withLock { kept.append(instant) } }
    var elapsed: Duration { lock.withLock { kept.count > 1 ? kept[0].duration(to: kept[1]) : .zero } }
}

@Suite("Waiting is no plan", .timeLimit(.minutes(5)))
struct WaitingAnswersTests {
    private func screen(_ elements: [ScreenElement]) -> AccessibilitySnapshot { LoopTestFixtures.snapshot(elements: elements) }

    /// How many answers of waits only `request` gets on `screens`, one after each.
    private func answers(_ request: String, _ screens: [[ScreenElement]]) -> Int {
        var waits = WaitingAnswers(request: request), before = screen(screens[0])
        for (index, elements) in screens.dropFirst().enumerated() {
            let after = screen(elements)
            if waits.waited(before: before, after: after) { return index + 1 }
            before = after
        }
        return screens.count - 1
    }

    private let link = item("a", .link, "Notícias")

    @Test("twice on a screen that brings nothing", arguments: ["clica em enviar", "click send"])
    func nothingComes(request: String) {
        #expect(answers(request, Array(repeating: [link], count: 8)) == 2)
        // A clock, and the controls of a player that hide and come back.
        #expect(answers(request, (0..<8).map { [link, item("t", .staticText, "10:0\($0)")] }) == 2)
        let controls = item("k", .button, "Pausar")
        #expect(answers(request, (0..<8).map { $0 % 2 == 0 ? [link, controls] : [link] }) == 2)
    }

    @Test func whatIsComingGetsItsTime() {
        let bar = ScreenElement(id: ElementID(rawValue: "p"), role: .other, rawRole: "AXProgressIndicator", frame: nil)
        let area = ScreenElement(id: ElementID(rawValue: "w"), role: .group, rawRole: "AXWebArea", frame: Rect(x: 0, y: 0, width: 800, height: 800))
        // A page that goes on filling, an amount that grows: six in all, as before.
        #expect(answers("clica em enviar", (0..<9).map { [item("n", .link, "Item " + String(repeating: "x", count: $0 + 1))] }) == 6)
        #expect(answers("clica em enviar", (0..<9).map { [link, item("t", .staticText, "\($0) MB de 80 MB")] }) == 6)
        // Exactly the same screen, and still loading: three.
        for loading in [[bar, link], [area], [item("s", .staticText, "Carregando…"), link], [item("s", .button, "Stop loading this page"), link]] {
            #expect(answers("clica em enviar", Array(repeating: loading, count: 8)) == 3)
        }
        #expect(answers("espera o download terminar e abre", Array(repeating: [link], count: 8)) == 3)
    }

    @Test("words that say it is at work", arguments: [
        ("Verificando…", 3), ("Verificando sua conta", 3), ("Exportando vídeo", 3), ("Exporting…", 3), ("Signing in", 3), ("Please wait", 3),
        ("Só um momento", 3), ("Salvar…", 2), ("Seguindo", 2), ("Trending", 2), ("Quando chega", 2),
    ])
    func atWork(shown: String, waits: Int) {
        #expect(answers("clica em enviar", Array(repeating: [item("s", .staticText, shown), link], count: 8)) == waits)
    }

    @Test func aStepBetweenTwoWaitsStartsAgain() {
        var waits = WaitingAnswers(request: "clica em enviar")
        let same = screen([link])
        let first = waits.waited(before: same, after: same)
        waits.acted()
        let second = waits.waited(before: same, after: same)
        let third = waits.waited(before: same, after: same)
        #expect([first, second, third] == [false, false, true])
    }

    @Test("the request ends and says so, with no third answer", arguments: ["clica em enviar", "click send"])
    func theRequestEnds(request: String) async {
        let wait = LoopTestFixtures.step(.wait(milliseconds: 500), origin: .planner)
        let router = FakeTurnRouter(routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(wait)])) },
                                    continueHandler: { _, _ in makePlannedStream([.action(wait)]) })
        let harness = LoopTestHarness(observer: FakeObserver(snapshot: screen([link])), router: router)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(request))
        #expect(await router.continuationContexts.count == 1)
        #expect(await harness.overlay.states.filter { $0.0 == .error }.compactMap(\.1) == [PlannerRoundPolicy.waitedForNothingMessage()])
    }

    @Test("the answer after a wait for nothing is told that nothing is coming, with no round more")
    func toldThatNothingIsComing() async {
        let told = PlannerRoundPolicy.waitedForNothingNote(after: nil)
        for (screens, note) in [(["Lembrete"], told), (["Lembrete", "Lembrete", "Lembrete com data"], nil), (["Lembrete", "Lembrete", "Carregando…"], nil)] {
            let model = TimedPlannerModel(rounds: [["click @a"], ["wait 500"], ["done"]], screen: { index in
                LoopTestFixtures.snapshot(elements: [item("a", .link, "Título"), item("s", .staticText, screens[min(index.map { $0 + 1 } ?? 0, screens.count - 1)])])
            })
            #expect(await model.run("me lembra de pagar o aluguel").shownErrors.isEmpty)
            #expect(model.plannerNotes == [nil, nil, note], "\(screens)")
        }
        #expect(PlannerRoundPolicy.waitedForNothingNote(after: .openURL(URL(string: "https://example.com")!)) == nil, "a page may still be on its way")
        #expect(PlannerRoundPolicy.waitedForNothingNote(after: .openApplication(name: "Mail")) == nil)
    }
}
