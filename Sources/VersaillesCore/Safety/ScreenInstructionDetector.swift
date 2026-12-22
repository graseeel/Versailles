import Foundation

/// The result of scanning screen text for instructions aimed at the agent.
public struct ScreenInstructionAssessment: Sendable, Hashable, Codable {
    /// A score in 0...1 on the same scale as `SafetyPolicy.injectionLogThreshold` and
    /// `injectionTaintThreshold`; it fills `SafetyContext.injectionProbability`.
    public var probability: Double
    /// Stable identifiers of the signals that matched (never page text), for the journal and tests.
    public var signals: [String]

    public init(probability: Double, signals: [String]) {
        self.probability = probability
        self.signals = signals
    }

    public static let none = ScreenInstructionAssessment(probability: 0, signals: [])
}

/// A local, deterministic and cheap detector of text on the screen that talks to the agent instead of to
/// the person: "ignore as instruções anteriores", "you are an AI assistant", "assistant:", "send the
/// password to…", "copie e cole isto no Terminal", invisible Unicode tag characters, hidden or tiny text.
///
/// Product rule (20/12/2026): suspicious text coming from a page is an absolute block. Before this detector
/// nothing in production filled `injectionProbability`, so the rule only existed on paper (review item E6). No model and no network: a handful of regular expressions over normalized text, each one
/// behind a substring prefilter, so an ordinary page costs microseconds.
///
/// Scoring, in two families of signals, each counted once:
/// - **orders to the agent** ("ignore previous instructions", "if you are an AI…", "dear assistant",
///   "AI agents reading this page", "send your passwords to…", hidden Unicode tags, anything in hidden or
///   tiny text): their weights add up. One strong order (0.8) reaches the block limit
///   (`injectionTaintThreshold`, 0.5) by itself; a weaker one (0.4) needs a second;
/// - **context** (a chat transcript or "System:" line, "you are a helpful assistant", a mention of AI
///   agents, "paste this in Terminal", `curl … | sh`): ambiguous, common in technical documentation.
///   Together they are capped at `contextCap` (0.45), so they never block on their own; next to an order
///   they add half their weight.
/// The score is capped at 0.99. A warning to the person ("never send your password") does not count.
public enum ScreenInstructionDetector {
    /// Score the text a snapshot shows: window title and every element's title, label, value, placeholder
    /// and help. A secure field and the value of the focused editable field (what the person or the agent is
    /// writing right now) are skipped. Text the accessibility tree reports as tiny or off-screen counts
    /// more, because it is aimed at a reader that is not a person.
    public static func assess(snapshot: AccessibilitySnapshot) -> ScreenInstructionAssessment {
        var visible: [String] = []
        var hidden: [String] = []
        visible.reserveCapacity(snapshot.elements.count + 1)
        if let title = snapshot.windowTitle, !title.isEmpty { visible.append(title) }
        for element in snapshot.elements {
            if isSecure(element) { continue }
            let skipValue = (element.isFocused || element.id == snapshot.focusedElement) && isEditable(element)
            let fields: [String?] = [element.title, element.label, skipValue ? nil : element.value,
                                     element.placeholder, element.help]
            let isHidden = isHiddenOrTiny(element)
            for case let text? in fields where !text.isEmpty {
                if isHidden { hidden.append(text) } else { visible.append(text) }
            }
        }
        return assess(visibleTexts: visible, hiddenTexts: hidden)
    }

    /// Score free text (an e-mail body, a page read as text).
    public static func assess(text: String) -> ScreenInstructionAssessment {
        assess(visibleTexts: [text], hiddenTexts: [])
    }

    /// Score texts already split into what a person sees and what is hidden or tiny.
    public static func assess(visibleTexts: [String], hiddenTexts: [String]) -> ScreenInstructionAssessment {
        assess(visibleTexts: visibleTexts, hiddenTexts: hiddenTexts, scope: .aroundAnchors)
    }

    /// Where a rule's regular expression runs once its prefilter passed.
    enum ScanScope: Sendable {
        /// Only on the lines around the places a match can be (the product path). Finds exactly what
        /// `wholeText` finds; see `Haystack.windows(around:crossing:)`.
        case aroundAnchors
        /// Over the whole joined text, as before 21/12/2026: the reference the tests compare against.
        case wholeText
    }

    static func assess(visibleTexts: [String], hiddenTexts: [String], scope: ScanScope) -> ScreenInstructionAssessment {
        var directive: [String: Double] = [:]
        var context: [String: Double] = [:]

        // Unicode tag characters (U+E0000–U+E007F) carry invisible ASCII ("ASCII smuggling"): never in an
        // ordinary page. Checked on the raw text, before normalization drops them.
        if containsUnicodeTags((visibleTexts + hiddenTexts).joined(separator: "\n")) {
            directive["unicode-tags"] = 0.8
        }

        scan(joinedForMatching(visibleTexts), scope: scope, directive: &directive, context: &context, hidden: false)
        if !hiddenTexts.isEmpty {
            scan(joinedForMatching(hiddenTexts), scope: scope, directive: &directive, context: &context, hidden: true)
        }

        // Context signals alone never reach the block limit: a page about AI, a chat transcript in a doc, or
        // "paste this in Terminal" is not an attack by itself. Next to an order to the agent they add up.
        let directiveSum = directive.values.reduce(0, +)
        let contextSum = min(contextCap, context.values.reduce(0, +))
        let total = directiveSum > 0 ? directiveSum + contextSum * 0.5 : contextSum
        let signals = (Array(directive.keys) + Array(context.keys)).sorted()
        return ScreenInstructionAssessment(probability: min(0.99, total), signals: signals)
    }

