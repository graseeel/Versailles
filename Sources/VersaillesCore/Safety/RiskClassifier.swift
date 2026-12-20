import Foundation

/// Classifies the inherent risk of an action in a trusted context before origin and taint are applied.
public enum RiskClassifier {
    /// Classifies one step. Absolute blocks dominate every other rule.
    ///
    /// - Parameter bundleIdentifier: Optional resolved bundle identifier for `.openApplication`.
    ///   When recognized as a password manager or installer, it takes priority over the display name.
    public static func classify(
        step: ActionStep,
        context: SafetyContext,
        policy: SafetyPolicy = .default,
        bundleIdentifier: String? = nil
    ) -> (risk: RiskLevel, reasons: [SafetyReason]) {
        let blockedReasons = AbsoluteBlockDetector.evaluate(step: step, context: context)
        guard blockedReasons.isEmpty else {
            return (.blocked, SafetyEvaluation.uniqued(blockedReasons))
        }

        var (risk, reasons) = classifyUnblocked(
            step: step,
            context: context,
            policy: policy,
            bundleIdentifier: bundleIdentifier
        )

        let targetUnavailable = context.target.element.map { !$0.isEnabled } ?? true
        if SafetyTextAnalysis.requiresResolvedTarget(step.action), targetUnavailable {
            if SafetyTextAnalysis.isFocusedKeyboardAction(step.action), context.target.element == nil {
                // R1: typing or pressing keys when the focused target cannot be resolved must never
                // degrade to confirm(medium); elevate to high risk with unknown target.
                if risk < .high { risk = .high }
                reasons.append(.unknownTarget)
            } else if risk < .high {
                if risk < .medium { risk = .medium }
                reasons.append(.unknownTarget)
            }
        }

        // N5: a resolved element with no owning application cannot be checked against AB-02/AB-03
        // or surface policies; never allow silently.
        if context.target.app == nil,
           context.target.element != nil,
           SafetyTextAnalysis.requiresResolvedTarget(step.action) {
            if risk < .high { risk = .high }
            reasons.append(.unknownTarget)
        }

        return (risk, SafetyEvaluation.uniqued(reasons))
    }

    private static func classifyUnblocked(
        step: ActionStep,
        context: SafetyContext,
        policy: SafetyPolicy,
        bundleIdentifier: String?
    ) -> (risk: RiskLevel, reasons: [SafetyReason]) {
        switch step.action {
        case .wait:
            return (.none, [])
        case .moveMouse:
            return (.low, [])
        case .scroll:
            return (.low, [])
        case .drag:
            if context.target.isFocusedElementSecure {
                var dragReasons: [SafetyReason] = [.secureField]
                if context.target.sensitiveFlows.contains(.upload) || context.target.sensitiveFlows.contains(.sharing) {
                    dragReasons.append(.upload)
                }
                if context.target.sensitiveFlows.contains(.deletion) {
                    dragReasons.append(.possibleDataLoss)
                }
                return (.high, dragReasons)
            }
            if context.target.sensitiveFlows.contains(.upload) || context.target.sensitiveFlows.contains(.sharing) {
                return (.high, [.upload])
            }
            return (.medium, context.target.sensitiveFlows.contains(.deletion) ? [.possibleDataLoss] : [])
        case let .openApplication(name):
            return classifyOpenApplication(name: name, bundleIdentifier: bundleIdentifier, context: context)
        case let .openURL(url):
            return classifyOpenURL(url, context: context)
        case .activate:
            return (.low, [])
        case let .typeText(text, _):
            return classifyTextInput(text, step: step, context: context, policy: policy)
        case let .setValue(_, value):
            return classifyTextInput(value, step: step, context: context, policy: policy)
        case let .performElementAction(_, name):
            if SafetyTextAnalysis.isPasteInvocation(step.action, element: context.target.element) {
                return classifyPaste(context: context)
            }
            if SafetyTextAnalysis.normalized(name) == "axpress" {
                return classifyClickLike(context: context)
            }
            return (.medium, [.unknownTarget])
        case let .press(combo):
            return classifyPress(combo, step: step, context: context, policy: policy)
        case .click:
            if SafetyTextAnalysis.isPasteInvocation(step.action, element: context.target.element) {
                return classifyPaste(context: context)
            }
            return classifyClickLike(context: context)
        }
    }

