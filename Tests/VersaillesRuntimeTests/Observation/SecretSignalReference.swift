import Foundation
@testable import VersaillesRuntime

/// The search for the signs of a secret written the plain way: every sign compared, letter by letter, with every text. It
/// is what `ObservationValuePolicy` has to answer, whatever it does to answer sooner (`SecretSignalEquivalenceTests`).
/// The lists are the ones of the policy; a rule changed there on purpose changes here too.
enum SecretSignalReference {
    private static let phrasesByFirstToken: [String: [[String]]] = {
        var table: [String: [[String]]] = [:]
        for phrase in ObservationValuePolicy.latinSecretPhrases {
            let tokens = phrase.split(separator: " ").map(String.init)
            guard let first = tokens.first else { continue }
            table[first, default: []].append(tokens)
        }
        return table
    }()

    private static let compactedPhraseTokens: Set<String> = {
        var set: Set<String> = []
        for phrase in ObservationValuePolicy.latinSecretPhrases {
            let joined = phrase.split(separator: " ").joined()
            if !joined.isEmpty {
                set.insert(joined)
            }
        }
        return set
    }()

    static func containsSecretSignal(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        return containsSecretSignal(normalizeForComparison(text))
    }

    private static func containsSecretSignal(_ normalized: NormalizedLabel) -> Bool {
        if let nonLatin = normalized.nonLatinLowercased {
            if ObservationValuePolicy.secretEmojiMarkers.contains(where: { nonLatin.contains($0) }) {
                return true
            }
            if ObservationValuePolicy.nonLatinSecretSubstrings.contains(where: { nonLatin.contains($0) }) {
                return true
            }
        }

        if ObservationValuePolicy.latinStrongSubstrings.contains(where: { normalized.latinFolded.contains($0) }) {
            return true
        }

        let compacted = compactIsolatedLetters(normalized.latinFolded)
        if let compacted, ObservationValuePolicy.latinStrongSubstrings.contains(where: { compacted.contains($0) }) {
            return true
        }

        if matchesLatinTokens(in: normalized.latinSource) {
            return true
        }
        if let compacted, matchesLatinTokens(in: compacted) {
            return true
        }

        return false
    }

    private static func matchesLatinTokens(in text: String) -> Bool {
        let tokens = extractLatinTokens(from: text)
        guard !tokens.isEmpty else { return false }

        for token in tokens {
            if ObservationValuePolicy.latinSecretTokens.contains(token) || compactedPhraseTokens.contains(token) {
                return true
            }
        }

        for start in 0..<tokens.count {
            guard let candidates = phrasesByFirstToken[tokens[start]] else { continue }
            for phraseTokens in candidates where start + phraseTokens.count <= tokens.count {
                var matched = true
                for offset in 1..<phraseTokens.count where tokens[start + offset] != phraseTokens[offset] {
                    matched = false
                    break
                }
                if matched {
                    return true
                }
            }
        }

        return false
    }

    private struct NormalizedLabel {
        /// NFKC + format controls (`Cf` / soft hyphen / Arabic diacritics & tatweel) stripped +
        /// Arabic alef folded + lowercased, preserving original non-Latin scripts for emoji and
        /// `ObservationValuePolicy.nonLatinSecretSubstrings` matching. `nil` on the pure-ASCII fast path.
        let nonLatinLowercased: String?
        /// NFKC + format controls stripped with conservative Cyrillic/Greek homoglyph folding,
        /// preserving letter case for camelCase Latin tokenization.
        let latinSource: String
        /// `latinSource` folded for case and diacritics and lowercased.
        let latinFolded: String
    }

    private static func foldForLatin(_ text: String) -> String {
        if text.utf8.allSatisfy({ $0 < 0x80 }) {
            return text.lowercased()
        }
        return text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
    }

    private static let arabicAlef: Unicode.Scalar = "\u{0627}"

