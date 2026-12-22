import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// A player's button or bar, and a tab by its title, are looked for among the controls in front before the whole screen is
/// read. The control clearly there is used; anything else reads the screen as before.
@Suite("The controls before the whole screen", .timeLimit(.minutes(1)))
struct ControlsBeforeReadingTests {
    private static let browser = AppRef(bundleID: "com.example.browser", name: "Navegador", pid: 50)

    private static func element(
        _ id: String, _ role: ElementRole, _ rawRole: String, _ title: String, x: Double = 100, y: Double = 600, width: Double = 40,
        subrole: String? = nil, depth: Int = 2
    ) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, subrole: subrole, title: title,
                      frame: Rect(x: x, y: y, width: width, height: 30), actions: ["AXPress"], depth: depth, app: browser)
    }

    private static func screen(_ controls: [ScreenElement], generation: UInt64 = 1) -> ObservationUpdate {
        let window = ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow", frame: Rect(x: 0, y: 0, width: 1000, height: 800), app: browser)
        let page = ScreenElement(id: ElementID(rawValue: "page"), role: .other, rawRole: "AXWebArea", frame: Rect(x: 0, y: 80, width: 1000, height: 720),
                                 isFocused: true, depth: 1, app: browser)
        let tabs = [ScreenElement(id: ElementID(rawValue: "g"), role: .other, rawRole: "AXTabGroup", depth: 1, app: browser)]
            + ["Receitas", "Mapa da cidade"].enumerated().map { index, title in
                element("t\(index)", .tab, "AXRadioButton", title, x: Double(index) * 120, y: 0, width: 110, subrole: "AXTabButton")
            }
        return ObservationUpdate(
            snapshot: AccessibilitySnapshot(app: browser, windowTitle: "Aula", elements: [window] + tabs + [page] + controls,
                                            capturedAt: Date(), focusedElement: ElementID(rawValue: "page")),
            generation: generation, metadata: ObservationMetadata(focusedApp: browser))
    }

    private static let play = element("play", .button, "AXButton", "Pausar", x: 20)
    private static let next = element("next", .link, "AXLink", "Próximo vídeo", x: 70)
    private static let full = element("full", .button, "AXButton", "Tela cheia", x: 900)
    private static let bar: ScreenElement = {
        var bar = element("bar", .slider, "AXSlider", "Barra de progresso", x: 0, y: 580, width: 1000)
        (bar.minValue, bar.maxValue, bar.value, bar.valueDescription) = (0, 600, "120", "2 minutos de 10 minutos")
        return bar
    }()
    private static let player = [bar, play, next, full]

    private static func harness(_ observer: FakeObserver, holding: Bool = false) -> LoopTestHarness {
        let engine = TurnRouterEngine()
        return LoopTestHarness(
            observer: observer,
            router: FakeTurnRouter(routeHandler: { try await engine.route(transcript: $0, context: $1) },
                                   continueHandler: { _, _ in makePlannedStream([.control(.done)]) },
                                   need: { engine.screenNeed($0, context: $1) },
                                   settled: { engine.settles($0, on: $1, context: $2) },
                                   decidesAlone: { engine.needsNoModel($0, on: $1, context: $2) }),
            gate: FakeStepGate { step, context in
                // Held on the first reading only.
                holding && step.provenance?.snapshotGeneration == 1
                    ? .block(reason: "held") : .allow
            }, executor: FakeStepExecutor())
    }

    private static func press(_ id: String) -> Action { .performElementAction(ElementID(rawValue: id), name: "AXPress") }

    @Test(arguments: [("próximo vídeo", "next"), ("tela cheia", "full"), ("pausa o vídeo", "play"),
                      ("vai para a aba mapa da cidade", "t1")])
    func theControlTheWordsNameIsPressedBeforeTheScreenIsRead(text: String, id: String) async {
        let observer = FakeObserver()
        await observer.answerControls(Self.screen(Self.player))
        let harness = Self.harness(observer)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(text))
        #expect(await harness.executor.executedSteps.map(\.action) == [Self.press(id)])
        #expect(await observer.currentCount == 0)
        #expect(await observer.readsAhead == [false], "the whole reading would hold up the light one")
        await harness.coordinator.stop()
    }

    @Test func aPlaceInTheMediaIsClickedOnItsBar() async throws {
        let observer = FakeObserver()
        await observer.answerControls(Self.screen(Self.player))
        let harness = Self.harness(observer)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("vai para o meio do vídeo"))
        let action = try #require(await harness.executor.executedSteps.first?.action)
        guard case let .click(.point(point), _, _) = action else { Issue.record("\(action)"); return }
        #expect(abs(point.x - 500) < 30)
        #expect(await observer.currentCount == 0)
        await harness.coordinator.stop()
    }

    /// Not there, twice there, or a "next" that may be a form's: the whole screen is read, and it decides.
    @Test(arguments: [("próximo vídeo", [play]), ("tela cheia", [play]), ("vai para o meio do vídeo", [play]),
                      ("próximo", [element("form", .button, "AXButton", "Próximo")]),
                      ("tela cheia", [full, element("full2", .button, "AXButton", "Tela cheia", x: 300)]),
                      ("vai para a aba cinema", [play])])
    func inDoubtTheWholeScreenIsRead(text: String, controls: [ScreenElement]) async {
        let observer = FakeObserver(reobserveHandler: { _, _ in Self.screen(Self.player, generation: 3) })
        await observer.setObservation(Self.screen(Self.player, generation: 2))
        await observer.answerControls(Self.screen(controls))
        let harness = Self.harness(observer)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(text))
        #expect(await observer.controlsAsked == 1)
        #expect(await observer.currentCount >= 1)
        await harness.coordinator.stop()
    }

    @Test func heldOnTheControlsTheRequestIsDecidedAgainOnTheWholeScreen() async {
        let observer = FakeObserver(reobserveHandler: { _, _ in Self.screen(Self.player, generation: 3) })
        let other = Self.element("other-next", .link, "AXLink", "Próximo vídeo", x: 70)
        await observer.setObservation(Self.screen([Self.bar, Self.play, other], generation: 2))
        await observer.answerControls(Self.screen(Self.player))
        let harness = Self.harness(observer, holding: true)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("próximo vídeo"))
        #expect(await harness.executor.executedSteps.map(\.action) == [Self.press("other-next")])
        await harness.coordinator.stop()
    }

    // MARK: The whole tree, without the picture

    private static func results(_ count: Int) -> [ScreenElement] {
        (0..<count).flatMap { index -> [ScreenElement] in
            [ScreenElement(id: ElementID(rawValue: "h\(index)"), role: .other, rawRole: "AXHeading", title: "Receita \(index) \(index + 3) minutos",
                           frame: Rect(x: 200, y: 120 + Double(index) * 160, width: 400, height: 24), depth: 2, app: browser),
             ScreenElement(id: ElementID(rawValue: "l\(index)"), role: .link, rawRole: "AXLink", title: "Receita \(index) \(index + 3) minutos",
                           frame: Rect(x: 200, y: 120 + Double(index) * 160, width: 400, height: 24), actions: ["AXPress"],
                           parent: ElementID(rawValue: "h\(index)"), depth: 3, app: browser)]
        }
    }

    @Test func anItemByItsPlaceIsClickedWithoutAPicture() async throws {
        let observer = FakeObserver()
        await observer.answerTree(Self.screen(Self.results(4)))
        let harness = Self.harness(observer)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("clica no segundo vídeo"))
        let action = try #require(await harness.executor.executedSteps.first?.action)
        guard case let .click(.element(id), _, _) = action else { Issue.record("\(action)"); return }
        #expect(id.rawValue.hasSuffix("1"))
        #expect(await observer.currentCount == 0)
        #expect(await observer.readsAhead == [false])
        await harness.coordinator.stop()
    }

    /// A model has to choose, and it looks at the picture.
    @Test(arguments: ["clica no segundo vídeo", "tela cheia"])
    func whatTheTreeDoesNotSettleIsReadWithThePicture(text: String) async {
        let two = [Self.full, Self.element("full2", .button, "AXButton", "Tela cheia", x: 300)]
        let observer = FakeObserver(reobserveHandler: { _, _ in Self.screen(two, generation: 3) })
        await observer.setObservation(Self.screen(two, generation: 2))
        await observer.answerControls(Self.screen(two))
        await observer.answerTree(Self.screen(two))
        let harness = Self.harness(observer)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(text))
        #expect(await observer.treesAsked == 1)
        #expect(await observer.currentCount >= 1)
        await harness.coordinator.stop()
    }

    @Test(arguments: ["clica em enviar", "resume essa página", "responde o último email"])
    func otherRequestsReadTheScreenAsBefore(text: String) async {
        let need = TurnRouterEngine().screenNeed(LoopTestFixtures.transcript(text), context: RoutingContext(sessionOpen: true))
        #expect(need == .wholeScreen)
    }
}
