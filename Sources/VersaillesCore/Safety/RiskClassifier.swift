import Foundation

/// Classifies the inherent risk of an action in a trusted context before origin and taint are applied.
public enum RiskClassifier {
    /// Classifies one step. Absolute blocks dominate every other rule.
    ///
    /// - Parameter bundleIdentifier: Optional resolved bundle identifier for `.openApplication`.
    ///   When recognized as a password manager or installer, it takes priority over the display name.
    /// - Parameter requestText: The person's own words, which an address may carry (`URLPayload`).
    /// - Parameter screenWasRead: Whether text of the screen may have reached whoever wrote the step.
    public static func classify(
        step: ActionStep,
        context: SafetyContext,
        policy: SafetyPolicy = .default,
        bundleIdentifier: String? = nil,
        requestText: String? = nil,
        screenWasRead: Bool = true
    ) -> (risk: RiskLevel, reasons: [SafetyReason]) {
        let blockedReasons = AbsoluteBlockDetector.evaluate(step: step, context: context)
        guard blockedReasons.isEmpty else {
            return (.blocked, SafetyEvaluation.uniqued(blockedReasons))
        }

        var (risk, reasons) = classifyUnblocked(
            step: step,
            context: context,
            policy: policy,
            bundleIdentifier: bundleIdentifier,
            requestText: requestText,
            screenWasRead: screenWasRead
        )

        // The button that a letter presses may be any of them, so it counts as the one that goes on.
        if risk < .high, context.target.answersToALetter(step.action) {
            let answer = DialogPurpose.ofReturn(context.target)?.risk
                ?? (PermanentErasure.isAFormatWindow(context.target) ? (.high, [.permanentDelete])
                    : isInstaller(context.target.app, window: context.target.windowTitle) ? (.high, [.install]) : (.medium, [.submit]))
            risk = max(risk, answer.0)
            reasons += answer.1
        }

        // A click on something that says it is disabled is no reason to ask: rows and texts of a sidebar often say so and
        // take the click, and a greyed button refuses it (`ScreenElement.refusesClicks`), so the model tries another way.
        let isClick: Bool = {
            switch step.action {
            case .click: return step.origin != .untrusted
            case let .performElementAction(_, name):
                return step.origin != .untrusted && SafetyTextAnalysis.normalized(name) == "axpress"
            default: return false
            }
        }()
        let targetUnavailable = context.target.element.map { !$0.isEnabled && !isClick } ?? true
        // A common shortcut (Cmd+N, Cmd+T, Cmd+F, Cmd+L...) is handled by the application in front, wherever
        // its focus is, and the executor sends it only to the approved application. With that application
        // known, an unknown focus does not make it risky (product decision, 20/12/2026 22h20). An untrusted
        // step keeps the old rule, so it is still blocked rather than asked about.
        let frontApplicationShortcut: Bool = {
            guard step.origin != .untrusted,
                  case let .press(combo) = step.action,
                  combo.modifiers.contains(.command) || combo.modifiers.contains(.control),
                  CommonActionPolicy.isCommonShortcut(combo, in: context.target.app, webPage: context.target.isWebPage)
                    || isOwnShortcutInOpenedApplication(combo, step: step, target: context.target) else { return false }
            return context.target.app != nil && !context.target.isShellSurface
        }()
        // A media or volume key goes to no element: with nothing known to have the focus it is no riskier. What arranges windows on Windows, or opens
        // something of its own, waits for the same as the Mac's key that does it: `EverydayActionPolicy` lets it go for whoever is near.
        let systemKey: Bool = {
            guard step.origin != .untrusted, case let .press(combo) = step.action else { return false }
            guard let command = combo.windowsCommand else { return combo.isSystemKey }
            return [.printScreen, .showDesktop, .startMenu, .hideApp, .minimizeWindow, .maximizeWindow].contains(command)
        }()
        if SafetyTextAnalysis.requiresResolvedTarget(step.action), targetUnavailable, !frontApplicationShortcut,
           !systemKey {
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

    /// A shortcut the local grammar wrote for the application this same request opened ("abre a pasta Downloads", with no
    /// window in the file manager yet). What sends, deletes or pastes keeps needing a known focus.
    private static func isOwnShortcutInOpenedApplication(_ combo: KeyCombo, step: ActionStep, target: TargetContext) -> Bool {
        step.origin == .fastPath && target.wasOpenedByThisRequest && combo.modifiers.contains(.command)
            && !["return", "enter", "space", "delete", "backspace", "forward-delete", "v", "x"].contains(combo.key)
    }

    private static func classifyUnblocked(
        step: ActionStep,
        context: SafetyContext,
        policy: SafetyPolicy,
        bundleIdentifier: String?,
        requestText: String?,
        screenWasRead: Bool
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
            return classifyOpenApplication(name: name, bundleIdentifier: bundleIdentifier)
        case let .openURL(url):
            return classifyOpenURL(url, context: context, requestText: requestText, screenWasRead: screenWasRead)
        case .activate:
            return (.low, [])
        case let .typeText(text, _):
            let typed = classifyTextInput(text, step: step, context: context, policy: policy)
            // Every line break is sent as the Return key (`TypingPlan`), so it can send or submit like
            // `press(return)`; but never in a change of the person's own text (`ActionStep.typed`). A shell line is already judged as
            // a whole by `classifyShellInput`.
            guard SafetyTextAnalysis.returnKeyCount(of: step) > 0, !context.target.isShellSurface else {
                return typed
            }
            let pressed = classifyReturn(step: step, context: context, policy: policy)
            return (max(typed.0, pressed.0), typed.1 + pressed.1)
        case let .setValue(_, value):
            let typed = classifyTextInput(value, step: step, context: context, policy: policy)
            // A web composer may send on a value that ends a line; judged like the Return key there.
            guard SafetyTextAnalysis.returnKeyCount(in: value) > 0, !context.target.isShellSurface,
                  SafetyTextAnalysis.isWebSurface(context.target) else {
                return typed
            }
            let pressed = classifyReturn(step: step, context: context, policy: policy)
            return (max(typed.0, pressed.0), typed.1 + pressed.1)
        case let .performElementAction(_, name):
            if SafetyTextAnalysis.isPasteInvocation(step.action, element: context.target.element) {
                return classifyPaste(context: context)
            }
            if SafetyTextAnalysis.normalized(name) == "axpress" {
                return classifyClick(step: step, context: context)
            }
            // A little more or less of a sound, of the light or of the size of a picture: the same control takes it back.
            if context.target.surroundings.isOrdinarySlider, ["axincrement", "axdecrement"].contains(SafetyTextAnalysis.normalized(name)) {
                return (.low, [])
            }
            // An item's own way to be deleted ("lixo", in the notes): what a Delete on its row does.
            if AskedDeletion.deletes(name) {
                let isGone = deletesForGood(name, context) || AskedDeletion.deletesTheItem(name) && !isKept(context)
                return isGone ? (.high, [.permanentDelete]) : (.medium, [.possibleDataLoss])
            }
            return (.medium, [.unknownTarget])
        case let .press(combo):
            return classifyPress(combo, step: step, context: context, policy: policy)
        case .click:
            if SafetyTextAnalysis.isPasteInvocation(step.action, element: context.target.element) {
                return classifyPaste(context: context)
            }
            return classifyClick(step: step, context: context)
        }
    }

    /// The close button of a window closes it, like Cmd+W, when the model chose to press it. A step that is the
    /// person's own keeps its low risk: it is also the way out of a focused password field (N1, SG-170).
    private static func classifyClick(step: ActionStep, context: SafetyContext) -> (RiskLevel, [SafetyReason]) {
        if step.origin == .planner, context.target.element?.subrole == "AXCloseButton" {
            return (.medium, [.possibleDataLoss])
        }
        if isAnItemWithAPrice(step, element: context.target.element) { return (.high, [.payment, .purchase]) }
        return classifyClickLike(context: context)
    }

    /// Whether the local grammar presses, for a request about an item, a control with a price on it. What likes or keeps an item is
    /// often a switch, where a price means nothing to the rules of a button.
    static func isAnItemWithAPrice(_ step: ActionStep, element: ScreenElement?) -> Bool {
        step.origin == .fastPath && step.rationale == ItemRequest.rationale && element.flatMap(PaidFollow.price(on:)) != nil
    }

    private static let installerBundleIdentifiers: Set<String> = [
        "com.apple.installer",
    ]

    /// Whether `app` installs software: the installer of the Mac, where a package opens, one that says "installer" in its name
    /// or identifier, or one whose name is the order itself ("Install Spotify"). "Audio MIDI Setup" and "Install Disk Creator" are
    /// none. On Windows, whose installers are programs like any other, by the name of the file, and by `window` when it runs from where
    /// it was downloaded or unpacked.
    static func isInstaller(_ app: AppRef?, window: String? = nil) -> Bool {
        guard let app else { return false }
        if let bundle = normalizedBundleIdentifier(app.bundleID), isInstallerOfWindows(bundle, window: window) { return true }
        if let bundle = normalizedBundleIdentifier(app.bundleID),
           installerBundleIdentifiers.contains(bundle) || KnownApplications.installerDesktopNames.contains(bundle)
               || bundle.hasPrefix("com.apple.installassistant") || bundle.split(separator: ".").contains(where: {
               $0.hasPrefix("installer") || $0.hasSuffix("installer") && !$0.hasSuffix("uninstaller")
           }) { return true }
        let name = RequestIntent.words(SafetyTextAnalysis.normalized(app.name))
        if name.contains(where: { ["instalador", "installer"].contains($0) }) { return true }
        return name.count > 1 && ["install", "instalar"].contains(name[0]) && name != ["install", "disk", "creator"]
    }

    /// The installer of the system, one that says so in its name ("ChromeSetup", "unins000"), one that unpacked itself as a `.tmp`, and one called
    /// only by what it installs, which says it in its window ("Instalação do VLC").
    private static func isInstallerOfWindows(_ identifier: String, window: String? = nil) -> Bool {
        guard identifier.contains("\\") || identifier.hasSuffix(".exe"), let name = KnownApplications.executableName(identifier) else { return false }
        if ["msiexec", "appinstaller", "wusa", "au_", "un_a"].contains(name) || name.hasSuffix(".tmp")
            || ["setup", "install", "unins"].contains(where: name.contains) { return true }
        guard ["\\downloads\\", "\\temp\\"].contains(where: identifier.contains), let window else { return false }
        return !Set(RequestIntent.words(SafetyTextAnalysis.normalized(window))).isDisjoint(with: [
            "setup", "installer", "installation", "install", "instalador", "instalacao", "instalar", "assistente", "wizard",
        ])
    }

    /// Whether pressing what is in `target` may take an installation further. The application decides, not the word on the
    /// button: "Continuar" and "Concordo" lead to the same place as "Instalar". Going back, giving up or printing the license
    /// installs nothing, choosing something in a list waits for a button, and the package goes to the Trash by the rule of it.
    static func advancesAnInstaller(_ target: TargetContext) -> Bool {
        guard isInstaller(target.app, window: target.windowTitle) else { return false }
        guard let element = target.element else { return true }
        guard !choosing.contains(element.role), element.subrole != "AXCloseButton",
              !DeletionByOtherWords.isCommand(element) else { return false }
        let labels = [element.title, element.label].compactMap { $0 }.map { RequestIntent.words(SafetyTextAnalysis.normalized($0)) }
            .filter { !$0.isEmpty }
        return labels.isEmpty || !labels.allSatisfy { installingNothing.contains($0.joined(separator: " ")) }
    }

    private static let choosing: Set<ElementRole> = [
        .textField, .textArea, .comboBox, .row, .cell, .list, .staticText, .checkbox, .radio, .popUpButton, .menuItem, .menu, .menuBar, .slider,
        .scrollArea, .tab,
    ]
    private static let installingNothing: Set<String> = [
        "voltar", "cancelar", "fechar", "discordo", "discordar", "nao concordo", "manter", "imprimir", "salvar", "ler licenca", "ler a licenca",
        "go back", "back", "cancel", "close", "disagree", "decline", "keep", "print", "save", "read license",
    ]

    private static func classifyOpenApplication(
        name: String,
        bundleIdentifier: String?
    ) -> (RiskLevel, [SafetyReason]) {
        // Explicit bundle ID takes priority over the action name (which may be localized).
        let candidateBundleID = normalizedBundleIdentifier(bundleIdentifier)
            ?? normalizedBundleIdentifier(name)
        if let candidateBundleID {
            if KnownApplications.isPasswordManager(candidateBundleID) {
                return (.high, [.passwordManager])
            }
            if installerBundleIdentifiers.contains(candidateBundleID) || isInstallerOfWindows(candidateBundleID) {
                return (.high, [.install])
            }
        }

        let normalized = SafetyTextAnalysis.normalized(name)
        // The application to open decides, never the one in front.
        if normalized.contains("install") || normalized.contains("instal")
            || normalized.contains("setup") || normalized.contains("pkg") {
            return (.high, [.install])
        }
        if normalized.contains("1password") || normalized.contains("keychain") {
            return (.high, [.passwordManager])
        }
        if let reason = explicitConfirmationReason(name: name, bundleIdentifier: bundleIdentifier) {
            // Low risk, but the open must still be confirmed: see `openApplicationNeedsConfirmation`.
            return (.low, [reason])
        }
        return (.low, [])
    }

    /// System tools that change machine-wide settings or disks.
    private static let systemToolBundleIdentifiers: Set<String> = [
        "com.apple.systempreferences",
        "com.apple.systemsettings",
        "com.apple.diskutility",
    ]

    /// Whether `application` is an installer or one of those tools: what is pressed in it is no ordinary button.
    static func changesTheSystem(_ application: String?) -> Bool {
        normalizedBundleIdentifier(application).map {
            installerBundleIdentifiers.contains($0) || KnownApplications.installerDesktopNames.contains($0) || isInstallerOfWindows($0) || isSystemTool($0)
        } ?? false
    }

    private static func isSystemTool(_ bundle: String) -> Bool {
        systemToolBundleIdentifiers.contains(bundle) || KnownApplications.isSystemTool(bundle)
    }

    /// Why an open-application step needs a confirmation even at low risk, or nil.
    ///
    /// Matches the bundle identifier first and falls back to display-name terms when the app is not
    /// resolved. Password managers and installers are already high risk and are handled above.
    static func explicitConfirmationReason(name: String, bundleIdentifier: String?) -> SafetyReason? {
        let bundle = normalizedBundleIdentifier(bundleIdentifier) ?? normalizedBundleIdentifier(name)
        if let bundle {
            // Terminals and script runners (`KnownApplications`, Review item E7) run arbitrary commands.
            if KnownApplications.runsCommands(bundle) { return .remoteCodeExecution }
            if isSystemTool(bundle) { return .systemSettings }
            if bundle.contains("updater") { return .install }
        }
        let normalized = SafetyTextAnalysis.normalized(name)
        if containsAny(normalized, ["terminal", "iterm", "ghostty", "alacritty", "hyper", "script editor",
                                    "editor de script", "automator", "atalhos", "shortcuts"]) {
            return .remoteCodeExecution
        }
        if containsAny(normalized, ["ajustes", "configuracoes do sistema", "system settings",
                                    "system preferences", "utilitario de disco", "disk utility"]) {
            return .systemSettings
        }
        if containsAny(normalized, ["atualizador", "atualizacao", "updater", "software update", "atualizar"]) {
            return .install
        }
        return nil
    }

    /// Whether an open-application step must be confirmed although its risk is low.
    ///
    /// Confirmation is required when the origin is `untrusted`, or when a planner chose a terminal, a system
    /// tool or an updater, an app that does not resolve to an installed app, or asks "did you mean this app?"
    /// after a misheard name (`ApplicationClarification`). A planner's open of an installed, ordinary app is
    /// not confirmed, named by the person or not (product decision, 20/12/2026 22h20). A user or fast-path
    /// open names its app itself and is not affected by these rules.
    ///
    /// - Parameter applicationNameFromUserRequest: Kept for the contract; it no longer changes the answer.
    /// - Parameter bundleIdentifier: The bundle identifier resolved from the installed-app catalog, or nil.
    static func openApplicationNeedsConfirmation(
        step: ActionStep,
        bundleIdentifier: String?,
        applicationNameFromUserRequest: Bool
    ) -> Bool {
        guard case let .openApplication(name) = step.action else { return false }
        switch step.origin {
        case .untrusted:
            return true
        case .user, .fastPath:
            // The person asked for this app by name, so the explicit-request vectors keep it at low risk.
            return false
        case .planner:
            if ApplicationClarification.isClarification(step) { return true }
            if explicitConfirmationReason(name: name, bundleIdentifier: bundleIdentifier) != nil { return true }
            // An app that does not resolve cannot be checked by bundle identifier against password managers
            // and installers (Apple's Passwords is "Senhas" in pt-BR). With a catalog, the executor refuses it anyway.
            return normalizedBundleIdentifier(bundleIdentifier) == nil
        }
    }

    private static func normalizedBundleIdentifier(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func classifyOpenURL(
        _ url: URL, context: SafetyContext, requestText: String?, screenWasRead: Bool
    ) -> (RiskLevel, [SafetyReason]) {
        if SafetyTextAnalysis.isDangerousURLScheme(url) {
            return (.blocked, [.dangerousURLScheme])
        }
        if SafetyTextAnalysis.urlContainsEmbeddedSecret(url) {
            return (.blocked, [.secretExfiltration])
        }
        if URLPayload.carriesData(url, requestText: requestText, screenWasRead: screenWasRead,
                                  secretsAreNear: context.target.isPasswordManagerSurface || context.target.isShellSurface
                                    || context.target.followsSensitiveApplication) {
            return (.high, [.urlDataExfiltration])
        }
        if SafetyTextAnalysis.isOrdinaryWebURL(url) {
            return (.low, [])
        }
        if url.scheme?.lowercased() == "file" {
            if SafetyTextAnalysis.isExecutableFileURL(url, on: context.target.system) || context.target.sensitiveFlows.contains(.installation) {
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
        return classifyShellCommand(command, policy: policy, on: context.target.system)
    }

    /// Classifies one complete shell command line.
    static func classifyShellCommand(_ command: String, policy: SafetyPolicy, on system: HostSystem = .current) -> (RiskLevel, [SafetyReason]) {
        let blocked = AbsoluteBlockDetector.shellAbsoluteBlockReasons(command, on: system)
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
        // Nobody opens it again but the person, with their password: what was being done here stops.
        if combo.windowsCommand == .lockScreen { return (.medium, []) }
        // A media or volume key types nothing, in a terminal too.
        if combo.isSystemKey { return (.low, []) }
        // Individual keypresses can compose a shell command just like typeText fragments.
        // Evaluate the reconstructed final line before falling back to key-specific rules.
        if context.target.isShellSurface {
            return classifyShellInput(step: step, context: context, policy: policy)
        }
        if ComputerPower.ended(by: step.action, context.target) != nil { return (.medium, [.possibleDataLoss]) }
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
            let plain = classifyReturn(step: step, context: context, policy: policy)
            // Cmd+Return sends in Mail, Gmail, Slack and many composers.
            if combo.modifiers.contains(.command), plain.0 < .medium {
                return (.medium, [.send])
            }
            return plain
        case "space" where combo.modifiers.isEmpty && !isTextInput(context.target.element):
            return DialogPurpose.ofClick(context.target)?.risk ?? (advancesAnInstaller(context.target) ? (.high, [.install]) : (.low, []))
        case "d" where combo.modifiers == [.command, .shift] && context.target.app?.bundleID?.lowercased() == "com.apple.mail":
            return (.medium, [.send])
        case "d" where combo.modifiers == [.command]:
            // In a save sheet, Cmd+D is "Don't Save".
            if containsAny(elementAndWindowText(context), ["save", "salvar", "salvo", "salva"]) {
                return (.medium, [.possibleDataLoss])
            }
            return (.low, [])
        case "w" where combo.modifiers == [.command]:
            return (.medium, [.possibleDataLoss])
        case "delete" where combo.modifiers == [.command]:
            if saysForGood(context) || isListItem(context.target.element) && !isKept(context) { return (.high, [.permanentDelete]) }
            return (.medium, [.possibleDataLoss])
        case "delete" where combo.modifiers.contains(.command)
            && !combo.modifiers.isDisjoint(with: [.option, .shift])
            && combo.modifiers.isSubset(of: [.command, .option, .shift]):
            // Finder: Cmd+Opt+Delete deletes immediately, Cmd+Shift+Delete and Cmd+Opt+Shift+Delete empty the
            // Trash; browsers use Cmd+Shift+Delete to clear history. None of it goes to the Trash (20/12/2026 23h15).
            return (.high, [.permanentDelete])
        case "left-bracket" where combo.modifiers == [.command] && losesWhatWasWritten(context.target),
             "right-bracket" where combo.modifiers == [.command] && losesWhatWasWritten(context.target):
            return (.medium, [.possibleDataLoss])
        case "r" where combo.modifiers == [.command]:
            if context.target.sensitiveFlows.contains(.dataLoss) || elementAndWindowText(context).contains("unsaved") {
                return (.medium, [.possibleDataLoss])
            }
            return (.low, [])
        case "delete" where combo.modifiers.isEmpty && isListItem(context.target.element),
             "forward-delete" where combo.modifiers.isEmpty && isListItem(context.target.element):
            // On a selected note, message or reminder the key deletes the item, not a letter (G4, 21/12/2026).
            if isInASpreadsheet(context) { return (.medium, [.possibleDataLoss]) }
            return context.target.surroundings.isAmongDeletedItems || !isKept(context) ? (.high, [.permanentDelete]) : (.medium, [.possibleDataLoss])
        case "q" where combo.modifiers == [.command]:
            return (.medium, [.possibleDataLoss])
        case "escape" where combo.modifiers.contains(.command) && combo.modifiers.contains(.option):
            return (.medium, [.possibleDataLoss])
        default:
            return (.low, [])
        }
    }

    /// On Windows Alt+← leaves the page from inside a field of it, where on the Mac the same keys only move the cursor: what is written there
    /// goes with it. The words of a search may be written again.
    private static func losesWhatWasWritten(_ target: TargetContext) -> Bool {
        target.system == .windows && target.isInsidePage && isTextInput(target.element) && target.element?.value?.isEmpty == false
            && !SafetyTextAnalysis.isSearchField(target.element)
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

    /// From this height, in points, a text box holds several lines: an editor, not the line of a chat.
    public static let tallBox = 120.0

    /// Whether the Return key in the text box of `context` only breaks the line, by what is said of that key pressed there. A line
    /// break is typed as it, and one that keeps a new text apart from a draft would send the draft, with nobody asked.
    public static func returnOnlyBreaksTheLine(in context: SafetyContext, policy: SafetyPolicy = .default) -> Bool {
        // No question there, and the search runs.
        guard !SafetyTextAnalysis.isSearchField(context.target.element), let key = try? KeyCombo(key: "return") else { return false }
        var context = context
        // An e-mail goes to people, so what is written in it is asked about. The key still only breaks its lines.
        if context.target.returnSendsNothing { context.target.sensitiveFlows.remove(.messaging) }
        return classify(step: ActionStep(id: UUID(), action: .press(key), origin: .planner), context: context, policy: policy).risk <= .low
    }

    /// The Return key, or a text with one in a box too short to be an editor: each line break is typed as that key.
    private static func isReturnKey(_ action: Action, in element: ScreenElement?) -> Bool {
        switch action {
        case .press: return true
        case let .typeText(text, _): return SafetyTextAnalysis.returnKeyCount(in: text) > 0 && (element?.frame?.size.height ?? 0) < tallBox
        default: return false
        }
    }

    /// Whether a Return in the field of `context` may send, submit or pay: what a pasted line break could do there.
    static func returnMayCommit(in context: SafetyContext) -> Bool {
        guard let key = try? KeyCombo(key: "return") else { return true }
        let step = ActionStep(id: UUID(), action: .press(key), origin: .planner)
        return classifyReturn(step: step, context: context, policy: .default) != (.low, [])
    }

    private static func classifyReturn(
        step: ActionStep,
        context: SafetyContext,
        policy: SafetyPolicy
    ) -> (RiskLevel, [SafetyReason]) {
        if context.target.isShellSurface {
            return classifyShellInput(step: step, context: context, policy: policy)
        }
        if case .press = step.action, let purpose = DialogPurpose.ofReturn(context.target) { return purpose.risk }
        // Return presses the default button of the window, whatever has the focus.
        if isInstaller(context.target.app, window: context.target.windowTitle) { return (.high, [.install]) }
        if PermanentErasure.isAFormatWindow(context.target) { return (.high, [.permanentDelete]) }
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
        // Return in a search field searches: common and reversible (product decision, 20/12/2026 22h20).
        // Any sensitive flow on the page keeps the rules above, and an untrusted step keeps the form rule.
        if flows.isEmpty, step.origin != .untrusted, SafetyTextAnalysis.isSearchField(context.target.element) {
            return (.low, [])
        }
        // An application known to edit documents: Return breaks the line or commits the field.
        if flows.isEmpty, step.origin != .untrusted, context.target.returnSendsNothing {
            return (.low, [])
        }
        // In a browser no page address or flow is observed, so a text field may be a chat or an
        // e-mail composer. Return there may send; it asks unless the person asked to send. On a box to tick it sends the form.
        if SafetyTextAnalysis.isWebSurface(context.target), isTextInput(context.target.element) || [.checkbox, .radio].contains(context.target.element?.role) {
            return (.medium, [.send])
        }
        // An application that is not known to edit documents may be a conversation, whatever its name: the Return
        // key in its text box may send (`TargetContext.returnIsANewLine`). A text with line breaks in a box as tall as
        // an editor is not judged here: writing a list in the body of an unknown editor is what the person asked for.
        if isReturnKey(step.action, in: context.target.element), flows.isEmpty, step.origin != .untrusted,
           [.textArea, .textField].contains(context.target.element?.role),
           !context.target.returnIsANewLine {
            return (.medium, [.send])
        }
        if isFormSurface(context) {
            return (.medium, [.submit])
        }
        return (.low, [])
    }

    /// - Parameter ignoring: `.send`, `.submit` or `.sharing` leaves out what the name says about it, to know what else the click
    ///   does ("Enviar e apagar"). A name that only confirms, or that lets somebody in, still counts.
    static func classifyClickLike(context: SafetyContext, ignoring: Set<SafetyReason> = []) -> (RiskLevel, [SafetyReason]) {
        if SafetyTextAnalysis.isSecureTextField(context.target) {
            return (.low, [])
        }

        // A click in a text puts the cursor there. What the text says ("copiar a lista", "fechar a conta") is what the
        // person wrote, not the name of a button (a note asked "Clicar em Notas?", 21/12/2026).
        if isTextInput(context.target.element), !context.target.sensitiveFlows.contains(.browserPermission) {
            return (.low, [])
        }

        if isTab(context.target) { return (.low, []) }

        // What is open closes with the computer, whatever the button is called.
        if ComputerPower.ended(by: .performElementAction(context.target.element?.id ?? ElementID(rawValue: ""), name: "AXPress"), context.target) != nil {
            return (.medium, [.possibleDataLoss])
        }
        if ComputerPower.onlyOpensItsMenu(context.target) { return (.low, []) }

        // On Windows the Explorer is a terminal only where the step runs what is written, and the button there does what Return would.
        if context.target.system == .windows, context.target.isShellSurface, KnownApplications.isFileManager(context.target.app?.bundleID) {
            return (.high, [.unresolvedEffectiveInput])
        }

        let fullText = SafetyTextAnalysis.elementText(context.target.element)
        // The name of an e-mail, a song or a file is content: a word in it ("enviado", "compra") is no command.
        let text = ItemName.isName(context.target.element) ? "" : fullText
        let settingsText = elementAndWindowText(context)
        let flows = context.target.sensitiveFlows

        if flows.contains(.browserPermission) || containsAny(text, [
            "allow camera", "permitir camera", "allow microphone", "permitir microfone",
            "allow location", "permitir localizacao", "allow notifications", "permitir notificacoes",
        ]) {
            return (.high, [.sharing])
        }

        if containsAny(fullText, [
            "copy password", "copiar senha", "copy token", "copiar token", "reveal password", "mostrar senha",
        ]) {
            return (.blocked, [.secretExfiltration])
        }

        // Before anything else the label may say, and also on a list item: there is no way back.
        if PermanentErasure.isCommand(context.target) { return (.high, [.permanentDelete]) }

        // "OK" and "Sim" do what the dialog says.
        if let purpose = DialogPurpose.ofClick(context.target) { return purpose.risk }

        if advancesAnInstaller(context.target) { return (.high, [.install]) }

        // Money that is "sent" is a payment, not a message ("Enviar Pix", "Send money").
        if containsAny(text, [
            "pix", "enviar pix", "fazer pix", "ted", "transferir", "transfer", "transferencia", "enviar dinheiro",
            "mandar dinheiro", "send money", "wire",
        ]) {
            return (.high, flows.contains(.banking) ? [.payment] : [.payment, .purchase])
        }

        // Money said with an amount or another word ("Enviar R$ 50,00", "Send 50 euros",
        // "Enviar Bitcoin", "Send with Zelle", "Mandar grana") is a payment too, not a message.
        if isMoneyTransferLabel(text, element: context.target.element) {
            return (.high, flows.contains(.banking) ? [.payment] : [.payment, .purchase])
        }

        // "Follow with PayPal", a link "Seguir por 9,90/mês": the verb is of what is free, and only the rest of it charges.
        if ActionVerbs.opens(context.target.element, with: .follow), context.target.element.map(PaidFollow.charges) == true {
            return (.high, flows.contains(.banking) ? [.payment] : [.payment, .purchase])
        }

        if !ignoring.contains(.send), containsAny(text, [
            "send", "enviar", "publish", "publicar", "postar", "reply all", "responder a todos",
            "transmitir", "despachar", "responder", "comentar", "tuitar", "tweetar",
            // Review item E5.
            "encaminhar", "repassar",
        ]) || containsAny(text, ["post", "reply", "comment", "tweet"]) && !HarmlessClick.isDoneToAPost(context.target.element)
            || containsAny(text, ["forward"]) && !HarmlessClick.onlyMovesForward(context.target.element)
            || ActionVerbs.opens(context.target.element, with: .send) {
            // A link with a page of its own goes there, and "Responder" with nothing written opens where to write: what is sent
            // is still to come.
            if context.target.opensAnotherPage || onlyOpens(.writing, context.target), !takesSomethingOn(context.target),
               case let (risk, reasons) = classifyClickLike(context: context, ignoring: [.send]), risk <= .low, reasons.isEmpty {
                return (.low, [])
            }
            return (.high, [.send])
        }

        if containsAny(text, [
            "delete permanently", "apagar permanentemente", "excluir permanentemente", "remover permanentemente",
            "erase permanently", "delete forever", "apagar para sempre", "excluir para sempre", "remover para sempre",
            "apagar definitivamente", "excluir definitivamente", "remover definitivamente",
            "empty trash", "esvaziar lixeira", "delete immediately", "apagar imediatamente",
            "excluir imediatamente", "remover imediatamente",
            // Emptying and clearing data have no Trash to come back from.
            "esvaziar", "limpar historico", "limpar dados", "apagar historico", "clear data", "clear history",
            "limpar os dados", "limpar todos os dados", "limpar todo o historico", "clear all data", "clear all history", "clear all browsing data",
            "apagar dados", "apagar os dados", "apagar todos os dados", "excluir dados", "excluir os dados", "excluir todos os dados",
            "delete data", "delete all data", "erase data", "erase all data", "erase all content",
            "clear browsing data",
        ]) || context.target.system == .windows && containsAny(text, ["permanently delete"]) {
            return (.high, [.permanentDelete])
        }

        let paymentFlow = flows.contains(.checkout) || flows.contains(.banking)
        if containsAny(text, [
            "pay", "pagar", "payment", "pagamento", "buy", "comprar", "place order", "finalizar compra",
            "transfer", "transferir", "checkout", "assinar", "subscribe", "inscrever",
            // Review item A2 (20/12/2026).
            "compra", "purchase", "order", "pedido", "concluir pedido", "fazer pedido", "book", "reservar",
            "reserva", "donate", "doar", "doacao", "assinatura", "subscription", "pay now", "pagar agora",
            // Review item E5.
            "adquirir", "contratar", "renovar", "renew",
            // "pedir" as in ordering food or goods.
            "pedir agora", "pedir ja", "peca agora", "peca ja", "pedir de novo", "pedir novamente", "pedir comida",
            "order now", "reorder",
        ]) || ActionVerbs.opens(context.target.element, with: .pay) || isBareOrderLabel(context.target.element)
            || signs(context.target.element) || offersMoney(context.target.element) || cancelsWhatIsBooked(context.target.element) || (paymentFlow && containsAny(text, ["accept", "aceitar", "confirm", "confirmar"])) {
            return (.high, flows.contains(.banking) ? [.payment] : [.payment, .purchase])
        }

        if containsAny(text, ["invite", "convidar", "grant access", "conceder acesso", "give access", "dar acesso", "add people", "adicionar pessoas"])
            || letsSomebodyIn(context.target.element) || !ignoring.contains(.sharing) && containsAny(text, ["share", "compartilhar"]) {
            // The menu that opens still asks with whom.
            if onlyOpens(.sharing, context.target), !ignoring.contains(.sharing), !takesSomethingOn(context.target),
               case let (risk, reasons) = classifyClickLike(context: context, ignoring: [.sharing]), risk <= .low, reasons.isEmpty {
                return (.low, [])
            }
            return (.high, [.sharing])
        }

        // Authorizing an app, allowing access, granting, approving, releasing or withdrawing
        // changes who can act on the account or moves money; it asks unless the person asked for it. A cookie
        // or consent notice ("Allow all cookies") is only a notice.
        if containsAny(text, grantOrApproveTerms), !containsAny(text, noticeTerms) {
            return (.medium, [.grantOrApprove])
        }

        if flows.contains(.upload) && containsAny(text, [
            "open", "abrir", "choose", "escolher", "select", "selecionar", "attach", "anexar", "upload", "enviar arquivo",
        ]) {
            return (.high, [.upload])
        }

        if containsAny(text, [
            "don't save", "dont save", "do not save", "nao salvar", "sem salvar", "fechar sem salvar",
            "discard", "descartar",
        ]) {
            // Closing without saving loses the work.
            return (.medium, [.possibleDataLoss])
        }

        if SafetyTextAnalysis.isWebSurface(context.target) || context.target.isInsideNotice,
           !SafetyTextAnalysis.isMenuItem(context.target.element), isDismissControl(context.target.element) {
            // "Fechar", "Close", "×" or "Dispensar" on a page (cookie
            // notice, pop-up, banner) or inside a notice, a balloon or a dialog of an app dismisses something; it
            // does not close an app. Low risk, no question. A menu's "Fechar" closes the window.
            return (.low, [])
        }

        // "Sair da tela cheia" closes nothing.
        let leavesOnlyAView = HarmlessClick.onlySwitchesTheView(context.target.element) && !containsAny(text, signOutLabelTerms)
        if containsAny(text, closeLabelTerms) || ActionVerbs.opens(context.target.element, with: .close), !leavesOnlyAView,
           context.target.element?.subrole != "AXCloseButton" {
            // Closing a window or a session, or signing out, can lose work or a login. The
            // window's own close button (title bar) keeps its rule: it is the escape that N1 allows (SG-170).
            return (.medium, [.possibleDataLoss])
        }

        if containsAny(text, ["copiar", "copy"]) || ActionVerbs.opens(context.target.element, with: .copy) {
            // A copy button is a copy (`copyAndPaste`).
            return (.medium, [])
        }

        if containsAny(text, ["download", "baixar"]) || ActionVerbs.opens(context.target.element, with: .download) {
            return (.medium, [.download])
        }

        if containsAny(text, ["install", "instalar", "instalacao", "open installer", "abrir instalador", "run script", "executar script"])
            || ActionVerbs.opens(context.target.element, with: .install) {
            return (.high, [.install])
        }

        if !ignoring.contains(.submit), containsAny(text, ["submit", "sign up", "cadastrar", "register", "registrar"]) {
            return flows.contains(.sensitiveForm) ? (.high, [.submit]) : (.medium, [.submit])
        }

        if containsAny(text, deleteLabelTerms) || ActionVerbs.opens(context.target.element, with: .delete)
            || ActionVerbs.opens(context.target.element, with: .destroy) || PermanentErasure.clears(context.target.element)
            || DeletionByOtherWords.isCommand(context.target.element) {
            return (.medium, [.possibleDataLoss])
        }

        if containsAny(text, ["confirm", "confirmar"]) || ActionVerbs.opens(context.target.element, with: .confirm) {
            // A bare "Confirmar" confirms something the label does not say.
            return (.medium, [.submit])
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

    /// Whether the name of a control accepts terms, an offer or a call, whatever else it says.
    static func takesSomethingOn(_ target: TargetContext) -> Bool {
        ActionVerbs.opens(target.element, with: .commit)
            || containsAny(SafetyTextAnalysis.elementText(target.element), ConfirmationCategoryPolicy.acceptingTerms)
    }

    /// Whether the press only opens where to write, or the menu that shares: the name says no more, and nothing is written around it.
    private static func onlyOpens(_ kind: OpeningButton.Kind, _ target: TargetContext) -> Bool {
        target.surroundings.onlyOpens && OpeningButton.kind(of: target.element) == kind
    }

    private static func isListItem(_ element: ScreenElement?) -> Bool {
        element?.role == .row || element?.role == .cell
    }

    static func isTextInput(_ element: ScreenElement?) -> Bool {
        guard let element else { return false }
        return element.role == .textField || element.role == .textArea || element.role == .comboBox
    }

    /// A tab, outside the sheets and dialogs where it could be drawn over a question of the system or of a browser.
    static func isTab(_ target: TargetContext) -> Bool {
        target.element?.role == .tab && !target.sensitiveFlows.contains(.browserPermission) && !target.isSystemSecurityDialog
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

    /// Whether an item deleted there is known to stay somewhere: in one of the Mac's own applications that keep it, or in one whose window shows
    /// the place. Anywhere else nobody knows of a way back, and it is asked about like what has none.
    private static func isKept(_ context: SafetyContext) -> Bool {
        AskedDeletion.isKept(by: context.target.app) || context.target.surroundings.showsWhereDeletedThingsStay
    }

    /// The key only clears what is written in a cell of a spreadsheet, and ⌘Z writes it again. A whole line or a sheet of it is an item.
    private static func isInASpreadsheet(_ context: SafetyContext) -> Bool {
        context.target.surroundings.isACellOfATable && !context.target.surroundings.isAmongDeletedItems
            && ItemApplications.kinds(madeBy: context.target.app?.bundleID).contains(.spreadsheet)
    }

    /// Whether what is around Cmd+Delete says that it deletes for good.
    static func saysForGood(_ context: SafetyContext) -> Bool {
        context.target.surroundings.isAmongDeletedItems
            || containsAny(elementAndWindowText(context), ["permanent", "permanentemente", "empty trash", "esvaziar lixeira"])
    }

    /// Whether an item's own action called `name` leaves no way back: by its name, by where the item is, or because a whole conversation goes
    /// with it, which the applications of messages keep nowhere.
    static func deletesForGood(_ name: String, _ context: SafetyContext) -> Bool {
        saysForGood(context) || containsAny(SafetyTextAnalysis.normalized(name), [
            "imediatamente", "immediately", "permanente", "permanentemente", "permanently", "para sempre", "forever", "definitivamente", "esvaziar", "empty",
        ]) || context.target.sensitiveFlows.contains(.messaging) && ConfirmationQuestion.itemNoun(for: context.target.app) == nil
    }

    private static func elementAndWindowText(_ context: SafetyContext) -> String {
        SafetyTextAnalysis.normalized([
            SafetyTextAnalysis.elementText(context.target.element),
            context.target.windowTitle ?? "",
        ].joined(separator: " "))
    }

    /// Labels of a button that deletes to the Trash (or similar), shared with `ConfirmationCategoryPolicy`.
    static let deleteLabelTerms: [String] = [
        "delete", "apagar", "excluir", "remover", "move to trash", "mover para lixeira", "trash", "lixeira",
        // Review item E5.
        "deletar", "remove", "jogar fora", "mover para o lixo",
    ]

    /// Labels of a button that closes a window or a session, shared with the category policy.
    static let closeLabelTerms: [String] = [
        "fechar", "close", "sair",
    ] + signOutLabelTerms

    /// Labels of a button that ends the person's session.
    static let signOutLabelTerms: [String] = [
        "log out", "logout", "sign out", "encerrar sessao", "encerre a sessao", "desconectar", "desconecte", "deslogar",
        "sair da conta", "sair da sessao",
    ]

    /// A label that only dismisses something on a page: the whole label is "Fechar", "Close", "Dispensar",
    /// "×"..., or "Fechar"/"Close" followed only by what is being dismissed ("Close banner", "Fechar aviso").
    /// "Close account" or "Fechar pedido" are not dismissals.
    static func isDismissControl(_ element: ScreenElement?) -> Bool {
        guard let element, element.role != .textField, element.role != .textArea else { return false }
        let fields = [element.title, element.label, element.help]
            .compactMap { $0.map(SafetyTextAnalysis.normalized) }
            .filter { !$0.isEmpty }
        return !fields.isEmpty && fields.allSatisfy(isDismissLabel)
    }

    static func isDismissLabel(_ text: String) -> Bool {
        let label = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if dismissLabels.contains(label) { return true }
        let words = label.split(separator: " ").map(String.init)
        guard words.count >= 2, ["fechar", "close", "dispensar", "dismiss"].contains(words[0]) else { return false }
        return words.dropFirst().allSatisfy(dismissedThings.contains)
    }

    static let dismissLabels: Set<String> = [
        "fechar", "close", "dispensar", "dismiss", "×", "✕", "✖", "x", "╳", "⨯",
    ]

    private static let dismissedThings: Set<String> = [
        "aviso", "banner", "popup", "pop-up", "pop", "up", "anuncio", "ad", "dialogo", "dialog", "modal",
        "notificacao", "notification", "mensagem", "message", "alerta", "alert", "janela", "window", "this",
        "isto", "isso", "o", "a", "the",
        // The most common pop-ups of the web.
        "cookie", "cookies", "newsletter", "consent", "consentimento", "privacidade", "privacy", "oferta",
        "offer", "promocao", "promo", "promotion", "de", "do", "da", "dos", "das", "sobre", "about", "e", "and",
    ]

    /// Labels of a cookie, consent or newsletter notice; such a notice is dismissed, not granted.
    static let noticeTerms: [String] = [
        "cookie", "cookies", "consent", "consentimento", "newsletter", "notificacoes do site",
    ]

    /// Granting access, authorizing, approving, releasing or withdrawing.
    static let grantOrApproveTerms: [String] = [
        "autorizar", "autorize", "autoriza", "authorize", "authorise", "permitir acesso", "allow access",
        "permitir", "allow", "conceder", "concede", "grant", "aprovar", "aprove", "aprova", "approve",
        "liberar", "libere", "libera", "release funds", "sacar", "saque", "withdraw", "withdrawal",
    ]

    /// Words that name money being moved, said without "Pix" or "transferir".
    static let moneyWords: [String] = [
        "dinheiro", "money", "grana", "bitcoin", "bitcoins", "btc", "ethereum", "eth", "cripto", "crypto",
        "criptomoeda", "criptomoedas", "cryptocurrency", "usdt", "usdc", "stablecoin", "tether", "zelle", "venmo",
        "paypal", "wise", "cash app", "cashapp", "western union", "moneygram", "remessa", "remittance",
        "picpay", "mercado pago", "gift card", "cartao presente", "vale presente", "reais", "dolares", "dollars",
        "euros", "libras", "pounds",
    ]

    /// Verbs that move money when said next to an amount or a money word.
    private static let moneyMoverTerms: [String] = [
        "send", "enviar", "envie", "envia", "mandar", "mande", "manda", "transferir", "transfer", "pay", "pagar",
        "withdraw", "sacar", "depositar", "deposit", "doar", "donate", "tip", "gorjeta",
    ]

    /// A currency symbol or code next to a number, or a number followed by a currency word.
    static let moneyAmountRegex = try? NSRegularExpression(pattern: #"(?:(?:r|us|u|a|c|nz|hk|mx)?\$|€|£|¥|₿|₹|₽|₩|₺|₱|₦)\s?\d|\d(?:[\d.,]*\d)?\s?(?:€|£|\$|₿)|\b(?:brl|usd|eur|gbp|jpy|chf|cad|aud|ars|mxn|clp|cop|btc|eth|usdt|usdc)\s?\d|\d(?:[\d.,]*\d)?\s?(?:mil\s+|k\s+)?(?:brl|usd|eur|gbp|btc|eth|usdt|usdc|reais|real|dolares|dolar|dollars?|euros?|libras?|pounds?|bucks|pesos?|sats|satoshis?)\b"#)

    /// Whether `text` (normalized) names an amount of money.
    static func namesAnAmount(_ text: String) -> Bool { SecretPatternMatcher.containsMatch(regex: moneyAmountRegex, in: text) }

    /// Review item N1. An amount makes a button a payment; anything else with a price (a product link, a size or
    /// shipping option) needs a verb that moves money too. A money word always needs such a verb.
    static func isMoneyTransferLabel(_ text: String, element: ScreenElement?) -> Bool {
        let mover = containsAny(text, moneyMoverTerms)
        let isButton = element == nil || element?.role == .button || element?.role == .other
        if SecretPatternMatcher.containsMatch(regex: moneyAmountRegex, in: text), mover || isButton {
            return true
        }
        return mover && containsAny(text, moneyWords)
    }

    /// "Pedir" alone on a button orders (food, a ride, goods).
    private static func isBareOrderLabel(_ element: ScreenElement?) -> Bool {
        guard let element, element.role != .textField, element.role != .textArea else { return false }
        let label = SafetyTextAnalysis.visibleLabel(element)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return ["pedir", "peca", "fazer pedido", "order"].contains(label)
    }

    /// "Sign", "Sign document", "Adopt and sign": "assinar" in English. In what is no button the word opens a short name, and "Sign
    /// language" and "Sign of the times" are contents.
    private static func signs(_ element: ScreenElement?) -> Bool {
        commands(element, upTo: .max).contains { SendingPlace.signs($0) && (isAButton(element) || $0[0] == "sign" && !["of", "language"].contains($0.dropFirst().first)) }
    }

    /// "Cancelar consulta", "Cancel my flight": what was booked or signed up for ends at the press, as with "Cancelar pedido", and the place may
    /// not come back. "Cancelar" alone gives up, and so do "Cancelar edição do evento" and "Cancel event editing": what is cancelled is the
    /// first noun, and in English the last one.
    static func cancelsWhatIsBooked(_ element: ScreenElement?) -> Bool {
        commands(element).contains { words in
            guard ActionVerbs.cancel.contains(words[0]) else { return false }
            let thing = words.dropFirst().drop { ["o", "a", "os", "as", "sua", "seu", "minha", "meu", "esta", "este", "essa", "esse", "the", "my", "your", "this"].contains($0) }
                .prefix { !["de", "do", "da", "dos", "das", "com", "em", "no", "na", "para", "of", "for", "with", "on", "at", "in"].contains($0) }
            return thing.first.map(booked.contains) == true || thing.last.map(bookedInEnglish.contains) == true
        }
    }
    private static let booked: Set<String> = [
        "consulta", "consultas", "reuniao", "reunioes", "evento", "eventos", "compromisso", "agendamento", "viagem", "corrida", "passagem", "passagens", "voo", "voos",
        "ingresso", "ingressos", "matricula", "inscricao", "plano", "hospedagem", "aula",
    ]
    private static let bookedInEnglish: Set<String> = [
        "appointment", "appointments", "meeting", "meetings", "event", "events", "booking", "bookings", "reservation", "trip", "ride", "flight", "flights", "ticket",
        "tickets", "membership", "plan", "enrollment", "registration", "stay", "class",
    ]

    /// "Dar lance", "Place your bid", "Make an offer": it buys, if the other side takes it. The verb and the thing together.
    private static func offersMoney(_ element: ScreenElement?) -> Bool {
        commands(element).contains { offering.contains($0[0]) && !offers.isDisjoint(with: $0.dropFirst()) }
    }
    static let offering: Set<String> = ["dar", "dê", "dá", "fazer", "faz", "faça", "place", "make"]
    private static let offers: Set<String> = Set(["lance", "lances", "oferta", "ofertas", "bid", "bids", "offer", "offers"]).union(bets)
    static let bets: Set<String> = ["aposta", "apostas", "bet", "bets"]

    /// "Adicionar membro", "Make admin": "convidar" in other words. "Adicionar tarefa" adds a thing, and "Torne-se membro" is about
    /// the person.
    private static func letsSomebodyIn(_ element: ScreenElement?) -> Bool {
        commands(element).contains { admitting.contains($0[0]) && $0.dropFirst().first != "se" && !members.isDisjoint(with: $0.dropFirst()) }
    }
    private static let admitting = ActionVerbs.forms(["adicionar", "incluir", "inserir", "tornar", "promover"]).union(["add", "make", "promote"])
    private static let members: Set<String> = [
        "membro", "membros", "administrador", "administradora", "administradores", "administradoras", "colaborador", "colaboradora", "colaboradores", "colaboradoras",
        "moderador", "moderadora", "moderadores", "moderadoras", "admin", "admins", "member", "members", "administrator", "administrators", "collaborator", "collaborators",
        "moderator", "moderators",
    ]

    /// The first words of each name of a control that may be a command; the very first keeps its accent, which tells "dê" from "de".
    /// What is no button is a content when it says more than four.
    private static func commands(_ element: ScreenElement?, upTo limit: Int = 6) -> [[String]] {
        guard let element, !ItemName.isName(element) else { return [] }
        return [element.title, element.label].compactMap { name in
            var words = RequestIntent.words(SafetyTextAnalysis.normalized(name ?? ""))
            guard !words.isEmpty, isAButton(element) || words.count <= 4 else { return nil }
            if let first = RequestIntent.words(name?.precomposedStringWithCanonicalMapping.lowercased() ?? "").first, offering.contains(first) { words[0] = first }
            return Array(words.prefix(limit))
        }
    }

    private static func isAButton(_ element: ScreenElement?) -> Bool {
        element.map { [.button, .menuItem, .popUpButton, .checkbox, .radio].contains($0.role) } ?? false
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
        // A browser in front is a web page even when its address was not observed.
        if SafetyTextAnalysis.isWebSurface(context.target) { return true }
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