    /// Unified normalization executed before both Latin and non-Latin matching (OBS2f):
    /// 1. NFKC compatibility mapping (e.g., halfwidth katakana, fullwidth/math Latin);
    /// 2. strip all Unicode format controls (`Cf`, including U+00AD, U+200B–U+200F,
    ///    U+202A–U+202E, U+2060–U+2064, U+2066–U+2069, U+FEFF) plus Arabic tatweel/diacritics;
    /// 3. fold Arabic alef forms (`أ إ آ ٱ` -> `ا`);
    /// 4. keep the script-faithful lowercased text for non-Latin/emoji matching;
    /// 5. conservatively fold common Cyrillic/Greek lookalike homoglyphs into Latin, then fold
    ///    case and diacritics for Latin matching.
    private static func normalizeForComparison(_ text: String) -> NormalizedLabel {
        if text.utf8.allSatisfy({ $0 < 0x80 }) {
            return NormalizedLabel(
                nonLatinLowercased: nil,
                latinSource: text,
                latinFolded: text.lowercased()
            )
        }

        let compatibility = text.precomposedStringWithCompatibilityMapping
        var nonLatinScalars: [Unicode.Scalar] = []
        var latinScalars: [Unicode.Scalar] = []
        nonLatinScalars.reserveCapacity(compatibility.unicodeScalars.count)
        latinScalars.reserveCapacity(compatibility.unicodeScalars.count)

        for scalar in compatibility.unicodeScalars {
            let v = scalar.value
            if isStrippedFormatOrDiacritic(scalar, value: v) {
                continue
            }
            if v == 0x0622 || v == 0x0623 || v == 0x0625 || v == 0x0671 {
                nonLatinScalars.append(arabicAlef)
                latinScalars.append(arabicAlef)
                continue
            }
            nonLatinScalars.append(scalar)
            latinScalars.append(foldHomoglyphToLatin(scalar))
        }

        let nonLatinLowercased = String(String.UnicodeScalarView(nonLatinScalars)).lowercased()
        let latinSource = String(String.UnicodeScalarView(latinScalars))
        let latinFolded = foldForLatin(latinSource)

        return NormalizedLabel(
            nonLatinLowercased: nonLatinLowercased,
            latinSource: latinSource,
            latinFolded: latinFolded
        )
    }

    private static func isStrippedFormatOrDiacritic(_ scalar: Unicode.Scalar, value v: UInt32) -> Bool {
        // Explicit cover for all requested Cf controls (soft hyphen, ZW*, bidi, joiners, isolates,
        // BOM), plus general category `.format` to catch the full Unicode Cf category.
        if v == 0x00AD
            || (v >= 0x200B && v <= 0x200F)
            || (v >= 0x202A && v <= 0x202E)
            || (v >= 0x2060 && v <= 0x2064)
            || (v >= 0x2066 && v <= 0x2069)
            || v == 0xFEFF
            || scalar.properties.generalCategory == .format
        {
            return true
        }
        // Arabic tatweel, harakat/diacritics, superscript alef, and Quranic combining marks.
        return v == 0x0640
            || (v >= 0x064B && v <= 0x065F)
            || v == 0x0670
            || (v >= 0x06D6 && v <= 0x06ED)
    }

    /// Conservatively folds Cyrillic and Greek homoglyphs commonly substituted inside Latin labels:
    /// а→a, е→e, о→o, р→p, с→c, у→y, х→x, ѕ→s, і→i, ј→j, ο→o, ρ→p, α→a (plus uppercase forms).
    private static func foldHomoglyphToLatin(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        switch scalar.value {
        // Cyrillic lowercase
        case 0x0430: return "a" // а
        case 0x0435: return "e" // е
        case 0x043E: return "o" // о
        case 0x0440: return "p" // р
        case 0x0441: return "c" // с
        case 0x0443: return "y" // у
        case 0x0445: return "x" // х
        case 0x0455: return "s" // ѕ
        case 0x0456: return "i" // і
        case 0x0458: return "j" // ј
        // Cyrillic uppercase
        case 0x0410: return "A" // А
        case 0x0415: return "E" // Е
        case 0x041E: return "O" // О
        case 0x0420: return "P" // Р
        case 0x0421: return "C" // С
        case 0x0423: return "Y" // У
        case 0x0425: return "X" // Х
        case 0x0405: return "S" // Ѕ
        case 0x0406: return "I" // І
        case 0x0408: return "J" // Ј
        // Greek lowercase
        case 0x03B1: return "a" // α
        case 0x03BF: return "o" // ο
        case 0x03C1: return "p" // ρ
        // Greek uppercase
        case 0x0391: return "A" // Α
        case 0x039F: return "O" // Ο
        case 0x03A1: return "P" // Ρ
        default: return scalar
        }
    }

