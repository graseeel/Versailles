import Foundation

/// "Atualizar sozinho", and what the app remembers about updates. In `UserDefaults`, like the other preferences.
/// `UserDefaults` is documented as thread-safe.
public struct UpdateSettings: @unchecked Sendable {
    public static let automaticKey = "Versailles.updates.automatic"
    static let lastCheckKey = "Versailles.updates.lastCheck"
    static let announcedKey = "Versailles.updates.announced"
    static let updatedKey = "Versailles.updates.updatedTo"

    /// A little under a day: the system may run the daily activity early.
    static let interval: TimeInterval = 20 * 60 * 60

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// On until the person turns it off.
    public var automatic: Bool {
        get { defaults.object(forKey: Self.automaticKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.automaticKey) }
    }

    public var lastCheck: Date? {
        get { defaults.object(forKey: Self.lastCheckKey) as? Date }
        nonmutating set { defaults.set(newValue, forKey: Self.lastCheckKey) }
    }

    /// The version the person was already told about.
    public var announced: AppVersionNumber? {
        get { version(Self.announcedKey) }
        nonmutating set { defaults.set(newValue?.description, forKey: Self.announcedKey) }
    }

    /// The version this copy was just updated to, until the menu says so.
    public var updatedTo: AppVersionNumber? {
        get { version(Self.updatedKey) }
        nonmutating set { defaults.set(newValue?.description, forKey: Self.updatedKey) }
    }

    /// Once a day. A date ahead of the clock says nothing.
    public func isDue(at now: Date) -> Bool {
        guard let lastCheck, lastCheck <= now else { return true }
        return now.timeIntervalSince(lastCheck) >= Self.interval
    }

    private func version(_ key: String) -> AppVersionNumber? { defaults.string(forKey: key).flatMap(AppVersionNumber.init) }
}
