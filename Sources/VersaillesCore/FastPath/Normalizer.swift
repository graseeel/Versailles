import Foundation

/// Deterministic local normalization (fastpath.md §4): case, accents, punctuation,
/// spaces, leading articles, and number words. The original text is preserved by
/// callers for literal `type` payloads and logging.
public enum TextNormalizer: Sendable {
    /// Normalizes for comparison: lowercase, de-accented (NFD minus diacritics),
    /// punctuation becomes spacing, whitespace collapses. Also rewrites number
    /// words (pt-BR/en) to digits.
    public static func normalize(_ text: String) -> String {
        let lowered = text.lowercased()
        let decomposed = lowered.decomposedStringWithCanonicalMapping
        var scalars = String.UnicodeScalarView()
        for scalar in decomposed.unicodeScalars where scalar.properties.generalCategory != .nonspacingMark {
            scalars.append(scalar)
        }
        let deaccented = String(scalars)
        var result = ""
        result.reserveCapacity(deaccented.count)
        for character in deaccented {
            if character.isLetter || character.isNumber {
                result.append(character)
            } else {
                result.append(" ")
            }
        }
        let collapsed = result.split(separator: " ").joined(separator: " ")
        return normalizeNumberWords(collapsed)
    }

    /// Kept: built again for every text, it was most of the time a text took.
    private static let singles: [String: Int] = [
        "zero": 0, "dois": 2, "duas": 2, "tres": 3, "treis": 3,
        "quatro": 4, "cinco": 5, "seis": 6, "sete": 7, "oito": 8, "nove": 9,
        "dez": 10, "onze": 11, "doze": 12, "treze": 13, "quatorze": 14, "quinze": 15,
        "dezesseis": 16, "dezessete": 17, "dezoito": 18, "dezenove": 19, "vinte": 20,
        "trinta": 30, "quarenta": 40, "cinquenta": 50, "sessenta": 60,
        "setenta": 70, "oitenta": 80, "noventa": 90,
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
        "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12,
        "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
        "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20,
        "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70,
        "eighty": 80, "ninety": 90
    ]

    /// Rewrites number words to digits (pt-BR one..twenty/thirty..hundred, en
    /// one..twenty/tens/hundred/thousand compounds).
    public static func normalizeNumberWords(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        let words = text.split(separator: " ").map(String.init)
        var out: [String] = []
        var i = 0
        while i < words.count {
            let word = words[i]
            // "X hundred [and] [Y]" / "X thousand ..." compounding; pt "cem" = 100.
            if word == "cem" {
                out.append("100"); i += 1; continue
            }
            if (word == "hundred" || word == "thousand") && !out.isEmpty, let last = Int(out.last ?? "") {
                let multiplier = word == "hundred" ? 100 : 1000
                out[out.count - 1] = String(last * multiplier)
                i += 1
                if i < words.count, words[i] == "and" { i += 1 }
                continue
            }
            if let value = singles[word] {
                // pt-BR tens+units: "vinte e um" / en "twenty one".
                if (21...99).contains(value), value % 10 == 0 {
                    var j = i + 1
                    if j < words.count, words[j] == "e" || words[j] == "and" { j += 1 }
                    if j < words.count, let unit = singles[words[j]], unit >= 1, unit <= 9 {
                        out.append(String(value + unit)); i = j + 1; continue
                    }
                }
                out.append(String(value)); i += 1; continue
            }
            out.append(word); i += 1
        }
        return out.joined(separator: " ")
    }

    /// Removes one leading article (o/a/os/as/um/uma/the/an) from a normalized phrase.
    public static func stripLeadingArticle(_ normalized: String) -> String {
        let articles: Set<String> = ["o", "a", "os", "as", "um", "uma", "the", "an"]
        let words = normalized.split(separator: " ").map(String.init)
        guard let first = words.first, articles.contains(first), words.count > 1 else { return normalized }
        return words.dropFirst().joined(separator: " ")
    }

    /// Splits a normalized string into words.
    public static func words(_ normalized: String) -> [String] {
        normalized.split(separator: " ").map(String.init)
    }
}
