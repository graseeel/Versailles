import Foundation
import Testing
@testable import VersaillesRuntime

@Suite("PrivacySettings")
struct PrivacySettingsTests {
    private func scratch() -> (UserDefaults, String) {
        let name = "PrivacySettingsTests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    @Test func theKeyIsTheOneTheSettingsScreenUses() {
        #expect(PrivacySettings.useBrowserHistoryKey == "Versailles.privacy.useBrowserHistory")
    }

    @Test func aMissingKeyMeansOn() {
        let (defaults, name) = scratch()
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(PrivacySettings.load(from: defaults).useBrowserHistory == true)
        #expect(PrivacySettings.isUsingBrowserHistory(in: defaults))
        #expect(PrivacySettings().useBrowserHistory == true)
    }

    @Test func theChoiceIsSavedAndReadBack() {
        let (defaults, name) = scratch()
        defer { defaults.removePersistentDomain(forName: name) }
        PrivacySettings(useBrowserHistory: false).save(to: defaults)
        #expect(defaults.bool(forKey: PrivacySettings.useBrowserHistoryKey) == false)
        #expect(PrivacySettings.load(from: defaults).useBrowserHistory == false)
        #expect(PrivacySettings.isUsingBrowserHistory(in: defaults) == false)
        // A value of the wrong kind falls back to the default.
        defaults.set("no", forKey: PrivacySettings.useBrowserHistoryKey)
        #expect(PrivacySettings.load(from: defaults).useBrowserHistory == true)
    }
}
