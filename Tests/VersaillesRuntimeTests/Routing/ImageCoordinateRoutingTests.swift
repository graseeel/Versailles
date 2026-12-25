import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

/// The router gives the parser the image the model was really sent and the frame of that same image; the whole
/// chain (observer, router, parser, coordinator, safety gate) then decides by what is at the converted point.
@Suite("Image coordinates through the router", .serialized, .timeLimit(.minutes(5)))
struct ImageCoordinateRoutingTests {
    private static let app = AppRef(bundleID: "com.example.player", name: "Player", pid: 77)
    /// A second display, left of the main one and higher.
    private static let frame = Rect(x: -1920, y: -200, width: 1920, height: 1080)
    private static let image = ImagePayload(data: Data([1]), mimeType: "image/jpeg", pixelWidth: 768, pixelHeight: 432)
    private static let request = "Versailles, organiza os próximos compromissos"

    private static func element(_ id: String, _ role: ElementRole, _ frame: Rect, label: String? = nil,
                                parent: String? = nil, depth: Int = 1) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: "AX\(role.rawValue.capitalized)", label: label,
                      frame: frame, isEnabled: true, actions: role == .button ? ["AXPress"] : [],
                      parent: parent.map(ElementID.init(rawValue:)), depth: depth, app: app)
    }

    private static func screen(_ elements: [ScreenElement]) -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: app, windowTitle: "Janela", elements: elements, capturedAt: Date())
    }

    private static func generator(_ line: String, images: Bool = true, latency: Duration = .zero) -> FakeGeneratorProvider {
        FakeGeneratorProvider(
            capabilities: images ? [.textInput, .imageInput, .textGeneration, .streamingOutput]
                : [.textInput, .textGeneration, .streamingOutput],
            fallbackEvents: [.textDelta(line + "\ndone\n"), .finished(GenerationUsage(model: "fake", total: .zero))],
            latency: latency
        )
    }

    private static func context(image: ImagePayload? = image, frame: Rect? = frame) -> RoutingContext {
        RoutingContext(snapshot: screen([element("e1", .group, frame ?? Self.frame)]), screenImage: image,
                       snapshotGeneration: 4, screenImageFrameInPoints: frame)
    }

    private func steps(_ route: TurnRoute) async throws -> [PlannedStep] {
        guard case let .planner(stream) = route else {
            Issue.record("expected a plan, got \(route)")
            return []
        }
        return try await PlannerTestFixtures.collect(stream)
    }

    private func points(_ steps: [PlannedStep]) -> [Point] {
        PlannerTestFixtures.actions(from: steps).compactMap {
            if case let .click(.point(point), _, _) = $0.action { point } else { nil }
        }
    }

    @Test func theFirstRoundAndTheNextOnesUseTheFrameOfTheirOwnObservation() async throws {
        let router = TurnRouterEngine(generator: Self.generator("click 192,108"), plannerSpeculationEnabled: false)
        let transcript = RoutingFixtures.transcript(Self.request)
        let first = try await steps(try await router.route(transcript: transcript, context: Self.context()))
        #expect(points(first) == [Point(x: -1440, y: 70)])

        let elsewhere = Self.context(frame: Rect(x: 0, y: 0, width: 1536, height: 864))
        let stream = try #require(try await router.continuePlanner(transcript: transcript, context: elsewhere))
        #expect(points(try await PlannerTestFixtures.collect(stream)) == [Point(x: 384, y: 216)])
    }

    @Test func aModelThatGotNoImageCannotPointAtTheScreen() async throws {
        let transcript = RoutingFixtures.transcript(Self.request)
        let textOnly = TurnRouterEngine(generator: Self.generator("click 192,108", images: false), plannerSpeculationEnabled: false)
        let withImage = TurnRouterEngine(generator: Self.generator("click 192,108"), plannerSpeculationEnabled: false)
        for (router, context) in [
            (textOnly, Self.context()),
            (withImage, Self.context(image: nil, frame: nil)),
            (withImage, Self.context(frame: nil)),
        ] {
            let steps = try await steps(try await router.route(transcript: transcript, context: context))
            #expect(PlannerTestFixtures.actions(from: steps).isEmpty)
            #expect(PlannerTestFixtures.lineErrors(from: steps).count == 1)
        }
    }

    @Test func aDraftIsPlacedByTheImageItWasDraftedFrom() async throws {
        let generator = Self.generator("click 192,108", latency: .milliseconds(15))
        let router = TurnRouterEngine(generator: generator, plannerSpeculationEnabled: true)
        let context = Self.context()
        let prepared = try #require(await router.speculate(
            transcript: RoutingFixtures.transcript(Self.request, final: false).paused, context: context
        ))
        #expect(await SignalWait.poll { generator.recordedRequests().count == 1 })
        let steps = try await steps(try await router.route(
            transcript: RoutingFixtures.transcript(Self.request), context: context, preparedRoute: prepared
        ))
        #expect(generator.recordedRequests().count == 1, "the draft was used")
        #expect(points(steps) == [Point(x: -1440, y: 70)])
    }

    @Test func aRequestPreparedFromAnEarlierImageIsBuiltAgain() async throws {
        let generator = Self.generator("click 192,108")
        let router = TurnRouterEngine(generator: generator, plannerSpeculationEnabled: false)
        let earlier = ImagePayload(data: Data([9]), mimeType: "image/jpeg", pixelWidth: 384, pixelHeight: 216)
        let prepared = try #require(await router.speculate(
            transcript: RoutingFixtures.transcript(Self.request, final: false),
            context: Self.context(image: earlier, frame: Rect(x: 0, y: 0, width: 384, height: 216))
        ))
        let steps = try await steps(try await router.route(
            transcript: RoutingFixtures.transcript(Self.request), context: Self.context(), preparedRoute: prepared
        ))
        #expect(PlannerScreenImage.image(in: try #require(generator.recordedRequests().last)) == Self.image)
        #expect(points(steps) == [Point(x: -1440, y: 70)])
    }

    // MARK: Whole chain

    private struct Turn {
        var executed: [Action]
        var asked: Int
    }

    private func turn(_ line: String, on elements: [ScreenElement]) async -> Turn {
        let snapshot = Self.screen(elements)
        let frame = ScreenFrame(id: 1, display: DisplayID(rawValue: 2), capturedAt: Date(), frameInPoints: Self.frame,
                                scale: 2, image: Self.image)
        let observer = ScreenObserver(
            accessibilityReader: FakeAccessibilityReader(snapshots: [snapshot], frontmost: Self.app),
            screenSource: FakeScreenSource(frames: [frame]),
            configuration: ScreenObserverConfiguration(
                settleTimeout: .milliseconds(5), frameSettleQuietWindow: .milliseconds(1),
                idleStopDelay: .milliseconds(30), ownProcessID: -1
            )
        )
        let executor = FakeStepExecutor()
        let overlay = LoopFakeOverlay(confirmationBehavior: .deny())
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: TurnRouterEngine(generator: Self.generator(line), plannerSpeculationEnabled: false),
                gate: SafetyStepGate(taintTracker: TaintTracker(), preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: executor, observer: observer, voice: FakeVoiceIO(), overlay: overlay,
                journal: ActionJournal(), eventBus: EventBus()
            ),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(20))
        )
        await coordinator.runTurn(transcript: LoopTestFixtures.transcript(Self.request))
        let result = Turn(executed: await executor.executedSteps.map(\.action), asked: await overlay.confirmationRequests.count)
        await coordinator.stop()
        await observer.stop()
        return result
    }

    /// Pixel 192,108 of the image is the point -1440,70.
    private static let around = Rect(x: -1460, y: 55, width: 60, height: 30)

    @Test func aVideoOrAPlainButtonIsJustClicked() async {
        let point = Action.click(target: .point(Point(x: -1440, y: 70)), button: .left, count: 1)
        let video = await turn("click 192,108", on: [Self.element("e1", .group, Rect(x: -1900, y: -100, width: 1200, height: 700))])
        #expect(video.executed == [point])
        #expect(video.asked == 0)
        let button = await turn("click 192,108", on: [Self.element("e1", .button, Self.around, label: "Nova Pasta")])
        #expect(button.executed == [point])
        #expect(button.asked == 0)
    }

    @Test func aSendButtonKeepsItsRuleEvenByItsIcon() async {
        let send = Self.element("e1", .button, Self.around, label: "Enviar")
        let icon = Self.element("e2", .image, Rect(x: -1445, y: 65, width: 12, height: 12), parent: "e1", depth: 2)
        for elements in [[send], [send, icon]] {
            let turn = await turn("click 192,108", on: elements)
            #expect(turn.executed.isEmpty)
            #expect(turn.asked == 1)
        }
    }

    @Test func aPointWithNothingKnownStillAsks() async {
        let turn = await turn("click 192,108", on: [Self.element("e1", .button, Rect(x: 0, y: 0, width: 50, height: 50), label: "Longe")])
        #expect(turn.executed.isEmpty)
        #expect(turn.asked == 1)
    }
}
