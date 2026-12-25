// Windows has no key that hides an app, and there the request is the model's (`CommandGrammar.hideCommand`).
#if !os(Windows)
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

private struct Running: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        switch name {
        case "terminal": FastPathApplication(displayName: "Terminal", bundleID: "com.apple.Terminal")
        case "calculadora": FastPathApplication(displayName: "Calculadora", bundleID: "com.apple.calculator")
        default: nil
        }
    }
    func isApplicationRunning(bundleID: String) -> Bool? { true }
}

/// "Esconde o terminal" is about the panel in front when there is one, and only the screen tells: the tree is read for it,
/// without the picture, and no model is asked when there is none.
@Suite("Hiding what is in front, in the loop", .timeLimit(.minutes(5)))
struct HideWhatIsInFrontLoopTests {
    private static let editor = AppRef(bundleID: "dev.test.editor", name: "Editor", pid: 50)
    private static let engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: Running()))

    private static func screen(panel: String?) -> ObservationUpdate {
        let frame = Rect(x: 0, y: 0, width: 1_000, height: 800)
        var elements = [ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow", frame: frame, app: editor)]
        if let panel {
            elements.append(ScreenElement(id: ElementID(rawValue: "t"), role: .tab, rawRole: "AXRadioButton", subrole: "AXTabButton", title: panel,
                                          frame: Rect(x: 20, y: 600, width: 90, height: 24), parent: ElementID(rawValue: "w"), app: editor))
        }
        return ObservationUpdate(
            snapshot: AccessibilitySnapshot(app: editor, windowTitle: "projeto", elements: elements, capturedAt: Date(timeIntervalSince1970: 0)),
            generation: 1, metadata: ObservationMetadata(focusedApp: editor))
    }

    private static func need(_ text: String) -> ScreenNeed {
        engine.screenNeed(LoopTestFixtures.asked(text), context: RoutingContext(sessionOpen: true))
    }

    @Test func onlyANameThatMayBeOnTheScreenReadsIt() {
        for text in ["esconde o terminal", "hide Terminal", "Esconde a calculadora"] { #expect(Self.need(text) == .tree, "\(text)") }
        for text in ["esconde o app Terminal", "hide the Terminal app", "abre o Terminal"] { #expect(Self.need(text) == .nothing, "\(text)") }
    }

    /// Steps done, and whether the picture was needed: only a model looks at it.
    private static func run(_ text: String, panel: String?) async -> (steps: [Action], readsWithPicture: Int) {
        let observer = FakeObserver()
        await observer.setObservation(screen(panel: panel))
        await observer.answerTree(screen(panel: panel))
        await observer.answerGlance(screen(panel: nil))
        let harness = LoopTestHarness(
            observer: observer,
            router: FakeTurnRouter(
                routeHandler: { transcript, context in
                    let decision = engine.fastPath.evaluate(transcript: transcript, sessionOpen: true, snapshot: context.snapshot, lastActionLine: nil)
                    guard decision.route == .local else { return .planner(stream: makePlannedStream([.control(.done)])) }
                    return .local(steps: decision.actions.map { LoopTestFixtures.step($0, origin: .fastPath) }, spokenReply: nil)
                },
                continueHandler: { _, _ in makePlannedStream([.control(.done)]) },
                need: { engine.screenNeed($0, context: $1) },
                decidesAlone: { engine.needsNoModel($0, on: $1, context: $2) }),
            executor: FakeStepExecutor())
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked(text))
        let result = (await harness.executor.executedSteps.map(\.action), await observer.currentCount)
        await harness.coordinator.stop()
        return result
    }

    private static func hiding(_ app: String) throws -> [Action] {
        [.openApplication(name: app), .press(try KeyCombo(key: "h", modifiers: [.command]))]
    }

    @Test func thePanelInFrontIsTheModels() async {
        let outcome = await Self.run("Esconde o terminal", panel: "Terminal (⌃`)")
        #expect(outcome.steps.isEmpty)
        #expect(outcome.readsWithPicture >= 1)
    }

    @Test(arguments: [("Esconde o terminal", nil), ("Esconde a calculadora", "Terminal"), ("Esconde o app Terminal", "Terminal")] as [(String, String?)])
    func otherwiseTheAppIsHiddenAtOnce(text: String, panel: String?) async throws {
        let outcome = await Self.run(text, panel: panel)
        #expect(outcome.steps == (try Self.hiding(text.contains("calculadora") ? "Calculadora" : "Terminal")))
        #expect(outcome.readsWithPicture == 0)
    }
}
#endif
