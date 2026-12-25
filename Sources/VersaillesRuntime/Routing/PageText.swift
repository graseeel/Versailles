import Foundation
import VersaillesCore

/// A text of a page, with what the lists ask of it worked out once: over one reading they ask the same of the same words many times.
struct PageText: Sendable {
    /// Without capitals, accents and signs, and with the numbers in digits.
    let words: [String]
    /// Nothing but a length: "10:32", "1:02:11", "10 minutos e 32 segundos".
    let isALength: Bool
    /// A title and, after it, a length said in words. "Há 2 horas" says when, and "em 10 minutos" is of the title.
    let endsWithLength: Bool
    /// Of how many parts the length at the end is: two in "8 minutos e 5 segundos".
    let lengthParts: Int
    /// The words as they are written, on one line and without the length among them, wherever it is. Nil when none is.
    let withoutLength: String?
    /// That length, as it is written.
    let length: String?

    init(_ text: String) {
        words = TextNormalizer.words(TextNormalizer.normalize(text))
        // A number in words ("vinte minutos") is of what is said, and a length on a page has digits.
        guard words.contains(where: { $0.contains(where: \.isNumber) }), text.utf8.contains(UInt8(ascii: ":")) || words.contains(where: Self.units.contains) else {
            (isALength, endsWithLength, lengthParts, withoutLength, length) = (false, false, 0, nil, nil)
            return
        }
        let line = words.joined(separator: " ")
        let isClock = text.utf8.count <= 60 && Self.clock.first(in: text) != nil
        let end = Self.atTheEnd.first(in: line)
        let before = end.map { line[..<$0.lowerBound].split(separator: " ") } ?? [], parts = end.map { line[$0].split(separator: " ").count { Int($0) != nil } } ?? 0
        isALength = isClock || end != nil && before.isEmpty && text.utf8.count <= 60
        // "Há 5 horas 21 minutos e 47 segundos": when it was, and then the length.
        let isAfterATime = before.last.map { Self.beforeATime.contains(String($0)) } ?? false
        lengthParts = isAfterATime ? parts - 1 : parts
        endsWithLength = !before.isEmpty && lengthParts > 0
        (withoutLength, length) = isALength ? (nil, nil) : Self.without(text) ?? (nil, nil)
    }

    // MARK: - The length among the words

    private static let hour = "(?:horas?|hours?)", minute = "(?:minutos?|minutes?)", second = "(?:segundos?|seconds?)"
    private static func length(_ blank: String, _ comma: String) -> String {
        func part(_ unit: String) -> String { "[0-9]{1,3}" + blank + unit }
        func then(_ unit: String) -> String { "(?:" + comma + blank + "(?:e" + blank + "|and" + blank + ")?" + part(unit) + ")?" }
        // From the longest to the shortest: "há 20 minutos 8 minutos e 5 segundos" has two times, and one is the length.
        return "(?:" + part(hour) + then(minute) + then(second) + "|" + part(minute) + then(second) + "|" + part(second) + ")"
    }
    private static let units: Set<String> = Set(["hora", "hour", "minuto", "minute", "segundo", "second"].flatMap { [$0, $0 + "s"] })