    /// Produces a secondary form where runs of two or more isolated single letters (or digits)
    /// separated only by whitespace, dot, hyphen, or underscore are collapsed into one word
    /// (e.g., `p a s s w o r d` -> `password`, `c.v.v` -> `cvv`, `m o t  d e  p a s s e` ->
    /// `motdepasse`). Multi-letter words (e.g. `e-mail`, `passageiros`, `passport`) are left
    /// intact. Returns `nil` when nothing collapsed.
    private static func compactIsolatedLetters(_ text: String) -> String? {
        let scalars = Array(text.unicodeScalars)
        let count = scalars.count
        guard count >= 3 else { return nil }

        // Fast reject: there must be at least one candidate separator before scanning segments.
        var hasSeparator = false
        for scalar in scalars where isCompactSeparator(scalar) {
            hasSeparator = true
            break
        }
        guard hasSeparator else { return nil }

        struct Segment {
            let start: Int
            let end: Int
            let isWord: Bool
            let isSingleChar: Bool
        }

        var segments: [Segment] = []
        var i = 0
        var singleCharCount = 0
        while i < count {
            let s = scalars[i]
            if isCompactChar(s) {
                let start = i
                i += 1
                while i < count && isCompactChar(scalars[i]) {
                    i += 1
                }
                let single = (i - start) == 1
                if single { singleCharCount += 1 }
                segments.append(Segment(start: start, end: i, isWord: true, isSingleChar: single))
            } else {
                let start = i
                i += 1
                while i < count && !isCompactChar(scalars[i]) {
                    i += 1
                }
                segments.append(Segment(start: start, end: i, isWord: false, isSingleChar: false))
            }
        }
        guard singleCharCount >= 2 else { return nil }

        func isAllCompactSeparators(_ seg: Segment) -> Bool {
            for idx in seg.start..<seg.end where !isCompactSeparator(scalars[idx]) {
                return false
            }
            return true
        }

        var didCollapse = false
        var output: [Unicode.Scalar] = []
        output.reserveCapacity(count)

        var segIndex = 0
        while segIndex < segments.count {
            let seg = segments[segIndex]
            if seg.isWord && seg.isSingleChar {
                var endSeg = segIndex
                while endSeg + 2 < segments.count,
                      !segments[endSeg + 1].isWord,
                      isAllCompactSeparators(segments[endSeg + 1]),
                      segments[endSeg + 2].isWord,
                      segments[endSeg + 2].isSingleChar
                {
                    endSeg += 2
                }
                if endSeg > segIndex {
                    didCollapse = true
                    var cursor = segIndex
                    while cursor <= endSeg {
                        output.append(scalars[segments[cursor].start])
                        cursor += 2
                    }
                    segIndex = endSeg + 1
                    continue
                }
            }
            output.append(contentsOf: scalars[seg.start..<seg.end])
            segIndex += 1
        }

        guard didCollapse else { return nil }
        return String(String.UnicodeScalarView(output))
    }

