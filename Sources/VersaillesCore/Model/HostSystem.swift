/// The system a rule speaks of.
///
/// What differs from one to the other (a key, an app, a folder, a word) is data, not an `#if` in the middle of a rule: the
/// rule takes `on system: HostSystem = .current` and looks it up, so the tests check both systems on either machine. `#if`
/// is only for what does not compile on the other.
public enum HostSystem: String, CaseIterable, Sendable {
    case mac, windows, linux

    /// The one this build runs on. Linux follows the Mac wherever nothing says otherwise.
    public static var current: HostSystem {
        #if os(Windows)
        return .windows
        #elseif os(Linux)
        return .linux
        #else
        return .mac
        #endif
    }
}
