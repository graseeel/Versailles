import Foundation
import Testing
@testable import VersaillesRuntime

/// A throwaway `UserDefaults` domain, so no test touches the real preferences.
private struct ScratchDefaults {
    let name = "WakeSettingsTests.\(UUID().uuidString)"

    var defaults: UserDefaults { UserDefaults(suiteName: name)! }

    func remove() {
        #if canImport(Darwin)
        defaults.removePersistentDomain(forName: name)
        #else
        for key in [WakeSettings.enabledKey, WakeSettings.phrasesKey, WakeSettings.followUpEnabledKey,
                    WakeSettings.followUpSecondsKey, WakeSettings.sensitivityKey] {
            defaults.removeObject(forKey: key)
        }
        #endif
    }
}

@Suite("WakeSettings")
struct WakeSettingsTests {
    @Test func offByDefault() {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }

        let loaded = WakeSettings.load(from: scratch.defaults, preferredLanguages: ["pt-BR"])
        #expect(loaded.isEnabled == false)
        #expect(loaded.isActive == false)
        #expect(WakeSettings().isEnabled == false)
    }

    @Test func suggestedPhrasesFollowTheSystemLanguage() {
        #expect(WakeSettings.suggestedPhrases(preferredLanguages: ["pt-BR", "en-US"]) == ["Versailles", "Oi Versailles"])
        #expect(WakeSettings.suggestedPhrases(preferredLanguages: ["pt-PT"]) == ["Versailles", "Oi Versailles"])
        #expect(WakeSettings.suggestedPhrases(preferredLanguages: ["en-GB"]) == ["Versailles", "Hey Versailles"])
        #expect(WakeSettings.suggestedPhrases(preferredLanguages: ["fr-FR"]) == ["Versailles", "Hey Versailles"])
        #expect(WakeSettings.suggestedPhrases(preferredLanguages: []) == ["Versailles", "Hey Versailles"])
        #expect(WakeSettings(preferredLanguages: ["pt-BR"]).phrases == ["Versailles", "Oi Versailles"])
    }

    @Test func recognizerLocaleFollowsTheSystemLanguage() {
        #expect(WakeSettings.recognizerLocale(language: .automatic, preferredLanguages: ["pt-BR"], region: nil) == "pt-BR")
        #expect(WakeSettings.recognizerLocale(language: .automatic, preferredLanguages: ["en-US"], region: "US") == "en-US")
        #expect(WakeSettings.recognizerLocale(language: .automatic, preferredLanguages: ["de-DE"], region: "DE") == "en-US")
    }

    @Test func choicesAreRememberedByTheNextLaunch() {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }

        var settings = WakeSettings(isEnabled: true, phrases: ["Computador", "Ei Computador"], preferredLanguages: ["pt-BR"])
        settings.followUpEnabled = false
        settings.setFollowUpSeconds(30)
        settings.sensitivity = .strict
        settings.save(to: scratch.defaults)

        // A different system language later does not replace the saved phrases.
        let loaded = WakeSettings.load(from: scratch.defaults, preferredLanguages: ["en-US"])
        #expect(loaded == settings)
        #expect(loaded.phrases == ["Computador", "Ei Computador"])
    }

    @Test func anEmptySavedListStaysEmptyAndInactive() {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }

        WakeSettings(isEnabled: true, phrases: [], preferredLanguages: ["pt-BR"]).save(to: scratch.defaults)
        let loaded = WakeSettings.load(from: scratch.defaults, preferredLanguages: ["pt-BR"])
        #expect(loaded.phrases.isEmpty)
        #expect(loaded.isEnabled)
        #expect(loaded.isActive == false)
    }

    @Test func unreadableValuesFallBackToDefaults() {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }

        scratch.defaults.set("yes", forKey: WakeSettings.enabledKey)
        scratch.defaults.set(42, forKey: WakeSettings.phrasesKey)
        scratch.defaults.set("loud", forKey: WakeSettings.sensitivityKey)
        let loaded = WakeSettings.load(from: scratch.defaults, preferredLanguages: ["pt-BR"])
        #expect(loaded.isEnabled == false)
        #expect(loaded.phrases == ["Versailles", "Oi Versailles"])
        #expect(loaded.sensitivity == .balanced)
    }

    @Test func followUpWindowIsClampedAndCanBeTurnedOff() {
        var settings = WakeSettings(followUpSeconds: 1)
        #expect(settings.followUpSeconds == WakeSettings.followUpSecondsRange.lowerBound)
        settings.setFollowUpSeconds(10_000)
        #expect(settings.followUpSeconds == WakeSettings.followUpSecondsRange.upperBound)
        settings.setFollowUpSeconds(45)
        #expect(settings.followUpDuration == .seconds(45))
        settings.followUpEnabled = false
        #expect(settings.followUpDuration == nil)
        #expect(WakeSettings().followUpDuration == .seconds(60))
    }

    @Test func phraseProblems() {
        #expect(WakeSettings.problem(with: "  ") == .empty)
        #expect(WakeSettings.problem(with: "!!") == .empty)
        #expect(WakeSettings.problem(with: "oi") == .noNameWord)
        #expect(WakeSettings.problem(with: "ok ok") == .noNameWord)
        #expect(WakeSettings.problem(with: "um dois tres quatro cinco") == .tooManyWords)
        #expect(WakeSettings.problem(with: String(repeating: "a", count: 41)) == .tooLong)
        #expect(WakeSettings.problem(with: "versailles", in: ["Versailles"]) == .duplicate)
        #expect(WakeSettings.problem(with: "Olá Versailles", in: ["ola versailles"]) == .duplicate)
        #expect(WakeSettings.problem(with: "Oi Versailles", in: ["Versailles"]) == nil)
    }

    @Test func phrasesAreCleanedAndCapped() {
        var settings = WakeSettings()
        settings.setPhrases(["  Versailles,  ", "oi", "VERSAILLES", "Oi   Versailles!", ""]
            + (1...10).map { "Nome\($0)" })
        #expect(Array(settings.phrases.prefix(2)) == ["Versailles", "Oi Versailles"])
        #expect(settings.phrases.count == WakeSettings.maximumPhrases)
    }

    @Test func settingsTextFollowsTheLanguageAndWarnsAboutTheMicrophone() {
        let pt = WakeSettingsText.explanation(preferredLanguages: ["pt-BR"], on: .mac)
        let en = WakeSettingsText.explanation(preferredLanguages: ["en-US"], on: .mac)
        #expect(pt.contains("microfone fica ligado"))
        #expect(pt.contains("ponto laranja"))
        #expect(en.contains("microphone stays on"))
        #expect(en.contains("orange dot"))
        #expect(WakeSettingsText.title(preferredLanguages: ["pt-BR"]) == "Acionar pela voz")
        for problem in [WakePhraseProblem.empty, .tooLong, .tooManyWords, .noNameWord, .duplicate] {
            #expect(!WakeSettingsText.problem(problem, preferredLanguages: ["pt-BR"]).isEmpty)
        }
    }
}
