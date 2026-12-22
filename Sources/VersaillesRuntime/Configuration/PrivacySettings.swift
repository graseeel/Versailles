import Foundation

/// The "Privacidade" preferences that the rest of the app reads.
///
/// Stored in `UserDefaults` under the `Versailles.privacy.*` keys, like ``WakeSettings`` under `Versailles.wake.*`.
/// A key never written reads as its default, so an app updated from a version that had no such key behaves as
/// the default says.
public struct PrivacySettings: Hashable, Sendable {
    // MARK: Keys

    /// Whether the sites the person visits (the browsers' own history, read-only and local) may be used to open
    /// a site by its short name ("abre o X").
    public static let useBrowserHistoryKey = "Versailles.privacy.useBrowserHistory"

    // MARK: Defaults

    /// Using the browsers' history starts on.
    public static let defaultUseBrowserHistory = true

    // MARK: Values

    /// Whether the browsers' history may be read. Off: no history file is opened and nothing read before stays
    /// in memory.
    public var useBrowserHistory: Bool

    public init(useBrowserHistory: Bool = PrivacySettings.defaultUseBrowserHistory) {
        self.useBrowserHistory = useBrowserHistory
    }

    // MARK: Persistence

    /// Reads the saved choices; anything missing or unreadable falls back to its default.
    public static func load(from defaults: UserDefaults = .standard) -> PrivacySettings {
        // `object(forKey:)`, not `bool(forKey:)`: a missing key must read as the default (true).
        PrivacySettings(
            useBrowserHistory: defaults.object(forKey: useBrowserHistoryKey) as? Bool ?? defaultUseBrowserHistory
        )
    }

    /// Saves every choice.
    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(useBrowserHistory, forKey: Self.useBrowserHistoryKey)
    }

    /// Shortcut for readers that need only this choice, read fresh from `defaults` on each call so a change
    /// applies without restarting the app.
    public static func isUsingBrowserHistory(in defaults: UserDefaults = .standard) -> Bool {
        load(from: defaults).useBrowserHistory
    }
}
