import Foundation
import VersaillesCore

/// Decided safety-gate input shape carrying raw observation facts and provenance only.
///
/// Every semantic flag (`isSecureTextField`, `isSystemSecurityDialog`, `isOwnConfirmationUI`,
/// `isShellSurface`, `isSystemSettingsSurface`, `isPasswordManagerSurface`) is derived inside
/// `SafetyStepGate` from these raw facts.
public struct SafetyStepGateInput: Sendable {
    public var snapshot: AccessibilitySnapshot?
    /// Raw observation facts collected by Le Nôtre's `ScreenObserver`.
    public var observationMetadata: ObservationMetadata?
    public var focusedApp: AppRef?
    public var elementOwner: AppRef?
    public var now: Date

    public var injectionProbability: Double?
    public var clipboard: ClipboardAssessment?
    /// True when the current turn's planner/decision prompt included text read from the screen.
    /// The gate records persistent session contamination from this provenance fact.
    public var screenTextInPrompt: Bool
    /// Optional explicit provenance source when `screenTextInPrompt` is true.
    /// Defaults to `observationMetadata?.screenTextSource ?? .screen`.
    public var screenTextSource: ExternalContentSource?
    /// Per-step provenance from Core (`ActionStep.provenance` / `StepGateContext.stepProvenance`).
    public var stepProvenance: StepProvenance?

    public var resolvedElement: ScreenElement?
    public var url: URL?
    public var effectiveInput: EffectiveInputState?
    public var sensitiveFlows: Set<SensitiveFlow>
    public var expectedConfirmationTerms: [String]
    /// Coordinator hit-test facts for `.point` click/scroll targets and both
    /// drag endpoints (origin and destination), gathered on the raw tree before
    /// gate evaluation. They only ever add conservative facts: a hit on a secure
    /// field or on the agent's own UI must never be dropped by this adapter.
    public var pointHitIsSecure: Bool
    public var pointHitIsOwnVersaillesUI: Bool
    public var resolvedApplicationBundleID: String?

    public init(
        snapshot: AccessibilitySnapshot? = nil,
        observationMetadata: ObservationMetadata? = nil,
        focusedApp: AppRef? = nil,
        elementOwner: AppRef? = nil,
        now: Date = Date(),
        injectionProbability: Double? = nil,
        clipboard: ClipboardAssessment? = nil,
        screenTextInPrompt: Bool = false,
        screenTextSource: ExternalContentSource? = nil,
        stepProvenance: StepProvenance? = nil,
        resolvedElement: ScreenElement? = nil,
        url: URL? = nil,
        effectiveInput: EffectiveInputState? = nil,
        sensitiveFlows: Set<SensitiveFlow> = [],
        expectedConfirmationTerms: [String] = [],
        pointHitIsSecure: Bool = false,
        pointHitIsOwnVersaillesUI: Bool = false,
        resolvedApplicationBundleID: String? = nil
    ) {
        self.snapshot = snapshot
        self.observationMetadata = observationMetadata
        self.focusedApp = focusedApp
        self.elementOwner = elementOwner
        self.now = now
        self.injectionProbability = injectionProbability
        self.clipboard = clipboard
        self.screenTextInPrompt = screenTextInPrompt
        self.screenTextSource = screenTextSource
        self.stepProvenance = stepProvenance
        self.resolvedElement = resolvedElement
        self.url = url
        self.effectiveInput = effectiveInput
        self.sensitiveFlows = sensitiveFlows
        self.expectedConfirmationTerms = expectedConfirmationTerms
        self.pointHitIsSecure = pointHitIsSecure
        self.pointHitIsOwnVersaillesUI = pointHitIsOwnVersaillesUI
        self.resolvedApplicationBundleID = resolvedApplicationBundleID
    }
}

