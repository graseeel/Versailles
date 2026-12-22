import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// The bar of a player is on screen by the tree and something is drawn over it: the pointer goes over the player, the
/// controls are read again, and one more click is tried. Then a model, or words: never silence.
@Suite("A player's bar that is covered", .timeLimit(.minutes(1)))
struct CoveredPlayerTests {
    private static let browser = AppRef(bundleID: "com.example.browser", name: "Navegador", pid: 50)
    private static let covered = "Approved element is covered at the click position: bar"

    private static func screen(second: Int = 120, generation: UInt64, player: Bool = true, picture: Bool = false) -> ObservationUpdate {
        func element(_ id: String, _ role: ElementRole, _ rawRole: String, _ frame: Rect) -> ScreenElement {
            ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, frame: frame, depth: 1, app: browser)
        }
        var bar = element("bar", .slider, "AXSlider", Rect(x: 0, y: 580, width: 1000, height: 6))
        (bar.label, bar.minValue, bar.maxValue, bar.value) = ("Barra de progresso", 0, 600, "\(second)")
        bar.valueDescription = "\(second / 60) minutos de 10 minutos"
        var elements = [element("w", .window, "AXWindow", Rect(x: 0, y: 0, width: 1000, height: 800)),
                        element("page", .other, "AXWebArea", Rect(x: 0, y: 40, width: 1000, height: 760))]
        if player { elements.append(element("video", .group, "AXGroup", Rect(x: 0, y: 40, width: 1000, height: 562))) }
        return ObservationUpdate(
            snapshot: AccessibilitySnapshot(app: browser, windowTitle: "Aula", elements: elements + [bar], capturedAt: Date()),
            image: picture ? ImagePayload(data: Data("p".utf8), mimeType: "image/png", pixelWidth: 1, pixelHeight: 1) : nil,
            generation: generation, metadata: ObservationMetadata(focusedApp: browser))
    }

    /// Refuses the first `refusals` clicks as covered.
    private actor Cover {
        private var refusals: Int
        init(_ refusals: Int) { self.refusals = refusals }
        func run(_ step: ActionStep) -> ActionExecutionResult {
            guard case .click = step.action, refusals > 0 else {
                return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            }
            refusals -= 1
            return ActionExecutionResult(step: step, outcome: .failed(reason: CoveredPlayerTests.covered), duration: .zero, targetChanged: true)
        }
    }

    private static func harness(refusals: Int, player: Bool = true, controls: Bool = true, model: [PlannedStep]?) async -> LoopTestHarness {
        let engine = TurnRouterEngine()
        let observer = FakeObserver(reobserveHandler: { _, index in screen(generation: UInt64(index) + 3, player: player, picture: true) })
        await observer.setObservation(screen(generation: 2, player: player, picture: true))
        await observer.answerControls(screen(generation: 1, player: player))
        if controls { await observer.answerControlsNow(screen(second: 180, generation: 9, player: player)) }
        let cover = Cover(refusals)
        return LoopTestHarness(
            observer: observer,
            router: FakeTurnRouter(routeHandler: { try await engine.route(transcript: $0, context: $1) },
                                   continueHandler: { _, _ in model.map(makePlannedStream) },
                                   need: { engine.screenNeed($0, context: $1) },
                                   settled: { engine.settles($0, on: $1, context: $2) },
                                   decidesAlone: { engine.needsNoModel($0, on: $1, context: $2) }),
            gate: FakeStepGate { _, _ in .allow }, executor: FakeStepExecutor(customHandler: { await cover.run($0) }))
    }

    private static func clicks(_ harness: LoopTestHarness) async -> [Point] {
        await harness.executor.executedSteps.compactMap { if case let .click(.point(point), _, _) = $0.action { point } else { nil } }
    }

    @Test(arguments: [true, false])
    func thePointerGoesOverThePlayerAndTheBarIsTriedOnce(player: Bool) async throws {
        let harness = await Self.harness(refusals: 1, player: player, model: nil)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("pula 10 segundos"))
        let steps = await harness.executor.executedSteps.map(\.action)
        let moves = steps.compactMap { if case let .moveMouse(point) = $0 { point } else { nil } }
        #expect(moves.count == 2 && moves.allSatisfy { (40 ... 602).contains($0.y) })
        guard case .click = steps.first, case .click = steps.last else { Issue.record("\(steps)"); return }
        let clicks = await Self.clicks(harness)
        #expect(clicks.count == 2)
        // Where the bar is by the new reading (190 of 600), not where the first one said.
        #expect(abs(clicks[1].x - 316) < 3, "\(clicks)")
        #expect(await harness.observer.currentCount == 0, "the controls were enough")
        #expect(await !harness.overlay.states.contains { $0.0 == .error })
        await harness.coordinator.stop()
    }

    @Test func stillCoveredTheModelTakesItWithThePicture() async {
        let harness = await Self.harness(refusals: 2, model: [.control(.cannot("Não alcancei a barra."))])
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("pula 10 segundos"))
        #expect(await Self.clicks(harness).count == 2)
        let asked = await harness.router.continuationContexts
        #expect(asked.count == 1)
        #expect(asked.first?.plannerNote == PlayerControls.coveredNote)
        #expect(asked.first?.screenImage != nil)
        #expect(await harness.overlay.states.contains { $0.0 == .error })
        await harness.coordinator.stop()
    }

    /// No model at all, or one that says it is done with nothing done.
    @Test(arguments: [nil, [PlannedStep.control(.done)]])
    func aRequestThatFailedNeverEndsInSilence(model: [PlannedStep]?) async {
        for text in ["pula 10 segundos", "vai para o meio do vídeo"] {
            let harness = await Self.harness(refusals: 9, controls: false, model: model)
            await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(text))
            #expect(await harness.overlay.states.contains { $0.0 == .error && $0.1?.isEmpty == false }, "\(text)")
            #expect(await Self.clicks(harness).count == 2, "\(text)")
            await harness.coordinator.stop()
        }
    }

    // MARK: The picture

    /// Nobody looks at the screen a local request leaves, unless the next one asks a model.
    @Test func theScreenAfterALocalStepIsReadWithoutAPicture() async {
        let harness = await Self.harness(refusals: 0, model: [.control(.done)])
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("pula 10 segundos"))
        #expect(await SignalWait.poll { await harness.observer.pictures == [false] })
        #expect(await harness.observer.currentCount == 0)
        await harness.coordinator.stop()
    }

    @Test func theNextRequestTakesThePictureOnlyForAModel() async {
        for (text, image) in [("resume essa página", true), ("vai para o meio do vídeo", false)] {
            let harness = await Self.harness(refusals: 0, model: [.control(.done)])
            // The next one comes while the screen of the first is still being read, and starts from that reading.
            let reading = LoopLatch()
            await harness.observer.holdReobserve(on: reading)
            await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("pula 10 segundos"))
            #expect(await reading.waitUntilEntered())
            let next = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(text)) }
            #expect(await SignalWait.poll { await harness.overlay.states.filter { $0.0 == .thinking }.count == 2 })
            try? await Task.sleep(for: .milliseconds(20))
            await reading.open()
            await next.value
            let context = await harness.router.routedContexts.last
            #expect((context?.screenImage != nil) == image, "\(text)")
            #expect(await harness.observer.currentCount == (image ? 1 : 0), "\(text)")
            await harness.coordinator.stop()
        }
    }
}
