import Foundation

/// The line under the typing field that teaches how to talk. A tap of the shortcut opens that field, and nothing else in
/// it says that holding the same keys listens. It leaves for good with the first request said with the shortcut.
public enum TalkHint {
    public static let learnedKey = "Versailles.typing.talkedWithShortcut"

    /// Nil without a shortcut that listens, or once the person has talked with it.
    public static func line(shortcut: String?, defaults: UserDefaults = .standard,
                            preferredLanguages: [String] = Locale.preferredLanguages) -> String? {
        guard let shortcut, !defaults.bool(forKey: learnedKey) else { return nil }
        return appText("Segure \(shortcut) para falar", "Hold \(shortcut) to talk", preferredLanguages: preferredLanguages)
    }

    public static func learned(defaults: UserDefaults = .standard) {
        if !defaults.bool(forKey: learnedKey) { defaults.set(true, forKey: learnedKey) }
    }
}
