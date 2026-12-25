import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

private let browser = AppRef(bundleID: "dev.test.browser", name: "Browser", pid: 3)

private func element(
    _ id: String, _ role: ElementRole, _ rawRole: String, _ label: String?, _ frame: Rect, parent: String? = nil
) -> ScreenElement {
    ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, label: label, frame: frame,
                  isEnabled: true, actions: ["AXPress"], parent: parent.map { ElementID(rawValue: $0) }, app: browser)
}

private func screen(_ title: String, _ elements: [ScreenElement] = []) -> AccessibilitySnapshot {
    let page = element("page", .other, "AXWebArea", nil, Rect(x: 0, y: 80, width: 1_440, height: 820))
    return AccessibilitySnapshot(app: browser, windowTitle: title, elements: [page] + elements,
                                 capturedAt: Date(timeIntervalSince1970: 1_000), focusedElement: page.id)
}

private func results(_ title: String) -> AccessibilitySnapshot {
    let titles = ["Gato no telhado 3 minutos e 2 segundos", "Gato na caixa 6 minutos e 7 segundos",
                  "Gato dormindo 1 minuto e 5 segundos"]
    var elements: [ScreenElement] = []
    for (index, text) in titles.enumerated() {
        let frame = Rect(x: 690, y: 217 + Double(index) * 267, width: 280, height: 24)
        elements.append(element("h\(index)", .other, "AXHeading", nil, frame))
        elements.append(element("a\(index)", .link, "AXLink", text, frame, parent: "h\(index)"))
    }
    return screen(title, elements)
}

private let found = results("gatos - YouTube")
private let asked = "entra no youtube, pesquisa gatos e clica no primeiro"

/// The screens given, one for each reading, the last one for good.
private actor ChainScreens: Observer {
    private var screens: [AccessibilitySnapshot]
    private var generation: UInt64 = 0
    private(set) var readingsBeforeOpening = 0
    private var opened = false

    init(_ screens: [AccessibilitySnapshot]) { self.screens = screens }
    func open() { opened = true }

    private func next(taking: Bool) -> ObservationUpdate {
        generation += 1
        let shown = taking && screens.count > 1 ? screens.removeFirst() : screens[0]
        return ObservationUpdate(snapshot: shown, generation: generation)
    }

    func beginActiveObservation() async {}
    func endActiveObservation() async {}
    func listenBeforeAction() async {}
    func readiness(of app: AppRef, forTyping: Bool) async -> StepReadiness? { nil }
    func glance() async -> ObservationUpdate? { ObservationUpdate(snapshot: screen("Ajustes")) }
    func currentObservation() async throws -> ObservationUpdate {
        if !opened { readingsBeforeOpening += 1 }
        return next(taking: false)
    }
    func reobserve(after action: Action) async throws -> ObservationUpdate { next(taking: false) }
    func readNow() async throws -> ObservationUpdate { next(taking: true) }
}

/// The real router with no model; what is asked of one is kept.
private actor Router: TurnRouter, ScreenlessRouting, LeftoverRouting {
    private let engine = TurnRouterEngine()
    private(set) var askedModel: [String] = []

    nonisolated func screenNeed(_ transcript: Transcript, context: RoutingContext) -> ScreenNeed {
        engine.screenNeed(transcript, context: context)
    }
    nonisolated func hasLocalPath(_ transcript: Transcript) -> Bool { engine.hasLocalPath(transcript) }
    func warmUp() async {}
    func speculate(transcript: Transcript, context: RoutingContext) async -> PreparedRoute? { nil }
    func cancelSpeculation() async {}
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        try await engine.route(transcript: transcript, context: context)
    }
    func continuePlanner(
        transcript: Transcript, context: RoutingContext
    ) async throws -> AsyncThrowingStream<PlannedStep, Error>? {
        askedModel.append(transcript.text)
        return makePlannedStream([.control(.cannot("nada"))])
    }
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
                if short {
                    await Task.yield()
                    try Task.checkCancellation()
                } else {
                    try await Task.sleep(for: .seconds(3_600))
                }
            })
    }
}

private struct Session {
    let coordinator: SessionCoordinator
    let observer: ChainScreens
    let router = Router()
    let executor: FakeStepExecutor

