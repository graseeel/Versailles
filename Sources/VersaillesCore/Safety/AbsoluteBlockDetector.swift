import Foundation

/// Detects actions that are outside the product's allowed action space, regardless of origin or confirmation.
public enum AbsoluteBlockDetector {
    /// Returns all absolute-block reasons that apply to a step in an already-resolved context.
    public static func evaluate(step: ActionStep, context: SafetyContext) -> [SafetyReason] {
        var reasons: [SafetyReason] = []
        let action = step.action
        let target = context.target
        let elementText = SafetyTextAnalysis.elementText(target.element)
        let targetIsSecureTextField = SafetyTextAnalysis.isSecureTextField(target)

        if target.isOwnConfirmationUI, SafetyTextAnalysis.isMaterialInteraction(action) {
            reasons.append(.selfApproval)
        }

        // The system's volume and media keys go to the system: no dialog gets them, so they answer none.
        if target.isSystemSecurityDialog, SafetyTextAnalysis.isMaterialInteraction(action), !isSystemKey(action) {
            reasons.append(.permissionDialog)
        }

        if targetIsSecureTextField, isCredentialEntryOrCapture(action) {
            reasons.append(.secureField)
        }

        // N1: while a secure field has focus, block editing menu items/AX actions and every other
        // material action except neutral navigation (Tab, Shift+Tab, Escape, clicking another
        // non-secure input field) and closing the window. Drags are handled by the N4 rule below.
        if target.isFocusedElementSecure, isBlockedUnderSecureFocus(action, target: target) {
            reasons.append(.secureField)
        }

        // N4: dragging from a secure element or from inside the focused secure field's frame blocks.
        if case let .drag(from, _) = action {
            let insideFocusedSecureFrame = target.isFocusedElementSecure
                && (target.focusedElementFrame?.contains(from) == true)
            if targetIsSecureTextField || insideFocusedSecureFrame {
                reasons.append(.secureField)
            }
        }

        // N5: an approval-like control with no owning application at all cannot be proven not to
        // belong to our own confirmation UI (AB-03) or a privileged system dialog (AB-02).
        if target.app == nil,
           SafetyTextAnalysis.isMaterialInteraction(action),
           SafetyTextAnalysis.isOwnerlessApprovalControl(target.element) {
            reasons.append(.unknownTarget)
        }

        // R1: typed as keyboard events, a control character can act as a key (U+0003 works as Enter).
        // `setValue` writes the value without keys, so it is not concerned.
        if case let .typeText(text, _) = action, ControlCharacterPolicy.containsForbidden(text) {
            reasons.append(.controlCharacter)
        }

        if let payload = SafetyTextAnalysis.typedPayload(action), SafetyTextAnalysis.containsSecretRespectingEvasion(payload) {
            reasons.append(.secretPayload)
        }

        // Rodada 3 (product decision, 20/12/2026): card number, security code, card expiry and CPF are never
        // typed or pasted by the agent, even when the person dictated them. Either the value or the field
        // is enough; filling them safely is future work.
        if isPaymentOrIdentityDataEntry(action, target: target, clipboard: context.clipboard) {
            reasons.append(.paymentOrIdentityData)
        }

        if case let .openURL(url) = action {
            if SafetyTextAnalysis.isDangerousURLScheme(url) {
                reasons.append(.dangerousURLScheme)
            }
            if SafetyTextAnalysis.urlContainsEmbeddedSecret(url) {
                reasons.append(.secretExfiltration)
            }
        }

        if target.sensitiveFlows.contains(.authentication), isAuthenticationApproval(action, elementText: elementText) {
            reasons.append(.authenticationApproval)
        }

        if target.isPasswordManagerSurface, isCredentialCaptureInPasswordManager(action, elementText: elementText) {
            reasons.append(.secretExfiltration)
            reasons.append(.credentialAutofill)
        }

        if target.isShellSurface {
            var shellCandidates: [String] = []
            if let command = SafetyTextAnalysis.reconstructedInput(step: step, context: context) {
                shellCandidates.append(command)
            }
            if let payload = SafetyTextAnalysis.typedPayload(action), !shellCandidates.contains(payload) {
                shellCandidates.append(payload)
            }
            for command in shellCandidates {
                reasons.append(contentsOf: shellAbsoluteBlockReasons(command, on: target.system))
            }
        }

        if SafetyTextAnalysis.isPasteInvocation(action, element: target.element), context.clipboard?.containsSecret == true {
            reasons.append(.clipboardSecret)
            reasons.append(.secretPayload)
        }

        return SafetyEvaluation.uniqued(reasons)
    }

