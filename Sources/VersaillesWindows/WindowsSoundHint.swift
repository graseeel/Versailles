import Foundation
import VersaillesCore
import VersaillesRuntime

/// V41: when sound made the open conversation set words aside, a short line tells how to be heard.
/// The decision is the Mac's `HeardVoice.hintOverSound`; the shortcut is the way this computer offers instead of its name.
enum WindowsSoundHint {
    static let duration: Duration = .seconds(2)

    static func text(for words: String, fastPath: FastPathEngine, locale: String, shortcut: String,
                     preferredLanguages: [String] = Locale.preferredLanguages, lastActionLine: String? = nil) -> String? {
        guard HeardVoice.hintOverSound(for: words, fastPath: fastPath, locale: locale, phrases: [shortcut],
                                      preferredLanguages: preferredLanguages, lastActionLine: lastActionLine) != nil else { return nil }
        return appText("Com som tocando, segure o atalho para falar", "While sound is playing, hold the shortcut to speak",
                       preferredLanguages: preferredLanguages)
    }

    /// The saved shortcut, or the first factory one. Another program may have taken it; the hint still names the way to try.
    static func shortcutName(preferredLanguages: [String] = Locale.preferredLanguages,
                             defaults: UserDefaults = .standard) -> String {
        let shortcut = defaults.string(forKey: WindowsShortcut.defaultsKey).flatMap(WindowsShortcut.init) ?? WindowsShortcut.factory[0]
        return shortcut.names(preferredLanguages).joined(separator: "+")
    }
}