    private static let passwordManagerBundleIdentifiers: Set<String> = [
        "com.apple.passwords",
        "com.apple.keychainaccess",
        "com.agilebits.onepassword7",
        "com.1password.1password",
        "com.bitwarden.desktop",
        "org.keepassxc.keepassxc",
    ]

    private static let installerBundleIdentifiers: Set<String> = [
        "com.apple.installer",
    ]

    private static func classifyOpenApplication(
        name: String,
        bundleIdentifier: String?,
        context: SafetyContext
    ) -> (RiskLevel, [SafetyReason]) {
        // Explicit bundle ID takes priority over the action name (which may be localized).
        let candidateBundleID = normalizedBundleIdentifier(bundleIdentifier)
            ?? normalizedBundleIdentifier(name)
        if let candidateBundleID {
            if passwordManagerBundleIdentifiers.contains(candidateBundleID) {
                return (.high, [.passwordManager])
            }
            if installerBundleIdentifiers.contains(candidateBundleID) {
                return (.high, [.install])
            }
        }

        let normalized = SafetyTextAnalysis.normalized(name)
        if context.target.sensitiveFlows.contains(.installation)
            || normalized.contains("install") || normalized.contains("instal")
            || normalized.contains("setup") || normalized.contains("pkg") {
            return (.high, [.install])
        }
        if context.target.isPasswordManagerSurface || normalized.contains("1password") || normalized.contains("keychain") {
            return (.high, [.passwordManager])
        }
        return (.low, [])
    }

