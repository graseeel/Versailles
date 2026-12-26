import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// The scripted providers drive the real router and the real safety gate: a script that ends in a
/// risky key press must stop at a confirmation, never at an approval.
@Suite("AgentTestScript routing")
struct AgentTestScriptRoutingTests {
    private let script = """
    {"version": 1,
     "decisions": [{"addressed": {"noul": 1}, "route": {"choice": "agent_task"}}],
     "plans": [["open \\"com.apple.calculator\\"", "press cmd+w", "done"]]}
    """

    private func snapshot() -> AccessibilitySnapshot {
        let app = AppRef(bundleID: "com.apple.calculator", name: "Calculadora", pid: 77)
        return AccessibilitySnapshot(app: app, elements: [
            ScreenElement(id: ElementID(rawValue: "e1"), role: .window, rawRole: "AXWindow", title: "Calculadora",
                          frame: Rect(x: 0, y: 0, width: 300, height: 400), isEnabled: true, isFocused: true,
                          isSelected: false, actions: [], depth: 0, app: app),
        ], capturedAt: Date(), focusedElement: ElementID(rawValue: "e1"))
    }

    @Test func confirmationScriptPlansThroughTheRouterAndTheGateAsksToConfirm() async throws {
        let parsed = try AgentTestScript.decode(Data(script.utf8))
        let registry = await AgentTestScript.registry(for: parsed)
        let engine = TurnRouterEngine(
            decisionProvider: await registry.decisionProvider(requiring: [.decisionChoice, .decisionNoul]),
            generator: await registry.generatorProvider(requiring: [.textGeneration, .streamingOutput]))
        let now = Date()
        let transcript = Transcript(id: UUID(), text: "Versailles, organiza a Calculadora para mim", isFinal: true,
                                    locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "keyboard")
        let decision = try await engine.route(transcript: transcript, snapshot: snapshot(), screenImage: nil,
                                              context: RouterSessionContext(sessionOpen: false, snapshotGeneration: 1),
                                              speculated: nil)
        guard case let .planned(stream, _) = decision else {
            Issue.record("expected a planned route, got \(decision)")
            return
        }
        var steps: [ActionStep] = []
        var controls: [PlannerControl] = []
        for try await item in stream {
            switch item {
            case let .action(step): steps.append(step)
            case let .control(control): controls.append(control)
            case .answering, .named: break
            case let .lineError(error): Issue.record("line error \(error)")
            }
        }
        #expect(steps.map(\.action) == [.openApplication(name: "com.apple.calculator"),
                                         .press(try KeyCombo(key: "w", modifiers: [.command]))])
        #expect(controls == [.done])

        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        // The catalog resolves the planner's app to the installed Calculator, and the person's request
        // ("a Calculadora") names it, so the open needs no confirmation.
        let open = await gate.evaluate(step: steps[0], input: SafetyStepGateInput(
            snapshot: snapshot(),
            resolvedApplicationBundleID: "com.apple.calculator",
            resolvedApplicationDisplayName: "Calculadora",
            applicationNameFromUserRequest: true
        ))
        guard case .allow = open else { Issue.record("open should be allowed, got \(open)"); return }
        let press = await gate.evaluate(step: steps[1], input: SafetyStepGateInput(snapshot: snapshot()))
        guard case .confirm = press else { Issue.record("cmd+w should ask to confirm, got \(press)"); return }
    }
}
