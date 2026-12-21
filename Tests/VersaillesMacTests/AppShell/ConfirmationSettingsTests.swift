import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesMac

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