/// The official `StepGate` implementation: adapts the deterministic `SafetyGate` to the
/// real-time loop port defined in `Loop/LoopPorts.swift`.
///
/// Anti-F1 architecture: `evaluate(step:input:)` and `evaluate(step:context:)` carry raw
/// observation facts and provenance only. Every semantic flag the safety policy needs — secure
/// fields, shell surfaces, system settings, password managers, system security dialogs and above
/// all the agent's own confirmation UI — is derived here, inside trusted safety code, by the
/// deterministic `SurfaceClassifier`. Wiring can starve the gate of evidence (which fails closed)
/// but can never silently disable a protection.
///
/// Additional responsibilities:
/// - resolves the target element from the snapshot (including `element.isFocused == true` fallback
///   when `snapshot.focusedElement == nil`, `input.resolvedElement?.id` for `.point` targets, and
///   Le Nôtre's raw `ObservationMetadata.focusedElement` when the focused element was pruned);
/// - evaluates system security dialogs, own confirmation UI, shell, settings and password-manager
///   surfaces conservatively across `elementOwner`, `focusedApp` and `snapshot?.app`;
/// - records prompt screen-text provenance and observed injection probability into the shared
///   `TaintTracker` *before* reading the taint state;
/// - treats planner steps whose textual payload came from screen text (`textFromScreen`) as
///   untrusted for that evaluation only — synthesized contamination that never persists in the
///   tracker, so transcription workflows survive through physical confirmation;
/// - re-redacts every string that leaves the adapter (defense in depth), derives deterministic
///   critical confirmation terms when the caller supplies none, and stamps the confirmation
///   expiration from the safety policy.
///
/// The adapter never cleans taint and never executes anything: it only evaluates.
public struct SafetyStepGate: StepGate {
    public let safetyGate: SafetyGate
    public let taintTracker: TaintTracker
    /// Identity used to recognize the agent's own UI. Injected in tests; in production it
    /// defaults to the current process plus the `dev.versailles` bundle family.
    public let ownProcessIdentity: AgentProcessIdentity
    private let requestFactory: ConfirmationRequestFactory
    private let redactor: PrivacyRedactor

    public init(
        safetyGate: SafetyGate = SafetyGate(),
        taintTracker: TaintTracker = TaintTracker(),
        confirmationTimeout: Duration? = nil,
        ownProcessIdentity: AgentProcessIdentity = AgentProcessIdentity()
    ) {
        self.safetyGate = safetyGate
        self.taintTracker = taintTracker
        self.ownProcessIdentity = ownProcessIdentity
        self.requestFactory = ConfirmationRequestFactory(
            timeout: confirmationTimeout ?? safetyGate.policy.confirmationTimeout
        )
        self.redactor = PrivacyRedactor()
    }

    /// Maps Bontemps' raw-fact `StepGateContext` port into `SafetyStepGateInput`.
    public func evaluate(step: ActionStep, context: StepGateContext) async -> StepGateDecision {
        let metadata = ObservationMetadata(
            focusedApp: context.focusedApp,
            focusedElement: context.focusedElement,
            elementOwners: context.elementOwners,
            secureElementIDs: context.secureElementIDs,
            focusedElementIsSecure: context.focusedElementIsSecure,
            ownVersaillesElementIDs: context.ownVersaillesElementIDs,
            containsScreenReadText: context.containsScreenReadText,
            screenTextSource: context.screenTextSource
        )
        let input = SafetyStepGateInput(
            snapshot: context.snapshot,
            observationMetadata: metadata,
            focusedApp: context.focusedApp,
            elementOwner: context.elementOwner,
            now: context.now,
            injectionProbability: context.injectionProbability,
            clipboard: context.clipboard,
            screenTextInPrompt: context.screenTextInPrompt,
            screenTextSource: context.screenTextSource,
            stepProvenance: context.stepProvenance,
            resolvedElement: context.resolvedElement,
            url: context.url,
            effectiveInput: context.effectiveInput,
            sensitiveFlows: context.sensitiveFlows,
            expectedConfirmationTerms: context.expectedConfirmationTerms,
            pointHitIsSecure: context.pointHitIsSecure,
            pointHitIsOwnVersaillesUI: context.pointHitIsOwnVersaillesUI,
            resolvedApplicationBundleID: context.resolvedApplicationBundleID
        )
        return await evaluate(step: step, input: input)
    }