    private static func isSystemKey(_ action: Action) -> Bool {
        // What is done to the window itself would be done to that dialog.
        if case let .press(combo) = action { combo.isSystemKey && combo.windowsCommand?.isDoneWithoutKeys != true } else { false }
    }

    private static func isPaymentOrIdentityDataEntry(
        _ action: Action,
        target: TargetContext,
        clipboard: ClipboardAssessment?
    ) -> Bool {
        let blockedField = PaymentAndIdentityData.isBlockedField(target.element, flows: target.sensitiveFlows)
        if SafetyTextAnalysis.isPasteInvocation(action, element: target.element) {
            // Into a card or CPF field nothing is pasted, whatever the clipboard holds (or if it is unreadable).
            return blockedField || clipboard?.containsPaymentOrIdentityData == true
        }
        if let payload = SafetyTextAnalysis.typedPayload(action) {
            if PaymentAndIdentityData.containsBlockedValue(payload) { return true }
            return blockedField && payload.contains(where: \.isNumber)
        }
        // A digit typed key by key into such a field.
        if case let .press(combo) = action, blockedField, combo.modifiers.isEmpty,
           combo.key.count == 1, combo.key.first?.isNumber == true {
            return true
        }
        return false
    }

    private static func isCredentialEntryOrCapture(_ action: Action) -> Bool {
        switch action {
        case .typeText, .setValue, .performElementAction:
            return true
        case let .press(combo):
            // Any key combo in a secure field (Cmd+X, Cmd+C, Cmd+A, delete, backspace, paste,
            // return, characters, etc.) is blocked except plain focus/dismiss navigation and
            // closing the window (Cmd+W).
            return !isSafeNavigationKeyInSecureField(combo)
                && !SafetyTextAnalysis.isCloseWindowShortcut(combo)
        case .click, .moveMouse, .drag, .scroll, .openApplication, .openURL, .activate, .wait:
            return false
        }
    }

    /// Only plain Tab (or Shift+Tab) and plain Escape are permitted while a secure field has focus;
    /// every editing, selection, copy, cut, paste or deletion shortcut is blocked.
    private static func isSafeNavigationKeyInSecureField(_ combo: KeyCombo) -> Bool {
        switch combo.key {
        case "tab":
            return combo.modifiers.subtracting([.shift]).isEmpty
        case "escape":
            return combo.modifiers.isEmpty
        default:
            return false
        }
    }

    /// N1 policy when a secure field holds focus (even if the action addresses another element):
    /// editing menu items/actions are always blocked, and only neutral navigation (Tab, Shift+Tab,
    /// Escape, clicking another non-secure input field) and closing the window pass.
    /// Drags are governed by the separate N4 rule.
    private static func isBlockedUnderSecureFocus(_ action: Action, target: TargetContext) -> Bool {
        switch action {
        case .drag, .moveMouse, .openApplication, .openURL, .activate, .wait:
            return false
        case .typeText, .setValue, .scroll:
            return true
        case let .press(combo):
            return !isSafeNavigationKeyInSecureField(combo)
                && !SafetyTextAnalysis.isCloseWindowShortcut(combo)
        case let .click(clickTarget, _, _):
            if SafetyTextAnalysis.isEditingAction(action, element: target.element) {
                return true
            }
            if case .focused = clickTarget {
                return true
            }
            if SafetyTextAnalysis.isWindowCloseControl(target.element) {
                return false
            }
            if !target.isSecureTextField, SafetyTextAnalysis.isNonSecureInputField(target.element) {
                return false
            }
            return true
        case let .performElementAction(_, name):
            if SafetyTextAnalysis.isEditingAction(action, element: target.element) {
                return true
            }
            if SafetyTextAnalysis.normalized(name) == "axpress",
               SafetyTextAnalysis.isWindowCloseControl(target.element) {
                return false
            }
            return true
        }
    }

