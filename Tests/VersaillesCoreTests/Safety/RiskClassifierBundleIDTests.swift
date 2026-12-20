import Foundation
import Testing
@testable import VersaillesCore

@Suite("RiskClassifierBundleID")
struct RiskClassifierBundleIDTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func classify(
        name: String,
        bundleIdentifier: String? = nil,
        context: TargetContext = TargetContext()
    ) -> (risk: RiskLevel, reasons: [SafetyReason]) {
        let step = ActionStep(
            id: UUID(),
            action: .openApplication(name: name),
            origin: .fastPath
        )
        return RiskClassifier.classify(
            step: step,
            context: SafetyContext(target: context, now: now),
            bundleIdentifier: bundleIdentifier
        )
    }

    @Test func recognizesLocalizedPasswordManagersByBundleID() {
        let bundleIDs = [
            "com.apple.Passwords",
            "com.apple.keychainaccess",
            "com.agilebits.onepassword7",
            "com.1password.1password",
            "com.bitwarden.desktop",
            "org.keepassxc.keepassxc",
        ]
        for bundleID in bundleIDs {
            let result = classify(name: "Senhas", bundleIdentifier: bundleID)
            #expect(result.risk == .high, "Expected high risk for \(bundleID)")
            #expect(result.reasons == [.passwordManager], "Expected passwordManager reason for \(bundleID)")
        }
    }

    @Test func recognizesLocalizedInstallersByBundleID() {
        let result = classify(name: "Assistente", bundleIdentifier: "com.apple.installer")
        #expect(result.risk == .high)
        #expect(result.reasons == [.install])
    }

    @Test func bundleIDMatchIsCaseInsensitiveAndTrimmed() {
        let passwordResult = classify(name: "Cofre", bundleIdentifier: "  COM.APPLE.PASSWORDS  ")
        #expect(passwordResult.risk == .high)
        #expect(passwordResult.reasons == [.passwordManager])

        let installerResult = classify(name: "App", bundleIdentifier: "  COM.APPLE.INSTALLER\n")
        #expect(installerResult.risk == .high)
        #expect(installerResult.reasons == [.install])
    }

    @Test func bundleIDTakesPriorityOverDisplayName() {
        let passwordNamedInstaller = classify(name: "Instalador", bundleIdentifier: "com.apple.Passwords")
        #expect(passwordNamedInstaller.risk == .high)
        #expect(passwordNamedInstaller.reasons == [.passwordManager])

        let installerNamedPasswordManager = classify(name: "1Password", bundleIdentifier: "com.apple.installer")
        #expect(installerNamedPasswordManager.risk == .high)
        #expect(installerNamedPasswordManager.reasons == [.install])

        let harmlessBundleIDWithPasswordNameInAction = classify(
            name: "com.apple.Passwords",
            bundleIdentifier: "com.apple.Safari"
        )
        #expect(harmlessBundleIDWithPasswordNameInAction.risk == .low)
        #expect(harmlessBundleIDWithPasswordNameInAction.reasons.isEmpty)
    }

    @Test func fallsBackToBundleIDPassedInActionNameWhenParameterIsNilOrBlank() {
        let nilParam = classify(name: "com.apple.Passwords", bundleIdentifier: nil)
        #expect(nilParam.risk == .high)
        #expect(nilParam.reasons == [.passwordManager])

        let blankParam = classify(name: "com.apple.installer", bundleIdentifier: "   ")
        #expect(blankParam.risk == .high)
        #expect(blankParam.reasons == [.install])
    }

    @Test func unknownBundleIDStillFallsBackToDisplayNameHeuristics() {
        let passwordClone = classify(name: "1Password", bundleIdentifier: "com.example.unknown")
        #expect(passwordClone.risk == .high)
        #expect(passwordClone.reasons == [.passwordManager])

        let installerClone = classify(name: "My Installer", bundleIdentifier: "com.example.unknown")
        #expect(installerClone.risk == .high)
        #expect(installerClone.reasons == [.install])
    }

    @Test func ordinaryAppRemainsLowRisk() {
        let safari = classify(name: "Safari", bundleIdentifier: "com.apple.Safari")
        #expect(safari.risk == .low)
        #expect(safari.reasons.isEmpty)
    }
}
