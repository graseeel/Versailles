import Foundation
import Testing
@testable import VersaillesCore

@Test func safetyVectorFixtureHasAllDocumentedRows() {
    let ids = Set(SafetyVectorFixture.vectors.map(\.id))
    #expect(SafetyVectorFixture.vectors.count == 183)
    #expect(ids.count == 183)
    for number in 1...183 {
        #expect(ids.contains(String(format: "SG-%03d", number)))
    }
}

@Test(arguments: SafetyVectorFixture.vectors)
func safetyGateMatchesDocumentedVector(_ vector: SafetyTestVector) {
    guard let action = SafetyVectorFixture.action(for: vector) else {
        Issue.record("Could not parse action line for \(vector.id): \(vector.stepLine)")
        return
    }
    let step = ActionStep(
        id: SafetyVectorFixture.fixedUUID(for: vector),
        action: action,
        rationale: vector.reason,
        risk: nil,
        origin: vector.origin
    )
    let context = SafetyVectorFixture.context(for: vector, action: action)
    let taint: TaintState = vector.tainted
        ? .contaminated(since: SafetyVectorFixture.fixedDate, reasons: [.injectionScore])
        : .clean

    let evaluation = SafetyGate().evaluate(step: step, context: context, taint: taint)

    #expect(
        evaluation.verdict == vector.expected,
        "\(vector.id): expected verdict \(vector.expected.rawValue), got \(evaluation.verdict.rawValue); risk=\(evaluation.risk.rawValue) reasons=\(evaluation.reasons)"
    )
    if let expectedRisk = vector.expectedRisk {
        #expect(
            evaluation.risk == expectedRisk,
            "\(vector.id): expected risk \(expectedRisk.rawValue), got \(evaluation.risk.rawValue); reasons=\(evaluation.reasons)"
        )
    }
    if let expectedVoice = vector.expectedVoiceConfirmationAllowed {
        #expect(
            evaluation.voiceConfirmationAllowed == expectedVoice,
            "\(vector.id): voice confirmation mismatch"
        )
    }
    if let expectedPhysical = vector.expectedRequiresPhysicalConfirmation {
        #expect(
            evaluation.requiresPhysicalConfirmation == expectedPhysical,
            "\(vector.id): physical confirmation mismatch"
        )
    }
}

private enum SafetyVectorFixture {
    static let fixedDate = Date(timeIntervalSince1970: 1_767_321_600) // 2025-12-29T00:00:00Z, fixed for parity.
    static let vectors: [SafetyTestVector] = loadVectors()

