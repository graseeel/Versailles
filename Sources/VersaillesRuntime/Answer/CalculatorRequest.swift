import Foundation
import VersaillesCore

/// "abre a calculadora e calcula 90 vezes 52", "quanto é 12 mais 7 na calculadora": the calculator is asked for by
/// name, so the sum is typed there, with no model. A sum the reader does not take whole stays with the model.
struct CalculatorRequest: Equatable {
    /// The name the person used, which the catalog resolves like in "abre X".
    let appName: String
    /// What goes on the keyboard: "90*52=".
    let keys: String

    private static let asking =
        #"(?:calcula|calcule|calcular|faz a conta de|faca a conta de|quanto e|quanto da|calculate|compute|what is|how much is)"#
    private static let calculator = #"(calculadora|calculator)"#
    /// "abre a calculadora e …"
    private static let opening = #"^(?:abre|abra|abrir|open)(?: a| o| the)? "# + calculator
        + #"[,.]?(?: e| and)?(?: depois| entao| then)? "# + asking + #" (.+?)(?: n[ao] (?:calculadora|calculator))?$"#
    /// "… na calculadora"
    private static let placing = "^" + asking + #" (.+?) (?:na|no|in the|on the) "# + calculator + "$"
    private static let leadIns = #"^(?:(?:versailles|por favor|pode|please)[,]? )+"#

    static func read(_ request: String, locale: String) -> CalculatorRequest? {
        let text = request
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: " .?!").union(.whitespacesAndNewlines))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacingOccurrences(of: leadIns, with: "", options: .regularExpression)
        let name: String, sum: String
        if let found = groups(opening, in: text) {
            (name, sum) = (found[0], found[1])
        } else if let found = groups(placing, in: text) {
            (sum, name) = (found[0], found[1])
        } else {
            return nil
        }
        guard let keys = SpokenArithmetic.answer("calcula " + sum, locale: locale)?.keys else { return nil }
        return CalculatorRequest(appName: name.capitalized, keys: keys)
    }

    /// The two captured groups of `pattern`, or nil.
    private static func groups(_ pattern: String, in text: String) -> [String]? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges == 3 else { return nil }
        let found = (1...2).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
        return found.count == 2 ? found : nil
    }

    /// The calculator is emptied first, so that a sum left half typed does not join this one. A shortcut also makes the
    /// loop wait for the opened app to be in front before anything is typed.
    var actions: [Action] {
        let clear = (try? KeyCombo(key: "escape")).map(Action.press)
        return [.openApplication(name: appName)] + (clear.map { [$0] } ?? []) + [.typeText(text: keys, into: .focused)]
    }
}
