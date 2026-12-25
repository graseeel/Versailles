import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders

/// A screen command from the FastPath (`FastPathDecision.intent`) closes in the router without a model: the
/// player's button as a step, the menu item through the menu port, the fallback key, or the decision model when
/// two controls fit alike (plan P2).
@Suite("TurnRouter screen commands")
struct ScreenIntentRoutingTests {
    private actor RecordingMenu: MenuCommandPressing {
        let outcome: MenuCommandOutcome
        private(set) var calls: [(titles: [String], app: AppRef)] = []

        init(_ outcome: MenuCommandOutcome) { self.outcome = outcome }

        func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async -> MenuCommandOutcome {
            calls.append((titles, app))
            return outcome
        }

        func callCount() -> Int { calls.count }
        func lastTitles() -> [String] { calls.last?.titles ?? [] }
    }

    /// Answers only the questions asked, like the real batch.
    private actor BoxDecision: DecisionProvider {
        nonisolated let id = ProviderID(rawValue: "box-decision")
        nonisolated let kind = ProviderKind.decision
        nonisolated let displayName = "Box Decision"
        nonisolated let capabilities: Set<Capability> = [.decisionNoul, .decisionChoice, .decisionBox, .imageInput]
        nonisolated let limits = DecisionLimits(maxQuestions: 16, contextTokens: 128_000)
        let answers: [String: DecisionAnswer]
        private(set) var calls = 0

        init(answers: [String: DecisionAnswer]) { self.answers = answers }

        func warmUp() async {}

        func decide(_ request: DecisionRequest) async throws -> DecisionResponse {
            calls += 1
            return DecisionResponse(answers: answers.filter { request.questions[$0.key] != nil },
                                    usage: DecisionUsage(model: "box", latency: .zero))
        }

        func callCount() -> Int { calls }
    }