    init(_ screens: [AccessibilitySnapshot]) {
        let observer = ChainScreens(screens)
        let executor = FakeStepExecutor(customHandler: { step in
            if case .openURL = step.action { await observer.open() }
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
        })
        self.observer = observer
        self.executor = executor
        coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: router, gate: FakeStepGate(), executor: executor, observer: observer, voice: FakeVoiceIO(),
                overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus()),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)),
            timeSource: ShortWaits().source)
    }

    func say(_ text: String) async {
        await coordinator.runTurn(transcript: LoopTestFixtures.transcript(text))
    }

    var done: [String] {
        get async {
            await executor.executedSteps.map { step in
                switch step.action {
                case let .openURL(url): "open " + url.absoluteString
                case let .click(.element(id), _, _): "click " + id.rawValue
                case .scroll: "scroll"
                case .press: "key"
                default: "other"
                }
            }
        }
    }
}

@Suite("Search, then an order on the results")
struct SearchThenOrderTests {
    private let opening = "open https://www.youtube.com/results?search_query=gatos"

    @Test(arguments: [asked, "pesquisa gatos no youtube e depois abre o primeiro vídeo",
                      "entra no youtube, pesquisa gatos e toca o primeiro",
                      "entra no youtube, pesquisa gatos, clica no primeiro",
                      "Entra no YouTube. Pesquisa gatos. Clica no primeiro."])
    func theWholeChainRunsWithNoModel(text: String) async {
        // The page in front starts with the same word and is not the results.
        let before = results("gatos engraçados - YouTube")
        let session = Session([before, screen("Nova guia"), found])

        await session.say(text)

        #expect(await session.done == [opening, "click a0"])
        #expect(await session.router.askedModel == [])
        #expect(await session.observer.readingsBeforeOpening == 0)
    }

    @Test func aLaterOrderWithItsOwnLocalWayTakesIt() async {
        let session = Session([found])

        await session.say("entra no youtube, pesquisa gatos e rola pra baixo")

        #expect(await session.done == [opening, "scroll"])
        #expect(await session.router.askedModel == [])
    }

    @Test func whatHasNoLocalWayGoesToTheModelAlone() async {
        let session = Session([found])

        await session.say("entra no youtube, pesquisa gatos e clica no botão de compartilhar")

        #expect(await session.done == [opening])
        #expect(await session.router.askedModel == ["clica no botão de compartilhar"])
    }

    @Test func whatFollowsThePressRunsAfterIt() async {
        let session = Session([found])

        await session.say("entra no youtube, pesquisa gatos, depois clica no segundo e coloca em tela cheia")

        #expect(await session.done == [opening, "click a1", "key"])
        #expect(await session.router.askedModel == [])
    }

    /// A fourth part, with no local way or not even read as an order, goes to the model: never into the search.
    @Test(arguments: [
        ("entra no youtube, pesquisa gatos, clica no primeiro, me manda o link", "me manda o link"),
        ("entra no youtube, pesquisa gatos, clica no primeiro, clica no botão de compartilhar",
         "clica no botão de compartilhar"),
    ])
    func aFourthPartNeverGoesIntoTheSearch(text: String, left: String) async {
        let session = Session([found])

        await session.say(text)

        let done = await session.done
        #expect(done.first == opening)
        #expect(await session.router.askedModel.count == 1)
        #expect(await session.router.askedModel.first?.hasSuffix(left) == true)
    }

    @Test func onlyASearchOfTheSiteTableStartsTheChain() throws {
        func chain(_ address: String) throws -> Bool {
            try SearchThenOrder(page: #require(URL(string: address)), request: asked) != nil
        }
        #expect(try chain("https://www.youtube.com/results?search_query=gatos"))
        #expect(try chain("https://lista.mercadolivre.com.br/gatos"))
        #expect(try chain("https://www.amazon.com/s?k=gatos") && chain("https://en.wikipedia.org/w/index.php?search=gatos"))
        #expect(try !chain("https://www.youtube.com"))
        #expect(try !chain("https://exemplo.com/artigo"))
        #expect(try !chain("https://pt.wikipedia.org/wiki/Gato"))
    }

    @Test func aPageThatNeverShowsTheSearchIsTheModels() async {
        let session = Session([screen("Outra coisa")])

        await session.say(asked)

        #expect(await session.done == [opening])
        #expect(await session.router.askedModel == ["clica no primeiro"])
    }
}