    private static func isCompactChar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (v >= 0x30 && v <= 0x39) || scalar.properties.isAlphabetic
    }

    private static func isCompactSeparator(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return v == 0x20 || v == 0x2E || v == 0x2D || v == 0x5F || v == 0x09 || scalar.properties.isWhitespace
    }

    /// Splits text into lowercased, diacritic-folded alphanumeric tokens, also splitting camelCase
    /// (`userPassword` -> `user`, `password`) and letter/digit boundaries (`Password123` -> `password`, `123`)
    /// while preserving common digit-prefixed tokens such as `2fa`.
    private static func extractLatinTokens(from text: String) -> [String] {
        var rawTokens: [String] = []
        var current = ""

        func flush() {
            guard !current.isEmpty else { return }
            rawTokens.append(current)
            current = ""
        }

        var prevWasLower = false
        var prevWasLetter = false
        var prevWasDigit = false

        for scalar in text.unicodeScalars {
            let v = scalar.value
            let isDigit = v >= 0x30 && v <= 0x39
            let isASCIIOrLatinLetter = !isDigit && ((v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) || (v >= 0xC0 && v < 0x0250 && scalar.properties.isAlphabetic))
            if isASCIIOrLatinLetter {
                let isUpper = (v >= 0x41 && v <= 0x5A) || (v >= 0xC0 && scalar.properties.isUppercase)
                if (prevWasLower && isUpper) || prevWasDigit {
                    flush()
                }
                current.unicodeScalars.append(scalar)
                prevWasLower = !isUpper
                prevWasLetter = true
                prevWasDigit = false
            } else if isDigit {
                if prevWasLetter {
                    flush()
                }
                current.unicodeScalars.append(scalar)
                prevWasLower = false
                prevWasLetter = false
                prevWasDigit = true
            } else {
                flush()
                prevWasLower = false
                prevWasLetter = false
                prevWasDigit = false
            }
        }
        flush()

        var result: [String] = []
        result.reserveCapacity(rawTokens.count)
        var idx = 0
        while idx < rawTokens.count {
            let foldedToken = foldForLatin(rawTokens[idx])
            if foldedToken == "2", idx + 1 < rawTokens.count, foldForLatin(rawTokens[idx + 1]) == "fa" {
                result.append("2fa")
                idx += 2
                continue
            }
            if !foldedToken.isEmpty {
                result.append(foldedToken)
            }
            idx += 1
        }
        return result
    }
}

/// The same numbers on every run.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Texts for the two searches to answer alike.
enum SecretTexts {
    typealias Policy = ObservationValuePolicy

    /// Every word of every list.
    static let signs: [String] = Policy.secretEmojiMarkers + Policy.nonLatinSecretSubstrings + Policy.latinStrongSubstrings
        + Policy.latinSecretPhrases + Policy.latinSecretTokens.sorted()

    /// Ways to write a word that a person reads the same, or nearly.
    enum Disguise: String, CaseIterable, Sendable {
        case none, upperCase, decomposed, decomposedApart, accents, markAfter, skinTone, variationSelector
        case zeroWidthSpaces, joiners, softHyphens, spaces, dots, hyphens, underscores
        case lookAlikes, fullWidth, arabicMarks, doubledLetter, missingLetter

        func apply(to word: String) -> String {
            func between(_ separator: String) -> String { word.map(String.init).joined(separator: separator) }
            func afterEach(_ mark: String) -> String { word.map { "\($0)\(mark)" }.joined() }
            func eachScalar(_ change: (Unicode.Scalar) -> Unicode.Scalar) -> String {
                var changed = String.UnicodeScalarView()
                for scalar in word.unicodeScalars { changed.append(change(scalar)) }
                return String(changed)
            }
            switch self {
            case .none: return word
            case .upperCase: return word.uppercased()
            case .decomposed: return word.decomposedStringWithCanonicalMapping
            // What is stripped keeps the marks from joining their letters again.
            case .decomposedApart:
                return word.decomposedStringWithCanonicalMapping.unicodeScalars.map { String($0) }.joined(separator: "\u{200C}")
            case .accents: return afterEach("\u{301}")
            case .markAfter: return word + "\u{301}"
            case .skinTone: return word + "\u{1F3FD}"
            case .variationSelector: return afterEach("\u{FE0F}")
            case .zeroWidthSpaces: return between("\u{200B}")
            case .joiners: return between("\u{200D}")
            case .softHyphens: return between("\u{AD}")
            case .spaces: return between(" ")
            case .dots: return between(".")
            case .hyphens: return between("-")
            case .underscores: return between("_")
            case .lookAlikes: return eachScalar { Self.lookAlikeScalars[$0] ?? $0 }
            case .fullWidth:
                return eachScalar { (0x21...0x7E).contains($0.value) ? Unicode.Scalar($0.value + 0xFEE0) ?? $0 : $0 }
            case .arabicMarks: return between("\u{64E}\u{640}")
            case .doubledLetter: return word.first.map { "\($0)" + word } ?? word
            case .missingLetter: return String(word.dropLast())
            }
        }