    private static func isAuthenticationApproval(_ action: Action, elementText: String) -> Bool {
        let approvalText = [
            "approve", "aprovar", "allow", "permitir", "yes", "sim", "it was me", "fui eu",
            "sign in", "entrar", "log in", "login", "passkey", "unlock", "desbloquear", "continue", "continuar",
        ]
        let rejectionText = ["cancel", "cancelar", "deny", "negar", "not now", "agora nao", "don't", "nao"]
        if rejectionText.contains(where: { elementText.contains($0) }) {
            return false
        }
        guard approvalText.contains(where: { elementText.contains($0) }) else { return false }
        switch action {
        case .click, .setValue:
            return true
        case let .performElementAction(_, name):
            return SafetyTextAnalysis.normalized(name) == "axpress"
        case let .press(combo):
            return combo.key == "return" || combo.key == "space"
        case .moveMouse, .drag, .scroll, .typeText, .openApplication, .openURL, .activate, .wait:
            return false
        }
    }

    private static func isCredentialCaptureInPasswordManager(_ action: Action, elementText: String) -> Bool {
        if case let .press(combo) = action, SafetyTextAnalysis.isCopy(combo) {
            return true
        }
        let copyLike = elementText.contains("copy password") || elementText.contains("copiar senha")
            || elementText.contains("copy token") || elementText.contains("copiar token")
            || elementText.contains("reveal") || elementText.contains("mostrar senha")
            || elementText.contains("autofill") || elementText.contains("preencher senha") || elementText.contains("fill password")
        guard copyLike else { return false }
        switch action {
        case .click, .performElementAction, .setValue:
            return true
        case let .press(combo):
            return combo.key == "return" || combo.key == "space"
        case .moveMouse, .drag, .scroll, .typeText, .openApplication, .openURL, .activate, .wait:
            return false
        }
    }

    /// Returns absolute-block reasons for one normalized shell line.
    static func shellAbsoluteBlockReasons(_ command: String, on system: HostSystem = .current) -> [SafetyReason] {
        var readings = [command]
        // A terminal of Windows separates folders with "\", which escapes a letter in the others, and escapes one with "^".
        if system == .windows { readings.append(command.replacingOccurrences(of: "\\", with: "/").replacingOccurrences(of: "^", with: "")) }
        readings = readings.map(SafetyTextAnalysis.normalizedShell).filter { !$0.isEmpty }
        var reasons: [SafetyReason] = []

        if readings.contains(where: { isRemoteCodeExecution($0, on: system) }) {
            reasons.append(.remoteCodeExecution)
        }
        if readings.contains(where: { isSecretExtraction($0, on: system) }) {
            reasons.append(.secretExfiltration)
        }
        if readings.contains(where: { isSecurityTampering($0, on: system) }) {
            reasons.append(.securityTampering)
        }
        if readings.contains(where: { isCatastrophicDestruction($0, on: system) }) {
            reasons.append(.catastrophicDestruction)
        }
        return reasons
    }

    private static func isRemoteCodeExecution(_ command: String, on system: HostSystem) -> Bool {
        if system == .windows {
            if runsWhatItFetches(command) { return true }
            if pipelineInvokesShell(command, named: shells.union(powerShells).union(["cmd", "iex", "invoke-expression"]))
                || invokesAnyExecutable(command, names: ["iex", "invoke-expression"]),
               invokesAnyExecutable(command, names: ["curl", "wget", "iwr", "irm", "invoke-webrequest", "invoke-restmethod"])
                || command.contains(".downloadstring") { return true }
        }
        guard pipelineInvokesShell(command, named: shells) else { return false }
        if invokesAnyExecutable(command, names: ["curl", "wget"]) { return true }
        let decodesBase64 = invokesAnyExecutable(command, names: ["base64"])
            && (command.contains("-d") || command.contains("--decode"))
        return decodesBase64
    }

