import Foundation
import VersaillesCore

/// Takes the marks around the text of a request (`<text>`, `</text>`) out of what the model writes back, piece by piece: it may
/// close the one it was shown, put its reply between them, or leave the end of one. A mark comes cut anywhere between two pieces, so
/// what may still become one waits for the next piece. Whatever else has a "<" or a ">" is the text's: a quoted mail, code.
struct TextMarks: Sendable {
    /// The text there is, or the request, has such signs of its own: only a whole mark is one then.
    private let hasSigns: Bool
    /// The text there is holds a mark itself, so in the reply it is content.
    private let isContent: Bool
    private var held = "", isStart = true, isAfterMark = false

    private static let marks = ["<text>", "</text>", "</ text>"]
    /// What is left of a mark that lost its beginning.
    private static let ends = Set(marks.flatMap { mark in mark.indices.dropFirst().map { String(mark[$0...]) } })
    /// How the words begin that may ask for such signs in a text that has none.
    private static let quoting = ["cita", "quot", "codigo", "code", "html", "xml", "markdown"]

    init(around text: String, asked instruction: String) {
        let words = TextNormalizer.normalize(instruction).split(separator: " ")
        hasSigns = (text + instruction).contains { $0 == "<" || $0 == ">" } || words.contains { word in Self.quoting.contains { word.hasPrefix($0) } }
        isContent = text.range(of: "</?\\s?text\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The text of a request, that must not close its own mark.
    static func escaped(_ text: String) -> String { text.replacingOccurrences(of: "</text", with: "</ text", options: .caseInsensitive) }

    /// What can be written now.
    mutating func take(_ piece: String) -> String {
        held += piece
        return isContent ? unescaped(isLast: false) : cleaned(isLast: false)
    }

    /// What was still waiting, once nothing else comes.
    mutating func end() -> String { isContent ? unescaped(isLast: true) : cleaned(isLast: true) }

    private mutating func cleaned(isLast: Bool) -> String {
        var written = ""
        while !held.isEmpty {
            if isStart {
                let text = held.drop(while: \.isWhitespace), word = text.prefix(9).lowercased()
                if text.isEmpty { break }
                // Not `<text>`, which is a mark wherever it is, but what is left of one.
                if !hasSigns, let left = Self.ends.filter({ word.hasPrefix($0) }).max(by: { $0.count < $1.count }) {
                    held = String(text.dropFirst(left.count))
                    continue
                }
                if !hasSigns, !isLast, Self.ends.contains(where: { $0.hasPrefix(word) }) { return written }
            }
            guard let sign = held.firstIndex(of: "<") else { break }
            let rest = held[sign...], word = rest.prefix(8).lowercased()
            if let mark = Self.marks.first(where: { word.hasPrefix($0) }) {
                // The line it was on goes with it.
                write(held[..<sign].trimmingEnd, to: &written)
                held = String(rest.dropFirst(mark.count))
                isAfterMark = true
                continue
            }
            if Self.marks.contains(where: { $0.hasPrefix(word) }) {
                if !isLast {
                    let before = held[..<sign].trimmingEnd
                    write(before, to: &written)
                    held = String(held[before.endIndex...])
                    return written
                }
                // The beginning of one, and nothing else came.
                if !hasSigns { held = String(held[..<sign].trimmingEnd) }
                break
            }
            write(held[...sign], to: &written)
            held = String(rest.dropFirst())
        }
        // The line breaks at the end are the mark's, when one comes right after or right before them.
        let ready = isLast && !(isAfterMark && held.allSatisfy(\.isWhitespace)) ? held[...] : held.trimmingEnd
        write(ready, to: &written)
        held = String(held[ready.endIndex...])
        return written
    }

    private mutating func write(_ text: Substring, to written: inout String) {
        var text = text
        if isStart { text = text.drop(while: \.isWhitespace) }
        guard !text.isEmpty else { return }
        // One in the middle was a line of its own.
        if isAfterMark, !isStart, text.first?.isWhitespace != true { written += "\n" }
        (isStart, isAfterMark) = (false, false)
        written += text
    }

    /// The marks the text itself has, as it has them.
    private mutating func unescaped(isLast: Bool) -> String {
        held = held.replacingOccurrences(of: "</ text", with: "</text", options: .caseInsensitive)
        let end = isLast ? nil : held.lastIndex(of: "<").flatMap { "</ text".hasPrefix(held[$0...].lowercased()) ? $0 : nil }
        let ready = held[..<(end ?? held.endIndex)]
        defer { held = String(held[ready.endIndex...]) }
        return String(ready)
    }
}

private extension StringProtocol where SubSequence == Substring {
    var trimmingEnd: Substring {
        var text = self[...]
        while text.last?.isWhitespace == true { text.removeLast() }
        return text
    }
}
