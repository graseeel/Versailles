import Foundation

/// Deterministic local normalization (fastpath.md §4): case, accents, punctuation,
/// spaces, leading articles, and number words. The original text is preserved by
/// callers for literal `type` payloads and logging.
public enum TextNormalizer: Sendable {
    /// Normalizes for comparison: lowercase, de-accented (NFD minus diacritics),
    /// punctuation becomes spacing, whitespace collapses. Also rewrites number
    /// words (pt-BR/en) to digits.
    public static func normalize(_ text: String) -> String {
        guard let plain = plainText(text) else { return normalizeAnyText(text) }
        return plain.hasNumberWords ? normalizeNumberWords(plain.text) : plain.text
    }

    /// `normalize` for any text at all, one step after the other. `plainText` gives the same for the letters it knows.
    static func normalizeAnyText(_ text: String) -> String {
        normalizeNumberWords(lettersOnly(text).split(separator: " ").joined(separator: " "))
    }

    /// Lowercase, without accents, and a space for everything that is no letter or number.
    private static func lettersOnly(_ text: String) -> String {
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
        return result
    }

    /// The UTF-8 of what `lettersOnly` makes of each scalar up to U+024F (Latin, with its accents) and of the dashes, quotes, bullet and
    /// ellipsis around U+2010, asked of `lettersOnly` itself. None of them changes with what is beside it. 0: not known here.
    private static let plainScalars: [UInt16] = (UInt32(0)..<UInt32(plainCount)).map { index in
        let value = index < latinCount ? index : index - latinCount + firstPunctuation
        guard let scalar = Unicode.Scalar(value) else { return 0 }
        let bytes = Array(lettersOnly(String(scalar)).utf8), length = String(scalar).utf8.count
        // The text never gets longer: what is written fits in the room of what was read.
        guard bytes.count <= length, let first = bytes.first, bytes.count <= 2 else { return 0 }
        return bytes.count == 1 ? UInt16(first) : UInt16(first) << 8 | UInt16(bytes[1])
    }
    private static let latinCount: UInt32 = 0x250, firstPunctuation: UInt32 = 0x2010, plainCount = 0x250 + 0x18

    /// Every word that `normalizeNumberWords` changes, and for each first letter a bit for each length they have, which tells most other
    /// words from them with no lookup.
    private static let numberWords = Set(singles.keys).union(["cem", "hundred", "thousand"])
    private static let numberWordLengths: [UInt32] = numberWords.reduce(into: [UInt32](repeating: 0, count: 256)) { lengths, word in
        if let first = word.utf8.first { lengths[Int(first)] |= 1 << UInt32(word.utf8.count) }
    }

    /// `text` lowercase, without accents, its words one space apart, in one pass; nil when it has a letter or a sign that is not in
    /// `plainScalars`. It is most of the time that reading a request takes, and Portuguese and English need no more than this.
    static func plainText(_ text: String) -> (text: String, hasNumberWords: Bool)? {
        var text = text, isKnown = true, hasNumberWords = false
        let plain = text.withUTF8 { said in
            plainScalars.withUnsafeBufferPointer { scalars in
                numberWordLengths.withUnsafeBufferPointer { lengths in
                    String(unsafeUninitializedCapacity: said.count) { written in
                        var read = 0, end = 0, start = 0
                        func isNumberWord() -> Bool {
                            end - start < 32 && lengths[Int(written[start])] & 1 << UInt32(end - start) != 0
                                && numberWords.contains(String(decoding: UnsafeBufferPointer(rebasing: written[start..<end]), as: UTF8.self))
                        }
                        while read < said.count {
                            let first = said[read]
                            var index = Int(first)
                            if first < 0x80 {
                                read += 1
                            } else if first < 0xE0 {
                                index = Int(first & 0x1F) << 6 | Int(said[read + 1] & 0x3F)
                                // Past these letters come the signs in the table, not the next letters.
                                if index >= Int(latinCount) { index = scalars.count }
                                read += 2
                            } else if first == 0xE2, said[read + 1] == 0x80, (0x90..<0xA8).contains(said[read + 2]) {
                                index = Int(latinCount) + Int(said[read + 2] - 0x90)
                                read += 3
                            } else {
                                index = scalars.count
                            }
                            guard index < scalars.count, scalars[index] != 0 else { isKnown = false; return 0 }
                            let scalar = scalars[index]
                            if scalar == 0x20 {
                                guard end > start else { continue }
                                hasNumberWords = hasNumberWords || isNumberWord()
                                written[end] = 0x20
                                end += 1
                                start = end
                            } else {
                                if scalar > 0xFF {
                                    written[end] = UInt8(scalar >> 8)
                                    end += 1
                                }
                                written[end] = UInt8(scalar & 0xFF)
                                end += 1
                            }
                        }
                        if end > start {
                            hasNumberWords = hasNumberWords || isNumberWord()
                            return end
                        }
                        // The space after the last word.
                        return max(0, end - 1)
                    }
                }
            }
        }
        return isKnown ? (plain, hasNumberWords) : nil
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
