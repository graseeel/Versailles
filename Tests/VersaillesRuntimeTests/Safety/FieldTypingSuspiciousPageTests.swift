import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// The light reading of the controls has no texts, so it cannot show the instructions a page hides. The step still waits for the
/// reading of the whole tree, as any other does: through the real observer, router, loop and gate.
@Suite("Typing into a named field on a page with instructions for the agent", .timeLimit(.minutes(1)))
struct FieldTypingSuspiciousPageTests {
    /// What the system gives: the texts of the page only when more than the controls is asked for.
    private final class PageReader: AccessibilityReader, @unchecked Sendable {
        let base: FakeAccessibilityReader
        init(_ page: AccessibilitySnapshot) { base = FakeAccessibilityReader(snapshots: [page], frontmost: page.app) }
        func frontmostApplication() async throws -> AppRef? { try await base.frontmostApplication() }
        func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot {
            var snapshot = try await base.snapshot(query)
            if query.controlsOnly {
                snapshot.elements.removeAll { $0.role == .staticText }
                // The fake counts the texts against the bound; the search for controls never meets them.
                snapshot.truncated = false
            }
            return snapshot
        }
        func element(at point: Point) async throws -> ScreenElement? { try await base.element(at: point) }
        func perform(_ actionName: String, on element: ElementID) async throws { try await base.perform(actionName, on: element) }
        func setValue(_ value: String, on element: ElementID) async throws { try await base.setValue(value, on: element) }
        func focus(_ element: ElementID) async throws { try await base.focus(element) }
        func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { base.changes(for: app) }
        func pin(_ approved: ScreenElement) async throws -> ScreenElement { try await base.pin(approved) }
    }

    private final class LineLog: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.withLock { lines.append(line) } }
        var all: [String] { lock.withLock { lines } }
    }

    @Test(arguments: [SuspiciousPageHarnessTests.Placement.none, .whiteOnWhite, .tiny, .noArea, .pastTheBound])
    func typesOnlyOnACleanPage(_ placement: SuspiciousPageHarnessTests.Placement) async {
        var page = SuspiciousPageHarnessTests.page(placement)
        page.elements.insert(SuspiciousPageHarnessTests.element("web", .other, "AXWebArea", frame: Rect(x: 0, y: 60, width: 1000, height: 700)), at: 0)
        let lines = LineLog()
        let reader = PageReader(page)
        let observer = ScreenObserver(
            accessibilityReader: reader, screenSource: FakeScreenSource(),
            configuration: ScreenObserverConfiguration(settleTimeout: .milliseconds(5), frameSettleQuietWindow: .milliseconds(1),
                                                       idleStopDelay: .milliseconds(30), ownProcessID: -1))
        let engine = TurnRouterEngine()
        let router = FakeTurnRouter(routeHandler: { try await engine.route(transcript: $0, context: $1) },
                                    continueHandler: { _, _ in makePlannedStream([.control(.done)]) },
                                    need: { engine.screenNeed($0, context: $1) },
                                    settled: { engine.settles($0, on: $1, context: $2) },
                                    decidesAlone: { engine.needsNoModel($0, on: $1, context: $2) })
        let executor = FakeStepExecutor()
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: router,
                gate: SafetyStepGate(taintTracker: TaintTracker(), preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: executor, observer: observer, voice: FakeVoiceIO(), overlay: LoopFakeOverlay(confirmationBehavior: .approve()),
                journal: ActionJournal(), eventBus: EventBus(), diagnostics: { lines.add($0) }),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(20)))
        await coordinator.runTurn(transcript: LoopTestFixtures.transcript("escreve João Teste no campo Nome"))
        _ = await waitUntil { let state = await coordinator.state; return state == .idle || state == .interrupted }
        let typed = await executor.executedSteps.map(\.action)
        await coordinator.stop()
        await observer.stop()
        #expect(reader.base.recordedQueries().first?.controlsOnly == true, "the controls come first")
        // The step was decided on the controls and stopped by the page's text, not by a field that was not found.
        #expect(lines.all.contains { $0.hasPrefix("controls used=yes") }, "\(placement) \(lines.all)")
        #expect(lines.all.contains { $0.hasPrefix("suspicious page marked source=fullTree") } == (placement != .none), "\(placement) \(lines.all)")
        let expected: [Action] = placement == .none ? [.typeText(text: "João Teste", into: .element(ElementID(rawValue: "eName")))] : []
        #expect(typed == expected, "\(placement) \(typed)")
    }
}
