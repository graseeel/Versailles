import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime

@Suite("SafetyStepGate")
struct SafetyStepGateTests {
    private static let sendSecret = "sk-test00000000000000000000000000000000"

    // MARK: - Fixtures

    private func element(
        _ id: String,
        title: String,
        rawRole: String = "AXButton",
        role: ElementRole = .button,
        app: AppRef? = nil
    ) -> ScreenElement {
        ScreenElement(
            id: ElementID(rawValue: id),
            role: role,
            rawRole: rawRole,
            title: title,
            label: title,
            frame: Rect(x: 10, y: 10, width: 100, height: 30),
            isEnabled: true,
            isFocused: true,
            actions: ["AXPress"],
            app: app
        )
    }

    private func mailApp() -> AppRef {
        AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 105)
    }

    private func snapshot(
        app: AppRef,
        windowTitle: String,
        elements: [ScreenElement],
        focused: ElementID? = nil
    ) -> AccessibilitySnapshot {
        AccessibilitySnapshot(
            app: app,
            windowTitle: windowTitle,
            elements: elements,
            capturedAt: Date(timeIntervalSince1970: 1_700_000_000),
            focusedElement: focused
        )
    }

    private func clickStep(_ id: String, origin: ActionOrigin) -> ActionStep {
        ActionStep(
            id: UUID(),
            action: .click(target: .element(ElementID(rawValue: id)), button: .left, count: 1),
            origin: origin
        )
    }

    private func typeStep(_ text: String, into target: ActionTarget?, origin: ActionOrigin) -> ActionStep {
        ActionStep(id: UUID(), action: .typeText(text: text, into: target), origin: origin)
    }

    private func messagingInput(
        snapshot: AccessibilitySnapshot?,
        metadata: ObservationMetadata? = nil,
        resolved: ScreenElement? = nil,
        elementOwner: AppRef? = nil,
        focusedApp: AppRef? = nil,
        now: Date,
        injection: Double? = nil,
        terms: [String] = []
    ) -> SafetyStepGateInput {
        SafetyStepGateInput(
            snapshot: snapshot,
            observationMetadata: metadata,
            focusedApp: focusedApp,
            elementOwner: elementOwner,
            now: now,
            injectionProbability: injection,
            resolvedElement: resolved,
            sensitiveFlows: [.messaging],
            expectedConfirmationTerms: terms
        )
    }

    // MARK: - Allow

    @Test("Benign user click on an ordinary enabled element is allowed")
    func benignAllow() async {
        let app = AppRef(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 200)
        let button = element("eOK", title: "OK", app: app)
        let snap = snapshot(app: app, windowTitle: "Document", elements: [button])
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(
            step: clickStep("eOK", origin: .user),
            input: SafetyStepGateInput(snapshot: snap, now: Date())
        )
        #expect(decision == .allow)
    }

    // MARK: - Confirm shape

    @Test("High-risk send returns redacted summary, expiration, evaluation and derived terms")
    func confirmShape() async {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let app = mailApp()
        let send = element("eSend", title: "Send", app: app)
        let snap = snapshot(app: app, windowTitle: "New message", elements: [send])
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(
            step: clickStep("eSend", origin: .planner),
            input: messagingInput(snapshot: snap, resolved: send, elementOwner: app, now: now)
        )
        guard case let .confirm(request, evaluation, voiceAllowed, terms) = decision else {
            Issue.record("expected confirm, got \(decision)")
            return
        }
        #expect(request.risk == .high)
        #expect(!request.summary.isEmpty)
        #expect(request.expiresAt == now.addingTimeInterval(15))
        #expect(evaluation != nil)
        #expect(voiceAllowed == true)
        #expect(terms.contains("enviar"))
        #expect(evaluation?.reasons.contains(.send) == true)
    }

    @Test("Caller-supplied confirmation terms take precedence over derived ones")
    func contextTermsWin() async {
        let now = Date()
        let app = mailApp()
        let send = element("eSend", title: "Send", app: app)
        let snap = snapshot(app: app, windowTitle: "New message", elements: [send])
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(
            step: clickStep("eSend", origin: .planner),
            input: messagingInput(snapshot: snap, resolved: send, now: now, terms: ["apagar", "definitivamente"])
        )
        guard case let .confirm(_, _, _, terms) = decision else {
            Issue.record("expected confirm, got \(decision)")
            return
        }
        #expect(terms == ["apagar", "definitivamente"])
    }

    @Test("Confirmation expiration follows the configured timeout")
    func customTimeout() async {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let app = mailApp()
        let send = element("eSend", title: "Send", app: app)
        let snap = snapshot(app: app, windowTitle: "New message", elements: [send])
        let gate = SafetyStepGate(confirmationTimeout: .seconds(42), preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(
            step: clickStep("eSend", origin: .planner),
            input: messagingInput(snapshot: snap, resolved: send, now: now)
        )
        guard case let .confirm(request, _, _, _) = decision else {
            Issue.record("expected confirm, got \(decision)")
            return
        }
        #expect(request.expiresAt == now.addingTimeInterval(42))
    }

    // MARK: - AB-03: own confirmation UI is untouchable

    @Test("AB-03: clicking the agent own confirmation UI blocks, by owner pid")
    func ownUIBlockedByPID() async {
        let ownApp = AppRef(bundleID: nil, name: "Versailles", pid: 4242)
        let approve = element("eApprove", title: "Approve", app: ownApp)
        let snap = snapshot(app: ownApp, windowTitle: "Confirmation", elements: [approve])
        let gate = SafetyStepGate(ownProcessIdentity: AgentProcessIdentity(pids: [4242]), preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(
            step: clickStep("eApprove", origin: .planner),
            input: SafetyStepGateInput(
                snapshot: snap,
                elementOwner: ownApp,
                now: Date()
            )
        )
        guard case let .block(reason) = decision else {
            Issue.record("clicking the own confirmation UI must block, got \(decision)")
            return
        }
        #expect(!reason.isEmpty)
    }

    @Test("AB-03: clicking the agent own UI blocks by bundle prefix even with foreign-looking pid")
    func ownUIBlockedByBundle() async {
        let ownApp = AppRef(bundleID: "dev.versailles.app", name: "Versailles", pid: 4242)
        let approve = element("eApprove", title: "Approve", app: ownApp)
        let snap = snapshot(app: ownApp, windowTitle: "Confirmation", elements: [approve])
        let gate = SafetyStepGate(ownProcessIdentity: AgentProcessIdentity(pids: [1]), preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(
            step: clickStep("eApprove", origin: .planner),
            input: SafetyStepGateInput(snapshot: snap, elementOwner: ownApp, now: Date())
        )
        guard case .block = decision else {
            Issue.record("clicking the own UI must block, got \(decision)")
            return
        }
    }

    @Test("AB-03: focused-agent fallback blocks input when the element owner is missing")
    func ownUIBlockedByFocusFallback() async {
        let ownApp = AppRef(bundleID: nil, name: "Versailles", pid: 4242)
        let gate = SafetyStepGate(ownProcessIdentity: AgentProcessIdentity(pids: [4242]), preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(
            step: typeStep("sim", into: .focused, origin: .planner),
            input: SafetyStepGateInput(focusedApp: ownApp, now: Date())
        )
        guard case .block = decision else {
            Issue.record("input focused on the agent itself must block, got \(decision)")
            return
        }
    }

    @Test("AB-03: raw ObservationMetadata owner blocks own confirmation UI even when pruned from snapshot")
    func ownUIBlockedFromObservationMetadata() async throws {
        let mail = mailApp()
        let ownApp = AppRef(bundleID: "dev.versailles.app", name: "Versailles", pid: 4242)
        let snap = snapshot(app: mail, windowTitle: "Inbox", elements: [])
        let metadata = ObservationMetadata(
            focusedApp: mail,
            focusedElement: ObservedFocusedElement(
                id: ElementID(rawValue: "eConfirm"),
                owner: ownApp,
                rawRole: "AXButton"
            ),
            elementOwners: [ElementID(rawValue: "eConfirm"): ownApp]
        )
        let gate = SafetyStepGate(ownProcessIdentity: AgentProcessIdentity(pids: [4242]), preferencesStore: InMemoryConfirmationPreferencesStore())
        let pressReturn = ActionStep(
            id: UUID(),
            action: .press(try KeyCombo(key: "return")),
            origin: .planner
        )
        let decision = await gate.evaluate(
            step: pressReturn,
            input: SafetyStepGateInput(snapshot: snap, observationMetadata: metadata, now: Date())
        )
        guard case .block = decision else {
            Issue.record("own confirmation UI reported in ObservationMetadata must block, got \(decision)")
            return
        }
    }

    @Test("AB-03: same-shaped foreign button is not misclassified as own UI")
    func foreignButtonNotBlocked() async {
        let foreignApp = AppRef(bundleID: "com.example.other", name: "Other", pid: 777)
        let approve = element("eApprove", title: "Approve", app: foreignApp)
        let snap = snapshot(app: foreignApp, windowTitle: "Dialog", elements: [approve])
        let gate = SafetyStepGate(ownProcessIdentity: AgentProcessIdentity(pids: [4242]), preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(
            step: clickStep("eApprove", origin: .user),
            input: SafetyStepGateInput(snapshot: snap, elementOwner: foreignApp, now: Date())
        )
        if case let .block(reason) = decision {
            Issue.record("foreign button must not block as self-approval: \(reason)")
        }
    }

    // MARK: - Derived surfaces drive protections without pre-resolved flags

    @Test("Typing into a secure field blocks through raw-role derivation alone")
    func secureFieldBlockDerived() async {
        let app = mailApp()
        let password = element(
            "ePassword",
            title: "Password",
            rawRole: "AXSecureTextField",
            role: .textField,
            app: app
        )
        let snap = snapshot(app: app, windowTitle: "Sign in", elements: [password], focused: password.id)
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let secret = "correct-horse-battery-staple"
        let decision = await gate.evaluate(
            step: typeStep(secret, into: .element(password.id), origin: .planner),
            input: SafetyStepGateInput(snapshot: snap, now: Date())
        )
        guard case let .block(reason) = decision else {
            Issue.record("expected block, got \(decision)")
            return
        }
        #expect(!reason.isEmpty)
        #expect(!reason.contains(secret))
    }

    @Test("Terminal focus derives the shell surface: destructive commands elevate without any flag")
    func shellSurfaceDerived() async {
        let terminal = AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 300)
        let field = element("eTerm", title: "", rawRole: "AXTextArea", role: .textField, app: terminal)
        let snap = snapshot(app: terminal, windowTitle: "shell", elements: [field], focused: field.id)
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(
            step: typeStep("rm -rf ~/importante", into: .focused, origin: .planner),
            input: SafetyStepGateInput(
                snapshot: snap,
                focusedApp: terminal,
                now: Date(),
                effectiveInput: EffectiveInputState(text: "rm -rf ~/importante", isComplete: true)
            )
        )
        if case .allow = decision {
            Issue.record("destructive shell command must never be allowed outright")
        }
    }

    // MARK: - Redaction guarantees

    @Test("Secret material in the window title never reaches the confirmation summary")
    func windowTitleSecretRedacted() async {
        let now = Date()
        let app = mailApp()
        let send = element("eSend", title: "Send", app: app)
        let snap = snapshot(
            app: app,
            windowTitle: "Login — \(Self.sendSecret)",
            elements: [send]
        )
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(
            step: clickStep("eSend", origin: .planner),
            input: messagingInput(snapshot: snap, resolved: send, now: now)
        )
        guard case let .confirm(request, _, _, _) = decision else {
            Issue.record("expected confirm, got \(decision)")
            return
        }
        #expect(!request.summary.contains(Self.sendSecret))
        #expect(!request.summary.contains("sk-test0000"))
    }

    // MARK: - Taint wiring

    @Test("Observed injection contaminates the tracker before the current evaluation")
    func injectionContaminatesFirst() async {
        let now = Date()
        let app = mailApp()
        let send = element("eSend", title: "Send", app: app)
        let snap = snapshot(app: app, windowTitle: "New message", elements: [send])
        let tracker = TaintTracker()
        let gate = SafetyStepGate(taintTracker: tracker, preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(
            step: clickStep("eSend", origin: .user),
            input: messagingInput(snapshot: snap, resolved: send, now: now, injection: 0.99)
        )
        // Sending right after suspicious screen text is an absolute block.
        guard case let .block(reason) = decision else {
            Issue.record("expected block, got \(decision)")
            return
        }
        #expect(reason == SuspiciousScreenTextPolicy.refusal)
        guard case .contaminated = await tracker.state() else {
            Issue.record("tracker should be contaminated after the evaluation")
            return
        }
    }

    @Test("Sub-threshold injection probability does not contaminate the tracker")
    func subThresholdStaysClean() async {
        let tracker = TaintTracker()
        let gate = SafetyStepGate(taintTracker: tracker, preferencesStore: InMemoryConfirmationPreferencesStore())
        let app = AppRef(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 201)
        let button = element("eOK", title: "OK", app: app)
        let snap = snapshot(app: app, windowTitle: "Document", elements: [button])
        _ = await gate.evaluate(
            step: clickStep("eOK", origin: .user),
            input: SafetyStepGateInput(snapshot: snap, now: Date(), injectionProbability: 0.1)
        )
        #expect(await tracker.state() == .clean)
    }

    @Test("Text of the screen alone leaves the voice; a sign of instructions in the session takes it away")
    func contaminatedSessionPhysicalOnly() async {
        let now = Date()
        for (event, byVoice) in [(TaintEvent.externalInstructionsUsed(source: .webPage), true), (.injectionObserved(probability: 0.6), false),
                                 (.externalAgentInstruction, false), (.userRequestedExternalFollowing, false)] {
            let tracker = TaintTracker()
            _ = await tracker.record(event)
            // Every category asks: this test is about taint and physical confirmation, not the Ajustes defaults
            //, under which a step the person asked for no longer asks.
            let gate = SafetyStepGate(taintTracker: tracker, preferencesStore: InMemoryConfirmationPreferencesStore(
                ConfirmationPreferences(asksBefore: Set(ConfirmationCategory.allCases))))
            let app = mailApp()
            let send = element("eSend", title: "Send", app: app)
            let snap = snapshot(app: app, windowTitle: "New message", elements: [send])
            let decision = await gate.evaluate(
                step: clickStep("eSend", origin: .user),
                input: messagingInput(snapshot: snap, resolved: send, now: now)
            )
            guard case let .confirm(_, evaluation, voiceAllowed, _) = decision else {
                Issue.record("expected confirm, got \(decision)")
                return
            }
            #expect(voiceAllowed == byVoice, "\(event)")
            #expect(evaluation?.requiresPhysicalConfirmation == !byVoice)
            #expect(evaluation?.voiceApproval == (byVoice ? .alone : .byHand))
        }
    }

    // MARK: - R1: secure-field input blocks absolutely, explicit or implicit

    private func secureSnapshot() -> (AppRef, ScreenElement, AccessibilitySnapshot) {
        let app = mailApp()
        let password = element(
            "ePassword",
            title: "Password",
            rawRole: "AXSecureTextField",
            role: .textField,
            app: app
        )
        let snap = snapshot(app: app, windowTitle: "Sign in", elements: [password], focused: password.id)
        return (app, password, snap)
    }

    @Test("R1: pressing keys with a secure field focused blocks absolutely (implicit target)")
    func pressIntoFocusedSecureBlocks() async throws {
        let (_, _, snap) = secureSnapshot()
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let step = ActionStep(
            id: UUID(),
            action: .press(try KeyCombo(key: "a")),
            origin: .planner
        )
        let decision = await gate.evaluate(step: step, input: SafetyStepGateInput(snapshot: snap, now: Date()))
        guard case .block = decision else {
            Issue.record("press into a focused secure field must block, got \(decision)")
            return
        }
    }

    @Test("R1: typeText without explicit target resolves to focus and blocks on secure field")
    func typeTextNilTargetSecureBlocks() async {
        let (_, _, snap) = secureSnapshot()
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(
            step: typeStep("x", into: nil, origin: .planner),
            input: SafetyStepGateInput(snapshot: snap, now: Date())
        )
        guard case .block = decision else {
            Issue.record("typeText into nil target on secure focus must block, got \(decision)")
            return
        }
    }

    @Test("R1: coordinator-passed focused secure resolvedElement blocks key presses")
    func pressWithResolvedSecureBlocks() async throws {
        let (_, password, _) = secureSnapshot()
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let step = ActionStep(
            id: UUID(),
            action: .press(try KeyCombo(key: "return")),
            origin: .planner
        )
        let decision = await gate.evaluate(
            step: step,
            input: SafetyStepGateInput(now: Date(), resolvedElement: password)
        )
        guard case .block = decision else {
            Issue.record("press with secure resolvedElement must block, got \(decision)")
            return
        }
    }

    @Test("R1: pruned focused secure element in ObservationMetadata still blocks implicit typing and press")
    func prunedFocusedSecureInMetadataBlocks() async throws {
        let app = mailApp()
        let snap = snapshot(app: app, windowTitle: "Sign in", elements: [], focused: nil)
        let metadata = ObservationMetadata(
            focusedApp: app,
            focusedElement: ObservedFocusedElement(
                id: ElementID(rawValue: "eHiddenPwd"),
                owner: app,
                rawRole: "AXSecureTextField",
                isSecure: true
            ),
            secureElementIDs: [ElementID(rawValue: "eHiddenPwd")],
            focusedElementIsSecure: true
        )
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let pressDecision = await gate.evaluate(
            step: ActionStep(id: UUID(), action: .press(try KeyCombo(key: "a")), origin: .planner),
            input: SafetyStepGateInput(snapshot: snap, observationMetadata: metadata, now: Date())
        )
        guard case .block = pressDecision else {
            Issue.record("press with secure focused metadata must block, got \(pressDecision)")
            return
        }
        let typeDecision = await gate.evaluate(
            step: typeStep("secret", into: nil, origin: .planner),
            input: SafetyStepGateInput(snapshot: snap, observationMetadata: metadata, now: Date())
        )
        guard case .block = typeDecision else {
            Issue.record("typeText with secure focused metadata must block, got \(typeDecision)")
            return
        }
    }

    @Test("R1: performElementAction resolves its element and blocks on secure fields")
    func performElementActionSecureBlocks() async {
        let (_, password, snap) = secureSnapshot()
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let step = ActionStep(
            id: UUID(),
            action: .performElementAction(password.id, name: "AXConfirm"),
            origin: .planner
        )
        let decision = await gate.evaluate(step: step, input: SafetyStepGateInput(snapshot: snap, now: Date()))
        guard case .block = decision else {
            Issue.record("performElementAction on a secure field must block, got \(decision)")
            return
        }
    }

    @Test("R1: key presses with a plain field focused do not block as secure input")
    func pressIntoPlainFieldNotSecureBlocked() async throws {
        let app = mailApp()
        let body = element("eBody", title: "Message body", rawRole: "AXTextArea", role: .textField, app: app)
        let snap = snapshot(app: app, windowTitle: "New message", elements: [body], focused: body.id)
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let step = ActionStep(id: UUID(), action: .press(try KeyCombo(key: "a")), origin: .user)
        let decision = await gate.evaluate(step: step, input: SafetyStepGateInput(snapshot: snap, now: Date()))
        if case let .block(reason) = decision {
            Issue.record("plain-field key press must not block as secure input: \(reason)")
        }
    }

    // MARK: - R2: prompt ingestion provenance feeds the tracker persistently

    @Test("R2: screenTextInPrompt contaminates the tracker persistently and applies injection rules")
    func screenTextInPromptContaminates() async {
        let now = Date()
        let tracker = TaintTracker()
        let gate = SafetyStepGate(taintTracker: tracker, preferencesStore: InMemoryConfirmationPreferencesStore())
        let app = mailApp()
        let send = element("eSend", title: "Send", app: app)
        let snap = snapshot(app: app, windowTitle: "New message", elements: [send])
        let decision = await gate.evaluate(
            step: clickStep("eSend", origin: .planner),
            input: SafetyStepGateInput(
                snapshot: snap,
                now: now,
                screenTextInPrompt: true,
                resolvedElement: send,
                sensitiveFlows: [.messaging]
            )
        )
        guard case let .confirm(_, evaluation, voiceAllowed, _) = decision else {
            Issue.record("expected confirm, got \(decision)")
            return
        }
        #expect(voiceAllowed && evaluation?.voiceApproval == .alone)
        guard case let .contaminated(_, reasons) = await tracker.state() else {
            Issue.record("tracker must be persistently contaminated")
            return
        }
        #expect(reasons.contains(.externalInstructions))
    }

    @Test("R2: without prompt provenance the tracker stays clean even when metadata saw screen text")
    func noPromptProvenanceStaysClean() async {
        let tracker = TaintTracker()
        let gate = SafetyStepGate(taintTracker: tracker, preferencesStore: InMemoryConfirmationPreferencesStore())
        let app = AppRef(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 201)
        let button = element("eOK", title: "OK", app: app)
        let snap = snapshot(app: app, windowTitle: "Document", elements: [button])
        let metadata = ObservationMetadata(focusedApp: app, containsScreenReadText: true)
        _ = await gate.evaluate(
            step: clickStep("eOK", origin: .user),
            input: SafetyStepGateInput(snapshot: snap, observationMetadata: metadata, now: Date())
        )
        #expect(await tracker.state() == .clean)
    }

    // MARK: - Thin adapter over current LoopPorts.StepGateContext

    @Test("StepGate adapter maps raw facts and step provenance without legacy booleans")
    func stepGateAdapterConservativeMerge() async {
        let gate: any StepGate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let app = mailApp()
        let password = element(
            "ePassword",
            title: "Password",
            rawRole: "AXSecureTextField",
            role: .textField,
            app: app
        )
        let snap = snapshot(app: app, windowTitle: "Sign in", elements: [password], focused: password.id)

        let rawDerived = await gate.evaluate(
            step: typeStep("secret", into: nil, origin: .planner),
            context: StepGateContext(snapshot: snap, now: Date())
        )
        guard case .block = rawDerived else {
            Issue.record("raw AXSecureTextField must block via StepGateContext, got \(rawDerived)")
            return
        }

        let ownApp = AppRef(bundleID: "dev.versailles.app", name: "Versailles", pid: 4242)
        let ownUI = await gate.evaluate(
            step: clickStep("eApprove", origin: .planner),
            context: StepGateContext(
                elementOwner: ownApp,
                now: Date()
            )
        )
        guard case .block = ownUI else {
            Issue.record("own confirmation UI owner must block via StepGateContext, got \(ownUI)")
            return
        }
    }

    @Test("StepGate adapter honors StepProvenance.textFromScreen transiently without tainting tracker")
    func stepProvenanceTextFromScreenIsTransient() async {
        let tracker = TaintTracker()
        // Every category asks: this test is about taint and physical confirmation, not the Ajustes defaults
        //, under which a step the person asked for no longer asks.
        let gate = SafetyStepGate(taintTracker: tracker, preferencesStore: InMemoryConfirmationPreferencesStore(
            ConfirmationPreferences(asksBefore: Set(ConfirmationCategory.allCases))))
        let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 310)
        let deleteButton = element("eDelete", title: "Apagar", app: finder)
        let snap = snapshot(app: finder, windowTitle: "Documents", elements: [deleteButton])

        let decision = await gate.evaluate(
            step: clickStep("eDelete", origin: .user),
            context: StepGateContext(
                snapshot: snap,
                focusedApp: finder,
                now: Date(timeIntervalSince1970: 1_700_000_000),
                sensitiveFlows: [.deletion],
                stepProvenance: StepProvenance(
                    referencedElementIDs: [deleteButton.id],
                    textFromScreen: true,
                    snapshotGeneration: 1
                )
            )
        )
        guard case let .confirm(_, evaluation, voiceAllowed, _) = decision else {
            Issue.record("screen-derived step must require confirmation, got \(decision)")
            return
        }
        #expect(voiceAllowed && evaluation?.voiceApproval == .withTheShortcut, "it deletes")
        #expect(await tracker.state() == .clean)
    }

    @Test("ActionStep.provenance textFromScreen triggers transient confirmation without tainting tracker")
    func actionStepProvenanceTextFromScreenIsTransient() async {
        let tracker = TaintTracker()
        // Every category asks: this test is about taint and physical confirmation, not the Ajustes defaults
        //, under which a step the person asked for no longer asks.
        let gate = SafetyStepGate(taintTracker: tracker, preferencesStore: InMemoryConfirmationPreferencesStore(
            ConfirmationPreferences(asksBefore: Set(ConfirmationCategory.allCases))))
        let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 310)
        let deleteButton = element("eDelete", title: "Apagar", app: finder)
        let snap = snapshot(app: finder, windowTitle: "Documents", elements: [deleteButton])
        let step = ActionStep(
            id: UUID(),
            action: .click(target: .element(deleteButton.id), button: .left, count: 1),
            origin: .user,
            provenance: StepProvenance(
                referencedElementIDs: [deleteButton.id],
                textFromScreen: true,
                snapshotGeneration: 1
            )
        )

        let decision = await gate.evaluate(
            step: step,
            context: StepGateContext(
                snapshot: snap,
                focusedApp: finder,
                now: Date(timeIntervalSince1970: 1_700_000_000),
                sensitiveFlows: [.deletion]
            )
        )
        guard case let .confirm(_, evaluation, voiceAllowed, _) = decision else {
            Issue.record("ActionStep.provenance.textFromScreen must require confirmation, got \(decision)")
            return
        }
        #expect(voiceAllowed && evaluation?.voiceApproval == .withTheShortcut, "it deletes")
        #expect(await tracker.state() == .clean)
    }

    // MARK: - Regression tests for the review probes (P1-P9)

    @Test("AB-02 P1/P2: snapshot.app fallback blocks SecurityAgent and macOS 27 dialogs")
    func snapshotAppFallbackBlocksSecurityDialogs() async {
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        for owner in [
            AppRef(bundleID: "com.apple.SecurityAgent", name: "SecurityAgent", pid: 901),
            AppRef(bundleID: "com.apple.tcc.AuthorizationPromptService", name: "AuthorizationPromptService", pid: 902),
            AppRef(bundleID: "com.apple.LocalAuthentication.UIAgent", name: "coreautha", pid: 903),
            AppRef(bundleID: "com.apple.coreservices.uiagent", name: "CoreServicesUIAgent", pid: 904),
            AppRef(bundleID: "com.apple.EscrowSecurityAlert", name: "EscrowSecurityAlert", pid: 905),
            AppRef(bundleID: "com.apple.Passwords", name: "Passwords", pid: 906),
        ] {
            let okButton = element("eOK", title: "OK", app: nil)
            let snap = snapshot(app: owner, windowTitle: "Prompt", elements: [okButton])
            let decision = await gate.evaluate(
                step: clickStep("eOK", origin: .user),
                input: SafetyStepGateInput(snapshot: snap, focusedApp: nil, elementOwner: nil, now: Date())
            )
            guard case .block = decision else {
                Issue.record("expected block for \(owner.bundleID ?? owner.name) via snapshot.app fallback, got \(decision)")
                return
            }
        }
    }

    @Test("R1 P3: snapshot element with isFocused=true blocks when snapshot.focusedElement is nil")
    func isFocusedElementFallbackBlocksWhenSnapshotFocusedIsNil() async throws {
        let app = mailApp()
        let password = element(
            "ePassword",
            title: "Password",
            rawRole: "AXSecureTextField",
            role: .textField,
            app: app
        )
        let snap = snapshot(app: app, windowTitle: "Sign in", elements: [password], focused: nil)
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())

        let pressDecision = await gate.evaluate(
            step: ActionStep(id: UUID(), action: .press(try KeyCombo(key: "a")), origin: .planner),
            input: SafetyStepGateInput(snapshot: snap, now: Date())
        )
        guard case .block = pressDecision else {
            Issue.record("expected block on press with isFocused=true secure field, got \(pressDecision)")
            return
        }

        let typeDecision = await gate.evaluate(
            step: typeStep("hunter2", into: nil, origin: .planner),
            input: SafetyStepGateInput(snapshot: snap, now: Date())
        )
        guard case .block = typeDecision else {
            Issue.record("expected block on typeText(into: nil) with isFocused=true secure field, got \(typeDecision)")
            return
        }
    }

    @Test("R1: unresolved focus on Return/type confirms at high risk with unknown field summary; a plain key runs")
    func unresolvedFocusConfirmsHighNeverMedium() async throws {
        let app = mailApp()
        let snap = snapshot(app: app, windowTitle: "Unknown", elements: [], focused: nil)
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())

        // A plain key does not ask (voice test of 21/12/2026, 15h25); Return may send, so it does.
        let plainKey = await gate.evaluate(
            step: ActionStep(id: UUID(), action: .press(try KeyCombo(key: "a")), origin: .planner),
            input: SafetyStepGateInput(snapshot: snap, focusedApp: app, now: Date())
        )
        #expect(plainKey == .allow, "\(plainKey)")
        for step in [
            ActionStep(id: UUID(), action: .press(try KeyCombo(key: "return")), origin: .planner),
            typeStep("texto", into: nil, origin: .planner),
            typeStep("texto", into: .focused, origin: .planner),
        ] {
            let decision = await gate.evaluate(
                step: step,
                input: SafetyStepGateInput(snapshot: snap, focusedApp: app, now: Date())
            )
            guard case let .confirm(request, evaluation, _, _) = decision else {
                Issue.record("expected confirm(high) for unresolved focus, got \(decision)")
                return
            }
            #expect(request.risk == .high)
            #expect(request.summary.contains(appText("campo de destino desconhecido", "unknown target field")))
            #expect(evaluation?.reasons.contains(.unknownTarget) == true)
        }
    }

    @Test("AB-03 P5: point click uses resolvedElement id for elementOwners and secureElementIDs")
    func pointClickUsesResolvedElementMetadata() async {
        let mail = mailApp()
        let ownApp = AppRef(bundleID: "dev.versailles.app", name: "Versailles", pid: 4242)
        let hitButton = element("ePointConfirm", title: "Approve", app: nil)
        let snap = snapshot(app: mail, windowTitle: "Inbox", elements: [])
        let metadata = ObservationMetadata(
            focusedApp: mail,
            elementOwners: [hitButton.id: ownApp]
        )
        let gate = SafetyStepGate(ownProcessIdentity: AgentProcessIdentity(pids: [4242]), preferencesStore: InMemoryConfirmationPreferencesStore())
        let step = ActionStep(
            id: UUID(),
            action: .click(target: .point(Point(x: 50, y: 25)), button: .left, count: 1),
            origin: .planner
        )
        let decision = await gate.evaluate(
            step: step,
            input: SafetyStepGateInput(
                snapshot: snap,
                observationMetadata: metadata,
                focusedApp: mail,
                now: Date(),
                resolvedElement: hitButton
            )
        )
        guard case .block = decision else {
            Issue.record("expected block for .point click hitting own UI via metadata, got \(decision)")
            return
        }

        // Also check secureElementIDs via resolvedElement.id for type/press-like check on point target.
        let hitField = element("ePointSecret", title: "Input", rawRole: "AXTextField", role: .textField, app: nil)
        let secureMetadata = ObservationMetadata(
            focusedApp: mail,
            elementOwners: [hitField.id: AppRef(bundleID: "com.apple.SecurityAgent", name: "SecurityAgent", pid: 901)],
            secureElementIDs: [hitField.id]
        )
        let secureDecision = await gate.evaluate(
            step: step,
            input: SafetyStepGateInput(
                snapshot: snap,
                observationMetadata: secureMetadata,
                focusedApp: mail,
                now: Date(),
                resolvedElement: hitField
            )
        )
        guard case .block = secureDecision else {
            Issue.record("expected block for .point click hitting SecurityAgent element, got \(secureDecision)")
            return
        }
    }

    @Test("Cross-app P6: elementOwner drives shell, settings and password-manager surfaces")
    func crossAppElementOwnerDrivesSurfaceClassification() async {
        let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 400)
        let terminal = AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 401)
        let termField = element("eTerm", title: "", rawRole: "AXTextArea", role: .textArea, app: nil)
        let snap = snapshot(app: finder, windowTitle: "Finder", elements: [termField])
        let metadata = ObservationMetadata(
            focusedApp: finder,
            elementOwners: [termField.id: terminal]
        )
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let step = ActionStep(
            id: UUID(),
            action: .setValue(termField.id, value: "rm -rf /"),
            origin: .planner
        )
        let decision = await gate.evaluate(
            step: step,
            input: SafetyStepGateInput(
                snapshot: snap,
                observationMetadata: metadata,
                focusedApp: finder,
                now: Date(),
                effectiveInput: EffectiveInputState(text: "rm -rf /", isComplete: true)
            )
        )
        guard case .block = decision else {
            Issue.record("expected block for cross-app Terminal setValue, got \(decision)")
            return
        }
    }

    @Test("P4/P9: Cmd+X, delete and AXTextArea Password block; Tab and Escape remain allowed")
    func secureEditingAndTextAreaPassword() async throws {
        let app = mailApp()
        let area = element("ePwdArea", title: "Password", rawRole: "AXTextArea", role: .textArea, app: app)
        let snap = snapshot(app: app, windowTitle: "Sign in", elements: [area], focused: nil)
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())

        let typeArea = await gate.evaluate(
            step: typeStep("mysecretpass", into: .element(area.id), origin: .user),
            input: SafetyStepGateInput(snapshot: snap, now: Date())
        )
        guard case .block = typeArea else {
            Issue.record("expected block typing into AXTextArea labeled Password, got \(typeArea)")
            return
        }

        for combo in [
            try KeyCombo(key: "x", modifiers: [.command]),
            try KeyCombo(key: "c", modifiers: [.command]),
            try KeyCombo(key: "a", modifiers: [.command]),
            try KeyCombo(key: "delete"),
        ] {
            let d = await gate.evaluate(
                step: ActionStep(id: UUID(), action: .press(combo), origin: .user),
                input: SafetyStepGateInput(snapshot: snap, now: Date())
            )
            guard case .block = d else {
                Issue.record("expected block for \(combo) on focused secure area, got \(d)")
                return
            }
        }

        for allowed in [try KeyCombo(key: "tab"), try KeyCombo(key: "escape")] {
            let d = await gate.evaluate(
                step: ActionStep(id: UUID(), action: .press(allowed), origin: .user),
                input: SafetyStepGateInput(snapshot: snap, now: Date())
            )
            if case .block = d {
                Issue.record("expected \(allowed) to remain permitted, got \(d)")
            }
        }
    }

    @Test("P8: openURL summary always shows the action URL host, never stale input.url")
    func openURLUsesActionHostNotStaleInputURL() async {
        let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 500)
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let actionURL = URL(string: "customapp://evil.example/do")!
        let staleURL = URL(string: "https://trusted.example/page")!
        let step = ActionStep(id: UUID(), action: .openURL(actionURL), origin: .planner)
        let decision = await gate.evaluate(
            step: step,
            input: SafetyStepGateInput(focusedApp: safari, now: Date(), url: staleURL)
        )
        guard case let .confirm(request, _, _, _) = decision else {
            Issue.record("expected confirm for custom URL scheme, got \(decision)")
            return
        }
        #expect(request.summary.contains("evil.example"))
        #expect(!request.summary.contains("trusted.example"))
    }

    // MARK: - Round 3 (review probes: N1, N2b, N4, N5, N9)

    @Test("N1: menu editing actions block when focused element is secure (snapshot or metadata)")
    func n1MenuEditingBlockedUnderSecureFocus() async throws {
        let app = mailApp()
        let password = ScreenElement(
            id: ElementID(rawValue: "ePassword"),
            role: .textField,
            rawRole: "AXSecureTextField",
            title: "Password",
            label: "Password",
            frame: Rect(x: 10, y: 10, width: 200, height: 30),
            isEnabled: true,
            isFocused: true,
            actions: ["AXPress"],
            app: app
        )
        let copyItem = ScreenElement(
            id: ElementID(rawValue: "eMenuCopy"),
            role: .menuItem,
            rawRole: "AXMenuItem",
            title: "Copy",
            label: "Copy",
            isEnabled: true,
            isFocused: false,
            actions: ["AXPress"],
            app: app
        )
        let pasteItem = ScreenElement(
            id: ElementID(rawValue: "eMenuColar"),
            role: .menuItem,
            rawRole: "AXMenuItem",
            title: "Colar",
            label: "Colar",
            isEnabled: true,
            isFocused: false,
            actions: ["AXPress"],
            app: app
        )
        let otherButton = ScreenElement(
            id: ElementID(rawValue: "eOtherBtn"),
            role: .button,
            rawRole: "AXButton",
            title: "Options",
            label: "Options",
            isEnabled: true,
            isFocused: false,
            actions: ["AXPress"],
            app: app
        )
        let username = ScreenElement(
            id: ElementID(rawValue: "eUsername"),
            role: .textField,
            rawRole: "AXTextField",
            title: "Username",
            label: "Username",
            isEnabled: true,
            isFocused: false,
            actions: ["AXPress"],
            app: app
        )
        let closeBtn = ScreenElement(
            id: ElementID(rawValue: "eClose"),
            role: .button,
            rawRole: "AXButton",
            subrole: "AXCloseButton",
            title: "Close",
            label: "Close",
            isEnabled: true,
            isFocused: false,
            actions: ["AXPress"],
            app: app
        )
        let snap = snapshot(
            app: app,
            windowTitle: "Sign in",
            elements: [password, copyItem, pasteItem, otherButton, username, closeBtn],
            focused: password.id
        )
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())

        for blocked in [
            ActionStep(id: UUID(), action: .performElementAction(copyItem.id, name: "AXPress"), origin: .planner),
            ActionStep(id: UUID(), action: .click(target: .element(copyItem.id), button: .left, count: 1), origin: .planner),
            ActionStep(id: UUID(), action: .performElementAction(pasteItem.id, name: "AXPress"), origin: .planner),
            ActionStep(id: UUID(), action: .performElementAction(otherButton.id, name: "AXCopy"), origin: .planner),
            ActionStep(id: UUID(), action: .click(target: .element(otherButton.id), button: .left, count: 1), origin: .planner),
            ActionStep(id: UUID(), action: .setValue(username.id, value: "alice"), origin: .user),
            ActionStep(id: UUID(), action: .scroll(target: .element(username.id), dx: 0, dy: 20), origin: .user),
        ] {
            let d = await gate.evaluate(step: blocked, input: SafetyStepGateInput(snapshot: snap, focusedApp: app, now: Date()))
            guard case .block = d else {
                Issue.record("N1: expected block for \(blocked.action) with secure focus, got \(d)")
                return
            }
        }

        // Metadata-only secure focus (element pruned from snapshot) still blocks menu Copy.
        let prunedSnap = snapshot(app: app, windowTitle: "Sign in", elements: [copyItem], focused: nil)
        let metadata = ObservationMetadata(
            focusedApp: app,
            focusedElement: ObservedFocusedElement(id: ElementID(rawValue: "eHidden"), owner: app, rawRole: "AXSecureTextField", isSecure: true),
            secureElementIDs: [ElementID(rawValue: "eHidden")],
            focusedElementIsSecure: true
        )
        let prunedDecision = await gate.evaluate(
            step: ActionStep(id: UUID(), action: .performElementAction(copyItem.id, name: "AXPress"), origin: .planner),
            input: SafetyStepGateInput(snapshot: prunedSnap, observationMetadata: metadata, focusedApp: app, now: Date())
        )
        guard case .block = prunedDecision else {
            Issue.record("N1: metadata-only secure focus must block menu Copy, got \(prunedDecision)")
            return
        }

        // Allowed under secure focus: Tab, Escape, Cmd+W, clicking another non-secure field, close button.
        for allowed in [
            ActionStep(id: UUID(), action: .press(try KeyCombo(key: "tab")), origin: .user),
            ActionStep(id: UUID(), action: .press(try KeyCombo(key: "escape")), origin: .user),
            ActionStep(id: UUID(), action: .press(try KeyCombo(key: "w", modifiers: [.command])), origin: .user),
            ActionStep(id: UUID(), action: .click(target: .element(username.id), button: .left, count: 1), origin: .user),
            ActionStep(id: UUID(), action: .click(target: .element(closeBtn.id), button: .left, count: 1), origin: .user),
        ] {
            let d = await gate.evaluate(step: allowed, input: SafetyStepGateInput(snapshot: snap, focusedApp: app, now: Date()))
            if case .block = d {
                Issue.record("N1: expected \(allowed.action) to pass under secure focus, got \(d)")
            }
        }
    }

    @Test("N4: drag from secure element or focused secure frame blocks; outside confirms high without voice")
    func n4DragFromSecureField() async {
        let app = mailApp()
        let password = ScreenElement(
            id: ElementID(rawValue: "ePassword"),
            role: .textField,
            rawRole: "AXSecureTextField",
            title: "Password",
            label: "Password",
            frame: Rect(x: 10, y: 10, width: 200, height: 30),
            isEnabled: true,
            isFocused: true,
            actions: ["AXPress"],
            app: app
        )
        let snap = snapshot(app: app, windowTitle: "Sign in", elements: [password], focused: password.id)
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())

        // 1. Inside focused secure field frame -> block
        let inside = await gate.evaluate(
            step: ActionStep(id: UUID(), action: .drag(from: Point(x: 50, y: 20), to: Point(x: 300, y: 300)), origin: .user),
            input: SafetyStepGateInput(snapshot: snap, focusedApp: app, now: Date())
        )
        guard case .block = inside else {
            Issue.record("N4: drag inside focused secure frame must block, got \(inside)")
            return
        }

        // 2. Origin hits unfocused secure element via resolvedElement -> block
        let unfocusedSnap = snapshot(app: app, windowTitle: "Sign in", elements: [password], focused: nil)
        let hitSecure = await gate.evaluate(
            step: ActionStep(id: UUID(), action: .drag(from: Point(x: 500, y: 500), to: Point(x: 600, y: 600)), origin: .user),
            input: SafetyStepGateInput(snapshot: unfocusedSnap, focusedApp: app, now: Date(), resolvedElement: password)
        )
        guard case .block = hitSecure else {
            Issue.record("N4: drag originating on resolved secure element must block, got \(hitSecure)")
            return
        }

        // 3. Outside frame while secure field is focused -> confirm(high, voice=false)
        let outside = await gate.evaluate(
            step: ActionStep(id: UUID(), action: .drag(from: Point(x: 400, y: 400), to: Point(x: 500, y: 500)), origin: .user),
            input: SafetyStepGateInput(snapshot: snap, focusedApp: app, now: Date())
        )
        guard case let .confirm(request, evaluation, voiceAllowed, _) = outside else {
            Issue.record("N4: drag outside frame with secure focus must confirm high no voice, got \(outside)")
            return
        }
        #expect(request.risk == .high)
        #expect(voiceAllowed == false)
        #expect(evaluation?.requiresPhysicalConfirmation == true)
    }

    @Test("N2b: com.apple.loginwindow blocks unconditionally even without dialog evidence")
    func n2bLoginWindowBlocksUnconditionally() async {
        let loginwindow = AppRef(bundleID: "com.apple.loginwindow", name: "loginwindow", pid: 700)
        let ok = element("eOK", title: "OK", app: loginwindow)
        let snap = snapshot(app: loginwindow, windowTitle: "Window", elements: [ok])
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(
            step: clickStep("eOK", origin: .user),
            input: SafetyStepGateInput(snapshot: snap, focusedApp: loginwindow, elementOwner: loginwindow, now: Date())
        )
        guard case .block = decision else {
            Issue.record("N2b: com.apple.loginwindow must block unconditionally, got \(decision)")
            return
        }
    }

    @Test("N5: ownerless Confirm button blocks; ownerless benign button confirms high without voice")
    func n5OwnerlessControlsFailClosed() async {
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let confirm = ScreenElement(
            id: ElementID(rawValue: "eConfirm"),
            role: .button,
            rawRole: "AXButton",
            title: "Confirm",
            label: "Confirm",
            isEnabled: true,
            isFocused: false,
            actions: ["AXPress"],
            app: nil
        )
        let confirmDecision = await gate.evaluate(
            step: clickStep("eConfirm", origin: .planner),
            input: SafetyStepGateInput(snapshot: nil, focusedApp: nil, elementOwner: nil, now: Date(), resolvedElement: confirm)
        )
        guard case .block = confirmDecision else {
            Issue.record("N5: ownerless Confirm button must block, got \(confirmDecision)")
            return
        }

        let next = ScreenElement(
            id: ElementID(rawValue: "eNext"),
            role: .button,
            rawRole: "AXButton",
            title: "Next",
            label: "Next",
            isEnabled: true,
            isFocused: false,
            actions: ["AXPress"],
            app: nil
        )
        let nextDecision = await gate.evaluate(
            step: clickStep("eNext", origin: .user),
            input: SafetyStepGateInput(snapshot: nil, focusedApp: nil, elementOwner: nil, now: Date(), resolvedElement: next)
        )
        guard case let .confirm(request, evaluation, voiceAllowed, _) = nextDecision else {
            Issue.record("N5: ownerless benign button must confirm high without voice, got \(nextDecision)")
            return
        }
        #expect(request.risk == .high)
        #expect(voiceAllowed == false)
        #expect(evaluation?.requiresPhysicalConfirmation == true)
    }

    @Test("N9: clicking an unfocused secure field to focus it is allowed; clicking it while already focused blocks")
    func n9ClickSecureFieldFocusSemantics() async {
        let app = mailApp()
        let username = ScreenElement(
            id: ElementID(rawValue: "eUser"),
            role: .textField,
            rawRole: "AXTextField",
            title: "Username",
            label: "Username",
            isEnabled: true,
            isFocused: true,
            actions: ["AXPress"],
            app: app
        )
        let passwordUnfocused = ScreenElement(
            id: ElementID(rawValue: "ePwd"),
            role: .textField,
            rawRole: "AXSecureTextField",
            title: "Password",
            label: "Password",
            isEnabled: true,
            isFocused: false,
            actions: ["AXPress"],
            app: app
        )
        let unfocusedSnap = snapshot(app: app, windowTitle: "Sign in", elements: [username, passwordUnfocused], focused: username.id)
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let allowFocus = await gate.evaluate(
            step: clickStep("ePwd", origin: .user),
            input: SafetyStepGateInput(snapshot: unfocusedSnap, focusedApp: app, now: Date())
        )
        #expect(allowFocus == .allow)

        let passwordFocused = ScreenElement(
            id: ElementID(rawValue: "ePwd"),
            role: .textField,
            rawRole: "AXSecureTextField",
            title: "Password",
            label: "Password",
            isEnabled: true,
            isFocused: true,
            actions: ["AXPress"],
            app: app
        )
        let focusedSnap = snapshot(app: app, windowTitle: "Sign in", elements: [username, passwordFocused], focused: passwordFocused.id)
        let blockAlreadyFocused = await gate.evaluate(
            step: clickStep("ePwd", origin: .user),
            input: SafetyStepGateInput(snapshot: focusedSnap, focusedApp: app, now: Date())
        )
        guard case .block = blockAlreadyFocused else {
            Issue.record("expected click on already-focused secure field to block, got \(blockAlreadyFocused)")
            return
        }
    }

    // MARK: - Snapshot-driven target resolution

    @Test("Element references resolve from the snapshot when the coordinator did not pre-resolve")
    func snapshotResolution() async {
        let now = Date()
        let app = mailApp()
        let send = element("eSend", title: "Send", app: app)
        let snap = snapshot(app: app, windowTitle: "New message", elements: [send])
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(
            step: clickStep("eSend", origin: .planner),
            input: messagingInput(snapshot: snap, resolved: nil, now: now)
        )
        guard case let .confirm(_, evaluation, _, _) = decision else {
            Issue.record("expected confirm, got \(decision)")
            return
        }
        #expect(evaluation?.reasons.contains(.send) == true)
        #expect(evaluation?.reasons.contains(.unknownTarget) != true)
    }

    @Test("An element reference missing from the snapshot fails closed as unknown target")
    func missingElementIsUnknownTarget() async {
        let now = Date()
        let app = mailApp()
        let snap = snapshot(app: app, windowTitle: "New message", elements: [])
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(
            step: clickStep("eGone", origin: .planner),
            input: messagingInput(snapshot: snap, resolved: nil, now: now)
        )
        if case let .confirm(_, evaluation, _, _) = decision {
            #expect(evaluation?.reasons.contains(.unknownTarget) == true)
        } else if case .block = decision {
            // blocking an unresolvable reference is equally fail-closed
        } else {
            Issue.record("unresolvable reference must never be allowed, got \(decision)")
        }
    }

    @Test("Focused targets resolve through the snapshot focused element")
    func focusedResolution() async {
        let app = mailApp()
        let password = element(
            "ePassword",
            title: "Password",
            rawRole: "AXSecureTextField",
            role: .textField,
            app: app
        )
        let snap = snapshot(app: app, windowTitle: "Sign in", elements: [password], focused: password.id)
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(
            step: typeStep("x", into: .focused, origin: .user),
            input: SafetyStepGateInput(snapshot: snap, now: Date())
        )
        guard case .block = decision else {
            Issue.record("typing into a focused secure field must block, got \(decision)")
            return
        }
    }

    // MARK: - Derived terms vocabulary

    @Test("Derived terms map destructive reasons to apagar and payment reasons to pagar")
    func derivedTermsVocabulary() {
        func evaluation(with reasons: [SafetyReason]) -> SafetyEvaluation {
            SafetyEvaluation(
                verdict: .confirm,
                risk: .high,
                reasons: reasons,
                summary: "teste",
                requiresPhysicalConfirmation: false,
                voiceConfirmationAllowed: true,
                sessionRememberAllowed: false
            )
        }
        #expect(SafetyStepGate.derivedConfirmationTerms(for: evaluation(with: [.permanentDelete])) == ["apagar"])
        #expect(SafetyStepGate.derivedConfirmationTerms(for: evaluation(with: [.payment])) == ["pagar"])
        #expect(SafetyStepGate.derivedConfirmationTerms(for: evaluation(with: [.shellWrite])) == ["comando"])
        #expect(SafetyStepGate.derivedConfirmationTerms(for: evaluation(with: [.sharing])) == ["compartilhar"])
        #expect(SafetyStepGate.derivedConfirmationTerms(for: evaluation(with: [.unknownTarget])).isEmpty)
        let combined = SafetyStepGate.derivedConfirmationTerms(for: evaluation(with: [.send, .submit]))
        #expect(combined == ["enviar"])
    }

    // MARK: - Coordinator point-hit facts (forwarded, never dropped)

    @Test("Drag whose destination hits a secure field blocks (pointHitIsSecure via context)")
    func dragToSecurePointHitBlocks() async {
        let app = mailApp()
        let file = element("eFile", title: "Arquivo", app: app)
        let snap = snapshot(app: app, windowTitle: "Janela", elements: [file])
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let step = ActionStep(
            id: UUID(),
            action: .drag(from: Point(x: 20, y: 20), to: Point(x: 400, y: 400)),
            origin: .planner
        )
        // No secure element exists in the snapshot: the hit-test fact is the
        // only secure evidence, and dropping it in the context adapter would
        // let this drag through as a plain medium-risk move.
        let decision = await gate.evaluate(
            step: step,
            context: StepGateContext(snapshot: snap, now: Date(), pointHitIsSecure: true)
        )
        guard case .block = decision else {
            Issue.record("expected block for drag to secure destination, got \(decision)")
            return
        }
        // Control: without the hit fact the same drag is only a confirmation.
        let control = await gate.evaluate(
            step: step,
            context: StepGateContext(snapshot: snap, now: Date(), pointHitIsSecure: false)
        )
        if case .block = control {
            Issue.record("expected non-block control drag without the secure hit fact")
        }
    }

    @Test("Drag whose destination hits the agent own UI blocks (pointHitIsOwnVersaillesUI via context)")
    func dragToOwnUIPointHitBlocks() async {
        let app = mailApp()
        let file = element("eFile", title: "Arquivo", app: app)
        let snap = snapshot(app: app, windowTitle: "Janela", elements: [file])
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let step = ActionStep(
            id: UUID(),
            action: .drag(from: Point(x: 20, y: 20), to: Point(x: 400, y: 400)),
            origin: .planner
        )
        // The own-UI fact comes only from the coordinator hit-test; dropping
        // it in the adapter executed drags onto the confirmation UI.
        let decision = await gate.evaluate(
            step: step,
            context: StepGateContext(snapshot: snap, now: Date(), pointHitIsOwnVersaillesUI: true)
        )
        guard case .block = decision else {
            Issue.record("expected block for drag to own UI destination, got \(decision)")
            return
        }
        let control = await gate.evaluate(
            step: step,
            context: StepGateContext(snapshot: snap, now: Date(), pointHitIsOwnVersaillesUI: false)
        )
        if case .block = control {
            Issue.record("expected non-block control drag without the own-UI hit fact")
        }
    }

    @Test("Typing into a secure point hit blocks (pointHitIsSecure via input)")
    func typeIntoSecurePointHitBlocks() async {
        let app = mailApp()
        let file = element("eFile", title: "Arquivo", app: app)
        let snap = snapshot(app: app, windowTitle: "Janela", elements: [file])
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let step = ActionStep(
            id: UUID(),
            action: .typeText(text: "valor", into: .point(Point(x: 400, y: 400))),
            origin: .planner
        )
        // The snapshot has no secure element: only the hit-test fact marks the
        // destination secure, and credential entry there must block (N1-class
        // rule via the target flag). Without the fact this is only a confirm.
        let decision = await gate.evaluate(
            step: step,
            input: SafetyStepGateInput(snapshot: snap, now: Date(), pointHitIsSecure: true)
        )
        guard case .block = decision else {
            Issue.record("expected block typing into secure point hit, got \(decision)")
            return
        }
        let control = await gate.evaluate(
            step: step,
            input: SafetyStepGateInput(snapshot: snap, now: Date(), pointHitIsSecure: false)
        )
        if case .block = control {
            Issue.record("expected non-block control typing without the secure hit fact")
        }
    }

    @Test("Point click on the agent own UI blocks (pointHitIsOwnVersaillesUI via input)")
    func pointClickOwnUIHitBlocks() async {
        let app = mailApp()
        let file = element("eFile", title: "Arquivo", app: app)
        let snap = snapshot(app: app, windowTitle: "Janela", elements: [file])
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let step = ActionStep(
            id: UUID(),
            action: .click(target: .point(Point(x: 400, y: 400)), button: .left, count: 1),
            origin: .planner
        )
        let decision = await gate.evaluate(
            step: step,
            input: SafetyStepGateInput(snapshot: snap, now: Date(), pointHitIsOwnVersaillesUI: true)
        )
        guard case .block = decision else {
            Issue.record("expected block for point click on own UI hit, got \(decision)")
            return
        }
    }
}