    private final class Reports: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func append(_ line: String) { lock.withLock { lines.append(line) } }
        var all: [String] { lock.withLock { lines } }
    }

    private static let app = AppRef(bundleID: "com.example.browser", name: "Browser", pid: 42)

    private static func snapshot(_ elements: [ScreenElement]) -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: app, elements: elements, capturedAt: Date(timeIntervalSince1970: 0))
    }

    private static func button(_ id: String, _ label: String) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: .button, rawRole: "AXButton", label: label,
                      frame: Rect(x: 10, y: 10, width: 40, height: 40), actions: ["AXPress"])
    }

    private static func slider(_ id: String, frame: Rect) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: .slider, rawRole: "AXSlider", frame: frame)
    }

    private static func press(_ combo: String) -> Action {
        Action(line: "press \(combo)") ?? .wait(milliseconds: -1)
    }

    private static var fullScreenKey: Action {
        ScreenIntentResolver.fullScreenKey(on: .current)
    }

    private func route(_ intent: ScreenIntent, router: TurnRouterEngine, snapshot: AccessibilitySnapshot?,
                       image: ImagePayload? = nil, frame: Rect? = nil) async throws -> RouteDecision? {
        try await router.screenIntentDecision(
            intent, transcript: RoutingFixtures.transcript("comando de tela"), snapshot: snapshot,
            screenImage: image, screenImageFrameInPoints: frame,
            context: RouterSessionContext(sessionOpen: true, snapshotGeneration: 7)
        )
    }

    private func steps(_ decision: RouteDecision?) -> (actions: [Action], route: RouterRouteKind)? {
        guard case let .steps(steps, _, route) = decision else { return nil }
        return (steps.map(\.action), route)
    }

    @Test func thePlayersButtonBecomesALocalStepBehindTheGate() async throws {
        let menu = RecordingMenu(.pressed)
        var router = TurnRouterEngine()
        router.menuCommand = menu
        let decision = try await route(.fullScreen(enter: true), router: router,
                                       snapshot: Self.snapshot([Self.button("b1", "Tela cheia (f)")]))
        guard case let .steps(steps, _, route) = decision else {
            Issue.record("expected local steps")
            return
        }
        #expect(route == .local)
        #expect(steps.map(\.action) == [.performElementAction(ElementID(rawValue: "b1"), name: "AXPress")])
        #expect(steps.first?.origin == .fastPath)
        #expect(steps.first?.provenance?.referencedElementIDs == [ElementID(rawValue: "b1")])
        #expect(steps.first?.provenance?.snapshotGeneration == 7)
        #expect(await menu.callCount() == 0, "a button on the screen comes before the menu")
    }

    @Test func aPressedMenuItemLeavesNothingElseToDo() async throws {
        let menu = RecordingMenu(.pressed)
        var router = TurnRouterEngine()
        router.menuCommand = menu
        let result = steps(try await route(.fullScreen(enter: true), router: router, snapshot: Self.snapshot([])))
        #expect(result?.actions == [])
        #expect(result?.route == .local)
        #expect(await menu.callCount() == 1)
        #expect(await menu.lastTitles().contains("Enter Full Screen"))
    }

    @Test func aMenuItemThatIsNotThereFallsBackToTheKey() async throws {
        var router = TurnRouterEngine()
        router.menuCommand = RecordingMenu(.notPressed)
        let result = steps(try await route(.fullScreen(enter: true), router: router, snapshot: Self.snapshot([])))
        #expect(result?.actions == [Self.fullScreenKey])
    }

    @Test func anUnconfirmedMenuPressIsNeverFollowedByTheKey() async throws {
        var router = TurnRouterEngine()
        router.menuCommand = RecordingMenu(.unconfirmed)
        let result = steps(try await route(.fullScreen(enter: true), router: router, snapshot: Self.snapshot([])))
        #expect(result?.actions == [], "Control-Command-F would undo a press that did happen")
    }

    @Test func withoutTheMenuPortTheKeyRuns() async throws {
        let result = steps(try await route(.fullScreen(enter: false), router: TurnRouterEngine(), snapshot: Self.snapshot([])))
        #expect(result?.actions == [Self.press("escape")])
    }

    @Test func withoutASnapshotTheMenuIsNotAskedAndTheKeyRuns() async throws {
        let menu = RecordingMenu(.pressed)
        var router = TurnRouterEngine()
        router.menuCommand = menu
        let result = steps(try await route(.fullScreen(enter: true), router: router, snapshot: nil))
        #expect(result?.actions == [Self.fullScreenKey])
        #expect(await menu.callCount() == 0)
    }

    @Test func pauseWithoutAButtonSendsTheMediaKey() async throws {
        let result = steps(try await route(.media(.pause), router: TurnRouterEngine(), snapshot: Self.snapshot([])))
        #expect(result?.actions == [Self.press("media-play-pause")])
    }

    /// Nothing to do, and said in its own words: never in silence, nor as a request nobody understood.
    @Test func alreadyPausedDoesNothingAndSaysSo() async throws {
        let decision = try await route(.media(.pause), router: TurnRouterEngine(),
                                       snapshot: Self.snapshot([Self.button("b1", "Reproduzir (k)")]))
        guard case let .planned(stream, _) = decision else {
            Issue.record("\(decision)")
            return
        }
        var planned: [PlannedStep] = []
        for try await step in stream { planned.append(step) }
        #expect(planned == [.control(.answer(PlannerAnswer(text: SpokenMessages.alreadySo(), readsScreen: false)))])
        #expect(SpokenMessages.alreadySo(preferredLanguages: ["pt-BR"]) == "Já está assim.")
        #expect(SpokenMessages.alreadySo(preferredLanguages: ["en-US"]) == "It is already like that.")
    }

    @Test func aSeekTheJevPointsAtClicksTheAskedFractionOfThatSlider() async throws {
        // Two sliders alike: the resolver does not guess. The Jev's box lands on the second one; the click goes to
        // 30% of its width, not to the box's centre.
        let snap = Self.snapshot([
            Self.slider("s1", frame: Rect(x: 0, y: 100, width: 600, height: 10)),
            Self.slider("s2", frame: Rect(x: 0, y: 500, width: 560, height: 10))
        ])
        let provider = BoxDecision(answers: [
            "addressed": .noul(0.99),
            "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
            // Normalized box centred at (0.5, 0.505) of an 800×1000 frame: (400, 505), inside s2.
            "target_visible": .noul(0.97),
            "target_box": .box(Rect(x: 0.45, y: 0.5, width: 0.1, height: 0.01), confidence: 0.9)
        ])
        let router = TurnRouterEngine(decisionProvider: provider)
        let image = ImagePayload(data: Data([0x89, 0x50, 0x4E, 0x47]), mimeType: "image/png", pixelWidth: 800, pixelHeight: 1000)
        let decision = try await route(.seek(fraction: 0.3), router: router, snapshot: snap, image: image,
                                       frame: Rect(x: 0, y: 0, width: 800, height: 1000))
        let result = steps(decision)
        #expect(result?.route == .decision)
        #expect(result?.actions == [.click(target: .point(Point(x: 168, y: 505)), button: .left, count: 1)])
        #expect(await provider.callCount() == 1)
    }

    @Test func aClearSeekNeverAsksTheJev() async throws {
        let provider = BoxDecision(answers: [:])
        let router = TurnRouterEngine(decisionProvider: provider)
        let snap = Self.snapshot([Self.slider("s1", frame: Rect(x: 100, y: 700, width: 800, height: 10))])
        let result = steps(try await route(.seek(fraction: 0.5), router: router, snapshot: snap))
        #expect(result?.actions == [.click(target: .point(Point(x: 500, y: 705)), button: .left, count: 1)])
        #expect(result?.route == .local)
        #expect(await provider.callCount() == 0)
    }

    @Test func continuousScrollingIsLeftToItsRunner() async throws {
        #expect(try await route(.scrollContinuously(up: false), router: TurnRouterEngine(), snapshot: Self.snapshot([])) == nil)
    }

    @Test func eachScreenCommandWritesOneLineWithoutWords() async throws {
        let reports = Reports()
        var router = TurnRouterEngine()
        router.onScreenIntent = { reports.append($0.logLine) }
        _ = try await route(.media(.pause), router: router, snapshot: Self.snapshot([Self.button("b1", "Pausar")]))
        #expect(reports.all.count == 1)
        let line = try #require(reports.all.first)
        #expect(line.hasPrefix("screen intent kind=media.pause outcome=button candidates=0 ms="))
        #expect(!line.contains("Pausar"))
    }

    @Test func aStopIsNeverAScreenCommand() async throws {
        // "pausa" alone stays a stop: the FastPath never sets an intent on it, and the router keeps it a stop.
        let decision = try await TurnRouterEngine().route(
            transcript: RoutingFixtures.transcript("pausa"), snapshot: Self.snapshot([Self.button("b1", "Pausar")]),
            screenImage: nil, context: RouterSessionContext(sessionOpen: true), speculated: nil
        )
        #expect(steps(decision)?.actions == [])
    }
}
