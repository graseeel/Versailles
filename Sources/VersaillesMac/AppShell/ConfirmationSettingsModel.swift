import VersaillesCore
import VersaillesRuntime

/// The page of the confirmations, on every system: its lines in order, and what each change saves.
struct ConfirmationSettingsModel {
    enum Line: Hashable {
        case category(ConfirmationCategory)
        case withoutShortcut
    }

    /// In the order shown. The one about the shortcut narrows "Enviar ou publicar", so it comes right below it.
    static let lines = ConfirmationCategory.allCases.flatMap { $0 == .sendOrPublish ? [Line.category($0), .withoutShortcut] : [.category($0)] }

    let store: any ConfirmationPreferencesStore
    private(set) var preferences = ConfirmationPreferences.default

    /// "Enviar ou publicar" already asks every time: the line below it shows as on and waits.
    var coversWithoutShortcut: Bool { preferences.asks(before: .sendOrPublish) }

    mutating func load() {
        preferences = store.load()
    }

    mutating func set(_ enabled: Bool, for category: ConfirmationCategory) {
        if enabled {
            preferences.asksBefore.insert(category)
        } else {
            preferences.asksBefore.remove(category)
        }
        store.save(preferences)
    }

    mutating func setAsksWithoutShortcut(_ enabled: Bool) {
        guard !coversWithoutShortcut else { return }
        preferences.asksWithoutShortcut = enabled
        store.save(preferences)
    }

    mutating func restore() {
        preferences = .default
        store.save(preferences)
    }
}
