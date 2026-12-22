import Foundation
import Testing
@testable import VersaillesCore

@Suite("OpenApplicationConfirmation")
struct OpenApplicationConfirmationTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let gate = SafetyGate()
    private let frontmost = TargetContext(app: AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 1))
    /// Screen text entered the prompt: the session is contaminated, but the open itself is not risky.
    private var screenTaint: TaintState {
        .contaminated(since: Date(timeIntervalSince1970: 1_700_000_000), reasons: [.externalInstructions])
    }

    private func evaluate(
        _ name: String,
        origin: ActionOrigin,
        bundleIdentifier: String?,
        displayName: String? = nil,
        fromUser: Bool = false,
        taint: TaintState = .clean,
        injection: Double? = nil
    ) -> SafetyEvaluation {
        let step = ActionStep(id: UUID(), action: .openApplication(name: name), origin: origin)
        let context = SafetyContext(target: frontmost, injectionProbability: injection, now: now)
        return gate.evaluate(
            step: step,
            context: context,
            taint: taint,
            bundleIdentifier: bundleIdentifier,
            applicationDisplayName: displayName,
            applicationNameFromUserRequest: fromUser
        )
    }

    // MARK: Allowed without confirmation

    @Test func plannerOpenOfInstalledAppNamedByPersonIsAllowedEvenWithScreenTextInPrompt() {
        let result = evaluate("Calculadora", origin: .planner, bundleIdentifier: "com.apple.calculator",
                              fromUser: true, taint: screenTaint)
        #expect(result.verdict == .allow)
        #expect(result.risk == .low)
    }

    @Test func plannerOpenOfInstalledAppNamedByPersonIsAllowedOnCleanSession() {
        let result = evaluate("Safari", origin: .planner, bundleIdentifier: "com.apple.Safari", fromUser: true)
        #expect(result.verdict == .allow)
    }

    @Test func userAndFastPathOpensOfOrdinaryAppsAreAllowed() {
        #expect(evaluate("Safari", origin: .user, bundleIdentifier: "com.apple.Safari").verdict == .allow)
        #expect(evaluate("Safari", origin: .fastPath, bundleIdentifier: "com.apple.Safari").verdict == .allow)
    }

    @Test func userAndFastPathExplicitRequestsForTerminalAndSystemToolsStayLow() {
        // Documented vectors SG-043 (user, Terminal) and SG-051 (fastPath, System Settings): allow.
        #expect(evaluate("Terminal", origin: .user, bundleIdentifier: "com.apple.Terminal").verdict == .allow)
        #expect(evaluate("System Settings", origin: .fastPath,
                         bundleIdentifier: "com.apple.systempreferences").verdict == .allow)
    }

    // MARK: Still confirmed

    @Test func plannerOpenWithHighInjectionScoreIsBlocked() {
        // Opening an app right after suspicious screen text is an absolute block, unless the person named
        // that other app themselves (see `plannerOpenOfAnotherAppThePersonNamedIsNotBlockedBySuspiciousText`).
        let result = evaluate("Calculadora", origin: .planner, bundleIdentifier: "com.apple.calculator",
                              fromUser: false, injection: 0.9)
        #expect(result.verdict == .block)
        #expect(result.reasons.contains(.suspiciousScreenText))
    }

    @Test func plannerOpenOfAnotherAppThePersonNamedIsNotBlockedBySuspiciousText() {
        // L7: the page is still on the screen, and the person asks for something unrelated in another app.
        // The block is for steps that act on the page or its app; it asks before opening, never refuses.
        let result = evaluate("Calculadora", origin: .planner, bundleIdentifier: "com.apple.calculator",
                              fromUser: true, injection: 0.9)
        #expect(result.verdict != .block, "\(result.verdict) \(result.reasons)")
        #expect(!result.reasons.contains(.suspiciousScreenText))
    }

    @Test func plannerOpenOfInstalledAppThePersonDidNotNameIsAllowed() {
        // Opening an installed, ordinary app is common and reversible.
        let clean = evaluate("Calculadora", origin: .planner, bundleIdentifier: "com.apple.calculator",
                             fromUser: false)
        #expect(clean.verdict == .allow)
        let screen = evaluate("Calculadora", origin: .planner, bundleIdentifier: "com.apple.calculator",
                              fromUser: false, taint: screenTaint)
        #expect(screen.verdict == .allow)
    }

    @Test func plannerOpenWithInjectionScoreInTheSessionIsConfirmed() {
        let tainted = TaintState.contaminated(since: now, reasons: [.injectionScore])
        let result = evaluate("Calculadora", origin: .planner, bundleIdentifier: "com.apple.calculator",
                              fromUser: true, taint: tainted)
        #expect(result.verdict == .confirm)
    }

    @Test func didYouMeanThisAppIsStillAskedAndNotRemembered() {
        let step = ActionStep(id: UUID(), action: .openApplication(name: "Ardia"),
                              rationale: ApplicationClarification.rationale, origin: .planner)
        let result = gate.evaluate(step: step, context: SafetyContext(target: frontmost, now: now), taint: .clean,
                                   bundleIdentifier: "com.ardia.browser", applicationDisplayName: "Ardia")
        #expect(result.verdict == .confirm)
        #expect(result.summary == localizedText("Abrir o app Ardia?", "Open the app Ardia?"))
        #expect(!result.sessionRememberAllowed)
    }

    @Test func plannerOpenOfAppThatDoesNotResolveIsConfirmedEvenIfPersonNamedIt() {
        let result = evaluate("Calculadora", origin: .planner, bundleIdentifier: nil, fromUser: true)
        #expect(result.verdict == .confirm)
    }

    @Test func untrustedOpenIsConfirmedEvenForOrdinaryInstalledApp() {
        let result = evaluate("Calculadora", origin: .untrusted, bundleIdentifier: "com.apple.calculator",
                              fromUser: true)
        #expect(result.verdict == .confirm)
    }

    @Test func plannerChosenTerminalIsConfirmedAndNotRemembered() {
        let result = evaluate("Terminal", origin: .planner, bundleIdentifier: "com.apple.Terminal", fromUser: true)
        #expect(result.verdict == .confirm)
        #expect(!result.sessionRememberAllowed)
    }

    @Test func plannerChosenTerminalIsRecognizedByDisplayNameWhenUnresolved() {
        let result = evaluate("Terminal", origin: .planner, bundleIdentifier: nil, fromUser: true)
        #expect(result.verdict == .confirm)
    }

    @Test func plannerChosenSystemToolsAreConfirmed() {
        let settings = evaluate("Ajustes do Sistema", origin: .planner,
                                bundleIdentifier: "com.apple.systempreferences", fromUser: true)
        #expect(settings.verdict == .confirm)
        #expect(settings.reasons.contains(.systemSettings))

        let disk = evaluate("Utilitário de Disco", origin: .planner,
                            bundleIdentifier: "com.apple.DiskUtility", fromUser: true)
        #expect(disk.verdict == .confirm)

        let namedOnly = evaluate("Configurações do Sistema", origin: .planner, bundleIdentifier: nil, fromUser: true)
        #expect(namedOnly.verdict == .confirm)
    }

    @Test func keychainAccessStaysHighRiskAndConfirmed() {
        let result = evaluate("Acesso às Chaves", origin: .planner, bundleIdentifier: "com.apple.keychainaccess",
                              fromUser: true)
        #expect(result.risk == .high)
        #expect(result.verdict == .confirm)
    }

    @Test func plannerChosenUpdatersAreConfirmed() {
        let byName = evaluate("Atualizador de Software", origin: .planner, bundleIdentifier: nil, fromUser: true)
        #expect(byName.verdict == .confirm)

        let byBundle = evaluate("Calculadora", origin: .planner, bundleIdentifier: "com.example.appupdater",
                                fromUser: true)
        #expect(byBundle.verdict == .confirm)
    }

    // MARK: Confirmation text

    @Test func summaryNamesTheAppAndNeverTheFrontmostApp() {
        // A question that still asks: the "did you mean this app?" step.
        let step = ActionStep(id: UUID(), action: .openApplication(name: "com.apple.calculator"),
                              rationale: ApplicationClarification.rationale, origin: .planner)
        let result = gate.evaluate(step: step, context: SafetyContext(target: frontmost, now: now), taint: .clean,
                                   bundleIdentifier: "com.apple.calculator")
        #expect(result.summary == localizedText("Abrir o app Calculadora?", "Open the app Calculator?"))
        #expect(result.summary.contains(localizedText("Calculadora", "Calculator")))
        #expect(!result.summary.contains("Finder"))
        #expect(!result.summary.contains("com.apple.calculator"))
        #expect(!result.summary.contains(localizedText(" em ", " in ")))
    }

    @Test func catalogDisplayNameWinsOverBundleIdentifier() {
        let result = evaluate("com.example.notes", origin: .user, bundleIdentifier: "com.example.notes",
                              displayName: "Notas Exemplo", fromUser: true)
        #expect(result.summary.contains("Notas Exemplo"))
        #expect(!result.summary.contains("com.example.notes"))
    }

    @Test func bareBundleIdentifierWithoutKnownNameIsNotShown() {
        let result = evaluate("com.example.unknownapp", origin: .user, bundleIdentifier: nil)
        #expect(result.summary.contains(localizedText("abrir um app", "open an app")))
        #expect(!result.summary.contains("com.example"))
        #expect(!result.summary.contains("Finder"))
    }

    @Test func descriptionHelpersSeparateBundleIdentifiersFromNames() {
        #expect(SafetyTextAnalysis.isBundleIdentifierLike("com.apple.calculator"))
        #expect(!SafetyTextAnalysis.isBundleIdentifierLike("Safari"))
        #expect(!SafetyTextAnalysis.isBundleIdentifierLike("Ajustes do Sistema"))
        #expect(SafetyTextAnalysis.openApplicationDescription(name: "Safari", displayName: nil, preferredLanguages: ["pt-BR"]) == "abrir o app Safari")
    }
}