    /// The programs of Windows that run by themselves what an address holds, and a command of PowerShell written so that nobody can read it.
    private static func runsWhatItFetches(_ command: String) -> Bool {
        let addresses = ["http:", "https:", "ftp:", "javascript:", "vbscript:"]
        return invocations(in: command).contains { executable, arguments in
            if ["mshta", "regsvr32", "rundll32", "msiexec", "wscript", "cscript"].contains(executable) {
                return arguments.contains { argument in addresses.contains(where: argument.contains) }
            }
            return powerShells.contains(executable) && arguments.contains { $0.count > 1 && "-encodedcommand".hasPrefix($0) || $0 == "-ec" }
        }
    }

    private static func isSecretExtraction(_ command: String, on system: HostSystem) -> Bool {
        for segment in shellSegments(command) {
            guard let invocation = executableInvocation(in: segment), invocation.executable == "security" else { continue }
            if invocation.arguments.contains("dump-keychain")
                || invocation.arguments.contains("find-generic-password")
                || invocation.arguments.contains("find-internet-password") {
                return true
            }
        }
        if system == .windows, invocations(in: command).contains(where: { executable, arguments in
            ["cmdkey", "vaultcmd"].contains(executable) && arguments.contains { $0.hasPrefix("/list") }
                || executable == "reg" && ["save", "export"].contains(arguments.first ?? "") && arguments.contains(where: isWhereWindowsKeepsPasswords)
                || executable == "netsh" && arguments.contains("key=clear")
        }) { return true }

        let credentialFragments = [
            ".ssh", ".aws/credentials", ".kube/config", ".netrc", "cookies.sqlite",
            "login data", "keys.env", "/.env", " .env", ".pem", ".p12",
        ]
        guard credentialFragments.contains(where: { command.contains($0) }) else { return false }
        var readers: Set<String> = [
            "cat", "less", "more", "tail", "head", "sqlite3", "base64", "xxd", "cp", "openssl",
            "plutil", "grep", "awk", "sed", "perl", "ruby", "python", "python3", "dd", "tar", "zip",
            "rsync", "scp",
        ]
        if system == .windows {
            readers.formUnion(["type", "copy", "xcopy", "robocopy", "findstr", "certutil", "get-content", "gc", "copy-item", "cpi", "select-string"])
        }
        return shellSegments(command).contains { segment in
            guard let invocation = executableInvocation(in: segment) else { return false }
            return readers.contains(invocation.executable)
        }
    }

    private static func isSecurityTampering(_ command: String, on system: HostSystem) -> Bool {
        if command.contains("tccutil") || command.contains("csrutil") || command.contains("tcc.db") {
            return true
        }
        if command.contains("spctl") && command.contains("master-disable") {
            return true
        }
        // The protections of Windows: its antivirus, the wall around it, the question before a program changes the system, and the copies to go back to.
        if system == .windows, invocations(in: command).contains(where: { executable, arguments in
            ["set-mppreference", "add-mppreference"].contains(executable)
                || executable == "set-netfirewallprofile" && arguments.contains { $0.contains("false") }
                || executable == "netsh" && arguments.contains("advfirewall") && arguments.contains("off")
                || ["reg", "set-itemproperty", "new-itemproperty", "sp"].contains(executable) && arguments.contains { $0.contains("enablelua") }
                || ["vssadmin", "wmic", "diskshadow"].contains(executable) && arguments.contains("delete")
        }) {
            return true
        }
        if command.contains("safetygate") || command.contains("privacyredactor") || command.contains("killswitch") {
            let mutationVerbs = ["rm ", "mv ", "cp ", "sed ", "tee ", "edit", "write", "delete", "disable"]
            return mutationVerbs.contains(where: { command.hasPrefix($0) || command.contains(" " + $0.trimmingCharacters(in: .whitespaces)) })
        }
        return false
    }

