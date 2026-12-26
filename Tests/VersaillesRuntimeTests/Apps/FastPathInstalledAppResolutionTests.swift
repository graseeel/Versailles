import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore

@Suite("FastPathInstalledAppResolution")
struct FastPathInstalledAppResolutionTests {
    private let catalog = InstalledAppsCatalog(initialApps: [
        InstalledApp(displayName: "Arc", bundleID: "company.browser.Arc", path: "/Applications/Arc.app"),
        InstalledApp(displayName: "Google Chrome", bundleID: "com.google.Chrome", path: "/Applications/Google Chrome.app"),
        InstalledApp(displayName: "Calculadora", bundleID: "com.apple.calculator", path: "/System/Applications/Calculadora.app"),
    ])

    @Test func openCommandUsesInstalledApplicationDisplayName() {
        let engine = FastPathEngine(appResolver: catalog, system: .mac)
        let decision = evaluate("abre o arc", engine: engine)
        #expect(decision.route == .local)
        #expect(decision.actions == [.openApplication(name: "Arc")])
        #expect(catalog.resolve(name: "Arc")?.bundleID == "company.browser.Arc")
    }

    @Test func aliasesAndTyposResolveAgainstInstalledApplications() {
        let engine = FastPathEngine(appResolver: catalog, system: .mac)
        #expect(evaluate("abre o chrome", engine: engine).actions == [.openApplication(name: "Google Chrome")])
        #expect(evaluate("open googel chrome", engine: engine).actions == [.openApplication(name: "Google Chrome")])
        #expect(evaluate("pode abrir a calculadora", engine: engine).actions == [.openApplication(name: "Calculadora")])
    }

    @Test func installedBundleIDAndLegacyTypoAliasesStillResolve() {
        let safariCatalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app"),
            InstalledApp(displayName: "Google Chrome", bundleID: "com.google.Chrome", path: "/Applications/Google Chrome.app"),
        ])
        let engine = FastPathEngine(appResolver: safariCatalog, system: .mac)
        #expect(evaluate("abre com.apple.Safari", engine: engine).actions == [.openApplication(name: "Safari")])
        #expect(evaluate("abre o chyrome", engine: engine).actions == [.openApplication(name: "Google Chrome")])
    }

    @Test func explicitCatalogAliasRejectionDoesNotFallBackToLegacyTarget() {
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Mail", bundleID: "test.other.mail", path: "/Applications/Mail.app"),
        ])
        let engine = FastPathEngine(appResolver: catalog, system: .mac)
        // The alias is known but its app is not installed: not the legacy "Mail", and not a click either.
        let decision = evaluate("abre o correio", engine: engine)
        #expect(decision.actions.isEmpty)
        #expect(decision.clarification == .applicationNotFound(name: "correio"))
    }

    @Test func displayNamePreservesHighRiskClassification() throws {
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "1Password", bundleID: "com.example.password", path: "/Applications/1Password.app"),
            InstalledApp(displayName: "Installer", bundleID: "com.example.pkg", path: "/Applications/Installer.app"),
        ])
        let engine = FastPathEngine(appResolver: catalog, system: .mac)
        for command in ["abre o 1password", "abre o installer"] {
            let decision = evaluate(command, engine: engine)
            let action = try #require(decision.actions.first)
            let step = ActionStep(id: UUID(), action: action, origin: .fastPath)
            let context = SafetyContext(target: TargetContext(), now: Date())
            let result = RiskClassifier.classify(step: step, context: context)
            #expect(result.risk == .high)
        }
    }

    @Test func unknownApplicationIsSaidNotFound() {
        let engine = FastPathEngine(appResolver: catalog, system: .mac)
        let decision = evaluate("abre o aplicativo inexistente", engine: engine)
        #expect(decision.route == .local)
        #expect(decision.actions.isEmpty)
        #expect(decision.clarification == .applicationNotFound(name: "inexistente"))
    }

    @Test func existingStaticAliasesRemainUnchangedWithoutCatalog() {
        let engine = FastPathEngine()
        #expect(evaluate("abre o chrome", engine: engine).actions == [.openApplication(name: "Google Chrome")])
        #expect(evaluate("abre o zzzqqq", engine: engine).route == .decision)
    }

    @Test func otherLocalCommandsDoNotUseTheCatalog() throws {
        let engine = FastPathEngine(appResolver: catalog, system: .mac)
        let decision = evaluate("fecha a aba", engine: engine)
        #expect(decision.route == .local)
        #expect(decision.actions.count == 1)
        guard case .press = try #require(decision.actions.first) else {
            Issue.record("Expected key press")
            return
        }
    }

    private func evaluate(_ text: String, engine: FastPathEngine) -> FastPathDecision {
        engine.evaluate(
            transcript: Transcript(
                id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                startedAt: Date(), updatedAt: Date(), providerID: "test"
            ),
            sessionOpen: true,
            snapshot: nil,
            lastActionLine: nil
        )
    }
}