    /// Evaluates one step against the decided raw-fact input shape.
    public func evaluate(step: ActionStep, input: SafetyStepGateInput) async -> StepGateDecision {
        // 1. Ingestion and injection evidence is recorded before the taint read, so this very
        //    evaluation already sees a poisoned screen or a prompt built from screen text.
        //    Both recordings are monotonic and idempotent.
        if input.screenTextInPrompt {
            let source = input.screenTextSource ?? input.observationMetadata?.screenTextSource ?? .screen
            _ = await taintTracker.record(.externalInstructionsUsed(source: source))
        }
        if let probability = input.injectionProbability {
            _ = await taintTracker.record(.injectionObserved(probability: probability))
        }
        var taint = await taintTracker.state()

        // 2. Screen-derived planner payloads are untrusted for this evaluation only. The
        //    tracker is not touched: one step must not permanently contaminate the session.
        if Self.stepTextFromScreen(step, provenance: input.stepProvenance), case .clean = taint {
            taint = .contaminated(since: input.now, reasons: [.untrustedStep])
        }

        // 3. Resolve the target element and derive every semantic flag from raw facts.
        let metadata = input.observationMetadata
        let focusedID = input.snapshot?.focusedElement
            ?? input.snapshot?.elements.first(where: { $0.isFocused })?.id
            ?? metadata?.focusedElement?.id
        let focusedSnapshotElement = focusedID.flatMap { id in
            input.snapshot?.elements.first { $0.id == id }
        }
        let focusedElementIsSecure: Bool =
            SurfaceClassifier.isSecureTextField(focusedSnapshotElement)
            || SurfaceClassifier.isSecureFocusedElement(metadata?.focusedElement)
            || metadata?.focusedElementIsSecure == true
            || (focusedID.map { metadata?.secureElementIDs.contains($0) == true } ?? false)
        let focusedElementFrame = focusedSnapshotElement?.frame

        // N4: detect when a drag originates on a secure element (either via coordinator hit-test
        // or by checking element frames in the snapshot).
        let dragSecureHit: ScreenElement? = {
            guard case let .drag(from, _) = step.action else { return nil }
            if let resolved = input.resolvedElement,
               SurfaceClassifier.isSecureTextField(resolved)
                || metadata?.secureElementIDs.contains(resolved.id) == true {
                return resolved
            }
            return input.snapshot?.elements.first { candidate in
                guard let frame = candidate.frame, frame.contains(from) else { return false }
                return SurfaceClassifier.isSecureTextField(candidate)
                    || metadata?.secureElementIDs.contains(candidate.id) == true
            }
        }()

        let targetID = Self.targetElementID(for: step, in: input.snapshot)
            ?? input.resolvedElement?.id
            ?? dragSecureHit?.id
        let targetsFocus = Self.isFocusedTarget(for: step)
        let element = input.resolvedElement
            ?? dragSecureHit
            ?? Self.resolveElement(for: step, in: input.snapshot)
        let focusedMetadata = targetsFocus ? metadata?.focusedElement : nil

        let metadataOwner = (targetID.flatMap { metadata?.elementOwners[$0] }) ?? focusedMetadata?.owner
        let elementOwner = input.elementOwner ?? element?.app ?? metadataOwner
        let focusedApp = input.focusedApp ?? metadata?.focusedApp
        let surfaceApp = focusedApp ?? input.snapshot?.app

        // For openURL, always display and evaluate the action's own normalized URL, never a stale input.url.
        let targetURL: URL?
        if case let .openURL(url) = step.action {
            targetURL = url.standardized
        } else {
            targetURL = input.url
        }

        let metadataSecure: Bool = {
            if let targetID, metadata?.secureElementIDs.contains(targetID) == true {
                return true
            }
            if targetsFocus {
                return focusedElementIsSecure
            }
            return false
        }()

        // The coordinator hit-test facts are OR-ed in, never dropped: `pointHitIsSecure`
        // covers `.point` click/scroll targets and both drag endpoints, so a drag whose
        // destination (or origin) hit a secure field is classified secure here and the
        // N4 drag rule in AbsoluteBlockDetector blocks it.
        let isSecureTextField = SurfaceClassifier.isSecureTextField(element)
            || dragSecureHit != nil
            || metadataSecure
            || input.pointHitIsSecure

        // Conservative OR across all known owners so missing or mismatched metadata cannot hide
        // a privileged system dialog, the agent's own UI, or another app's sensitive surface.
        let candidateApps: [AppRef?] = [elementOwner, focusedApp, input.snapshot?.app]
        let isSystemSecurityDialog = candidateApps.contains { owner in
            SurfaceClassifier.isSystemSecurityDialog(
                owner: owner,
                snapshot: input.snapshot,
                targetElement: element,
                isSecureField: isSecureTextField
            )
        }
        let isOwnConfirmationUI = candidateApps.contains { ownProcessIdentity.matches($0) }
            || input.pointHitIsOwnVersaillesUI
        let isShellSurface = SurfaceClassifier.isShellSurface(app: elementOwner)
            || SurfaceClassifier.isShellSurface(app: surfaceApp)
        let isSystemSettingsSurface = SurfaceClassifier.isSystemSettingsSurface(app: elementOwner)
            || SurfaceClassifier.isSystemSettingsSurface(app: surfaceApp)
        let isPasswordManagerSurface = SurfaceClassifier.isPasswordManagerSurface(app: elementOwner)
            || SurfaceClassifier.isPasswordManagerSurface(app: surfaceApp)

        let target = TargetContext(
            app: elementOwner ?? surfaceApp,
            windowTitle: input.snapshot?.windowTitle,
            url: targetURL,
            element: element,
            effectiveInput: input.effectiveInput,
            sensitiveFlows: input.sensitiveFlows,
            isSecureTextField: isSecureTextField,
            isSystemSecurityDialog: isSystemSecurityDialog,
            isOwnConfirmationUI: isOwnConfirmationUI,
            isShellSurface: isShellSurface,
            isSystemSettingsSurface: isSystemSettingsSurface,
            isPasswordManagerSurface: isPasswordManagerSurface,
            isFocusedElementSecure: focusedElementIsSecure,
            focusedElementFrame: focusedElementFrame
        )
        let safetyContext = SafetyContext(
            target: target,
            clipboard: input.clipboard,
            injectionProbability: input.injectionProbability,
            now: input.now
        )

        let evaluation = safetyGate.evaluate(step: step, context: safetyContext, taint: taint,
            bundleIdentifier: input.resolvedApplicationBundleID)
        switch evaluation.verdict {
        case .allow:
            return .allow
        case .confirm:
            let request = requestFactory.makeRequest(step: step, evaluation: evaluation, now: input.now)
            let terms = input.expectedConfirmationTerms.isEmpty
                ? Self.derivedConfirmationTerms(for: evaluation)
                : input.expectedConfirmationTerms
            return .confirm(
                request: redacted(request),
                evaluation: evaluation,
                voiceConfirmationAllowed: evaluation.voiceConfirmationAllowed,
                expectedTerms: terms
            )
        case .block:
            return .block(reason: redactor.redactText(evaluation.summary).text)
        }
    }