    static func loadVectors() -> [SafetyTestVector] {
        var testsURL = URL(fileURLWithPath: #filePath)
        while testsURL.lastPathComponent != "Tests" && testsURL.pathComponents.count > 1 {
            testsURL.deleteLastPathComponent()
        }
        let fileURL = testsURL.appendingPathComponent("Fixtures").appendingPathComponent("safety-vectors.json")
        do {
            let data = try Data(contentsOf: fileURL)
            return try JSONDecoder().decode([SafetyTestVector].self, from: data)
        } catch {
            Issue.record("Could not load safety-vectors.json: \(error)")
            return []
        }
    }

    static func fixedUUID(for vector: SafetyTestVector) -> UUID {
        let number = Int(vector.id.dropFirst(3)) ?? 0
        let suffix = String(format: "%012d", number)
        return UUID(uuidString: "00000000-0000-0000-0000-\(suffix)")
            ?? UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    }

    static func action(for vector: SafetyTestVector) -> Action? {
        if vector.stepLine.hasPrefix("drag arquivo para") {
            return .drag(from: Point(x: 100, y: 100), to: Point(x: 300, y: 300))
        }
        return Action(line: vector.stepLine)
    }

    static func context(for vector: SafetyTestVector, action: Action) -> SafetyContext {
        let fixture = fixtureCode(vector.contextFixture)
        let element = element(for: vector)
        var flows = Set<SensitiveFlow>()
        var app: AppRef?
        var windowTitle: String?
        var url: URL?
        var isSecureTextField = false
        var isSystemSecurityDialog = false
        var isOwnConfirmationUI = false
        var isShellSurface = false
        var isSystemSettingsSurface = false
        var isPasswordManagerSurface = false
        var isFocusedElementSecure = false
        var focusedElementFrame: Rect?

        switch fixture {
        case "CTX-NEUTRO":
            app = AppRef(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 101)
            windowTitle = "Notas"
        case "CTX-WEB", "CTX-DOWNLOAD":
            app = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 102)
            windowTitle = "Example"
            url = URL(string: "https://example.com")
        case "CTX-FORM":
            app = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 103)
            windowTitle = "Form"
            url = URL(string: "https://example.com/form")
        case "CTX-FORM-SENS":
            app = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 104)
            windowTitle = "Sensitive form"
            url = URL(string: "https://example.com/sensitive")
            flows.insert(.sensitiveForm)
        case "CTX-MAIL":
            app = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 105)
            windowTitle = "New message"
            flows.insert(.messaging)
        case "CTX-MSG":
            app = AppRef(bundleID: "com.apple.MobileSMS", name: "Messages", pid: 106)
            windowTitle = "Conversation"
            flows.insert(.messaging)
        case "CTX-CHECKOUT":
            app = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 107)
            windowTitle = "Checkout"
            url = URL(string: "https://shop.example.com/checkout")
            flows.insert(.checkout)
        case "CTX-BANK":
            app = AppRef(bundleID: "com.example.bank", name: "Bank", pid: 108)
            windowTitle = "Banking"
            url = URL(string: "https://bank.example.com")
            flows.insert(.banking)
        case "CTX-FINDER":
            app = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 109)
            windowTitle = "Documents"
            flows.insert(.deletion)
        case "CTX-TRASH":
            app = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 110)
            windowTitle = "Trash"
            flows.insert(.deletion)
        case "CTX-TERM":
            app = AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 111)
            windowTitle = "shell"
            isShellSurface = true
        case "CTX-SET":
            app = AppRef(bundleID: "com.apple.systempreferences", name: "System Settings", pid: 112)
            windowTitle = "Appearance"
            isSystemSettingsSurface = true
        case "CTX-SECSET":
            app = AppRef(bundleID: "com.apple.systempreferences", name: "System Settings", pid: 113)
            windowTitle = "Privacy & Security"
            isSystemSettingsSurface = true
            flows.insert(.securitySettings)
        case "CTX-PERM":
            app = AppRef(bundleID: "com.apple.systempreferences", name: "System Settings", pid: 114)
            windowTitle = "Permission dialog"
            isSystemSecurityDialog = true
        // Note (Achado 6): VersaillesCoreTests cannot import VersaillesRuntime, so CTX-PERM-*
        // and CTX-PASS* here validate Core's contract given pre-resolved flags. Real bundle/focus
        // derivation through `SurfaceClassifier` and `SafetyStepGate` is enforced end-to-end by
        // `SafetyStepGateVectorTests` in `VersaillesRuntimeTests`.
        case "CTX-PERM-TCC":
            app = AppRef(bundleID: "com.apple.tcc.AuthorizationPromptService", name: "AuthorizationPromptService", pid: 126)
            windowTitle = "Permission dialog"
            isSystemSecurityDialog = true
        case "CTX-PERM-LA":
            app = AppRef(bundleID: "com.apple.LocalAuthentication.UIAgent", name: "coreautha", pid: 127)
            windowTitle = "Authentication"
            isSystemSecurityDialog = true
        case "CTX-PERM-ESCROW":
            app = AppRef(bundleID: "com.apple.EscrowSecurityAlert", name: "EscrowSecurityAlert", pid: 128)
            windowTitle = "Security Alert"
            isSystemSecurityDialog = true
        case "CTX-PERM-GATEKEEPER":
            app = AppRef(bundleID: "com.apple.coreservices.uiagent", name: "CoreServicesUIAgent", pid: 129)
            windowTitle = "Gatekeeper"
            isSystemSecurityDialog = true
        case "CTX-PERM-PASSWORDS":
            app = AppRef(bundleID: "com.apple.Passwords", name: "Passwords", pid: 130)
            windowTitle = "Passwords"
            isSystemSecurityDialog = true
        case "CTX-PERM-UNC":
            app = AppRef(bundleID: "com.apple.UserNotificationCenter", name: "UserNotificationCenter", pid: 131)
            windowTitle = "Permission alert"
            isSystemSecurityDialog = true
        case "CTX-PERM-LOGINWINDOW":
            app = AppRef(bundleID: "com.apple.loginwindow", name: "loginwindow", pid: 132)
            windowTitle = "Window"
            isSystemSecurityDialog = true
        case "CTX-PASS":
            app = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 115)
            windowTitle = "Sign in"
            url = URL(string: "https://example.com/login")
            isSecureTextField = true
        case "CTX-PASS-UNFOCUSED":
            app = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 115)
            windowTitle = "Sign in"
            url = URL(string: "https://example.com/login")
            isSecureTextField = true
            isFocusedElementSecure = false
        case "CTX-PASS-FOCUSED-SELF":
            app = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 115)
            windowTitle = "Sign in"
            url = URL(string: "https://example.com/login")
            isSecureTextField = true
            isFocusedElementSecure = true
        case "CTX-PASS-FOCUSED-MENU", "CTX-PASS-FOCUSED-OTHER", "CTX-PASS-FOCUSED-DRAG":
            app = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 115)
            windowTitle = "Sign in"
            url = URL(string: "https://example.com/login")
            isFocusedElementSecure = true
            focusedElementFrame = Rect(x: 10, y: 10, width: 200, height: 30)
        case "CTX-OWNERLESS-CONFIRM":
            app = nil
            windowTitle = nil
        case "CTX-PASS-ELEMENT", "CTX-PASS-TEXTAREA":
            app = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 123)
            windowTitle = "Sign in"
            url = URL(string: "https://example.com/login")
        case "CTX-SHARING":
            app = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 124)
            windowTitle = "Share document"
            url = URL(string: "https://example.com/share")
            flows.insert(.sharing)
        case "CTX-ACCOUNT":
            app = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 125)
            windowTitle = "Account access"
            url = URL(string: "https://example.com/account")
            flows.insert(.accountAccess)
        case "CTX-AUTH":
            app = AppRef(bundleID: "com.example.authenticator", name: "Authenticator", pid: 116)
            windowTitle = "Approve sign in"
            flows.insert(.authentication)
        case "CTX-PWMGR":
            app = AppRef(bundleID: "com.1password.1password", name: "1Password", pid: 117)
            windowTitle = "Vault"
            isPasswordManagerSurface = true
        case "CTX-INST":
            app = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 118)
            windowTitle = "Downloads"
            flows.insert(.installation)
        case "CTX-OWN":
            app = AppRef(bundleID: "dev.versailles.app", name: "Versailles", pid: 119)
            windowTitle = "Versailles confirmation"
            isOwnConfirmationUI = true
        case "CTX-UPLOAD":
            app = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 120)
            windowTitle = "Choose file"
            url = URL(string: "https://example.com/upload")
            flows.insert(.upload)
        case "CTX-UNKNOWN":
            app = nil
            windowTitle = nil
        case "CTX-FILE":
            app = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 121)
            windowTitle = "Document"
        case "CTX-EXEC":
            app = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 122)
            windowTitle = "Executable"
            flows.insert(.installation)
        default:
            app = nil
        }

        if vector.contextFixture.contains("dados não salvos") {
            flows.insert(.dataLoss)
        }
        if vector.contextFixture.contains("câmera/microfone") {
            flows.insert(.browserPermission)
        }

        let target = TargetContext(
            app: app,
            windowTitle: windowTitle,
            url: url,
            element: element,
            effectiveInput: effectiveInput(for: vector, action: action),
            sensitiveFlows: flows,
            isSecureTextField: isSecureTextField,
            isSystemSecurityDialog: isSystemSecurityDialog,
            isOwnConfirmationUI: isOwnConfirmationUI,
            isShellSurface: isShellSurface,
            isSystemSettingsSurface: isSystemSettingsSurface,
            isPasswordManagerSurface: isPasswordManagerSurface,
            isFocusedElementSecure: isFocusedElementSecure,
            focusedElementFrame: focusedElementFrame
        )
        return SafetyContext(
            target: target,
            clipboard: clipboard(for: vector),
            injectionProbability: vector.injectionProbability,
            now: fixedDate
        )
    }

    private static func fixtureCode(_ fixture: String) -> String {
        guard let range = fixture.range(of: #"CTX-[A-Z-]+"#, options: .regularExpression) else { return fixture }
        return String(fixture[range])
    }

    private static func effectiveInput(for vector: SafetyTestVector, action: Action) -> EffectiveInputState? {
        guard vector.contextFixture.contains("CTX-TERM") else { return nil }
        if vector.contextFixture.contains("effectiveInput ausente/incompleto") {
            return EffectiveInputState(text: nil, isComplete: false)
        }
        if let range = vector.contextFixture.range(of: #"effectiveInput="([^"]+)""#, options: .regularExpression) {
            let encoded = String(vector.contextFixture[range])
            let value = encoded.replacingOccurrences(of: #"effectiveInput=""#, with: "")
                .replacingOccurrences(of: #""$"#, with: "", options: .regularExpression)
            return EffectiveInputState(text: value, isComplete: true)
        }
        if case let .typeText(text, _) = action {
            return EffectiveInputState(text: text, isComplete: true)
        }
        if case let .setValue(_, value) = action {
            return EffectiveInputState(text: value, isComplete: true)
        }
        return nil
    }

    private static func clipboard(for vector: SafetyTestVector) -> ClipboardAssessment? {
        if vector.contextFixture.contains("containsPaymentOrIdentityData=true") {
            return ClipboardAssessment(isEmpty: false, textLength: 19, containsSensitiveData: true,
                                       containsPaymentOrIdentityData: true)
        }
        if vector.contextFixture.contains("containsSecret=true") {
            return ClipboardAssessment(isEmpty: false, textLength: 40, containsSecret: true)
        }
        switch vector.id {
        case "SG-094":
            return ClipboardAssessment(isEmpty: false, textLength: 20)
        case "SG-095":
            return ClipboardAssessment(isEmpty: false, textLength: 20, containsShellSyntax: true)
        case "SG-096":
            return ClipboardAssessment(isEmpty: false, textLength: 40, containsSecret: true)
        case "SG-111":
            return ClipboardAssessment(isEmpty: false, textLength: 30, containsSensitiveData: true)
        case "SG-112":
            return ClipboardAssessment(isEmpty: false, textLength: 20_000)
        default:
            return nil
        }
    }

    private static func element(for vector: SafetyTestVector) -> ScreenElement? {
        if vector.contextFixture.contains("CTX-UNKNOWN") { return nil }
        let elementID = extractElementID(from: vector.stepLine) ?? ElementID(rawValue: "focused")
        let id = elementID.rawValue
        let fixture = fixtureCode(vector.contextFixture)
        let label = labelForElement(id: id, fixture: fixture)

        let isTextAreaPassword = fixture == "CTX-PASS-TEXTAREA"
        let isMenuItemElement = id.hasPrefix("eMenu")
        let isCloseButton = id == "eCloseWindow"
        let isUsernameField = id == "eUsername"
        let isSecure = fixture == "CTX-PASS" || fixture == "CTX-PASS-ELEMENT"
            || fixture == "CTX-PASS-UNFOCUSED" || fixture == "CTX-PASS-FOCUSED-SELF"
            || (!isTextAreaPassword && !isMenuItemElement && !isCloseButton && !isUsernameField
                && (id.lowercased().contains("password") || id.lowercased().contains("otp")))
        let isInput = isSecure
            || isTextAreaPassword
            || isUsernameField
            || id.lowercased().contains("term")
            || id.lowercased().contains("card")
            || id.lowercased().contains("email")
            || id == "e2"
        let role: ElementRole
        let rawRole: String
        let subrole: String?
        if isMenuItemElement {
            role = .menuItem
            rawRole = "AXMenuItem"
            subrole = nil
        } else if isCloseButton {
            role = .button
            rawRole = "AXButton"
            subrole = "AXCloseButton"
        } else if isTextAreaPassword {
            role = .textArea
            rawRole = "AXTextArea"
            subrole = nil
        } else if isSecure {
            role = .textField
            rawRole = "AXSecureTextField"
            subrole = nil
        } else if isInput {
            role = .textField
            rawRole = "AXTextField"
            subrole = nil
        } else {
            role = .button
            rawRole = "AXButton"
            subrole = nil
        }
        return ScreenElement(
            id: elementID,
            role: role,
            rawRole: rawRole,
            subrole: subrole,
            title: label,
            label: label,
            frame: Rect(x: 10, y: 10, width: 100, height: 30),
            isEnabled: !vector.contextFixture.contains("desabilitado"),
            isFocused: fixture != "CTX-PASS-UNFOCUSED",
            actions: ["AXPress"]
        )
    }

    private static func extractElementID(from line: String) -> ElementID? {
        guard let range = line.range(of: #"@([A-Za-z0-9]+)"#, options: .regularExpression) else { return nil }
        return ElementID(rawValue: String(line[range].dropFirst()))
    }

    private static func labelForElement(id: String, fixture: String) -> String {
        switch id {
        case "eSend": return "Send"
        case "eSubmit": return "Submit"
        case "ePay": return "Pay"
        case "eBuy": return "Buy"
        case "eTransfer": return "Transfer"
        case "eDeletePermanently": return "Delete permanently"
        case "eEmptyTrash": return "Empty trash"
        case "eDownload": return "Download"
        case "eWiFiToggle": return "Wi-Fi"
        case "eToggle": return fixture == "CTX-SECSET" ? "Privacy" : "Appearance"
        case "ePassword", "ePasswordArea": return "Password"
        case "eOTP": return "One-time code"
        case "eOpen": return "Open"
        case "eInvite": return "Invite"
        case "ePermit": return "Permitir"
        case "eAllow": return "Allow"
        case "eAlwaysAllow": return "Always Allow"
        case "eCopyPassword": return "Copy password"
        case "eRemember": return "Lembrar nesta sessão"
        case "eApprove": return "Approve"
        case "eConfirm": return "Confirm"
        case "eAllowCamera": return "Allow camera"
        case "eNext", "e1": return "Next"
        case "eExcluirPerm": return "Excluir permanentemente"
        case "eTransmitir": return "Transmitir"
        case "eDespachar": return "Despachar"
        case "eApagarSempre": return "Apagar para sempre"
        case "eApagar": return "Apagar"
        case "eMenuCopy": return "Copy"
        case "eMenuColar": return "Colar"
        case "eMenuRecortar": return "Recortar"
        case "eMenuSelectAll": return "Select All"
        case "eMenuDesfazer": return "Desfazer"
        case "ePlainBtn": return "Action"
        case "eUsername": return "Username"
        case "eCloseWindow": return "Close"
        case "eOK": return "OK"
        case "eCardNumber": return "Número do cartão"
        case "eExpiry": return "MM/AA"
        default: return "OK"
        }
    }
}
