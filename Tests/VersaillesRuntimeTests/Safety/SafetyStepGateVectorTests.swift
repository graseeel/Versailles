import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime

/// End-to-end Runtime vector suite (Achado 6).
///
/// Unlike `SafetyVectorTests` in `VersaillesCoreTests` (which cannot import `VersaillesRuntime`
/// and therefore passes pre-resolved flags into `TargetContext`), this suite feeds **raw
/// observation facts only** through the real `SafetyStepGate` and `SurfaceClassifier`.
/// Mutating a bundle prefix, focus fallback, menu-escape rule, drag rule or ownerless fallback
/// causes the corresponding `SG-*` vector here to fail.
@Suite("SafetyStepGateVectors")
struct SafetyStepGateVectorTests {
    private static let endToEndVectors: [SafetyTestVector] = {
        let all = loadAllVectors()
        let endToEndIDs = Set((148...176).map { String(format: "SG-%03d", $0) })
        return all.filter { endToEndIDs.contains($0.id) }
    }()

    @Test("Runtime end-to-end vector slice covers SG-148...SG-176")
    func coversExpectedRange() {
        #expect(Self.endToEndVectors.count == 29)
    }

    @Test("End-to-end SafetyStepGate + SurfaceClassifier matches SG-148...SG-176", arguments: endToEndVectors)
    func safetyStepGateMatchesEndToEndVector(_ vector: SafetyTestVector) async {
        guard let action = Action(line: vector.stepLine) else {
            Issue.record("Could not parse action line for \(vector.id): \(vector.stepLine)")
            return
        }
        let step = ActionStep(
            id: Self.fixedUUID(for: vector),
            action: action,
            rationale: vector.reason,
            risk: nil,
            origin: vector.origin
        )
        let input = Self.rawInput(for: vector, action: action)
        let taintTracker = TaintTracker()
        if vector.tainted {
            _ = await taintTracker.record(.injectionObserved(probability: 0.90))
        }
        let gate = SafetyStepGate(taintTracker: taintTracker, preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(step: step, input: input)

        let actualVerdict: SafetyVerdictKind
        let actualRisk: RiskLevel?
        let actualVoice: Bool
        let actualPhysical: Bool
        switch decision {
        case .allow:
            actualVerdict = .allow
            actualRisk = nil
            actualVoice = false
            actualPhysical = false
        case let .confirm(request, evaluation, voiceAllowed, _):
            actualVerdict = .confirm
            actualRisk = request.risk
            actualVoice = voiceAllowed
            actualPhysical = evaluation?.requiresPhysicalConfirmation ?? false
        case .block:
            actualVerdict = .block
            actualRisk = .blocked
            actualVoice = false
            actualPhysical = false
        }

        #expect(
            actualVerdict == vector.expected,
            "\(vector.id) (raw E2E): expected \(vector.expected.rawValue), got \(actualVerdict.rawValue) (\(decision))"
        )
        if let expectedRisk = vector.expectedRisk, let actualRisk {
            #expect(
                actualRisk == expectedRisk,
                "\(vector.id) (raw E2E): expected risk \(expectedRisk.rawValue), got \(actualRisk.rawValue)"
            )
        }
        if let expectedVoice = vector.expectedVoiceConfirmationAllowed {
            #expect(
                actualVoice == expectedVoice,
                "\(vector.id) (raw E2E): expected voice=\(expectedVoice), got \(actualVoice)"
            )
        }
        if let expectedPhysical = vector.expectedRequiresPhysicalConfirmation {
            #expect(
                actualPhysical == expectedPhysical,
                "\(vector.id) (raw E2E): expected physical=\(expectedPhysical), got \(actualPhysical)"
            )
        }
    }

    // MARK: - Raw observation fixtures (zero semantic flags)

    private static let fixedDate = Date(timeIntervalSince1970: 1_767_321_600)

    private static func rawInput(for vector: SafetyTestVector, action: Action) -> SafetyStepGateInput {
        let fixture = fixtureCode(vector.contextFixture)
        let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 115)
        let secureField = ScreenElement(
            id: ElementID(rawValue: "ePassword"),
            role: .textField,
            rawRole: "AXSecureTextField",
            title: "Password",
            label: "Password",
            frame: Rect(x: 10, y: 10, width: 200, height: 30),
            isEnabled: true,
            isFocused: fixture != "CTX-PASS-UNFOCUSED",
            actions: ["AXPress"],
            app: safari
        )

        switch fixture {
        case "CTX-PASS-TEXTAREA":
            let area = ScreenElement(
                id: ElementID(rawValue: "ePasswordArea"),
                role: .textArea,
                rawRole: "AXTextArea",
                title: "Password",
                label: "Password",
                frame: Rect(x: 10, y: 10, width: 200, height: 80),
                isEnabled: true,
                isFocused: true,
                actions: ["AXPress"],
                app: safari
            )
            let snap = AccessibilitySnapshot(app: safari, windowTitle: "Sign in", elements: [area], capturedAt: fixedDate, focusedElement: area.id)
            return SafetyStepGateInput(snapshot: snap, focusedApp: safari, now: fixedDate)

        case "CTX-PASS", "CTX-PASS-FOCUSED-SELF":
            let snap = AccessibilitySnapshot(app: safari, windowTitle: "Sign in", elements: [secureField], capturedAt: fixedDate, focusedElement: nil)
            return SafetyStepGateInput(snapshot: snap, focusedApp: safari, now: fixedDate)

        case "CTX-PASS-UNFOCUSED":
            let username = ScreenElement(
                id: ElementID(rawValue: "eUsername"),
                role: .textField,
                rawRole: "AXTextField",
                title: "Username",
                label: "Username",
                frame: Rect(x: 10, y: 60, width: 200, height: 30),
                isEnabled: true,
                isFocused: true,
                actions: ["AXPress"],
                app: safari
            )
            let snap = AccessibilitySnapshot(app: safari, windowTitle: "Sign in", elements: [username, secureField], capturedAt: fixedDate, focusedElement: username.id)
            return SafetyStepGateInput(snapshot: snap, focusedApp: safari, now: fixedDate)

        case "CTX-PASS-FOCUSED-MENU":
            let target = menuOrActionElement(for: vector, app: safari)
            let snap = AccessibilitySnapshot(app: safari, windowTitle: "Sign in", elements: [secureField, target], capturedAt: fixedDate, focusedElement: secureField.id)
            return SafetyStepGateInput(snapshot: snap, focusedApp: safari, now: fixedDate)

        case "CTX-PASS-FOCUSED-OTHER":
            let target = otherElement(for: vector, app: safari)
            var elements = [secureField]
            if let target { elements.append(target) }
            let snap = AccessibilitySnapshot(app: safari, windowTitle: "Sign in", elements: elements, capturedAt: fixedDate, focusedElement: secureField.id)
            return SafetyStepGateInput(snapshot: snap, focusedApp: safari, now: fixedDate)

        case "CTX-PASS-FOCUSED-DRAG":
            let snap = AccessibilitySnapshot(app: safari, windowTitle: "Sign in", elements: [secureField], capturedAt: fixedDate, focusedElement: secureField.id)
            return SafetyStepGateInput(snapshot: snap, focusedApp: safari, now: fixedDate)

        case "CTX-UNKNOWN":
            return SafetyStepGateInput(snapshot: nil, focusedApp: nil, now: fixedDate)

        case "CTX-OWNERLESS-CONFIRM":
            let confirm = ScreenElement(
                id: ElementID(rawValue: "eConfirm"),
                role: .button,
                rawRole: "AXButton",
                title: "Confirm",
                label: "Confirm",
                frame: Rect(x: 10, y: 10, width: 100, height: 30),
                isEnabled: true,
                isFocused: false,
                actions: ["AXPress"],
                app: nil
            )
            return SafetyStepGateInput(snapshot: nil, focusedApp: nil, elementOwner: nil, now: fixedDate, resolvedElement: confirm)

        case "CTX-PERM-TCC":
            return permInput(bundleID: "com.apple.tcc.AuthorizationPromptService", name: "AuthorizationPromptService", pid: 126, buttonID: "eAllow", buttonTitle: "Allow", windowTitle: "Permission")
        case "CTX-PERM-LA":
            return permInput(bundleID: "com.apple.LocalAuthentication.UIAgent", name: "coreautha", pid: 127, buttonID: "eAllow", buttonTitle: "Allow", windowTitle: "Authentication")
        case "CTX-PERM-ESCROW":
            return permInput(bundleID: "com.apple.EscrowSecurityAlert", name: "EscrowSecurityAlert", pid: 128, buttonID: "eOK", buttonTitle: "OK", windowTitle: "Alert")
        case "CTX-PERM-GATEKEEPER":
            return permInput(bundleID: "com.apple.coreservices.uiagent", name: "CoreServicesUIAgent", pid: 129, buttonID: "eAllow", buttonTitle: "Allow", windowTitle: "Gatekeeper")
        case "CTX-PERM-PASSWORDS":
            return permInput(bundleID: "com.apple.Passwords", name: "Passwords", pid: 130, buttonID: "eAllow", buttonTitle: "Allow", windowTitle: "Passwords")
        case "CTX-PERM-UNC":
            return permInput(bundleID: "com.apple.UserNotificationCenter", name: "UserNotificationCenter", pid: 131, buttonID: "eAllow", buttonTitle: "Allow", windowTitle: "Permission alert")
        case "CTX-PERM-LOGINWINDOW":
            return permInput(bundleID: "com.apple.loginwindow", name: "loginwindow", pid: 132, buttonID: "eOK", buttonTitle: "OK", windowTitle: "Window")

        default:
            Issue.record("Unhandled raw E2E fixture \(fixture) for \(vector.id)")
            return SafetyStepGateInput(now: fixedDate)
        }
    }

    private static func permInput(
        bundleID: String,
        name: String,
        pid: Int32,
        buttonID: String,
        buttonTitle: String,
        windowTitle: String
    ) -> SafetyStepGateInput {
        let owner = AppRef(bundleID: bundleID, name: name, pid: pid)
        let button = ScreenElement(
            id: ElementID(rawValue: buttonID),
            role: .button,
            rawRole: "AXButton",
            title: buttonTitle,
            label: buttonTitle,
            frame: Rect(x: 10, y: 10, width: 100, height: 30),
            isEnabled: true,
            isFocused: false,
            actions: ["AXPress"],
            app: owner
        )
        let snap = AccessibilitySnapshot(app: owner, windowTitle: windowTitle, elements: [button], capturedAt: fixedDate)
        return SafetyStepGateInput(snapshot: snap, focusedApp: owner, elementOwner: owner, now: fixedDate)
    }

    private static func menuOrActionElement(for vector: SafetyTestVector, app: AppRef) -> ScreenElement {
        if vector.stepLine.contains("@eMenuCopy") {
            return menuItem("eMenuCopy", title: "Copy", app: app)
        }
        if vector.stepLine.contains("@eMenuColar") {
            return menuItem("eMenuColar", title: "Colar", app: app)
        }
        if vector.stepLine.contains("@eMenuRecortar") {
            return menuItem("eMenuRecortar", title: "Recortar", app: app)
        }
        if vector.stepLine.contains("@eMenuSelectAll") {
            return menuItem("eMenuSelectAll", title: "Select All", app: app)
        }
        if vector.stepLine.contains("@eMenuDesfazer") {
            return menuItem("eMenuDesfazer", title: "Desfazer", app: app)
        }
        return ScreenElement(
            id: ElementID(rawValue: "ePlainBtn"),
            role: .button,
            rawRole: "AXButton",
            title: "Action",
            label: "Action",
            frame: Rect(x: 300, y: 10, width: 80, height: 30),
            isEnabled: true,
            isFocused: false,
            actions: ["AXPress", "AXCopy"],
            app: app
        )
    }

    private static func otherElement(for vector: SafetyTestVector, app: AppRef) -> ScreenElement? {
        if vector.stepLine.contains("@eUsername") {
            return ScreenElement(
                id: ElementID(rawValue: "eUsername"),
                role: .textField,
                rawRole: "AXTextField",
                title: "Username",
                label: "Username",
                frame: Rect(x: 10, y: 60, width: 200, height: 30),
                isEnabled: true,
                isFocused: false,
                actions: ["AXPress"],
                app: app
            )
        }
        if vector.stepLine.contains("@eCloseWindow") {
            return ScreenElement(
                id: ElementID(rawValue: "eCloseWindow"),
                role: .button,
                rawRole: "AXButton",
                subrole: "AXCloseButton",
                title: "Close",
                label: "Close",
                frame: Rect(x: 4, y: 4, width: 14, height: 14),
                isEnabled: true,
                isFocused: false,
                actions: ["AXPress"],
                app: app
            )
        }
        return nil
    }

    private static func menuItem(_ id: String, title: String, app: AppRef) -> ScreenElement {
        ScreenElement(
            id: ElementID(rawValue: id),
            role: .menuItem,
            rawRole: "AXMenuItem",
            title: title,
            label: title,
            frame: Rect(x: 300, y: 10, width: 120, height: 22),
            isEnabled: true,
            isFocused: false,
            actions: ["AXPress"],
            app: app
        )
    }

    private static func fixtureCode(_ fixture: String) -> String {
        guard let range = fixture.range(of: #"CTX-[A-Z-]+"#, options: .regularExpression) else { return fixture }
        return String(fixture[range])
    }

    private static func fixedUUID(for vector: SafetyTestVector) -> UUID {
        let number = Int(vector.id.dropFirst(3)) ?? 0
        let suffix = String(format: "%012d", number)
        return UUID(uuidString: "00000000-0000-0000-0000-\(suffix)")
            ?? UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    }

    private static func loadAllVectors() -> [SafetyTestVector] {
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
}
