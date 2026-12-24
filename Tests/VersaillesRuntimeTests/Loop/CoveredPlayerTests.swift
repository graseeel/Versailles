import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// The bar of a player is on screen by the tree and something is drawn over it: the pointer goes over the player, the
/// controls are read again, and one more click is tried. Then a model, or words: never silence.
@Suite("A player's bar that is covered", .timeLimit(.minutes(5)))
struct CoveredPlayerTests {
    private static let browser = AppRef(bundleID: "com.example.browser", name: "Navegador", pid: 50)
    private static let covered = "Approved element is covered at the click position: bar"

    private static func screen(second: Int = 120, generation: UInt64, player: Bool = true, picture: Bool = false) -> ObservationUpdate {
        func element(_ id: String, _ role: ElementRole, _ rawRole: String, _ frame: Rect) -> ScreenElement {
            ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, frame: frame, depth: 1, app: browser)
        }
        var bar = element("bar", .slider, "AXSlider", Rect(x: 0, y: 580, width: 1000, height: 6))
        (bar.label, bar.minValue, bar.maxValue, bar.value) = ("Barra de progresso", 0, 600, "\(second)")
        bar.valueDescription = "\(second / 60) minutos e \(second % 60) segundos de 10 minutos"
        var elements = [element("w", .window, "AXWindow", Rect(x: 0, y: 0, width: 1000, height: 800)),
                        element("page", .other, "AXWebArea", Rect(x: 0, y: 40, width: 1000, height: 760))]
        if player { elements.append(element("video", .group, "AXGroup", Rect(x: 0, y: 40, width: 1000, height: 562))) }
        return ObservationUpdate(
            snapshot: AccessibilitySnapshot(app: browser, windowTitle: "Aula", elements: elements + [bar], capturedAt: Date(),
                                            focusedElement: ElementID(rawValue: "page")),
            image: picture ? ImagePayload(data: Data("p".utf8), mimeType: "image/png", pixelWidth: 1, pixelHeight: 1) : nil,
            generation: generation, metadata: ObservationMetadata(focusedApp: browser))
    }

    /// Refuses the first `refusals` clicks as covered.
    private actor Cover {
        private var refusals: Int
        private let reason: String
        private let hiddenBehind: [Rect]
        init(_ refusals: Int, _ reason: String, hiddenBehind: [Rect] = []) {
            (self.refusals, self.reason, self.hiddenBehind) = (refusals, reason, hiddenBehind)
        }
        func run(_ step: ActionStep) -> ActionExecutionResult {
            guard case .click = step.action, refusals > 0 else {
                return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            }
            refusals -= 1
            var refused = ActionExecutionResult(step: step, outcome: .failed(reason: reason), duration: .zero, targetChanged: true)
            refused.hiddenBehind = hiddenBehind
            return refused
        }
    }

    private static func harness(refusals: Int, reason: String = covered, secondsAStep: Int = 0, player: Bool = true, controls: Bool = true, model: [PlannedStep]?) async -> LoopTestHarness {
        let engine = TurnRouterEngine()
        let observer = FakeObserver(reobserveHandler: { _, index in screen(second: 120 + (index + 1) * secondsAStep, generation: UInt64(index) + 3, player: player, picture: true) })
        await observer.setObservation(screen(generation: 2, player: player, picture: true))
        await observer.answerControls(screen(generation: 1, player: player))
        if controls { await observer.answerControlsNow(screen(second: 180, generation: 9, player: player)) }
        let cover = Cover(refusals, reason)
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

    // MARK: Another window over it

    /// The pointer over the player brings nothing back from under another window: straight to the model, with no wait
    /// and no reading but the one it is asked about, taken after the window came.
    @Test func underAnotherWindowTheModelIsAskedAtOnce() async {
        let refused = Self.covered.replacingOccurrences(of: ":", with: " by another window:")
        let harness = await Self.harness(refusals: 1, reason: refused, model: [.control(.cannot("Não alcancei a barra."))])
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("pula 10 segundos"))
        #expect(await harness.executor.executedSteps.count == 1, "no pointer over the video, no second click")
        #expect(await harness.observer.reobserveActions == [.wait(milliseconds: 0)])
        #expect(await harness.router.continuationContexts.first?.plannerNote == PlayerControls.underWindowNote)
        #expect(await harness.router.continuationContexts.first?.screenImage != nil)
        await harness.coordinator.stop()
    }

    /// The pointer went over the player and every other way to the bar was tried in the step itself: not once more.
    @Test func withEveryWayTriedTheModelIsAskedAtOnce() async {
        let refused = Self.covered.replacingOccurrences(of: ":", with: ", and nothing else moved the bar:")
        let harness = await Self.harness(refusals: 1, reason: refused, model: [.control(.cannot("Não alcancei a barra."))])
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("vai para o meio do vídeo"))
        #expect(await harness.executor.executedSteps.count == 1, "no pointer over the video, no second click")
        #expect(await harness.router.continuationContexts.first?.plannerNote == PlayerControls.coveredNote)
        #expect(await harness.router.continuationContexts.first?.screenImage != nil)
        await harness.coordinator.stop()
    }

    /// The model presses the arrow three times; two took the media ten seconds on.
    @Test(arguments: [(5, 2), (2, 3)])
    func theModelStopsWhenTheBarWentAsFarAsAsked(step: Int, presses: Int) async throws {
        let combo = try KeyCombo(key: "right")
        let rights = (0..<3).map { _ in PlannedStep.action(LoopTestFixtures.step(.press(combo))) }
        let refused = Self.covered.replacingOccurrences(of: ":", with: " by another window:")
        let harness = await Self.harness(refusals: 1, reason: refused, secondsAStep: step,
                                         model: rights + [.control(.done)])
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("pula 10 segundos"))
        let pressed = await harness.executor.executedSteps.filter { if case .press = $0.action { true } else { false } }
        #expect(pressed.count == presses)
        #expect(await !harness.overlay.states.contains { $0.0 == .error })
        await harness.coordinator.stop()
    }

    /// A refusal sent nothing, so nothing is waited for; the page moves a card out from under the window, once.
    @Test(arguments: [true, false])
    func aCardUnderAWindowComesOutByScrollingAndIsClickedOnce(comesOut: Bool) async throws {
        var card = ScreenElement(id: ElementID(rawValue: "card"), role: .group, rawRole: "AXGroup", label: "Aula 2",
                                 frame: Rect(x: 100, y: 640, width: 100, height: 40), depth: 2, app: Self.browser)
        card.parent = ElementID(rawValue: "page")
        var update = Self.screen(generation: 1, player: false, picture: true)
        update.snapshot.elements.append(card)
        let screen = update
        let window = comesOut ? Rect(x: 0, y: 600, width: 400, height: 200) : Rect(x: 0, y: 0, width: 400, height: 800)
        let observer = FakeObserver(reobserveHandler: { _, _ in screen })
        await observer.setObservation(screen)
        let refusals = Cover(comesOut ? 1 : 9, Self.covered.replacingOccurrences(of: ":", with: " by another window:"), hiddenBehind: [window])
        let click = LoopTestFixtures.step(.click(target: .element(card.id), button: .left, count: 1))
        let harness = LoopTestHarness(
            observer: observer, router: FakeTurnRouter(routeHandler: { _, _ in .local(steps: [click]) }),
            gate: FakeStepGate { _, _ in .allow }, executor: FakeStepExecutor(customHandler: { await refusals.run($0) }))
        // The scroll changes the screen too: it is not taken for what the click did.
        let sign = LoopLatch()
        await sign.open()
        await observer.answerChange(.focus, on: sign)
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("clica na aula 2")) }
        // The page takes a moment to come to rest after the wheel.
        #expect(await SignalWait.poll {
            let count = await harness.executor.executedSteps.count
            if comesOut, count == 2 { harness.time.advance(by: .milliseconds(50)) }
            return comesOut ? count == 3 : count == 2
        })
        await turn.value
        let steps = await harness.executor.executedSteps.map(\.action)
        let targets = await harness.executor.approvedTargets
        if comesOut {
            #expect(steps == [click.action, .scroll(target: .focused, dx: 0, dy: -92), click.action], "\(steps)")
            #expect(targets.last??.frame?.minY == 548, "looked for where it has to be now")
            #expect(await !sign.hasEntered, "the screen is read whole")
            #expect(await harness.observer.reobserveActions.contains(click.action))
        } else {
            #expect(!steps.contains { if case .scroll = $0 { true } else { false } })
            #expect(await harness.observer.reobserveActions.first == .wait(milliseconds: 0), "nothing was sent: nothing to wait for")
        }
        await harness.coordinator.stop()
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
