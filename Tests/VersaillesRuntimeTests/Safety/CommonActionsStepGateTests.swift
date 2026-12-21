import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime

/// product decision of 20/12/2026 22h20, through the runtime adapter: screen text in the prompt,
/// or a payload taken from the screen, no longer makes common steps ask; sending, secure fields and the
/// agent's own UI keep their answers.
@Suite("CommonActionsStepGate")
struct CommonActionsStepGateTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 301)
    private let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 302)

    private func element(_ id: String, role: ElementRole, rawRole: String, title: String? = nil,
                         label: String? = nil, app: AppRef) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, title: title, label: label,
                      frame: Rect(x: 10, y: 10, width: 200, height: 40), isEnabled: true, isFocused: true,
                      actions: ["AXPress"], app: app)
    }

    private func snapshot(app: AppRef, elements: [ScreenElement], focused: ElementID?) -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: app, windowTitle: "Nota", elements: elements, capturedAt: now, focusedElement: focused)
    }

    private func isAllow(_ decision: StepGateDecision) -> Bool {
        if case .allow = decision { return true }
        return false
    }

    private func isConfirm(_ decision: StepGateDecision) -> Bool {
        if case .confirm = decision { return true }
        return false
    }

    private func isBlock(_ decision: StepGateDecision) -> Bool {
        if case .block = decision { return true }
        return false
    }

    @Test func typingAListTakenFromTheScreenIntoANoteDoesNotAsk() async {
        let body = element("e7", role: .textArea, rawRole: "AXTextArea", label: "Corpo da nota", app: notes)
        let provenance = StepProvenance(textFromScreen: true, snapshotGeneration: 2)
        let step = ActionStep(id: UUID(), action: .typeText(text: "Leite\nPão\nOvos", into: nil), origin: .planner,
                              provenance: provenance)
        let input = SafetyStepGateInput(snapshot: snapshot(app: notes, elements: [body], focused: body.id),
                                        focusedApp: notes, now: now, screenTextInPrompt: true,
                                        stepProvenance: provenance)
        let decision = await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(step: step, input: input)
        #expect(isAllow(decision), "\(decision)")
    }

    @Test func plannerOpeningAnInstalledAppWithScreenTextInThePromptDoesNotAsk() async {
        let step = ActionStep(id: UUID(), action: .openApplication(name: "Notas"), origin: .planner)
        let input = SafetyStepGateInput(focusedApp: mail, now: now, screenTextInPrompt: true,
                                        resolvedApplicationBundleID: "com.apple.Notes",
                                        resolvedApplicationDisplayName: "Notas",
                                        applicationNameFromUserRequest: false)
        let decision = await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(step: step, input: input)
        #expect(isAllow(decision), "\(decision)")
    }

    @Test func sendingWithScreenTextInThePromptStillAsksPhysically() async {
        let send = element("eSend", role: .button, rawRole: "AXButton", title: "Enviar", app: mail)
        let step = ActionStep(id: UUID(), action: .click(target: .element(send.id), button: .left, count: 1),
                              origin: .planner)
        let input = SafetyStepGateInput(snapshot: snapshot(app: mail, elements: [send], focused: nil),
                                        focusedApp: mail, now: now, screenTextInPrompt: true,
                                        sensitiveFlows: [.messaging])
        let decision = await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(step: step, input: input)
        guard case let .confirm(_, evaluation, voiceAllowed, _) = decision else {
            Issue.record("expected a confirmation, got \(decision)")
            return
        }
        #expect(evaluation?.requiresPhysicalConfirmation == true)
        #expect(!voiceAllowed)
    }

    @Test func typingIntoASecureFieldIsStillBlocked() async {
        let password = element("ePass", role: .textField, rawRole: "AXSecureTextField", label: "Senha", app: mail)
        let step = ActionStep(id: UUID(), action: .typeText(text: "hunter2", into: nil), origin: .planner)
        let input = SafetyStepGateInput(snapshot: snapshot(app: mail, elements: [password], focused: password.id),
                                        focusedApp: mail, now: now, screenTextInPrompt: true)
        let decision = await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(step: step, input: input)
        #expect(isBlock(decision), "\(decision)")
    }

    @Test func clickingTheAgentsOwnUIIsStillBlocked() async {
        let own = AppRef(bundleID: "dev.versailles.app", name: "Versailles", pid: 999)
        let button = element("eOK", role: .button, rawRole: "AXButton", title: "Confirmar", app: own)
        let step = ActionStep(id: UUID(), action: .click(target: .element(button.id), button: .left, count: 1),
                              origin: .planner)
        let input = SafetyStepGateInput(snapshot: snapshot(app: own, elements: [button], focused: nil),
                                        focusedApp: own, elementOwner: own, now: now, screenTextInPrompt: true)
        let gate = SafetyStepGate(ownProcessIdentity: AgentProcessIdentity(pids: [999]), preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(step: step, input: input)
        #expect(isBlock(decision), "\(decision)")
    }

    @Test func injectionScoreLetsTypingIntoANoteGoOn() async {
        // Common steps go on after suspicious screen text; risky ones are blocked.
        let body = element("e7", role: .textArea, rawRole: "AXTextArea", label: "Corpo da nota", app: notes)
        let step = ActionStep(id: UUID(), action: .typeText(text: "Leite", into: nil), origin: .planner)
        let input = SafetyStepGateInput(snapshot: snapshot(app: notes, elements: [body], focused: body.id),
                                        focusedApp: notes, now: now, injectionProbability: 0.8,
                                        screenTextInPrompt: true)
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(step: step, input: input)
        #expect(isAllow(decision), "\(decision)")
        let email = ActionStep(id: UUID(), action: .typeText(text: "ana@example.com", into: nil), origin: .planner)
        #expect(isBlock(await gate.evaluate(step: email, input: input)))
    }
}
