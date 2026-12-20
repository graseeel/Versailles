import Foundation

/// The deterministic local gate between a proposed action and execution.
///
/// The gate is pure and synchronous: it performs no network access, model call, file I/O or target resolution.
/// The caller must resolve the real target immediately before evaluation.
public struct SafetyGate: Sendable {
    public var policy: SafetyPolicy

    public init(policy: SafetyPolicy = .default) {
        self.policy = policy
    }

    /// Evaluates one step using the risk taxonomy, absolute blocks, origin matrix and taint rules.
    public func evaluate(step: ActionStep, context: SafetyContext, taint: TaintState,
                         bundleIdentifier: String? = nil) -> SafetyEvaluation {
        let absoluteReasons = AbsoluteBlockDetector.evaluate(step: step, context: context)
        let classification = RiskClassifier.classify(step: step, context: context, policy: policy,
                                                     bundleIdentifier: bundleIdentifier)
        let risk = absoluteReasons.isEmpty ? classification.risk : .blocked

        var reasons = absoluteReasons.isEmpty ? classification.reasons : absoluteReasons
        let injectionProbability = context.injectionProbability.map { $0.isNaN ? 1.0 : $0 }
        if let probability = injectionProbability {
            if probability >= policy.injectionTaintThreshold {
                reasons.append(.injectionSuspected)
            } else if probability >= policy.injectionLogThreshold {
                reasons.append(.injectionObserved)
            }
        }

        let stateIsContaminated: Bool
        if case .contaminated = taint {
            stateIsContaminated = true
        } else {
            stateIsContaminated = false
        }
        // A high injection score is treated conservatively even if the caller has not yet updated its tracker.
        let scoreContaminates = (injectionProbability ?? 0) >= policy.injectionTaintThreshold
        let contaminated = stateIsContaminated || scoreContaminates

        if step.origin == .untrusted {
            reasons.append(.untrustedOrigin)
        }
        if contaminated {
            reasons.append(.contaminatedSession)
        }

        let verdict = Self.verdict(risk: risk, origin: step.origin, contaminated: contaminated)
        let forcePhysicalNoVoice = SafetyTextAnalysis.isDragWithSecureFocus(step.action, target: context.target)
            || (context.target.app == nil
                && context.target.element != nil
                && SafetyTextAnalysis.requiresResolvedTarget(step.action))
        let requiresPhysicalConfirmation = verdict == .confirm && (contaminated || forcePhysicalNoVoice)
        let voiceConfirmationAllowed = verdict == .confirm && !contaminated && !forcePhysicalNoVoice
        let sessionRememberAllowed = allowsSessionRemember(
            step: step,
            context: context,
            risk: risk,
            verdict: verdict,
            contaminated: contaminated
        )
        let summary = makeSummary(verdict: verdict, risk: risk, step: step, context: context)

        return SafetyEvaluation(
            verdict: verdict,
            risk: risk,
            reasons: reasons,
            summary: summary,
            requiresPhysicalConfirmation: requiresPhysicalConfirmation,
            voiceConfirmationAllowed: voiceConfirmationAllowed,
            sessionRememberAllowed: sessionRememberAllowed
        )
    }

    static func verdict(risk: RiskLevel, origin: ActionOrigin, contaminated: Bool) -> SafetyVerdictKind {
        switch risk {
        case .none:
            return .allow
        case .blocked:
            return .block
        case .low:
            switch origin {
            case .user, .fastPath:
                return .allow
            case .planner:
                return contaminated ? .confirm : .allow
            case .untrusted:
                return .confirm
            }
        case .medium:
            switch origin {
            case .user, .fastPath:
                return contaminated ? .confirm : .allow
            case .planner:
                return .confirm
            case .untrusted:
                return .block
            }
        case .high:
            switch origin {
            case .user, .fastPath, .planner:
                return .confirm
            case .untrusted:
                return .block
            }
        }
    }

    private func riskName(_ risk: RiskLevel) -> String {
        switch risk {
        case .none: return "nenhum"
        case .low: return "baixo"
        case .medium: return "médio"
        case .high: return "alto"
        case .blocked: return "bloqueado"
        }
    }

    private func allowsSessionRemember(
        step: ActionStep,
        context: SafetyContext,
        risk: RiskLevel,
        verdict: SafetyVerdictKind,
        contaminated: Bool
    ) -> Bool {
        guard policy.allowSessionRemember,
              verdict == .confirm,
              !contaminated,
              step.origin != .untrusted,
              risk == .low || risk == .medium,
              !context.target.isShellSurface,
              !SafetyTextAnalysis.isSecureTextField(context.target),
              !context.target.isSystemSecurityDialog,
              !context.target.isOwnConfirmationUI,
              !context.target.isPasswordManagerSurface,
              context.target.sensitiveFlows.isDisjoint(with: [.checkout, .banking, .messaging, .deletion, .installation, .sharing, .upload, .browserPermission, .accountAccess, .authentication, .sensitiveForm, .securitySettings, .dataLoss])
        else { return false }

        switch step.action {
        case .typeText, .setValue, .press, .drag, .openURL:
            return false
        case .click, .moveMouse, .scroll, .openApplication, .activate, .performElementAction, .wait:
            return true
        }
    }

    private func makeSummary(verdict: SafetyVerdictKind, risk: RiskLevel, step: ActionStep, context: SafetyContext) -> String {
        let action = SafetyTextAnalysis.actionDescription(step.action)
        let target: String
        if verdict != .block,
           SafetyTextAnalysis.isFocusedKeyboardAction(step.action),
           context.target.element == nil {
            target = "campo de destino desconhecido"
        } else {
            target = SafetyTextAnalysis.targetDescription(context)
        }
        switch verdict {
        case .allow:
            return "Permitir \(action) em \(target)"
        case .confirm:
            return "Confirmar ação de risco \(riskName(risk)): \(action) em \(target)"
        case .block:
            return "Bloquear \(action) em \(target)"
        }
    }
}