        private static let lookAlikeScalars: [Unicode.Scalar: Unicode.Scalar] = [
            "a": "\u{430}", "e": "\u{435}", "o": "\u{3BF}", "p": "\u{440}", "c": "\u{441}", "y": "\u{443}", "x": "\u{445}",
            "s": "\u{455}", "i": "\u{456}", "j": "\u{458}",
        ]
    }

    /// Where a word stands: alone, in a sentence, and inside another word.
    static func places(for word: String) -> [String] {
        [word, "Não é aqui: \(word), só amanhã às 9h.", "ação\(word)ção"]
    }

    private static let words = [
        "ação", "você", "não", "Parágrafo", "São João", "receita de pão", "às 15h", "R$ 12,50", "½ xícara", "“aspas”", "– nº 3", "e-mail",
        "passageiro", "Pineapple", "naïve", "Straße", "œuvre", "İstanbul", "ǅ", "ﬁm", "Ελλάδα", "привет", "Москва", "こんにちは", "東京都", "한국어",
        "مرحبا", "नमस्ते", "कोडिंग", "😍✈️", "👩🏽‍💻", "🛡️", "🗝️", "🇧🇷", "1️⃣", "ß", "K", "Å", "\r\n",
    ]

    /// Letters and marks that join, part or vanish, on their own.
    private static let scalars: [Unicode.Scalar] = [
        "\u{AD}", "\u{200B}", "\u{200C}", "\u{200D}", "\u{202E}", "\u{2060}", "\u{2066}", "\u{FEFF}", "\u{61C}", "\u{600}",
        "\u{300}", "\u{301}", "\u{303}", "\u{306}", "\u{307}", "\u{308}", "\u{323}", "\u{327}", "\u{20DD}", "\u{20E3}",
        "\u{FE0E}", "\u{FE0F}", "\u{E0100}", "\u{1F3FB}", "\u{1F3FF}", "\u{64E}", "\u{640}", "\u{654}", "\u{670}", "\u{610}",
        "\u{93C}", "\u{93F}", "\u{94D}", "\u{902}", "\u{3099}", "\u{309A}", "\u{302E}", "\u{D4E}", "\u{111C2}", "\u{1F1E7}",
        "\u{1107}", "\u{1175}", "\u{11AF}", "\u{11AB}", "\u{1160}", "\u{BBF8}", "\u{D53C}", "\u{30CF}", "\u{30B3}", "\u{FF9E}",
        "\u{418}", "\u{438}", "\u{419}", "\u{622}", "\u{623}", "\u{627}", "\u{626}", "\u{958}", "\u{921}", "a", "p", "S", "2", "9",
    ]

    /// Whole signs, near misses and disguises among ordinary words, in every order.
    static func random(_ count: Int, seed: UInt64) -> [String] {
        var random = SeededRandom(state: seed)
        func pick<T>(_ list: [T]) -> T { list[Int.random(in: 0..<list.count, using: &random)] }
        return (0..<count).map { _ in
            var text = ""
            for _ in 0..<Int.random(in: 1...6, using: &random) {
                switch Int.random(in: 0..<10, using: &random) {
                case 0, 1: text += pick(Disguise.allCases).apply(to: pick(signs))
                case 2:
                    // A sign with one of its letters gone, or changed.
                    var letters = Array(pick(signs))
                    let at = Int.random(in: 0..<letters.count, using: &random)
                    if Bool.random(using: &random) { letters.remove(at: at) } else { letters[at] = pick(Array(pick(signs))) }
                    text += String(letters)
                case 3: text += String(pick(signs).prefix(Int.random(in: 1...6, using: &random)))
                case 4, 5, 6: text += pick(words)
                default: text.unicodeScalars.append(pick(scalars))
                }
                text += pick(["", "", "", " ", " ", ".", "-", "_", "\u{200B}", "\n"])
            }
            return text
        }
    }
}
