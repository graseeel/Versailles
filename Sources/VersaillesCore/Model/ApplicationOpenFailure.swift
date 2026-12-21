import Foundation

/// Why opening an application failed, and the sentence the person reads about it.
///
/// The executor and the macOS adapter report failures as technical English strings. Those never
/// reach the pill: `userMessage(appName:reason:)` turns the ones about opening an app into a short,
/// clear sentence in Portuguese, so a failed "abre o <app>" says what happened.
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
    public static func userMessage(appName: String, reason: String) -> String? {
        let name = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = name.isEmpty ? "esse app" : "o app \(name)"
        if reason.hasPrefix(notFoundPrefix) || reason.hasPrefix(unresolvedPrefix) {
            return name.isEmpty ? "Não achei esse app." : "Não achei o app \(name)."
        }
        if reason.hasPrefix(launchFailedPrefix) {
            return "Achei \(label), mas o macOS não deixou abrir."
        }
        return nil
    }
}