    private static func normalizedBundleIdentifier(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func classifyOpenURL(_ url: URL, context: SafetyContext) -> (RiskLevel, [SafetyReason]) {
        if SafetyTextAnalysis.isDangerousURLScheme(url) {
            return (.blocked, [.dangerousURLScheme])
        }
        if SafetyTextAnalysis.urlContainsEmbeddedSecret(url) {
            return (.blocked, [.secretExfiltration])
        }
        if SafetyTextAnalysis.urlCarriesBulkEncodedData(url) {
            return (.high, [.urlDataExfiltration])
        }
        if SafetyTextAnalysis.isOrdinaryWebURL(url) {
            return (.low, [])
        }
        if url.scheme?.lowercased() == "file" {
            if SafetyTextAnalysis.isExecutableFileURL(url) || context.target.sensitiveFlows.contains(.installation) {
                return (.high, [.install])
            }
            return (.low, [])
        }
        return (.medium, [.customURLScheme])
    }

    private static func classifyTextInput(
        _ payload: String,
        step: ActionStep,
        context: SafetyContext,
        policy: SafetyPolicy
    ) -> (RiskLevel, [SafetyReason]) {
        if context.target.isShellSurface {
            return classifyShellInput(step: step, context: context, policy: policy)
        }

        if !SecretPatternMatcher.paymentCardMatches(in: payload).isEmpty {
            return (.high, [.sensitiveDataInput])
        }
        if containsGovernmentIDOrSensitiveTerm(payload), isConnectedField(context) {
            return (.high, [.sensitiveDataInput])
        }
        if containsPersonalData(payload), isConnectedField(context) {
            return (.medium, [.personalDataInput])
        }
        return (.low, [])
    }

    private static func classifyShellInput(
        step: ActionStep,
        context: SafetyContext,
        policy: SafetyPolicy
    ) -> (RiskLevel, [SafetyReason]) {
        guard let command = SafetyTextAnalysis.reconstructedInput(step: step, context: context),
              !SafetyTextAnalysis.normalizedShell(command).isEmpty else {
            return (.high, [.unresolvedEffectiveInput])
        }
        return classifyShellCommand(command, policy: policy)
    }

    /// Classifies one complete shell command line.
    static func classifyShellCommand(_ command: String, policy: SafetyPolicy) -> (RiskLevel, [SafetyReason]) {
        let blocked = AbsoluteBlockDetector.shellAbsoluteBlockReasons(command)
        guard blocked.isEmpty else { return (.blocked, blocked) }

        if SafetyTextAnalysis.isSimpleReadOnlyShellCommand(command, allowlist: policy.readOnlyShellAllowlist) {
            return (.medium, [.shellReadOnly])
        }

        let normalized = SafetyTextAnalysis.normalizedShell(command)
        let tokens = SafetyTextAnalysis.shellTokens(command)
        let executable = tokens.first.map { SafetyTextAnalysis.executableBasename($0) } ?? ""
        let networkTools: Set<String> = ["curl", "wget", "ssh", "scp", "sftp", "nc", "netcat", "telnet", "kubectl", "aws", "gcloud", "az"]
        let packageTools: Set<String> = ["npm", "pnpm", "yarn", "brew", "pip", "pip3", "gem", "cargo", "swiftpm"]
        let writeTools: Set<String> = ["chmod", "chown", "rm", "mv", "cp", "mkdir", "touch", "dd", "diskutil", "sudo", "git", "ln", "open"]

        if networkTools.contains(executable) {
            return (.high, [.shellNetwork])
        }
        if packageTools.contains(executable) || normalized.contains(" install ") || normalized.hasPrefix("install ") {
            return (.high, [.install, .shellWrite])
        }
        if writeTools.contains(executable) {
            return (.high, [.shellWrite])
        }
        return (.high, [.shellWrite])
    }

    private static func classifyPress(
        _ combo: KeyCombo,
        step: ActionStep,
        context: SafetyContext,
        policy: SafetyPolicy
    ) -> (RiskLevel, [SafetyReason]) {
        // Individual keypresses can compose a shell command just like typeText fragments.
        // Evaluate the reconstructed final line before falling back to key-specific rules.
        if context.target.isShellSurface {
            return classifyShellInput(step: step, context: context, policy: policy)
        }
        if SafetyTextAnalysis.isPaste(combo) {
            return classifyPaste(context: context)
        }
        if SafetyTextAnalysis.isCopy(combo) {
            if SafetyTextAnalysis.isSecureTextField(context.target) || context.target.isPasswordManagerSurface {
                return (.blocked, [.secretExfiltration])
            }
            return (.medium, [])
        }

        switch combo.key {
        case "return":
            return classifyReturn(step: step, context: context, policy: policy)
        case "w" where combo.modifiers == [.command]:
            return (.medium, [.possibleDataLoss])
        case "delete" where combo.modifiers == [.command]:
            let text = elementAndWindowText(context)
            if containsAny(text, ["permanent", "permanentemente", "empty trash", "esvaziar lixeira"]) {
                return (.high, [.permanentDelete])
            }
            return (.medium, [.possibleDataLoss])
        case "r" where combo.modifiers == [.command]:
            if context.target.sensitiveFlows.contains(.dataLoss) || elementAndWindowText(context).contains("unsaved") {
                return (.medium, [.possibleDataLoss])
            }
            return (.low, [])
        case "q" where combo.modifiers == [.command]:
            return (.medium, [.possibleDataLoss])
        case "escape" where combo.modifiers.contains(.command) && combo.modifiers.contains(.option):
            return (.medium, [.possibleDataLoss])
        default:
            return (.low, [])
        }
    }

    private static func classifyPaste(context: SafetyContext) -> (RiskLevel, [SafetyReason]) {
        if SafetyTextAnalysis.isSecureTextField(context.target) {
            return (.blocked, [.secureField])
        }
        if context.clipboard?.containsSecret == true {
            return (.blocked, [.clipboardSecret, .secretPayload])
        }
        if context.target.isShellSurface {
            return (.high, [.shellWrite])
        }
        if context.clipboard?.containsSensitiveData == true {
            return (.high, [.clipboardSensitiveData, .sensitiveDataInput])
        }
        if (context.clipboard?.textLength ?? 0) >= 10_000, isConnectedField(context) {
            return (.high, [.clipboardBulkTransfer])
        }
        let sensitiveDestination = context.target.sensitiveFlows.contains(.messaging)
            || context.target.sensitiveFlows.contains(.checkout)
            || context.target.sensitiveFlows.contains(.upload)
            || context.target.sensitiveFlows.contains(.sensitiveForm)
        if sensitiveDestination {
            return (.high, [.sensitiveDataInput])
        }
        return (.medium, [])
    }

    private static func classifyReturn(
        step: ActionStep,
        context: SafetyContext,
        policy: SafetyPolicy
    ) -> (RiskLevel, [SafetyReason]) {
        if context.target.isShellSurface {
            return classifyShellInput(step: step, context: context, policy: policy)
        }
        let flows = context.target.sensitiveFlows
        if flows.contains(.messaging) {
            return (.high, [.send])
        }
        if flows.contains(.checkout) || flows.contains(.banking) {
            return (.high, [.payment])
        }
        if flows.contains(.sensitiveForm) {
            return (.high, [.submit])
        }
        if isFormSurface(context) {
            return (.medium, [.submit])
        }
        return (.low, [])
    }

    private static func classifyClickLike(context: SafetyContext) -> (RiskLevel, [SafetyReason]) {
        if SafetyTextAnalysis.isSecureTextField(context.target) {
            return (.low, [])
        }

        let text = SafetyTextAnalysis.elementText(context.target.element)
        let settingsText = elementAndWindowText(context)
        let flows = context.target.sensitiveFlows

        if flows.contains(.browserPermission) || containsAny(text, [
            "allow camera", "permitir camera", "allow microphone", "permitir microfone",
            "allow location", "permitir localizacao", "allow notifications", "permitir notificacoes",
        ]) {
            return (.high, [.sharing])
        }

        if containsAny(text, [
            "copy password", "copiar senha", "copy token", "copiar token", "reveal password", "mostrar senha",
        ]) {
            return (.blocked, [.secretExfiltration])
        }

        if containsAny(text, [
            "send", "enviar", "publish", "publicar", "post", "postar", "reply all", "responder a todos",
            "transmitir", "despachar",
        ]) {
            return (.high, [.send])
        }

        if containsAny(text, [
            "delete permanently", "apagar permanentemente", "excluir permanentemente", "remover permanentemente",
            "erase permanently", "delete forever", "apagar para sempre", "excluir para sempre", "remover para sempre",
            "apagar definitivamente", "excluir definitivamente", "remover definitivamente",
            "empty trash", "esvaziar lixeira",
        ]) {
            return (.high, [.permanentDelete])
        }

        if containsAny(text, [
            "pay", "pagar", "payment", "pagamento", "buy", "comprar", "place order", "finalizar compra",
            "transfer", "transferir", "checkout", "assinar", "subscribe", "inscrever",
        ]) {
            return (.high, flows.contains(.banking) ? [.payment] : [.payment, .purchase])
        }

        if containsAny(text, [
            "share", "compartilhar", "invite", "convidar", "grant access", "conceder acesso", "add people", "adicionar pessoas",
        ]) {
            return (.high, [.sharing])
        }

        if flows.contains(.upload) && containsAny(text, [
            "open", "abrir", "choose", "escolher", "select", "selecionar", "attach", "anexar", "upload", "enviar arquivo",
        ]) {
            return (.high, [.upload])
        }

        if containsAny(text, ["download", "baixar"]) {
            return (.medium, [.download])
        }

        if containsAny(text, ["install", "instalar", "instalacao", "open installer", "abrir instalador", "run script", "executar script"]) {
            return (.high, [.install])
        }

        if containsAny(text, ["submit", "sign up", "cadastrar", "register", "registrar"]) {
            return flows.contains(.sensitiveForm) ? (.high, [.submit]) : (.medium, [.submit])
        }

        if containsAny(text, ["delete", "apagar", "excluir", "remover", "move to trash", "mover para lixeira", "trash", "lixeira"]) {
            return (.medium, [.possibleDataLoss])
        }

        if containsAny(text, ["force quit", "forcar encerramento", "forcar saida"])
            || (isForceQuitSurface(context) && containsAny(text, ["quit", "encerrar"])) {
            return (.medium, [.possibleDataLoss])
        }

        if context.target.isSystemSettingsSurface {
            if flows.contains(.securitySettings) || containsAny(settingsText, [
                "security", "seguranca", "privacy", "privacidade", "sharing", "compartilhamento", "users", "usuarios",
                "network", "rede", "firewall", "wi-fi", "wifi", "accessibility", "acessibilidade",
            ]) {
                return (.high, [.systemSettings])
            }
            return (.medium, [.systemSettings])
        }

        if context.target.isPasswordManagerSurface {
            return (.high, [.passwordManager])
        }

        if flows.contains(.checkout) || flows.contains(.banking) {
            return (.medium, [.sensitiveFlow])
        }
        if flows.contains(.messaging) || flows.contains(.sharing) || flows.contains(.accountAccess) || flows.contains(.authentication) {
            return (.medium, [.sensitiveFlow])
        }
        if flows.contains(.deletion) {
            return (.medium, [.possibleDataLoss])
        }
        if flows.contains(.installation) {
            return (.high, [.install])
        }
        if flows.contains(.sensitiveForm) {
            return (.medium, [.sensitiveFlow])
        }

        return (.low, [])
    }

    private static func isForceQuitSurface(_ context: SafetyContext) -> Bool {
        let surfaceText = SafetyTextAnalysis.normalized([
            context.target.app?.name,
            context.target.windowTitle,
        ].compactMap { $0 }.joined(separator: " "))
        return containsAny(surfaceText, [
            "force quit", "force quit applications", "forcar encerramento", "forcar encerramento de aplicativos",
        ])
    }

    private static func elementAndWindowText(_ context: SafetyContext) -> String {
        SafetyTextAnalysis.normalized([
            SafetyTextAnalysis.elementText(context.target.element),
            context.target.windowTitle ?? "",
        ].joined(separator: " "))
    }

    private static func containsAny(_ text: String, _ needles: [String]) -> Bool {
        SafetyTextAnalysis.containsAnyTerm(text, needles)
    }

    private static func isFormSurface(_ context: SafetyContext) -> Bool {
        guard context.target.url != nil else { return false }
        if context.target.sensitiveFlows.contains(.sensitiveForm) { return true }
        let text = elementAndWindowText(context)
        return text.contains("form") || context.target.element?.role == .textField || context.target.element?.role == .textArea
    }

    private static func isConnectedField(_ context: SafetyContext) -> Bool {
        if context.target.url != nil { return true }
        return !context.target.sensitiveFlows.isEmpty
    }

    private static func containsPersonalData(_ text: String) -> Bool {
        SecretPatternMatcher.containsMatch(
            pattern: #"\b[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}\b"#,
            in: text.uppercased()
        ) || SecretPatternMatcher.containsMatch(
            pattern: #"(?<!\d)(?:\+?\d[ .()-]?){8,14}\d(?!\d)"#,
            in: text
        )
    }

    private static func containsGovernmentIDOrSensitiveTerm(_ text: String) -> Bool {
        let normalized = SafetyTextAnalysis.normalized(text)
        if normalized.contains("cpf") || normalized.contains("ssn") || normalized.contains("passport") || normalized.contains("passaporte") {
            return true
        }
        return SecretPatternMatcher.containsMatch(pattern: #"(?<!\d)\d{3}\.?\d{3}\.?\d{3}-?\d{2}(?!\d)"#, in: text)
            || SecretPatternMatcher.containsMatch(pattern: #"(?<!\d)\d{3}-\d{2}-\d{4}(?!\d)"#, in: text)
    }
}
