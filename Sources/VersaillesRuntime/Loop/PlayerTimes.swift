import Foundation
import VersaillesCore

/// The times and the bars a screen shows of what it plays, each by its place: what moved between two readings plays, with or without a sound.
struct PlayerTimes {
    private struct Mark {
        var at: Double
        var isBar = false
        /// "-1:53", "1:53 restantes": what is left runs down.
        var isLeft = false
    }

    private let marks: [String: Mark]
    private let readAt: Date

    init(_ screen: AccessibilitySnapshot) {
        readAt = screen.capturedAt
        var marks: [String: Mark] = [:]
        for element in screen.elements {
            guard let frame = element.frame, let mark = Self.mark(of: element, readAt: screen.capturedAt) else { continue }
            let words = mark.isBar ? "" : Self.words(element) ?? ""
            marks["\(element.role.rawValue) \(Int(frame.minX)) \(Int(frame.minY)) \(words)"] = mark
        }
        self.marks = marks
    }

    /// Whether any of them went on since `earlier`, by no more than the time that passed: a number that jumps counts something else.
    func moved(since earlier: PlayerTimes) -> Bool {
        let passed = max(0, readAt.timeIntervalSince(earlier.readAt)) + Self.tick
        return marks.contains { place, mark in
            guard let before = earlier.marks[place] else { return false }
            let step = mark.isLeft ? before.at - mark.at : mark.at - before.at
            return step > 0 && (mark.isBar || step <= passed)
        }
    }

    /// A time is written in whole seconds, and a reading may fall right before or after it changes.
    private static let tick = 1.5

    private static func mark(of element: ScreenElement, readAt: Date) -> Mark? {
        if element.role == .slider {
            let names = ScreenIntentResolver.names(of: element)
            guard !ScreenControlVocabulary.mentions(ScreenControlVocabulary.volumeWords, in: names),
                  names.isEmpty || ScreenControlVocabulary.mentions(ScreenControlVocabulary.progressWords, in: names) else { return nil }
            return (element.value.flatMap(Double.init) ?? ScreenIntentResolver.position(of: element).map(Double.init)).map { Mark(at: $0, isBar: true) }
        }
        guard element.role == .staticText, let text = text(of: element), !isTimeOfDay(text, at: readAt), let at = seconds(in: text) else { return nil }
        // "Termina em 0:59" and "há 12 s" are of something else.
        let said = spokenWords(text)
        guard said.allSatisfy({ playing.contains($0) || beside.contains($0) || left.contains($0) }) else { return nil }
        return Mark(at: at, isLeft: text.hasPrefix("-") || text.hasPrefix("−") || !left.isDisjoint(with: said))
    }

    // MARK: - Times in words

    /// "Tocando em 3 de 120 s", "Playing 0:03 / 2:00": the player says so, with where it is. A title has words of its own ("Tocando em Frente").
    static func saysItPlays(_ element: ScreenElement) -> Bool {
        guard element.role == .staticText || element.role == .group, let text = text(of: element), seconds(in: text) != nil else { return false }
        let said = spokenWords(text)
        return said.contains(where: playing.contains) && said.allSatisfy { playing.contains($0) || beside.contains($0) }
    }

    private static func spokenWords(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().split { !$0.isLetter }.map(String.init)
    }

    /// The text without its numbers: the same line of the player from one reading to the next.
    static func words(_ element: ScreenElement) -> String? { text(of: element).map { String($0.filter { !$0.isNumber }) } }

    private static func text(of element: ScreenElement) -> String? {
        [element.value, element.label, element.title].compactMap { $0 }.first { !$0.isEmpty }.flatMap { $0.count <= longestLine ? $0 : nil }
    }

    /// Where the media is, from "0:07", "1:02:03", "0:07 / 2:00", "3 de 120 s", "12 segundos de 4 minutos".
    private static func seconds(in text: String) -> Double? {
        if let pair = ScreenIntentResolver.timePair(text) { return Double(pair.current) }
        if let clock = text.range(of: #"(?<![\d:])\d{1,2}(?::\d{2}){1,2}(?![\d:])"#, options: .regularExpression) {
            return text[clock].split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
        }
        let counted = #"\b\d+(?=\s*(?:(?:de|of|/)\s*\d+\s*)?(?:s|seg|segundos?|sec|seconds?)\b)"#
        return text.range(of: counted, options: [.regularExpression, .caseInsensitive]).flatMap { Double(text[$0]) }
    }

    /// The clock of a page goes on too.
    private static func isTimeOfDay(_ text: String, at now: Date) -> Bool {
        guard let clock = text.range(of: #"\b\d{1,2}:\d{2}(?::\d{2})?\b"#, options: .regularExpression) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let time = calendar.dateComponents([.hour, .minute], from: now), parts = text[clock].split(separator: ":").compactMap { Int($0) }
        guard let hour = time.hour, let minute = time.minute, parts.count > 1 else { return false }
        return [hour, (hour + 11) % 12 + 1].contains(parts[0]) && [0, 1, 59].contains((parts[1] - minute + 60) % 60)
    }

    private static let longestLine = 60
    private static let playing: Set<String> = ["tocando", "reproduzindo", "reproducao", "playing"]
    private static let beside: Set<String> = [
        "em", "de", "e", "agora", "s", "seg", "segundo", "segundos", "minuto", "minutos", "min", "h", "now", "at", "of", "and", "in", "sec", "second", "seconds", "minute", "minutes",
        "tempo", "decorrido", "atual", "time", "elapsed", "current", "duracao", "duration", "total",
    ]
    private static let left: Set<String> = ["restante", "restantes", "falta", "faltam", "remaining", "left"]
}
