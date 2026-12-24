import Foundation

/// Why opening an application failed, and the sentence the person reads about it.
///
/// The executor and the macOS adapter report failures as technical English strings. Those never
/// reach the pill: `userMessage(appName:reason:)` turns the ones about opening an app into a short,
/// clear sentence in the person's language, so a failed "abre o <app>" says what happened.
public enum ApplicationOpenFailure: Sendable {
    public static let notFoundPrefix = "Application not found: "
    public static let unresolvedPrefix = "Application identity is unresolved or ambiguous: "
    public static let launchFailedPrefix = "Failed to open application "

    public static func notFoundReason(_ name: String) -> String { notFoundPrefix + name }
    public static func unresolvedReason(_ name: String) -> String { unresolvedPrefix + name }
    public static func launchFailedReason(_ name: String, detail: String) -> String {
        "\(launchFailedPrefix)'\(name)': \(detail)"
    }

    /// The pill sentence for a failed `.openApplication` step, or nil when `reason` is about something else.
    public static func userMessage(
        appName: String, reason: String, preferredLanguages languages: [String] = Locale.preferredLanguages
    ) -> String? {
        let name = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        if reason.hasPrefix(notFoundPrefix) || reason.hasPrefix(unresolvedPrefix) {
            return name.isEmpty
                ? localizedText("Não achei esse app.", "I couldn't find that app.", languages)
                : localizedText("Não achei o app \(name).", "I couldn't find the app \(name).", languages)
        }
        if reason.hasPrefix(launchFailedPrefix) {
            return name.isEmpty
                ? localizedText(
                    "Achei esse app, mas o \(SystemNames.system) não deixou abrir.", "I found that app, but \(SystemNames.system) didn't let it open.", languages)
                : localizedText(
                    "Achei o app \(name), mas o \(SystemNames.system) não deixou abrir.",
                    "I found the app \(name), but \(SystemNames.system) didn't let it open.", languages)
        }
        return nil
    }
}
