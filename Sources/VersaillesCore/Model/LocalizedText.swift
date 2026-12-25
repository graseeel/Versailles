import Foundation

/// The rule of `appText`, for the targets below the runtime: Portuguese when it is this Mac's first language,
/// English otherwise.
package func localizedText(_ portuguese: String, _ english: String,
                           _ preferredLanguages: [String] = Locale.preferredLanguages) -> String {
    (preferredLanguages.first?.lowercased().hasPrefix("pt") ?? false) ? portuguese : english
}

/// What the person calls this computer, its system and the browser it comes with, for the texts every system shows.
package enum SystemNames {
    #if os(Windows)
    package static let system = "Windows", computer = "PC", browser = "Edge"
    #elseif os(Linux)
    package static let system = "Linux", computer = "PC", browser = "Firefox"
    #else
    package static let system = "macOS", computer = "Mac", browser = "Safari"
    #endif
}
