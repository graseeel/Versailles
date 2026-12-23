import Foundation
import NaturalLanguage
import VersaillesCore
import VersaillesRuntime

/// Whether the recognizer wrote what was said in a language the person does not speak to this Mac. Parakeet tells its
/// 25 languages apart by itself, and a few unclear seconds of Portuguese can come out as French (use of 22/12/2026:
/// "Ouais mais c'est bon."). Such words are no request: nobody said them.
///
/// Runs once per utterance, on the final text, on this Mac.
enum HeardLanguage {
    /// The languages of the person: the two the app speaks, and every one this Mac is set to use.
    static func spoken(preferredLanguages: [String] = Locale.preferredLanguages, locale: String = SpeechLanguage.currentLocale()) -> Set<String> {
        Set((preferredLanguages + [locale, "pt", "en"]).map(code))
    }

    /// True only when it is clear: enough words (or an alphabet none of the person's languages uses), one other language
    /// nearly certain and none of the person's left. An order in the person's language that names something foreign
    /// ("toca La Vie en Rose") is theirs, whatever the name does to the count.
    static func isForeign(_ text: String, spoken: Set<String> = spoken()) -> Bool {
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        if let first = words.first,
           FastPathConfig.default.wakeWordVariants.contains(TextNormalizer.normalize(first)) { words.removeFirst() }
        let said = words.joined(separator: " ")
        guard !CalledByName.opensWithAnOrder(said) else { return false }
        let letters = said.unicodeScalars.filter(\.properties.isAlphabetic)
        guard !letters.isEmpty else { return false }
        // Up to the end of Latin Extended-B.
        let isLatin = letters.contains { $0.value < 0x250 }
        guard words.count >= 3 || !isLatin else { return false }
        return isPlainlyAnother(said, spoken: spoken)
    }

    /// The same of any number of words ("Besser sagen."), for whoever only asks whether they may be what was said.
    static func isPlainlyAnother(_ said: String, spoken: Set<String> = spoken()) -> Bool {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = heard.union(spoken).map { NLLanguage($0) }
        recognizer.processString(said)
        let guesses = recognizer.languageHypotheses(withMaximum: 5)
        let own = guesses.filter { spoken.contains(code($0.key.rawValue)) }.values.reduce(0, +)
        let other = guesses.filter { !spoken.contains(code($0.key.rawValue)) }.values.max() ?? 0
        // Short Portuguese can lean to Spanish ("aba número 2", 0.9); what is really another language comes out whole.
        return other >= 0.97 && own < 0.02
    }

    /// The languages the recognizer can write.
    private static let heard = Set(ParakeetSpeechToTextProvider.locales.map(code))

    private static func code(_ language: String) -> String {
        String(language.lowercased().prefix { $0 != "-" && $0 != "_" })
    }
}
