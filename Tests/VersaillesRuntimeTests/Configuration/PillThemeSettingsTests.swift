import Foundation
import Testing
import VersaillesRuntime

private struct ScratchThemeDefaults {
    let name = "PillThemeSettingsTests.\(UUID().uuidString)"

    var defaults: UserDefaults { UserDefaults(suiteName: name)! }

    func remove() {
        #if canImport(Darwin)
        defaults.removePersistentDomain(forName: name)
        #else
        defaults.removeObject(forKey: PillThemeSettings.themeKey)
        #endif
    }
}

@Suite("PillThemeSettings")
struct PillThemeSettingsTests {
    @Test func defaultsToLiquidGlassWhenNothingWasSaved() {
        let scratch = ScratchThemeDefaults()
        defer { scratch.remove() }

        #expect(PillThemeSettings.themeKey == "Versailles.pillTheme")
        #expect(PillThemeSettings.defaultTheme == .liquidGlass)
        #expect(PillThemeSettings().theme == .liquidGlass)
        #expect(PillThemeSettings.load(from: scratch.defaults).theme == .liquidGlass)
    }

    @Test(arguments: PillTheme.allCases)
    func savesAndRestoresEveryTheme(theme: PillTheme) {
        let scratch = ScratchThemeDefaults()
        defer { scratch.remove() }

        PillThemeSettings(theme: theme).save(to: scratch.defaults)
        #expect(scratch.defaults.string(forKey: PillThemeSettings.themeKey) == theme.rawValue)
        #expect(PillThemeSettings.load(from: scratch.defaults) == PillThemeSettings(theme: theme))
    }

    @Test func switchingBetweenThemesOverwritesPreviousChoice() {
        let scratch = ScratchThemeDefaults()
        defer { scratch.remove() }

        PillThemeSettings(theme: .dark).save(to: scratch.defaults)
        #expect(PillThemeSettings.load(from: scratch.defaults).theme == .dark)

        PillThemeSettings(theme: .light).save(to: scratch.defaults)
        #expect(PillThemeSettings.load(from: scratch.defaults).theme == .light)

        PillThemeSettings(theme: .liquidGlass).save(to: scratch.defaults)
        #expect(PillThemeSettings.load(from: scratch.defaults).theme == .liquidGlass)
    }

    @Test func invalidOrWrongTypeStoredValuesFallBackToDefault() {
        let scratch = ScratchThemeDefaults()
        defer { scratch.remove() }

        scratch.defaults.set("unknown-theme", forKey: PillThemeSettings.themeKey)
        #expect(PillThemeSettings.load(from: scratch.defaults).theme == .liquidGlass)

        scratch.defaults.set(42, forKey: PillThemeSettings.themeKey)
        #expect(PillThemeSettings.load(from: scratch.defaults).theme == .liquidGlass)

        scratch.defaults.set(true, forKey: PillThemeSettings.themeKey)
        #expect(PillThemeSettings.load(from: scratch.defaults).theme == .liquidGlass)

        #expect(PillThemeSettings.resolve(storedRawValue: nil) == .liquidGlass)
        #expect(PillThemeSettings.resolve(storedRawValue: "") == .liquidGlass)
        #expect(PillThemeSettings.resolve(storedRawValue: "dark") == .dark)
        #expect(PillThemeSettings.resolve(storedRawValue: "light") == .light)
    }

    @Test func allThreeThemesHaveDistinctTitlesAndSummaries() {
        let themes = PillTheme.allCases
        #expect(themes == [.liquidGlass, .dark, .light])
        #expect(Set(themes.map(\.titlePtBR)).count == 3)
        #expect(Set(themes.map(\.summaryPtBR)).count == 3)
        for theme in themes {
            #expect(!theme.titlePtBR.isEmpty)
            #expect(!theme.summaryPtBR.isEmpty)
        }
    }

    @Test func codableRoundTripPreservesEveryTheme() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for theme in PillTheme.allCases {
            let data = try encoder.encode(theme)
            let decoded = try decoder.decode(PillTheme.self, from: data)
            #expect(decoded == theme)
        }
    }
}