    /// Resolves the step's target element inside the snapshot.
    ///
    /// Explicit targets (`.element`) are looked up by identifier; that includes
    /// `performElementAction` and `setValue`, which address elements without clicking.
    /// Implicit keyboard input — `press` and `typeText(into: nil)` — lands wherever focus is,
    /// so it resolves through `snapshot.focusedElement`, falling back to the first element with
    /// `isFocused == true` (matching `ObservationMetadataExtractor`). Point targets and non-input
    /// actions resolve to nothing here; hit-tested `.point` elements enter via `input.resolvedElement`.
    public static func resolveElement(for step: ActionStep, in snapshot: AccessibilitySnapshot?) -> ScreenElement? {
        guard let snapshot, let id = targetElementID(for: step, in: snapshot) else { return nil }
        return snapshot.elements.first { $0.id == id }
    }

    /// Returns whether the step targets accessibility focus (explicitly or implicitly).
    static func isFocusedTarget(for step: ActionStep) -> Bool {
        switch step.action {
        case .click(target: .focused, button: _, count: _): true
        case .scroll(target: .focused, dx: _, dy: _): true
        case let .typeText(text: _, into: target): target == nil || target == .focused
        case .press: true
        default: false
        }
    }

    private static func targetElementID(for step: ActionStep, in snapshot: AccessibilitySnapshot?) -> ElementID? {
        let target: ActionTarget?
        switch step.action {
        case let .click(target: t, button: _, count: _): target = t
        case let .scroll(target: t, dx: _, dy: _): target = t
        case let .typeText(text: _, into: t): target = t ?? .focused
        case let .setValue(id, value: _): target = .element(id)
        case let .performElementAction(id, name: _): target = .element(id)
        case .press: target = .focused
        default: target = nil
        }
        switch target {
        case let .element(id):
            return id
        case .focused:
            return snapshot?.focusedElement ?? snapshot?.elements.first(where: { $0.isFocused })?.id
        case .point, .none:
            return nil
        }
    }

    /// Deterministic pt-BR critical terms derived from the evaluation reasons. The voice
    /// approval of a high-risk step must repeat them, tying the spoken authorization to the
    /// specific operation. Operations outside this vocabulary keep an empty list, which makes
    /// them impossible to approve by voice at high risk — fail-closed by construction.
    public static func derivedConfirmationTerms(for evaluation: SafetyEvaluation) -> [String] {
        var terms: [String] = []
        for reason in evaluation.reasons {
            switch reason {
            case .permanentDelete, .massDelete, .catastrophicDestruction:
                terms.append("apagar")
            case .send, .submit:
                terms.append("enviar")
            case .payment, .purchase:
                terms.append("pagar")
            case .shellWrite, .shellNetwork, .remoteCodeExecution, .install:
                terms.append("comando")
            case .sharing:
                terms.append("compartilhar")
            default:
                continue
            }
        }
        var seen: Set<String> = []
        return terms.filter { seen.insert($0).inserted }
    }

    /// Reads per-step provenance from `ActionStep.provenance` (Core) or `input.stepProvenance` /
    /// `context.stepProvenance` via conservative OR.
    private static func stepTextFromScreen(_ step: ActionStep, provenance: StepProvenance?) -> Bool {
        step.provenance?.textFromScreen == true || provenance?.textFromScreen == true
    }

    /// Defense-in-depth redaction: the gate already redacts at source, and the adapter
    /// re-applies the redactor so the contract "nothing secret ever reaches overlay or voice"
    /// does not depend on a single layer.
    private func redacted(_ request: ConfirmationRequest) -> ConfirmationRequest {
        ConfirmationRequest(
            id: request.id,
            summary: redactor.redactText(request.summary).text,
            risk: request.risk,
            step: request.step,
            expiresAt: request.expiresAt
        )
    }
}
