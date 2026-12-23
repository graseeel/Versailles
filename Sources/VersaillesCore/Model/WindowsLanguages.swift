#if os(Windows)
import Foundation

/// Foundation on Windows always answers "en-001" here, so a Portuguese app asked its questions in English. This is the
/// person's list, as on the Mac. Each module that reads it declares it again: its own comes before Foundation's.
extension Locale {
    public static var preferredLanguages: [String] { windowsLanguages }

    /// Written once, by `adoptWindowsLanguages()`, as the first thing a Windows program does. The core imports no
    /// Windows framework, so it cannot ask by itself.
    public nonisolated(unsafe) static var windowsLanguages = ["en"]
}
#endif