    /// Made once: making one takes longer than what it reads.
    private static let clock = Pattern(#"^\s*\d{1,2}(?::\d{2}){1,2}\s*$"#)
    private static let atTheEnd = Pattern("(?:^| )" + length(" ", "") + "$")
    private static let written = Pattern(#"(?<![\w:.,/])(?:[0-9]{1,2}(?::[0-5][0-9]){1,2}(?![\w:/])|"# + length(#"\s+"#, ",?") + #"(?!\w))"#)
    private static let oneTime = Pattern(#"^[0-9]+\s+\w+"#)
    private static let date = Pattern(#"^\W*\d{1,4}[/.-]\d{1,2}(?:[/.-]\d{1,4})?\W*$"#)

    private struct Pattern: Sendable {
        private let expression: NSRegularExpression?
        init(_ pattern: String) { expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) }

        func first(in text: String, _ range: Range<String.Index>? = nil) -> Range<String.Index>? {
            expression?.firstMatch(in: text, range: NSRange(range ?? text.startIndex..<text.endIndex, in: text)).flatMap { Range($0.range, in: text) }
        }
    }

    /// What goes before a time that is no length: when it was or will be, and what a title says of how long a thing takes.
    private static let beforeATime: Set<String> = [
        "ha", "faz", "em", "de", "das", "as", "ate", "por", "desde", "apos", "cada", "hoje", "ontem", "in", "of", "for", "at", "from", "to", "until", "within", "after", "today", "yesterday",
    ]
    private static let afterATime: Set<String> = ["ago", "atras", "de", "da", "of", "read", "h"]

    private static func without(_ text: String) -> (rest: String?, length: String?)? {
        var found: [Range<String.Index>] = [], from = text.startIndex
        while let range = written.first(in: text, from..<text.endIndex) {
            let said = String(text[range]), first = oneTime.first(in: said).map { text.index(range.lowerBound, offsetBy: said.distance(from: said.startIndex, to: $0.upperBound)) }
            from = range.upperBound
            let before = text[..<range.lowerBound].split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
            let after = text[range.upperBound...].split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
            func folded(_ word: String) -> String { TextNormalizer.words(TextNormalizer.normalize(word)).last ?? "" }
            // "24/12/2026 14:32": a date is before an hour of the day.
            let isAfterADate = date.first(in: before) != nil
            // "10:32 De volta pro aconchego": a title starts with a capital, and what goes on from the time does not.
            let goesOn = ["am", "pm"].contains(folded(after)) || after.first?.isUppercase != true && afterATime.contains(folded(after))
            if beforeATime.contains(folded(before)) {
                // Of two times said one after the other, only the first is when it was.
                if let first { from = first }
            } else if !isAfterADate, !goesOn { found.append(range) }
        }
        // Of two, the one at an end is what the page adds to the title.
        guard let length = found.first(where: { text[$0.upperBound...].allSatisfy { !$0.isLetter && !$0.isNumber } })
            ?? found.first(where: { text[..<$0.lowerBound].allSatisfy { !$0.isLetter && !$0.isNumber } }) ?? found.last else { return nil }
        let signs = CharacterSet.whitespacesAndNewlines.union(.controlCharacters).union(CharacterSet(charactersIn: ",;:·•|–—-("))
        var start = text[..<length.lowerBound].trimmingCharacters(in: signs.subtracting(CharacterSet(charactersIn: ":")))
        // "Duração: 10:32": what the time is called goes with it.
        if start.hasSuffix(":") { start = start.split(whereSeparator: \.isWhitespace).dropLast().joined(separator: " ").trimmingCharacters(in: signs) }
        let end = text[length.upperBound...].trimmingCharacters(in: signs.union(CharacterSet(charactersIn: ")")))
        let rest = PlayByName.onOneLine(start + " " + end)
        return rest.contains(where: \.isLetter) ? (rest, String(text[length])) : nil
    }

    /// Whether these, one on each card in the order they are read, are hours of the day and no lengths: news and what is on go by the clock.
    static func areHours(_ lengths: [String]) -> Bool {
        let times = lengths.compactMap { length -> Int? in
            let parts = length.split(separator: ":").compactMap { Int($0) }
            return parts.count == 2 && parts[0] < 24 ? parts[0] * 60 + parts[1] : nil
        }
        guard times.count == lengths.count, times.count >= 5, Set(times).count > 1 else { return false }
        return times == times.sorted() || times == times.sorted(by: >)
    }

    // MARK: - Once for each text

    /// What was read of the last screens' texts.
    private final class Kept: @unchecked Sendable {
        let lock = NSLock()
        var texts: [String: PageText] = [:]
    }
    private static let kept = Kept()
    private static let most = 6_000

    static func of(_ text: String) -> PageText {
        if let known = kept.lock.withLock({ kept.texts[text] }) { return known }
        let read = PageText(text)
        kept.lock.withLock {
            if kept.texts.count >= most { kept.texts.removeAll(keepingCapacity: true) }
            kept.texts[text] = read
        }
        return read
    }
}

// MARK: - What the page adds to a title

extension PageText {
    /// `names` without how many saw each thing and when, where the page writes that after them: a number, and a word that most of the names
    /// have with one ("12 mil visualizações", "1.2M views"), or a time since ("há 3 dias"). Whose it is stays.
    static func withoutCounts(_ names: [String]) -> [String] {
        guard names.count > 1 else { return names }
        let all = names.map { $0.split(separator: " ").map(String.init) }, folded = all.map { $0.map { of($0).words.joined() } }
        func isNumber(_ word: String) -> Bool { word.contains(where: \.isNumber) }
        // The words right before a number, and those up to three after one, by how many of the names have them so.
        var before: [String: Int] = [:], after: [String: Int] = [:]
        for words in folded {
            let numbers = words.indices.filter { isNumber(words[$0]) }
            for word in Set(numbers.compactMap { $0 > 0 ? words[$0 - 1] : nil }) { before[word, default: 0] += 1 }
            for word in Set(numbers.flatMap { words[($0 + 1)..<min($0 + 4, words.count)].prefix { !isNumber($0) } }) { after[word, default: 0] += 1 }
        }
        func isMost(_ count: Int?) -> Bool { (count ?? 0) > 1 && (count ?? 0) * 2 > names.count }
        return names.indices.map { place in
            let words = folded[place]
            var end = words.count
            while end > 1 {
                if words[end - 1].isEmpty { end -= 1; continue }
                if end > 2, timeUnits.contains(words[end - 1]), isNumber(words[end - 2]), isMost(before[words[end - 3]]) { end -= 3; continue }
                guard isMost(after[words[end - 1]]), let number = (max(0, end - 4)..<(end - 1)).last(where: { isNumber(words[$0]) }),
                      // "Episódio 5 completo", on all of them, is what they are called.
                      number == 0 || !isMost(before[words[number - 1]]) || isMost(after[words[number - 1]]) else { break }
                end = number
            }
            let title = all[place][..<end]
            return end < words.count && (title.count > 2 || title.joined(separator: " ").count >= 12) ? title.joined(separator: " ") : names[place]
        }
    }

    private static let timeUnits: Set<String> = Set(["segundo", "minuto", "hora", "dia", "semana", "ano", "second", "minute", "hour", "day", "week", "month", "year"].flatMap { [$0, $0 + "s"] } + ["mes", "meses"])
}
