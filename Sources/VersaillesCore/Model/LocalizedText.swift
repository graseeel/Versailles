import Foundation

/// The rule of `appText`, for the targets below the runtime: Portuguese when it is this Mac's first language,
/// English otherwise.
package func localizedText(_ portuguese: String, _ english: String,
                           _ preferredLanguages: [String] = Locale.preferredLanguages) -> String {
    (preferredLanguages.first?.lowercased().hasPrefix("pt") ?? false) ? portuguese : english
}
