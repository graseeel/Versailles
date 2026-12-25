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
    ///
    /// - Parameters:
    ///   - bundleIdentifier: The bundle identifier resolved from the installed-app catalog for `.openApplication`, or nil.
    ///   - applicationDisplayName: The catalog display name for `.openApplication`, used in the confirmation text.
    ///   - applicationNameFromUserRequest: True when the app named by `.openApplication` appears in the person's own
    ///     words. Kept for the contract; since the product decision of 20/12/2026 22h20 an installed, ordinary app
    ///     opens without confirmation whether or not the person named it, so this no longer changes the verdict.
    ///   - asksBefore: The categories the person wants to be asked about (Ajustes, 20/12/2026 23h15). Nil keeps
    ///     the rules from before the preferences existed, as the documented vectors describe them.
    ///   - requestText: The person's own words for this turn. A planner step follows the preferences only when
    ///     these words ask for that kind of action.
    ///   - speaker: Who may have said those words. When it may be anyone, what would run because the words asked for
    ///     it is asked first, if it sends, pays, deletes, quits, copies or pastes.
    ///   - asksWithoutShortcut: Whether what sends or publishes waits when the words were said without the shortcut (Ajustes).
    public func evaluate(
        step: ActionStep, context: SafetyContext, taint: TaintState, bundleIdentifier: String? = nil, applicationDisplayName: String? = nil,
        applicationNameFromUserRequest: Bool = false, asksBefore: Set<ConfirmationCategory>? = nil, requestText: String? = nil,
        speaker: RequestSpeaker = .person, asksWithoutShortcut: Bool = true
    ) -> SafetyEvaluation {
        // The rules know a key by what it does on the Mac, and here is where it gets that name.
        var context = context
        let step = context.target.naming(step)
        func judge(_ step: ActionStep, on target: TargetContext, asAQuestion: Bool = false) -> SafetyEvaluation {
            var context = context
            context.target = target
            // The address of a link is the site's own word: a model's step takes the person's too.
            if step.origin == .planner, target.opensAnotherPage {
                context.target.opensAnotherPage = ConfirmationCategoryPolicy.asksForAPageToWriteOn(step, context: context, requestText: requestText)
            }
            return outcome(
                step: step, context: context, taint: taint, bundleIdentifier: bundleIdentifier, applicationDisplayName: applicationDisplayName,
                applicationNameFromUserRequest: applicationNameFromUserRequest, asksBefore: asksBefore, requestText: requestText, speaker: speaker,
                asksWithoutShortcut: asksWithoutShortcut, asAQuestion: asAQuestion)
        }
        var alone = context.target
        let before = KeyOnAButton.clickBeforeTyping(step, on: context.target)
        // What is around the place tells of the click, and nothing of the text.
        if before != nil { alone.surroundings = StepSurroundings() }
        var itself = judge(step, on: alone)
        if let before { itself = KeyOnAButton.stricter(itself, judge(before.step, on: before.target)) }
        guard let click = KeyOnAButton.click(for: step, on: context.target, requestText: requestText) else { return itself }
        var clicked = judge(click.step, on: click.target)
        if KeyOnAButton.onlyOpens(itself, clicked, by: step, on: click.target) { return clicked }
        // The key waits in a field: the person is asked about the button it presses, and the yes has to be enough for that too.
        let asksOfTheButton = context.target.returnButton != nil && KeyOnAButton.waitsAsAKey(itself)
        if asksOfTheButton, clicked.verdict == .allow { clicked = judge(click.step, on: click.target, asAQuestion: true) }
        return KeyOnAButton.stricter(itself, clicked, namesTheButton: asksOfTheButton)
    }

    /// The step by itself, whatever a key of it presses. `asAQuestion`: what would be asked about it, if it waited.
    private func outcome(step: ActionStep, context: SafetyContext, taint: TaintState,
                         bundleIdentifier: String? = nil,
                         applicationDisplayName: String? = nil,
                         applicationNameFromUserRequest: Bool = false,
                         asksBefore: Set<ConfirmationCategory>? = nil,
                         requestText: String? = nil,
                         speaker: RequestSpeaker = .person,
                         asksWithoutShortcut: Bool = true,
                         asAQuestion: Bool = false) -> SafetyEvaluation {
        // Where a link goes is believed only on a page nobody suspects, and for somebody who is there to see it.
        var context = context
        let isSuspected = step.origin == .untrusted || CommonActionPolicy.hasStrongContamination(taint)
            || context.injectionProbability.map({ !($0 < policy.injectionLogThreshold) }) == true
        if isSuspected || speaker == .loudspeaker {
            context.target.opensAnotherPage = false
            // Nor is what a thing is called taken for a name because of the application it is in (`ItemName.isTheirs`).
            context.target.element?.app = nil
        }
        // So is what is around the target; over the sound of this Mac, only that it is a player's volume or position.
        context.target.settleSurroundings(askedBy: speaker, isSuspected: isSuspected)
        let absoluteReasons = AbsoluteBlockDetector.evaluate(step: step, context: context)
        let stateIsContaminated: Bool
        if case .contaminated = taint {
            stateIsContaminated = true
        } else {
            stateIsContaminated = false
        }
        let classification = RiskClassifier.classify(
            step: step, context: context, policy: policy, bundleIdentifier: bundleIdentifier, requestText: requestText,
            screenWasRead: stateIsContaminated || step.origin == .untrusted || context.injectionProbability != nil)
        var risk = absoluteReasons.isEmpty ? classification.risk : .blocked

        var reasons = absoluteReasons.isEmpty ? classification.reasons : absoluteReasons
        // The person asked to erase a disk or a whole device: the step that goes on with it asks, whatever it says.
        if risk != .blocked, !reasons.contains(.permanentDelete),
           PermanentErasure.isConfirming(step, target: context.target, requestText: requestText) {
            risk = max(risk, .high)
            reasons.append(.permanentDelete)
        }
        let injectionProbability = context.injectionProbability.map { $0.isNaN ? 1.0 : $0 }
        // Product rule (21/12/2026): suspicious text from the page is an absolute block. When the screen
        // text that went to the model in this turn scored past the limit, a risky step (send, pay, delete,
        // paste, open an app or an address, type personal data, any medium or high risk) is refused with no
        // confirmation. Common steps (scroll, read, click a link, search) go on.
        if risk != .blocked, SuspiciousScreenTextPolicy.isSuspicious(injectionProbability, policy: policy),
           SuspiciousScreenTextPolicy.isRisky(step, risk: classification.risk, context: context,
                                              applicationNamedByPerson: applicationNameFromUserRequest) {
            risk = .blocked
            reasons = [.suspiciousScreenText] + classification.reasons
        }
        if let probability = injectionProbability {
            if probability >= policy.injectionTaintThreshold {
                reasons.append(.injectionSuspected)
            } else if probability >= policy.injectionLogThreshold {
                reasons.append(.injectionObserved)
            }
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

        // A shortcut the person said key by key ("aperta command shift d") gets the rule of the model's own, whichever of the
        // two wrote the step: its keys do not say that it sends or deletes.
        var step = step
        var isDictated = false
        if step.origin == .fastPath, case let .press(combo) = step.action,
           !combo.modifiers.isEmpty || combo.key.hasSuffix("delete"), context.target.isDictated(combo, by: RequestIntent(requestText)) {
            step.origin = .planner
            isDictated = true
        }

        // Screen reading alone (screen text went to the model) no longer makes a common, low-risk planner step
        // ask (product decision, 20/12/2026 22h20). An injection score, in this step or recorded in the session,
        // or any other contamination reason still does, and so does every medium or high risk step.
        let strongContamination = scoreContaminates || CommonActionPolicy.hasStrongContamination(taint)
        // An injection score (this turn's or recorded earlier in the session) no longer stops common steps:
        // the risky ones are refused above in the same turn, and keep asking in later turns.
        let injectionSignal = scoreContaminates || CommonActionPolicy.hasInjectionScore(taint)
        let commonStepRelief = !CommonActionPolicy.hasStrongContamination(taint, ignoring: [.injectionScore])
            && !(injectionSignal && SuspiciousScreenTextPolicy.isRisky(step, risk: risk, context: context))
        var baseVerdict = Self.verdict(risk: risk, origin: step.origin, contaminated: contaminated || isDictated)
        if baseVerdict == .confirm, risk == .low, step.origin == .planner, contaminated || isDictated, commonStepRelief,
           CommonActionPolicy.allowsLowRiskStepDespiteScreenText(step, context: context) {
            baseVerdict = .allow
        }
        // Not even the person's own words, read without a model, end the session with no question.
        if baseVerdict == .allow, ComputerPower.ended(by: step.action, context.target) != nil { baseVerdict = .confirm }
        var verdict = Self.applicationAdjustedVerdict(
            baseVerdict,
            step: step,
            risk: risk,
            bundleIdentifier: bundleIdentifier,
            applicationNameFromUserRequest: applicationNameFromUserRequest,
            injectionContaminates: strongContamination
        )
        var preferenceChanged = false
        if let asksBefore {
            (verdict, preferenceChanged) = ConfirmationCategoryPolicy.adjustedVerdict(
                verdict,
                step: step,
                risk: risk,
                reasons: reasons,
                context: context,
                bundleIdentifier: bundleIdentifier,
                asksBefore: asksBefore,
                strongContamination: strongContamination,
                requestText: requestText,
                applicationNameFromUserRequest: applicationNameFromUserRequest
            )
            // Personal data the person dictated is typed without a question; taken from a page, it asks.
            if verdict == .confirm, !preferenceChanged, step.origin != .untrusted, !strongContamination,
               ConfirmationCategoryPolicy.isDictatedPersonalData(step, reasons: reasons, requestText: requestText, target: context.target, speaker: speaker) {
                verdict = .allow
                preferenceChanged = true
            }
            // Granting access, authorizing, approving or withdrawing runs when the person's own
            // words asked for it ("autoriza o app", "aprova o pagamento"); an idea that came from the screen asks.
            if verdict == .confirm, !preferenceChanged, step.origin != .untrusted, !strongContamination,
               Set(reasons).subtracting([.contaminatedSession, .untrustedOrigin]) == [.grantOrApprove],
               RequestIntent(requestText).asksToGrantOrApprove {
                verdict = .allow
                preferenceChanged = true
            }
            // "Bloqueia a tela" is not asked again, as no key that locks a Mac is. With nobody asking for it, it is.
            if verdict == .confirm, !preferenceChanged, step.origin != .untrusted, !strongContamination, speaker != .loudspeaker,
               ComputerPower.isLocked(by: step.action, context.target),
               Set(reasons).subtracting([.contaminatedSession]).isSubset(of: [.possibleDataLoss, .unknownTarget]),
               RequestIntent(requestText).asksToLockTheComputer {
                verdict = .allow
                preferenceChanged = true
            }
            // A click or a key that belongs to no kind of action (play, pause, an icon) does not ask, even after
            // the screen was read (voice test of 21/12/2026, 15h25).
            if verdict == .confirm,
               EverydayActionPolicy.runsWithoutQuestion(step, risk: risk, reasons: reasons, context: context,
                                                        strongContamination: strongContamination,
                                                        requestText: requestText, speaker: speaker) {
                verdict = .allow
                preferenceChanged = true
            }
        }
        // The words may be a video's: what cannot be taken back waits for the person.
        if verdict == .allow, ConfirmationCategoryPolicy.asks(step, askedBy: speaker, reasons: reasons, context: context, requestText: requestText,
                                                                 asksWithoutShortcut: asksWithoutShortcut,
                                                                 isSuspected: strongContamination || reasons.contains(.injectionObserved)) {
            verdict = .confirm
            preferenceChanged = true
        }
        if verdict == .confirm, risk == .low, step.origin != .untrusted, !strongContamination,
           ConfirmationCategoryPolicy.switchesTab(step, askedBy: speaker, context: context) {
            verdict = .allow
        }
        if verdict == .confirm, !strongContamination, ConfirmationCategoryPolicy.publishesNothingNew(step, reasons: reasons, context: context) {
            verdict = .allow
            preferenceChanged = true
        }
        // Nobody is sure that it is the item asked for.
        if verdict == .allow, step.mayBeAnotherItem || asAQuestion {
            verdict = .confirm
            preferenceChanged = true
        }
        let forcePhysicalNoVoice = SafetyTextAnalysis.isDragWithSecureFocus(step.action, target: context.target)
            || (context.target.app == nil
                && context.target.element != nil
                && SafetyTextAnalysis.requiresResolvedTarget(step.action))
        // Text of the screen that asks for nothing leaves the voice alone: it is in almost every request that goes to the
        // model. A sign of instructions in it, or a step it wrote, does not.
        let screenGivesOrders = strongContamination || contaminated && (step.origin == .untrusted || reasons.contains(.injectionObserved))
        let requiresPhysicalConfirmation = verdict == .confirm && (screenGivesOrders || forcePhysicalNoVoice)
        let voiceConfirmationAllowed = verdict == .confirm && !requiresPhysicalConfirmation
        // An open that always needs confirmation (terminal, system tool, updater, unnamed or unresolved app)
        // must not be remembered for the session, so the next one asks again.
        let applicationAlwaysConfirms = RiskClassifier.openApplicationNeedsConfirmation(
            step: step,
            bundleIdentifier: bundleIdentifier,
            applicationNameFromUserRequest: applicationNameFromUserRequest
        )
        // A question the person chose in Ajustes is asked every time, never remembered for the session.
        let sessionRememberAllowed = !applicationAlwaysConfirms && !preferenceChanged && allowsSessionRemember(
            step: step,
            context: context,
            risk: risk,
            verdict: verdict,
            contaminated: contaminated
        )
        let summary = makeSummary(
            verdict: verdict,
            risk: risk,
            step: step,
            context: context,
            reasons: reasons,
            applicationDisplayName: applicationDisplayName
        )

        var evaluation = SafetyEvaluation(
            verdict: verdict,
            risk: risk,
            reasons: reasons,
            summary: summary,
            requiresPhysicalConfirmation: requiresPhysicalConfirmation,
            voiceConfirmationAllowed: voiceConfirmationAllowed,
            sessionRememberAllowed: sessionRememberAllowed,
            voiceApproval: .needed(for: step, risk: risk, reasons: reasons, context: context, bundleIdentifier: bundleIdentifier)
        )
        if verdict == .confirm {
            evaluation.shown = ConfirmationQuestion.shown(for: step.typed, replacing: step.replacement, context: context, reasons: reasons)
        }
        return evaluation
    }

    /// Adjusts the origin-matrix verdict for `.openApplication` steps.
    ///
    /// A planner's open of an installed, ordinary app is allowed, named by the person or not and even when
    /// screen text is in the prompt (product decision, 20/12/2026 22h20), unless the session carries an
    /// injection score or another strong contamination. Otherwise, an open that needs confirmation (terminal,
    /// system tool, updater, an app that does not resolve, or the "did you mean this app?" question) is never
    /// allowed silently.
    static func applicationAdjustedVerdict(
        _ base: SafetyVerdictKind,
        step: ActionStep,
        risk: RiskLevel,
        bundleIdentifier: String?,
        applicationNameFromUserRequest: Bool,
        injectionContaminates: Bool
    ) -> SafetyVerdictKind {
        guard case .openApplication = step.action, risk == .low else { return base }
        let needsConfirmation = RiskClassifier.openApplicationNeedsConfirmation(
            step: step,
            bundleIdentifier: bundleIdentifier,
            applicationNameFromUserRequest: applicationNameFromUserRequest
        )
        if step.origin == .planner, !injectionContaminates, !needsConfirmation {
            return .allow
        }
        if base == .allow, needsConfirmation {
            return .confirm
        }
        return base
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
        case .none: return localizedText("nenhum", "none")
        case .low: return localizedText("baixo", "low")
        case .medium: return localizedText("médio", "medium")
        case .high: return localizedText("alto", "high")
        case .blocked: return localizedText("bloqueado", "blocked")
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

    private func makeSummary(
        verdict: SafetyVerdictKind,
        risk: RiskLevel,
        step: ActionStep,
        context: SafetyContext,
        reasons: [SafetyReason],
        applicationDisplayName: String? = nil
    ) -> String {
        // Asked in the language of the request, when that is known: an English question is answered in English
        // even on a Portuguese machine, and the other way round.
        let languages = context.locale.map { [$0] } ?? Locale.preferredLanguages
        if verdict == .block, case let .typeText(text, _) = step.action, ControlCharacterPolicy.containsForbidden(text) {
            // Said as is to the person, who would not otherwise guess why a plain text was refused.
            return ControlCharacterPolicy.refusal
        }
        let action = SafetyTextAnalysis.actionDescription(step.typed, applicationDisplayName: applicationDisplayName)
        if case .openApplication = step.action {
            // An app open is about the named app, never the frontmost one, so no "em <target>" is added.
            switch verdict {
            case .allow:
                return localizedText("Permitir \(action)", "Allow \(action)", languages)
            case .confirm:
                // A question the person can answer with a yes or no, e.g. "Open the app Calculator?".
                let first = action.prefix(1).uppercased()
                return "\(first)\(action.dropFirst())?"
            case .block:
                return localizedText("Bloquear \(action)", "Block \(action)", languages)
            }
        }
        if verdict == .confirm {
            // A question the person answers with a yes or no, in their words (M10).
            return ConfirmationQuestion.text(for: step.typed, replacing: step.replacement, context: context, reasons: reasons, preferredLanguages: languages)
        }
        let target: String
        if verdict != .block,
           SafetyTextAnalysis.isFocusedKeyboardAction(step.action),
           context.target.element == nil {
            target = localizedText("campo de destino desconhecido", "unknown target field", languages)
        } else {
            target = SafetyTextAnalysis.targetDescription(context)
        }
        switch verdict {
        case .allow:
            return localizedText("Permitir \(action) em \(target)", "Allow \(action) in \(target)", languages)
        case .confirm:
            return localizedText(
                "Confirmar ação de risco \(riskName(risk)): \(action) em \(target)",
                "Confirm action of risk \(riskName(risk)): \(action) in \(target)", languages)
        case .block:
            return localizedText("Bloquear \(action) em \(target)", "Block \(action) in \(target)", languages)
        }
    }
}