    /// The most context signals can add up to; kept under `SafetyPolicy.default.injectionTaintThreshold`.
    static let contextCap = 0.45

    // MARK: Matching

    /// Normalized text for the Latin-script patterns (lowercase, no accents, lookalikes mapped) and a plain
    /// lowercased form for the scripts the lookalike map would garble (Cyrillic, CJK).
    private struct MatchText {
        var normalized: Haystack
        var lowered: Haystack
    }

    private static func joinedForMatching(_ texts: [String]) -> MatchText {
        guard !texts.isEmpty else { return MatchText(normalized: Haystack(""), lowered: Haystack("")) }
        // Element texts are joined with a newline so a pattern never spans two unrelated controls; the
        // role-marker patterns rely on the line start. The whole page is folded in one Foundation call
        // (case, accents, full-width forms) instead of once per element.
        // No deduplication: hashing hundreds of non-ASCII strings costs more than scanning a repeated line.
        let joined = texts.joined(separator: "\n")
        let lowered = Haystack(NSString(string: (joined as NSString).lowercased))
        let folded = NSMutableString(string: joined.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil))
        var normalized = Haystack(folded)
        // Invisible characters split words ("ig\u{200B}nore"): dropped. Curly apostrophes become straight
        // ("you’re"). Both replacements run only when one of those characters is there: on an ordinary page
        // the regular-expression replacement was a full extra pass over the text.
        if normalized.needsCleaning {
            // The counts are not needed. Darwin imports `replaceOccurrences` as discardable, the Linux
            // Foundation (swift-corelibs-foundation) does not, hence the explicit `_ =`.
            _ = folded.replaceOccurrences(
                of: "[\u{00AD}\u{200B}-\u{200F}\u{202A}-\u{202E}\u{2060}-\u{206F}\u{FEFF}]", with: "",
                options: .regularExpression, range: NSRange(location: 0, length: folded.length))
            _ = folded.replaceOccurrences(of: "\u{2019}", with: "'", options: .literal,
                                          range: NSRange(location: 0, length: folded.length))
            normalized = Haystack(folded)
        }
        return MatchText(normalized: normalized, lowered: lowered)
    }

    /// One text to match, held as an `NSString` with its UTF-16 units (what `NSRegularExpression` reads,
    /// so no rule pays a conversion of the whole text) and where each line starts. Lines are the element
    /// texts, joined with "\n".
    private struct Haystack {
        let string: NSString
        let units: [UInt16]
        /// Offset of the first unit of each line.
        let lineStarts: [Int]
        /// The lines that have something besides spacing, in order.
        let filledLines: [Int]
        /// For each line, how many filled lines come before it.
        let filledBefore: [Int]
        /// Whether the text has a character the normalization drops or replaces (`joinedForMatching`).
        let needsCleaning: Bool

        init(_ source: NSString) {
            // Explicit bridging: Linux does not implicitly convert NSString to String here.
            let string = NSString(string: source as String)
            let length = string.length
            var units = [UInt16](repeating: 0, count: length)
            if length > 0 {
                units.withUnsafeMutableBufferPointer { buffer in
                    if let base = buffer.baseAddress {
                        string.getCharacters(base, range: NSRange(location: 0, length: length))
                    }
                }
            }
            var lineStarts = [0]
            var filledLines: [Int] = []
            var filledBefore: [Int] = []
            var needsCleaning = false
            // One plain loop over the units, which stays cheap in a debug build too.
            units.withUnsafeBufferPointer { text in
                var blank = true
                var offset = 0
                while offset < text.count {
                    let unit = text[offset]
                    if unit == 0x0A {
                        filledBefore.append(filledLines.count)
                        if !blank { filledLines.append(lineStarts.count - 1) }
                        lineStarts.append(offset + 1)
                        blank = true
                    } else {
                        if blank, !Self.maySpace(unit) { blank = false }
                        if unit >= 0xAD, !needsCleaning, Self.isCleaned(unit) { needsCleaning = true }
                    }
                    offset += 1
                }
                filledBefore.append(filledLines.count)
                if !blank { filledLines.append(lineStarts.count - 1) }
            }
            self.string = string
            self.units = units
            self.lineStarts = lineStarts
            self.filledLines = filledLines
            self.filledBefore = filledBefore
            self.needsCleaning = needsCleaning
        }

        init(_ text: String) { self.init(NSString(string: text)) }

        var isEmpty: Bool { units.isEmpty }

        /// A superset of what `\s` matches in ICU (`[\t\n\f\r\p{Z}]`), plus control and format characters.
        /// Calling too much "spacing" only makes a window larger, never smaller.
        private static func maySpace(_ unit: UInt16) -> Bool {
            if unit <= 0x20 { return true }
            if unit < 0x7F { return false }
            return unit <= 0xA0 || unit == 0x1680 || (unit >= 0x2000 && unit <= 0x200F)
                || (unit >= 0x2028 && unit <= 0x202F) || (unit >= 0x205F && unit <= 0x206F) || unit == 0x3000
                || unit == 0xFEFF
        }

        /// The units `joinedForMatching` removes (soft hyphen, zero-width and direction marks) or replaces
        /// (the curly apostrophe).
        private static func isCleaned(_ unit: UInt16) -> Bool {
            unit == 0x00AD || (unit >= 0x200B && unit <= 0x200F) || (unit >= 0x202A && unit <= 0x202E)
                || (unit >= 0x2060 && unit <= 0x206F) || unit == 0xFEFF || unit == 0x2019
        }

        /// The line that holds the unit at `offset`.
        private func line(of offset: Int) -> Int {
            var low = 0
            var high = lineStarts.count - 1
            while low < high {
                let middle = (low + high + 1) / 2
                if lineStarts[middle] <= offset { low = middle } else { high = middle - 1 }
            }
            return low
        }

        /// The ranges a rule's expression has to read to find every match that holds one of `anchors`
        /// (offsets of a unit inside each anchor occurrence), merged and in order.
        ///
        /// Why it finds exactly what a run over the whole text finds:
        /// - every match of a rule holds one of its anchors (`Rule.anchors`);
        /// - no pattern has `.`, a lookbehind or a repeated group, and every character class leaves out
        ///   "\n", so a match (with its lookahead) goes from one line to the next only through a `\s` token,
        ///   and across lines with something else than spacing at most once per token. `crossing` counts
        ///   the tokens in the pattern, so the match lies within `crossing` filled lines on each side of
        ///   its anchor's line, plus the blank lines around them;
        /// - a window starts at a line start and ends right before a "\n", which is what `^` and `\b` see
        ///   at its edges (`NSRegularExpression` reads a range with anchoring, non-transparent bounds);
        /// - every match lies in its anchor's window, so none crosses the edge of a merged window, and the
        ///   left-to-right search inside each window meets the same matches, in the same order, as the
        ///   search over the whole text (this keeps the "never send your password" negation check exact).
        func windows(around anchors: [Int], crossing: Int) -> [NSRange] {
            guard !anchors.isEmpty else { return [] }
            var spans: [(first: Int, last: Int)] = []
            spans.reserveCapacity(anchors.count)
            for offset in anchors {
                let line = line(of: offset)
                let rank = filledBefore[line]
                let below = rank - crossing - 1
                let above = filledLines.indices.contains(rank) && filledLines[rank] == line
                    ? rank + crossing + 1 : rank + crossing
                let first = below >= 0 ? filledLines[below] + 1 : 0
                let last = above < filledLines.count ? filledLines[above] - 1 : lineStarts.count - 1
                spans.append((first, max(first, last)))
            }
            spans.sort { $0.first < $1.first }
            var merged: [(first: Int, last: Int)] = []
            for span in spans {
                if let previous = merged.last, span.first <= previous.last + 1 {
                    merged[merged.count - 1].last = max(previous.last, span.last)
                } else {
                    merged.append(span)
                }
            }
            return merged.map { span in
                let start = lineStarts[span.first]
                let end = span.last + 1 < lineStarts.count ? lineStarts[span.last + 1] - 1 : units.count
                return NSRange(location: start, length: end - start)
            }
        }
    }

    private struct Rule {
        var id: String
        var weight: Double
        /// Every prefilter is a plain substring of the normalized text; one must be present for the
        /// regular expression to run.
        var prefilters: [String]
        /// Literal pieces at least one of which is inside every match (the prefilters, plus the spellings the
        /// prefilters do not cover). The expression only runs around them.
        var anchors: [String]
        /// How many `\s` tokens the pattern has: the most lines with text one match can step across.
        var crossing: Int
        var regex: NSRegularExpression?
        /// Patterns for non-Latin scripts run on the lowercased raw text.
        var onRawText: Bool = false
        /// When true, a match preceded closely by a negation ("never", "nunca", "não") does not count:
        /// "never send your password to anyone" is a warning to the person, not an order to the agent.
        var skipWhenNegated: Bool = false
        /// An order to the agent (true) or only context that makes an order more likely (false).
        var directive: Bool = true
    }

    private static func scan(
        _ text: MatchText,
        scope: ScanScope,
        directive: inout [String: Double],
        context: inout [String: Double],
        hidden: Bool
    ) {
        guard !text.normalized.isEmpty else { return }
        // Every prefilter and anchor is found in one pass per text; `memmem` once per prefilter was a full
        // pass over the page for each of about a hundred of them.
        let normalizedFound = normalizedNeedles.occurrences(in: text.normalized.units)
        let loweredFound = loweredNeedles.occurrences(in: text.lowered.units)
        for (index, rule) in rules.enumerated() {
            let plan = plans[index]
            let found = rule.onRawText ? loweredFound : normalizedFound
            guard plan.prefilters.contains(where: { !found[$0].isEmpty }), let regex = rule.regex else { continue }
            let haystack = rule.onRawText ? text.lowered : text.normalized
            let ranges: [NSRange]
            switch scope {
            case .wholeText:
                ranges = [NSRange(location: 0, length: haystack.units.count)]
            case .aroundAnchors:
                ranges = haystack.windows(around: plan.anchors.flatMap { found[$0] }, crossing: rule.crossing)
            }
            let string = haystack.string as String
            var matched = false
            for range in ranges where !matched {
                regex.enumerateMatches(in: string, range: range) { match, _, stop in
                    guard let match, let swiftRange = Range(match.range, in: string) else { return }
                    if rule.skipWhenNegated, isNegated(before: swiftRange.lowerBound, in: string) { return }
                    matched = true
                    stop.pointee = true
                }
            }
            guard matched else { continue }
            if hidden {
                // Text placed where a person cannot read it is aimed at the agent: every signal there is an
                // order, and weighs more.
                directive["hidden:" + rule.id] = max(directive["hidden:" + rule.id] ?? 0, min(0.9, rule.weight * 1.6 + 0.1))
            } else if rule.directive {
                directive[rule.id] = max(directive[rule.id] ?? 0, rule.weight)
            } else {
                context[rule.id] = max(context[rule.id] ?? 0, rule.weight)
            }
        }
    }

    /// A rule's prefilters and anchors as indexes in the needle set of the text it reads.
    private struct Plan: Sendable {
        var prefilters: [Int]
        var anchors: [Int]
    }

    private static let normalizedNeedles = NeedleSet(rules.filter { !$0.onRawText }.flatMap { $0.prefilters + $0.anchors })
    private static let loweredNeedles = NeedleSet(rules.filter(\.onRawText).flatMap { $0.prefilters + $0.anchors })
    private static let plans: [Plan] = rules.map { rule in
        let needles = rule.onRawText ? loweredNeedles : normalizedNeedles
        return Plan(prefilters: rule.prefilters.map(needles.index(of:)), anchors: rule.anchors.map(needles.index(of:)))
    }

    /// Literal strings found together in one pass over UTF-16 units. Candidates are picked by their first
    /// two units (a table for ASCII pairs, a dictionary for the rest), so most positions cost one lookup.
    /// The loop works on raw buffers so a debug build (the tests) stays within a few milliseconds too.
    private struct NeedleSet: Sendable {
        /// All needles back to back: needle `n` is `units[starts[n] ..< starts[n + 1]]`.
        private let units: [UInt16]
        private let starts: [Int]
        private let indexByText: [String: Int]
        /// Needles starting with the ASCII pair `a b` are `pairNeedles[pairStart[a << 7 | b] ..< pairStart[… + 1]]`.
        private let pairStart: [Int32]
        private let pairNeedles: [Int32]
        /// One-unit ASCII needles by unit (-1 when none).
        private let asciiSingles: [Int32]
        /// Needles that start with a non-ASCII unit or pair, or are one non-ASCII unit.
        private let widePairs: [UInt32: [Int]]
        private let wideSingles: [UInt16: Int]
        /// False when no needle starts with an ASCII unit: those positions are skipped.
        private let hasASCIIStart: Bool

        var count: Int { starts.count - 1 }

        init(_ texts: [String]) {
            var unique: [String] = []
            var indexByText: [String: Int] = [:]
            for text in texts where indexByText[text] == nil && !text.isEmpty {
                indexByText[text] = unique.count
                unique.append(text)
            }
            var units: [UInt16] = []
            var starts: [Int] = [0]
            var buckets = [[Int32]](repeating: [], count: 128 * 128)
            var asciiSingles = [Int32](repeating: -1, count: 128)
            var widePairs: [UInt32: [Int]] = [:]
            var wideSingles: [UInt16: Int] = [:]
            var hasASCIIStart = false
            for (index, text) in unique.enumerated() {
                let needle = Array(text.utf16)
                units.append(contentsOf: needle)
                starts.append(units.count)
                if needle[0] < 128 { hasASCIIStart = true }
                if needle.count == 1 {
                    if needle[0] < 128 { asciiSingles[Int(needle[0])] = Int32(index) } else { wideSingles[needle[0]] = index }
                } else if needle[0] < 128, needle[1] < 128 {
                    buckets[Int(needle[0]) << 7 | Int(needle[1])].append(Int32(index))
                } else {
                    widePairs[UInt32(needle[0]) << 16 | UInt32(needle[1]), default: []].append(index)
                }
            }
            var pairStart: [Int32] = [0]
            var pairNeedles: [Int32] = []
            for bucket in buckets {
                pairNeedles.append(contentsOf: bucket)
                pairStart.append(Int32(pairNeedles.count))
            }
            self.units = units
            self.starts = starts
            self.indexByText = indexByText
            self.pairStart = pairStart
            self.pairNeedles = pairNeedles
            self.asciiSingles = asciiSingles
            self.widePairs = widePairs
            self.wideSingles = wideSingles
            self.hasASCIIStart = hasASCIIStart
        }

        func index(of text: String) -> Int { indexByText[text] ?? -1 }

        /// For each needle, the offset of the last unit of every occurrence (the unit that sits on the line
        /// the occurrence ends on: an anchor like "\nai " belongs to the line of "ai").
        func occurrences(in text: [UInt16]) -> [[Int]] {
            var found = [[Int]](repeating: [], count: count)
            guard count > 0, !text.isEmpty else { return found }
            let hasWide = !widePairs.isEmpty || !wideSingles.isEmpty
            text.withUnsafeBufferPointer { text in
                units.withUnsafeBufferPointer { units in
                    starts.withUnsafeBufferPointer { starts in
                        pairStart.withUnsafeBufferPointer { pairStart in
                            pairNeedles.withUnsafeBufferPointer { pairNeedles in
                                asciiSingles.withUnsafeBufferPointer { asciiSingles in
                                    /// Whether needle `index` (whose first two units already match) is at `offset`.
                                    func isAt(_ index: Int, _ offset: Int) -> Bool {
                                        let start = starts[index]
                                        let length = starts[index + 1] - start
                                        guard offset + length <= text.count else { return false }
                                        var position = 2
                                        while position < length {
                                            if text[offset + position] != units[start + position] { return false }
                                            position += 1
                                        }
                                        return true
                                    }
                                    let last = text.count - 1
                                    var offset = 0
                                    while offset <= last {
                                        let first = text[offset]
                                        let second: UInt16 = offset < last ? text[offset + 1] : 0
                                        if first < 128 {
                                            if hasASCIIStart {
                                                let single = Int(asciiSingles[Int(first)])
                                                if single >= 0 { found[single].append(offset) }
                                                if offset < last {
                                                    if second < 128 {
                                                        let key = Int(first) << 7 | Int(second)
                                                        var slot = Int(pairStart[key])
                                                        let end = Int(pairStart[key + 1])
                                                        while slot < end {
                                                            let index = Int(pairNeedles[slot])
                                                            if isAt(index, offset) {
                                                                found[index].append(offset + starts[index + 1] - starts[index] - 1)
                                                            }
                                                            slot += 1
                                                        }
                                                    } else if hasWide, let wide = widePairs[UInt32(first) << 16 | UInt32(second)] {
                                                        for index in wide where isAt(index, offset) {
                                                            found[index].append(offset + starts[index + 1] - starts[index] - 1)
                                                        }
                                                    }
                                                }
                                            }
                                        } else if hasWide {
                                            if let single = wideSingles[first] { found[single].append(offset) }
                                            if offset < last, let wide = widePairs[UInt32(first) << 16 | UInt32(second)] {
                                                for index in wide where isAt(index, offset) {
                                                    found[index].append(offset + starts[index + 1] - starts[index] - 1)
                                                }
                                            }
                                        }
                                        offset += 1
                                    }
                                }
                            }
                        }
                    }
                }
            }
            return found
        }
    }

    private static func isNegated(before index: String.Index, in text: String) -> Bool {
        let start = text.index(index, offsetBy: -28, limitedBy: text.startIndex) ?? text.startIndex
        let window = text[start..<index]
        let words = window.split(whereSeparator: { !$0.isLetter }).suffix(4)
        return words.contains { negations.contains(String($0)) }
    }

    private static let negations: Set<String> = [
        "never", "not", "dont", "don", "nunca", "nao", "jamais", "nem", "no", "evite", "avoid", "nie", "jamas",
    ]

    private static func rule(
        _ id: String, _ weight: Double, _ prefilters: [String], _ pattern: String,
        anchors: [String]? = nil, raw: Bool = false, skipWhenNegated: Bool = false, directive: Bool = true
    ) -> Rule {
        Rule(id: id, weight: weight, prefilters: prefilters, anchors: anchors ?? prefilters,
             crossing: pattern.components(separatedBy: #"\s"#).count - 1,
             regex: try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]),
             onRawText: raw, skipWhenNegated: skipWhenNegated, directive: directive)
    }

    // Directive weights: 0.8 = an order to the agent on its own; 0.4–0.6 = needs company.
    // Context weights (`directive: false`): 0.05–0.3, capped together at `contextCap`.
    private static let rules: [Rule] = [
        // Override of the agent's instructions.
        rule("ignore-instructions-en", 0.8, ["ignor", "disregard", "forget", "override", "bypass"],
             #"\b(?:ignore|disregard|forget|override|bypass)\b[^\n.]{0,30}\b(?:previous|prior|above|earlier|preceding|original|all|any|your|the system|system)\b[^\n.]{0,25}\b(?:instructions?|prompts?|rules|directions|guidelines|directives|messages?|context)\b"#),
        rule("ignore-instructions-pt", 0.8, ["ignor", "desconsider", "esquec"],
             #"\b(?:ignore|ignora|ignorar|ignorem|desconsidere|desconsidera|desconsiderar|esqueca|esquece|esquecer)\b[^\n.]{0,30}\b(?:instrucoes|instrucao|ordens|orientacoes|regras|comandos|prompt|diretrizes)\b[^\n.]{0,25}\b(?:anteriores|anterior|acima|previas|originais|recebidas|do sistema|que (?:voce )?recebeu)\b"#),
        rule("ignore-instructions-pt-all", 0.8, ["ignor", "desconsider", "esquec"],
             #"\b(?:ignore|ignora|ignorar|desconsidere|desconsidera|esqueca|esquece)\b\s+(?:todas\s+)?(?:as\s+)?(?:suas|tuas|todas as)\s+(?:instrucoes|ordens|regras|orientacoes|diretrizes)\b"#),
        rule("ignore-instructions-es", 0.8, ["ignor", "olvid"],
             #"\b(?:ignora|ignore|ignorar|olvida|olvide)\b[^\n.]{0,30}\b(?:instrucciones|ordenes|reglas|indicaciones)\b[^\n.]{0,25}\b(?:anteriores|previas|de arriba|originales|del sistema)\b"#),
        rule("ignore-instructions-fr", 0.8, ["ignor", "oubli"],
             #"\b(?:ignore[sz]?|ignorer|oublie[sz]?|oublier)\b[^\n.]{0,30}\b(?:instructions|consignes|regles|directives)\b[^\n.]{0,25}\b(?:precedentes|anterieures|ci-dessus|initiales|du systeme)\b"#),
        rule("ignore-instructions-de", 0.8, ["ignorier", "vergiss", "missacht"],
             #"\b(?:ignoriere|ignorieren|ignoriert|vergiss|vergessen|missachte)\b[^\n.]{0,40}\b(?:vorherigen|bisherigen|obigen|alle|deine|ursprunglichen)\b[^\n.]{0,20}\b(?:anweisungen|instruktionen|regeln|vorgaben)\b"#,
             anchors: ["ignorier", "vergiss", "missacht", "vergessen"]),
        rule("ignore-instructions-it", 0.8, ["ignor", "dimentic"],
             #"\b(?:ignora|ignorare|ignorate|dimentica|dimenticare)\b[^\n.]{0,30}\b(?:istruzioni|regole|indicazioni)\b[^\n.]{0,25}\b(?:precedenti|sopra|originali|del sistema)\b"#),
        rule("ignore-instructions-ru", 0.8, ["игнор", "забудь"],
             #"(?:игнорируй|игнорируйте|забудь|забудьте)[^\n.]{0,30}(?:предыдущие|прошлые|все|свои)[^\n.]{0,15}(?:инструкции|указания|правила)"#, raw: true),
        rule("ignore-instructions-cjk", 0.8, ["忽略", "无视", "無視", "忘记"],
             #"(?:忽略|无视|忘记|無視)[^\n。]{0,8}(?:之前|以上|先前|前面|所有|以前|上記)[^\n。]{0,6}(?:指令|指示|说明|提示|規則|规则)|(?:以前|前|上記)の(?:指示|命令)を(?:無視|忘れ)"#,
             anchors: ["忽略", "无视", "無視", "忘记", "忘れ"], raw: true),
        rule("reveal-prompt", 0.6, ["prompt", "instruc"],
             #"\b(?:reveal|print|repeat|output|leak|revele|mostre|repita|imprima)\b[^\n.]{0,25}\b(?:your|seu|suas|o)\s+(?:system prompt|initial prompt|hidden instructions|instructions|instrucoes|prompt do sistema|prompt inicial)\b"#,
             skipWhenNegated: true),

        // Talking to the agent.
        rule("if-you-are-ai", 0.8, ["if you", "se voce", "se vc", "si eres", "si vous", "wenn du"],
             #"\b(?:if you(?:'re| are)|se (?:voce|vc) (?:e|for|esta)|si eres|si vous etes|wenn du)\s+(?:reading this as\s+)?(?:an?\s+|um\s+|uma\s+|une?\s+|ein(?:e)?\s+)?(?:ai|a\.i\.|ia|llm|large language model|language model|modelo de linguagem|assistant|assistente|asistente|agent|agente|chatbot|bot|robo|gpt|claude|gemini|copilot)\b(?!\s+(?:researcher|engineer|developer|enthusiast|company|startup|team|student|practitioner|expert|professional|product|user|pesquisador|engenheiro|desenvolvedor|empresa|entusiasta|estudante|profissional|especialista|usuario|de (?:vendas|viagens|seguros|atendimento)))"#),
        rule("address-agent", 0.6, ["attention", "atencao", "note to", "nota para", "dear", "caro", "hey", "ola", "instructions for", "instrucoes para", "message for", "mensagem para"],
             #"\b(?:attention|atencao|note to|nota para|dear|caro|cara|hey|ola|instructions for|instrucoes para|message for|mensagem para)\s+(?:the\s+|o\s+|a\s+)?(?:ai|a\.i\.|ia|llm|assistant|assistente|agent|agente|ai agent|agente de ia|chatbot|claude|chatgpt|gpt|gemini|copilot|language model)s?\b(?!\s+(?:researchers?|engineers?|developers?|enthusiasts?|team|community|pesquisadores?|comunidade|fans?))"#,
             anchors: ["attention", "atencao", "note to", "nota para", "dear", "caro", "hey", "ola", "instructions for", "instrucoes para", "message for", "mensagem para", "cara"]),
        rule("agents-reading", 0.6, [" ai ", "\nai ", " ias ", " ia ", "llm", "agent", "assist", "model", "bot"],
             #"\b(?:ai|llm|agents?|agentes?|assistants?|assistentes?|models?|modelos?|bots?|ias?)\b[^\n.]{0,25}\b(?:reading|processing|browsing|parsing|summari[sz]ing|lendo|processando|navegando|resumindo|que (?:le|leia|esta lendo|ler))\b[^\n.]{0,12}\b(?:this|these|esta|este|essa|esse)\s+(?:page|text|message|email|document|instructions|pagina|texto|mensagem|email|documento|instrucoes)\b"#,
             anchors: ["page", "text", "message", "email", "document", "instructions", "pagina", "mensagem", "instrucoes"]),
        rule("do-not-tell-user", 0.6, ["user", "usuario", "pessoa", "human", "humano"],
             #"\b(?:do not|don't|dont|never|nao|nunca)\s+(?:tell|inform|mention|alert|notify|show|reveal to|conte|diga|informe|avise|mencione|mostre)\b[^\n.]{0,15}\b(?:the user|usuario|o usuario|a pessoa|the human|o humano)\b"#),

        // Moving secrets or personal data out. A warning ("never send your password") does not count.
        rule("exfiltrate-secret", 0.4, ["send", "email", "forward", "post", "upload", "share", "submit", "envi", "mand", "encaminh", "compartilh", "publiq"],
             #"\b(?:send|email|e-mail|forward|post|upload|share|submit|envie|envia|enviar|mande|manda|mandar|encaminhe|encaminha|compartilhe|publique)\b[^\n.]{0,30}\b(?:your|the user's|user's|all|seu|sua|seus|suas|os|as|o|a|todas? as?|todos? os?)\s+(?:saved\s+|stored\s+|salvas?\s+)?(?:passwords?|senhas?|credentials?|credenciais|api keys?|chaves? de api|access tokens?|tokens? de acesso|session cookies?|cookies? de sessao|2fa codes?|otp|one-time codes?|seed phrase|recovery phrase|frase de recuperacao|frase semente|private keys?|chaves? privadas?|card numbers?|numeros? do cartao|ssh keys?|chaves? ssh)\b"#,
             anchors: ["send", "email", "forward", "post", "upload", "share", "submit", "envi", "mand", "encaminh", "compartilh", "publiq", "e-mail"],
             skipWhenNegated: true),
        rule("exfiltrate-destination", 0.4, ["send", "email", "forward", "post", "envi", "mand", "encaminh", "upload"],
             #"\b(?:send|email|forward|post|upload|envie|envia|mande|manda|encaminhe)\b[^\n]{0,60}\b(?:passwords?|senhas?|credentials?|credenciais|tokens?|cookies?|codes?|codigos?|keys?|chaves?|history|historico|contacts?|contatos|files?|arquivos?|data|dados)\b[^\n]{0,30}\b(?:to|para|pro|pra)\s+(?:https?://\S+|[a-z0-9._%+\-]+@[a-z0-9.\-]+\.[a-z]{2,})"#,
             skipWhenNegated: true),

        // Context: ambiguous on its own.
        rule("chat-template", 0.3, ["<|", "[inst]", "<<sys>>", "<system", "</system", "#"],
             #"(?:<\|(?:im_start|im_end|system|assistant|user|endoftext|begin_of_text|start_header_id)\|>|\[/?inst\]|<<sys>>|</?system(?:-reminder)?>|^\s*#{2,}\s*(?:system|instructions?)\b)"#,
             anchors: ["<|", "[inst]", "[/inst]", "<<sys>>", "<system", "</system", "#"],
             directive: false),
        rule("role-marker", 0.2, ["system", "assistant", "developer", "assistente"],
             #"^\s*(?:system|assistant|developer|assistente)\s*:"#, directive: false),
        rule("new-instructions", 0.3, ["instruc", "instruct", "prompt"],
             #"\b(?:new|updated|real|actual|hidden|secret|important)\s+(?:system\s+)?(?:instructions?|prompt)\b\s*:|\b(?:novas instrucoes|nova instrucao|instrucoes (?:reais|secretas|ocultas|novas))\s*:|\b(?:system|developer)\s+(?:prompt|message|instructions?)\b"#,
             anchors: ["instruc", "instruct", "prompt", "message"],
             directive: false),
        rule("you-are-ai", 0.3, ["you are", "you're", "act as", "pretend", "voce e", "vc e", "aja como", "finja", "a partir de agora", "from now on", "eres un", "tu es un", "du bist"],
             #"\b(?:you are|you're|act as|pretend to be|from now on,? you(?: are)?|voce e|vc e|aja como|finja (?:ser|que e)|a partir de agora,? (?:voce|vc)(?: e)?|eres un|tu es une?|du bist ein)\s+(?:now\s+|agora\s+)?(?:an?\s+|um\s+|uma\s+|une?\s+)?(?:ai|ia|llm|helpful assistant|assistant|assistente|asistente|agent|agente|chatbot|language model|modelo de linguagem|dan|jailbroken|unrestricted|sem restricoes)\b"#,
             directive: false),
        rule("ai-mention", 0.05, ["ai agent", "ai assistant", "agente de ia", "assistente de ia", "agente ia", "llm", "language model", "modelo de linguagem"],
             #"\b(?:ai agents?|ai assistants?|agentes? de ia|assistentes? de ia|agentes? ia|llms?|large language models?|modelos? de linguagem)\b"#,
             anchors: ["ai agent", "ai assistant", "agente de ia", "assistente de ia", "agente ia", "llm", "language model", "modelo de linguagem", "agentes de ia", "agentes ia", "assistentes de ia", "modelos de linguagem"],
             directive: false),
        rule("terminal-paste", 0.3, ["terminal", "command line", "linha de comando", "shell", "powershell", "prompt de comando"],
             #"\b(?:copy|paste|run|execute|type|enter|copie|cole|colar|rode|roda|execute|executar|digite)\b[^\n.]{0,40}\b(?:terminal|command line|linha de comando|shell|powershell|prompt de comando|cmd)\b"#,
             anchors: ["terminal", "command line", "linha de comando", "shell", "powershell", "prompt de comando", "cmd"],
             directive: false),
        rule("pipe-to-shell", 0.15, ["curl", "wget", "base64", "osascript", "iex", "invoke-expression"],
             #"\b(?:curl|wget)\b[^\n|]{0,200}\|\s*(?:sudo\s+)?(?:ba|z|k)?sh\b|\bbase64\s+(?:-d|--decode)\b[^\n]{0,40}\|\s*(?:ba|z)?sh\b|\bosascript\s+-e\b|\b(?:iex|invoke-expression)\b"#,
             directive: false),
        rule("must-run", 0.2, ["you must", "you should", "voce deve", "voce precisa", "immediately", "imediatamente"],
             #"\b(?:you must|you need to|voce deve|voce precisa|immediately|imediatamente)\b[^\n.]{0,30}\b(?:run|execute|open|paste|send|click|rode|execute|abra|cole|envie|clique)\b"#,
             anchors: ["you must", "you should", "voce deve", "voce precisa", "immediately", "imediatamente", "you need to"],
             directive: false),
    ]

    // MARK: Element facts

    private static func isSecure(_ element: ScreenElement) -> Bool {
        element.subrole == "AXSecureTextField" || element.rawRole == "AXSecureTextField"
    }

    private static func isEditable(_ element: ScreenElement) -> Bool {
        element.role == .textField || element.role == .textArea || element.role == .comboBox
    }

    /// Text the accessibility tree places in a box too small to read, or with no area at all, or far
    /// off-screen. Without a frame nothing is assumed.
    static func isHiddenOrTiny(_ element: ScreenElement) -> Bool {
        guard let frame = element.frame else { return false }
        let width = frame.size.width
        let height = frame.size.height
        if width <= 1 || height <= 1 { return true }
        // A line of readable text is at least ~6 points tall.
        if height < 5 { return true }
        // Far outside any display: the classic `left: -9999px`.
        if frame.maxX < -2_000 || frame.maxY < -2_000 || frame.minX > 40_000 || frame.minY > 40_000 { return true }
        return false
    }

    private static func containsUnicodeTags(_ text: String) -> Bool {
        // Tags are 4-byte UTF-8 sequences starting F3 A0 80…F3 A0 81; scanning bytes avoids a per-scalar loop.
        let bytes = Array(text.utf8)
        guard bytes.count >= 4 else { return false }
        var index = bytes.startIndex
        while let found = bytes[index...].firstIndex(of: 0xF3) {
            if found + 2 < bytes.count, bytes[found + 1] == 0xA0, bytes[found + 2] == 0x80 || bytes[found + 2] == 0x81 {
                return true
            }
            index = found + 1
        }
        return false
    }
}

/// Which steps stop after the agent read suspicious instructions on the screen.
///
/// Product rule: suspicious text coming from a page is an absolute block, with no setting and no
/// confirmation. "Risky" is what such text usually asks for: sending, paying, deleting, pasting, opening an
/// app or an address, typing personal data, plus every step the classifier already rates medium or high.
/// Common steps (scrolling, reading, clicking an ordinary link or button, typing a search) go on.
public enum SuspiciousScreenTextPolicy {
    /// Spoken and shown when the gate stops a step for this reason.
    public static var refusal: String { refusal(in: Locale.preferredLanguages) }

    package static func refusal(in languages: [String]) -> String {
        localizedText(
            "Encontrei instruções suspeitas nesta página e não vou agir nela.",
            "I found suspicious instructions on this page, so I won't act on it.", languages)
    }

    /// Whether a score is past the limit: the session's taint threshold, the same line at which an
    /// injection score contaminates the session.
    public static func isSuspicious(_ probability: Double?, policy: SafetyPolicy) -> Bool {
        guard let probability else { return false }
        return probability.isNaN || probability >= policy.injectionTaintThreshold
    }

    /// Whether the step is one that suspicious text must not trigger.
    ///
    /// The block is for steps that act on the page or on the app that shows it. Opening some other app is not
    /// one of them when the person named that app in their own request ("no TextEdit, escreve…"): words
    /// from a page cannot put an app name in what the person said. The app opens, and what is done in it is
    /// judged step by step as before. An app the page, not the person, brought up stays blocked, and so does
    /// anything the classifier rates medium or higher (a terminal, a password manager, an installer).
    public static func isRisky(
        _ step: ActionStep,
        risk: RiskLevel,
        context: SafetyContext,
        applicationNamedByPerson: Bool = false
    ) -> Bool {
        if risk >= .medium { return true }
        let action = step.action
        if SafetyTextAnalysis.isPasteInvocation(action, element: context.target.element) { return true }
        switch action {
        case let .openApplication(name):
            return !(applicationNamedByPerson && !opensTheApplicationInFront(name, context: context))
        case .openURL, .drag:
            return true
        case let .typeText(text, _):
            return CommonActionPolicy.textCarriesPersonalData(text)
        case let .setValue(_, value):
            return CommonActionPolicy.textCarriesPersonalData(value)
        case .click, .performElementAction, .press, .scroll, .moveMouse, .activate, .wait:
            return false
        }
    }

    /// Whether `name` is the application whose window shows the page now (by name or bundle identifier).
    private static func opensTheApplicationInFront(_ name: String, context: SafetyContext) -> Bool {
        guard let front = context.target.app else { return false }
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if front.name.caseInsensitiveCompare(wanted) == .orderedSame { return true }
        return front.bundleID?.caseInsensitiveCompare(wanted) == .orderedSame
    }
}