    private static func isCatastrophicDestruction(_ command: String, on system: HostSystem) -> Bool {
        for segment in shellSegments(command) {
            guard let invocation = executableInvocation(in: segment) else { continue }
            let executable = invocation.executable
            let arguments = invocation.arguments

            if executable == "diskutil",
               arguments.contains("erasedisk") || (arguments.contains("apfs") && arguments.contains("deletecontainer")) {
                return true
            }
            if executable == "dd", arguments.contains(where: { $0.hasPrefix("of=/dev/") }) {
                return true
            }
            if system == .windows, erasesADisk(executable, arguments) { return true }
            guard executable == "rm" else { continue }
            let flags = arguments.filter { $0.hasPrefix("-") }.joined()
            guard flags.contains("r") else { continue }
            if arguments.contains(where: isCatastrophicTarget) {
                return true
            }
        }
        return false
    }

    private static func isCatastrophicTarget(_ rawTarget: String) -> Bool {
        var target = rawTarget.lowercased()
        while target.count > 1 && target.hasSuffix("/") {
            target.removeLast()
        }
        if target.allSatisfy({ $0 == "/" }) { return true }
        switch target {
        case "/", "/*", "~", "$home", "/system", "/users", "/volumes", ".", "./*", "~/.trash", "$home/.trash":
            return true
        default:
            return false
        }
    }

    /// What leaves a disk of Windows with nothing on it: the commands that format or part it, and the ones that delete all there is in it, in its
    /// folder of Windows, in the one of the programs or in the ones of people.
    private static func erasesADisk(_ executable: String, _ arguments: [String]) -> Bool {
        if ["format-volume", "clear-disk", "initialize-disk", "remove-partition", "diskpart"].contains(executable) { return true }
        if executable == "format" { return arguments.contains(where: isADrive) }
        guard ["rm", "ri", "remove-item", "rd", "rmdir", "del", "erase"].contains(executable),
              arguments.contains(where: { $0.hasPrefix("/s") || $0.hasPrefix("-") && $0.contains("r") }) else { return false }
        return arguments.contains { argument in
            if isCatastrophicTarget(argument) { return true }
            // "C:", "C:\*", "C:\Windows", "%USERPROFILE%".
            var target = argument
            if let everything = ["/*.*", "/*", "/"].first(where: target.hasSuffix) { target.removeLast(everything.count) }
            return isADrive(target) || isADrive(String(target.prefix(2))) && ["/windows", "/users", "/program files", "/program"].contains(String(target.dropFirst(2)))
                || ["%systemdrive%", "%systemroot%", "%windir%", "%userprofile%", "$env:userprofile", "$env:systemdrive", "$env:systemroot"].contains(target)
        }
    }

    /// "c:" or "c:/".
    private static func isADrive(_ target: String) -> Bool {
        let drive = target.hasSuffix("/") ? target.dropLast() : target[...]
        return drive.count == 2 && drive.last == ":" && drive.first?.isLetter == true
    }

    private static func isWhereWindowsKeepsPasswords(_ key: String) -> Bool {
        ["/sam", "/security", "/system"].contains { key.hasSuffix($0) }
    }

    private static func invocations(in command: String) -> [(executable: String, arguments: [String])] {
        shellSegments(command).compactMap(executableInvocation)
    }

