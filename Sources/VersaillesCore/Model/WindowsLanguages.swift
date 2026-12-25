#if os(Windows) || os(Linux)
import Foundation

/// Foundation on Windows always answers "en-001" here, so a Portuguese app asked its questions in English. This is the
/// person's list, as on the Mac. Each module that reads it declares it again: its own comes before Foundation's.
extension Locale {
    public static var preferredLanguages: [String] { windowsLanguages }

    /// Written once, by `adoptWindowsLanguages()`, as the first thing a Windows program does. The core imports no
    /// Windows framework, so it cannot ask by itself.
    #if os(Windows)
    public nonisolated(unsafe) static var windowsLanguages = ["en"]
    #else
    /// Foundation does not look at them on Linux either. There they are in the environment every program receives.
    public static let windowsLanguages = languages(in: ProcessInfo.processInfo.environment)

    /// `LANGUAGE=pt_BR:pt:en` is a list; the others name one language each, with its alphabet: `pt_BR.UTF-8`.
    package static func languages(in environment: [String: String]) -> [String] {
        let one = ["LC_ALL", "LC_MESSAGES", "LANG"].lazy.compactMap { environment[$0] }.first { !$0.isEmpty } ?? ""
        // The plain language of the machine rules over the list.
        guard !["", "C", "POSIX"].contains(one.prefix { $0 != "." }) else { return ["en"] }
        return ((environment["LANGUAGE"] ?? "").split(separator: ":").map(String.init) + [one])
            .map { $0.prefix { $0 != "." && $0 != "@" }.replacingOccurrences(of: "_", with: "-") }
            .reduce(into: []) { if !$1.isEmpty, !$0.contains($1) { $0.append($1) } }
    }
    #endif
}
#endif
