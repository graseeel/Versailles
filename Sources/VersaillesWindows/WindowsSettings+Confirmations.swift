import Foundation
import VersaillesCore
import VersaillesRuntime

/// Confirmations: what it asks before.
extension WindowsSettings {
    func takeConfirmations(_ id: String, _ value: String) -> Taken {
        switch id {
        case "confirm.restore": confirmations.save(.default)
        case let id where id.hasPrefix("confirm."): ask(value == "1", before: ConfirmationCategory(rawValue: String(id.dropFirst("confirm.".count))))
        default: return .elsewhere
        }
        return .shown
    }

    private var confirmations: UserDefaultsConfirmationPreferencesStore { .init(defaults: defaults) }

    private func ask(_ on: Bool, before category: ConfirmationCategory?) {
        guard let category else { return }
        var preferences = confirmations.load()
        if on { preferences.asksBefore.insert(category) } else { preferences.asksBefore.remove(category) }
        confirmations.save(preferences)
    }

    // PORT: the line right below "Enviar ou publicar", for what is asked without the shortcut (`ConfirmationPreferences.asksWithoutShortcut`). It
    // is on until somebody can turn it off here. Its text says "Mac" (`ConfirmationPreferencesStrings.withoutShortcutDetails`).
    var confirmationsPage: [SettingsLine] {
        typealias Shared = ConfirmationPreferencesStrings
        let locale = OnboardingLocale.system(preferredLanguages: languages), preferences = confirmations.load()
        // Written for the Mac: its keys and its programs.
        func here(_ text: String) -> String {
            [("Cmd+W", "Ctrl+W"), ("Cmd+Q", "Alt+F4"), ("Ajustes do Sistema", "Configurações do Windows"), ("System Settings", "Windows Settings"),
             ("o app Senhas", "um gerenciador de senhas"), ("opening Passwords", "opening a password manager"),
             ("to Trash", "to the Recycle Bin"), ("the Trash", "the Recycle Bin")].reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
        }
        return [
            .page(.confirmations, title: Shared.tabTitle(locale: locale), detail: Shared.sectionFooter(locale: locale)),
            .group(Shared.sectionTitle(locale: locale)),
            .button("confirm.restore", Shared.restore(locale: locale), .link),
        ] + ConfirmationCategory.allCases.flatMap { category -> [SettingsLine] in
            [.row(here(Shared.title(category, locale: locale)), here(Shared.example(category, locale: locale))),
             .toggle("confirm.\(category.rawValue)", preferences.asks(before: category))]
        } + [
            .group(Shared.blockedTitle(locale: locale)),
            .row(Shared.blockedDetails(locale: locale), Shared.blockedFooter(locale: locale)),
        ]
    }
}
