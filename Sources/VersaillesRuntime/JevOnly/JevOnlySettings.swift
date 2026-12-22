import Foundation

/// Internal switch for the "Jev only" step loop: Jev picks each step when there is no text model.
///
/// Off by default. With it on and no text model connected, a request whose rest needs the screen is stepped by
/// one grouped Jev choice per step over options the app builds locally. Nothing about the safety gate changes:
/// every step still comes out as a planner-origin `ActionStep`.
///
/// Two ways to turn it on, because an app opened from the Dock does not see the shell's environment:
/// the environment variable `VERSAILLES_JEV_ONLY=1` (a run from a terminal or a test), or the same key as a
/// boolean preference of the app (`defaults write <bundle id> VERSAILLES_JEV_ONLY -bool YES`). The variable
/// wins when both are present.
public enum JevOnlySettings: Sendable {
    /// Name of the environment variable and of the preference.
    public static let environmentKey = "VERSAILLES_JEV_ONLY"

    public static func isEnabled(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults? = .standard
    ) -> Bool {
        if let raw = environment[environmentKey] {
            return isTruthy(raw)
        }
        switch defaults?.object(forKey: environmentKey) {
        case let flag as Bool: return flag
        case let text as String: return isTruthy(text)
        default: return false
        }
    }

    private static func isTruthy(_ raw: String) -> Bool {
        ["1", "true", "yes", "on"].contains(raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}