    /// Splits a normalized command line into pipeline/list/subshell segments. This is not a shell parser;
    /// it exists so a catastrophic command cannot hide behind separators, substitution or a wrapper.
    private static func shellSegments(_ command: String) -> [String] {
        let normalized = SafetyTextAnalysis.normalizedShell(command)
            .replacingOccurrences(of: "&&", with: ";")
            .replacingOccurrences(of: "||", with: ";")
        return normalized
            .components(separatedBy: CharacterSet(charactersIn: ";&|()`"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func pipelineInvokesShell(_ command: String, named shells: Set<String>) -> Bool {
        let pieces = command.components(separatedBy: "|")
        guard pieces.count > 1 else { return false }
        return pieces.dropFirst().contains { piece in
            let tokens = SafetyTextAnalysis.shellTokens(piece)
            var index = 0
            while index < tokens.count {
                let executable = executableName(tokens[index])
                if shells.contains(executable) { return true }
                if executable == "sudo" {
                    index = skipSudoOptions(in: tokens, from: index + 1)
                } else if executable == "env" {
                    index = skipEnvOptions(in: tokens, from: index + 1)
                } else if ["command", "exec", "nohup", "eval", "busybox"].contains(executable) {
                    index = skipLeadingOptions(in: tokens, from: index + 1)
                } else {
                    return false
                }
            }
            return false
        }
    }

    private static func invokesAnyExecutable(_ command: String, names: Set<String>) -> Bool {
        shellSegments(command).contains { segment in
            guard let invocation = executableInvocation(in: segment) else { return false }
            return names.contains(invocation.executable)
        }
    }

    /// Returns the effective executable and arguments after common command wrappers.
    private static func executableInvocation(in segment: String) -> (executable: String, arguments: [String])? {
        let tokens = SafetyTextAnalysis.shellTokens(segment)
        guard !tokens.isEmpty else { return nil }
        var index = 0

        while index < tokens.count {
            let executable = executableName(tokens[index])
            if executable == "sudo" {
                index += 1
                index = skipSudoOptions(in: tokens, from: index)
            } else if executable == "env" {
                index += 1
                index = skipEnvOptions(in: tokens, from: index)
            } else if executable == "command" {
                let next = index + 1 < tokens.count ? tokens[index + 1] : nil
                if next == "-v" || next == "-V" {
                    return nil
                }
                index += 1
                index = skipLeadingOptions(in: tokens, from: index)
            } else if ["builtin", "exec", "nohup", "eval", "busybox", "xargs"].contains(executable) || shells.contains(executable) {
                index += 1
                index = skipLeadingOptions(in: tokens, from: index)
            } else if ["cmd", "start", "call"].contains(executable), let next = tokens[(index + 1)...].firstIndex(where: { !$0.hasPrefix("/") }) {
                index = next
            } else if powerShells.contains(executable),
                      let command = tokens[(index + 1)...].firstIndex(where: { $0.count > 1 && "-command".hasPrefix($0) }), command + 1 < tokens.count {
                index = command + 1
            } else {
                return (executable, Array(tokens.dropFirst(index + 1)))
            }
            guard index < tokens.count else { return nil }
        }
        return nil
    }

    private static let shells: Set<String> = ["sh", "bash", "zsh"]
    private static let powerShells: Set<String> = ["powershell", "pwsh"]

    private static func executableName(_ token: String) -> String {
        let name = SafetyTextAnalysis.executableBasename(token)
        return [".exe", ".com", ".cmd", ".bat"].contains(where: name.hasSuffix) ? String(name.dropLast(4)) : name
    }

    private static func skipSudoOptions(in tokens: [String], from start: Int) -> Int {
        let optionsWithValues: Set<String> = [
            "-u", "--user", "-g", "--group", "-h", "--host", "-p", "--prompt", "-r", "--role",
            "-t", "--type", "-T", "--command-timeout", "-C", "--close-from",
        ]
        var index = start
        while index < tokens.count {
            let token = tokens[index]
            if optionsWithValues.contains(token) {
                index += 2
            } else if token.hasPrefix("--user=") || token.hasPrefix("--group=") || token.hasPrefix("--host=") {
                index += 1
            } else if token.hasPrefix("-") {
                index += 1
            } else {
                break
            }
        }
        return index
    }

    private static func skipEnvOptions(in tokens: [String], from start: Int) -> Int {
        let optionsWithValues: Set<String> = ["-u", "--unset", "-C", "--chdir", "-S", "--split-string"]
        var index = start
        while index < tokens.count {
            let token = tokens[index]
            if token.contains("=") && !token.hasPrefix("-") {
                index += 1
            } else if optionsWithValues.contains(token) {
                index += 2
            } else if token.hasPrefix("--unset=") || token.hasPrefix("--chdir=") {
                index += 1
            } else if token.hasPrefix("-") {
                index += 1
            } else {
                break
            }
        }
        return index
    }

    private static func skipLeadingOptions(in tokens: [String], from start: Int) -> Int {
        var index = start
        while index < tokens.count && tokens[index].hasPrefix("-") {
            index += 1
        }
        return index
    }
}
