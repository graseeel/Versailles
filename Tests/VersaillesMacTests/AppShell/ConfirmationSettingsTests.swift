import Testing
import VersaillesCore
import VersaillesRuntime
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

struct ConfirmationSettingsTests {
    @Test func savesOnlyTheChangedCategory() {
        let store = InMemoryConfirmationPreferencesStore(.init(asksBefore: []))
        var model = ConfirmationSettingsModel(store: store)
        model.load()
        #expect(model.preferences.asksBefore.isEmpty)
        var expected = Set<ConfirmationCategory>()
        for category in ConfirmationCategory.allCases {
            model.set(true, for: category)
            expected.insert(category)
            #expect(store.load().asksBefore == expected)
            #expect(model.preferences == store.load())
        }
        model.set(false, for: .payOrBuy)
        expected.remove(.payOrBuy)
        #expect(store.load().asksBefore == expected)
    }

    @Test func theQuestionWithoutTheShortcutIsSavedAlone() {
        let store = InMemoryConfirmationPreferencesStore()
        var model = ConfirmationSettingsModel(store: store)
        model.load()
        #expect(model.preferences.asksWithoutShortcut)
        model.setAsksWithoutShortcut(false)
        #expect(!store.load().asksWithoutShortcut && store.load().asksBefore == ConfirmationPreferences.default.asksBefore)
        // Another choice does not turn it on again, and restoring does.
        model.set(true, for: .payOrBuy)
        #expect(!store.load().asksWithoutShortcut && store.load().asks(before: .payOrBuy))
        #expect(model.preferences != .default)
        model.restore()
        #expect(store.load() == .default && store.load().asksWithoutShortcut)
    }

    @Test func theLineAboutTheShortcutIsRightBelowTheOneItNarrows() throws {
        let lines = ConfirmationSettingsModel.lines
        let place = try #require(lines.firstIndex(of: .category(.sendOrPublish)))
        #expect(lines[place + 1] == .withoutShortcut)
        #expect(lines.filter { $0 != .withoutShortcut } == ConfirmationCategory.allCases.map { .category($0) })
    }

    @Test(arguments: [true, false])
    func askingBeforeEverySendHoldsTheLineBelow(chosen: Bool) {
        let store = InMemoryConfirmationPreferencesStore(.init(asksBefore: [.payOrBuy], asksWithoutShortcut: chosen))
        var model = ConfirmationSettingsModel(store: store)
        model.load()
        #expect(!model.coversWithoutShortcut && model.preferences.asksWhenSaidWithoutShortcut == chosen)

        model.set(true, for: .sendOrPublish)
        #expect(model.coversWithoutShortcut && model.preferences.asksWhenSaidWithoutShortcut)
        for touched in [true, false] { model.setAsksWithoutShortcut(touched) }
        #expect(model.preferences.asksWhenSaidWithoutShortcut)

        // Turned off again, what the person had chosen is still there.
        model.set(false, for: .sendOrPublish)
        #expect(!model.coversWithoutShortcut && model.preferences.asksWhenSaidWithoutShortcut == chosen)
        #expect(store.load() == .init(asksBefore: [.payOrBuy], asksWithoutShortcut: chosen))
    }

    @Test func reloadsAndRestoresDefaults() {
        let store = InMemoryConfirmationPreferencesStore()
        var model = ConfirmationSettingsModel(store: store)
        model.load()
        store.save(.init(asksBefore: [.copyAndPaste]))
        model.load()
        #expect(model.preferences.asksBefore == [.copyAndPaste])
        model.restore()
        #expect(model.preferences == .default)
        #expect(store.load() == .default)
    }
}
