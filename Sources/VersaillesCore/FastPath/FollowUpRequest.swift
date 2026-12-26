import Foundation

/// A few words that go on with the request just done: "mais 10", "de novo", "volta um pouco".
///
/// What was done is one line, given to the grammar as `lastActionLine`: the action's own ("scroll …", "press cmd+z"), or,
/// for what is resolved on the screen, one written here ("skip 10", "volume -2", "track next media"). The words become the
/// whole request they stand for ("pula 10 segundos"), which is then read, judged and run as if it had been said whole.
///
/// Only what is safe to do once more leaves a line for a later request: a time of the media, volume, zoom, scrolling, the
/// next and the previous, undo and redo. Opening, clicking, typing, sending and closing never do.
public enum FollowUpRequest {
    // MARK: - What a request leaves

    /// The line `decision` leaves for the request after it; nil when it is not one that a few words may repeat.
    public static func line(of decision: FastPathDecision, saying request: String, on system: HostSystem = .current) -> String? {
        guard decision.route == .local, !decision.stop, decision.clarification == nil, decision.remainder == nil else { return nil }
        if let intent = decision.intent { return decision.actions.isEmpty ? line(of: intent, saying: request) : nil }
        guard decision.actions.count == 1, let line = try? decision.actions[0].line, keys(on: system).contains(where: { $0.line == line })
        else { return nil }
        return line
    }

    static func line(of intent: ScreenIntent, saying request: String) -> String? {
        switch intent {
        case let .skip(seconds): return seconds == 0 ? nil : skipMark + String(seconds)
        case let .volume(steps): return steps == 0 ? nil : volumeMark + String(steps)
        case let .media(command) where command == .next || command == .previous:
            let words = TextNormalizer.words(TextNormalizer.normalize(request))
            let named = words.contains(where: MediaCommands.heardNouns.contains) ? "heard"
                : words.contains(where: MediaCommands.mediaNouns.contains) ? "media" : "alone"
            return trackMark + (command == .next ? "next " : "previous ") + named
        default: return nil
        }
    }

    /// Whether `line` is one a later request may go on with.
    public static func isKept(_ line: String, on system: HostSystem = .current) -> Bool {
        line.hasPrefix("scroll ") || TabCommands.isSwitchLine(line) || keys(on: system).contains { $0.line == line }
            || [skipMark, volumeMark, trackMark].contains(where: line.hasPrefix)
    }

    /// Whether `line` is of the media or of a change of tab: what a bare "próxima" goes on with.
    static func isOfMediaOrTab(_ line: String?) -> Bool {
        guard let line else { return false }
        return TabCommands.isSwitchLine(line) || [skipMark, trackMark].contains(where: line.hasPrefix) || line.contains("media-") || line.contains("play")
    }

    private static let skipMark = "skip "
    private static let volumeMark = "volume "
    private static let trackMark = "track "

    /// The shortcuts that are repeated on every system, with the words the grammar reads each from.
    private static let commonKeys: [(line: String, isZoom: Bool, portuguese: String, english: String)] = {
        func line(_ key: String, _ modifiers: Set<Modifier>) -> String {
            (try? KeyCombo(key: key, modifiers: modifiers)).flatMap { try? Action.press($0).line } ?? ""
        }
        return [
            (line("equal", [.command]), true, "aumenta o zoom", "zoom in"),
            (line("minus", [.command]), true, "diminui o zoom", "zoom out"),
            (line("z", [.command]), false, "desfaz", "undo"),
        ]
    }()

    /// The shortcuts that are repeated on `system`, including that system's own redo key.
    private static func keys(on system: HostSystem) -> [(line: String, isZoom: Bool, portuguese: String, english: String)] {
        guard let redo = CommonCommand.redo.keys(on: system).first.flatMap({ try? Action.press($0).line }) else { return commonKeys }
        return commonKeys + [(redo, false, "refaz", "redo")]
    }

    // MARK: - The words

    /// "The same again", whatever was done. As everywhere here, "one" is already the "1" of `TextNormalizer`.
    static let again: Set<String> = [
        "de novo", "mais uma vez", "outra vez", "repete", "repete isso", "again", "1 more time", "once more", "repeat that",
    ]
    /// "More of it", after what has an amount: a time, volume, zoom, scrolling.
    static let more: Set<String> = [
        "mais", "mais um pouco", "um pouco mais", "mais um pouquinho", "um pouquinho mais", "more", "a bit more", "a little more",
        "a little bit more", "some more", "little more",
    ]
    /// "One more", after what is counted: the next, the previous, undo, redo.
    private static let oneMore: Set<String> = ["mais uma", "mais um", "1 more", "another 1"]
    private static let some: Set<String> = [
        "um pouco", "um pouquinho", "mais um pouco", "mais um pouquinho", "um pouco mais", "mais", "a bit", "a little", "a little bit",
        "a bit more", "a little more", "some more", "more",
    ]

    /// Whether `words` ask for the same scroll, tab or time again, and nothing else.
    static func repeats(_ words: [String]) -> Bool {
        let joined = MediaCommands.trimmingSoftTail(words).joined(separator: " ")
        return again.contains(joined) || more.contains(joined)
    }

    /// Whether `words` start as a repeat does. With no name and nothing to go on with, they are talk ("de novo", "mais uma
    /// pessoa vem hoje").
    static func opensAsRepeat(_ words: [String]) -> Bool {
        guard let first = words.first else { return false }
        return ["mais", "more", "again", "another"].contains(first)
            || [["de", "novo"], ["outra", "vez"], ["1", "more"], ["once", "more"]].contains(Array(words.prefix(2)))
    }

    /// Whether `text` goes on with `line`.
    static func goesOn(_ text: String, after line: String?, on system: HostSystem = .current) -> Bool {
        guard let line else { return false }
        let words = TextNormalizer.words(FastPathEngine.stripRequestLeadIns(TextNormalizer.normalize(text)))
        return (line.hasPrefix("scroll ") && repeats(words)) || (TabCommands.isSwitchLine(line) && TabCommands.isFollowUp(words: words))
            || spelledOut(words, after: line, portuguese: true, on: system) != nil
    }

    /// Whether the words are offered to somebody rather than asked for: "mais um pouco?", heard by an open microphone. A
    /// time said whole ("mais 10 segundos?") is a request even so.
    static func isOffered(_ words: [String], by transcript: Transcript) -> Bool {
        guard transcript.origin == .openMicrophone, opensAsRepeat(words) || repeats(words),
              transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") else { return false }
        return MediaCommands.length(MediaCommands.trimmingSoftTail(words)) == nil
    }

    // MARK: - The whole request

    /// The request `words` (normalized, lead-ins gone) stand for right after `line`, whole; nil when they do not go on with
    /// it, and for a scroll or a tab, whose lines the grammar repeats by themselves.
    static func spelledOut(_ words: [String], after line: String, portuguese: Bool, on system: HostSystem = .current) -> String? {
        let words = MediaCommands.trimmingSoftTail(words)
        let joined = words.joined(separator: " ")
        if line.hasPrefix(skipMark), let last = Int(line.dropFirst(skipMark.count)) {
            return skip(words, after: last).map { said($0, portuguese: portuguese) }
        }
        if line.hasPrefix(volumeMark), let steps = Int(line.dropFirst(volumeMark.count)) {
            guard again.contains(joined) || more.contains(joined) else { return nil }
            let amount = abs(steps) == 1 ? (" um pouco", " a bit") : abs(steps) > 2 ? (" muito", " a lot") : ("", "")
            // The English grammar takes the amount after the noun.
            return portuguese ? (steps > 0 ? "aumenta" : "abaixa") + amount.0 + " o volume"
                : (steps > 0 ? "raise" : "lower") + " the volume" + amount.1
        }
        let counted = again.contains(joined) || oneMore.contains(joined)
        if line.hasPrefix(trackMark) {
            guard counted else { return nil }
            let next = line.contains(" next ")
            if line.hasSuffix(" heard") { return portuguese ? (next ? "próxima música" : "música anterior") : (next ? "next song" : "previous song") }
            if line.hasSuffix(" media") { return portuguese ? (next ? "próximo vídeo" : "vídeo anterior") : (next ? "next video" : "previous video") }
            return portuguese ? (next ? "próxima" : "anterior") : (next ? "next" : "previous")
        }
        if let key = keys(on: system).first(where: { $0.line == line }) {
            guard key.isZoom ? again.contains(joined) || more.contains(joined) : counted else { return nil }
            return portuguese ? key.portuguese : key.english
        }
        return nil
    }

    /// How far to go after having gone `last` seconds. A time with no direction goes the same way; "volta" and "avança" say
    /// theirs. A number alone is in seconds, whatever the unit was before.
    private static func skip(_ words: [String], after last: Int) -> Int? {
        let joined = words.joined(separator: " ")
        if again.contains(joined) || more.contains(joined) { return last }
        let same = last < 0 ? -1 : 1
        if let length = MediaCommands.length(words) {
            switch length.way {
            case .forward: return length.seconds
            case .back, .less: return -length.seconds
            case .more: return same * length.seconds
            }
        }
        // "One more" is no second.
        func number(_ word: String) -> Int? { Int(word).flatMap { (2...600).contains($0) ? $0 : nil } }
        if words.count == 2 {
            if ["mais", "another"].contains(words[0]), let seconds = number(words[1]) { return same * seconds }
            if words[1] == "more", let seconds = number(words[0]) { return same * seconds }
        }
        var rest = words
        if rest.first == "go" { rest.removeFirst() }
        guard let verb = rest.first else { return nil }
        let way: Int
        if MediaCommands.backwardVerbs.contains(verb) { way = -1 } else if forwardVerbs.contains(verb) { way = 1 } else { return nil }
        rest.removeFirst()
        if some.contains(rest.joined(separator: " ")) { return way * abs(last) }
        if rest.first == "mais" { rest.removeFirst() }
        if rest.last == "more" { rest.removeLast() }
        return rest.count == 1 ? number(rest[0]).map { way * $0 } : nil
    }

    /// Without "passa" and "fast", which need the time said whole.
    private static let forwardVerbs = MediaCommands.forwardVerbs.subtracting(["passa", "passar", "fast"])

    static func said(_ seconds: Int, portuguese: Bool) -> String {
        let total = abs(seconds)
        let units = portuguese ? ["hora", "minuto", "segundo"] : ["hour", "minute", "second"]
        let parts = zip([total / 3600, total % 3600 / 60, total % 60], units).filter { $0.0 > 0 }
            .map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
        let verb = portuguese ? (seconds > 0 ? "pula" : "volta") : (seconds > 0 ? "skip" : "go back")
        return ([verb] + parts).joined(separator: " ")
    }
}

extension FastPathEngine {
    /// The whole request that `transcript` stands for right after `line` ("mais 10" after a skip is "pula 10 segundos");
    /// nil when its words are read as they are.
    public func wholeRequest(_ transcript: Transcript, after line: String?) -> Transcript? {
        guard let line else { return nil }
        let words = body(of: transcript).words
        guard let text = FollowUpRequest.spelledOut(words, after: line, portuguese: !transcript.locale.lowercased().hasPrefix("en"), on: system)
        else { return nil }
        var whole = transcript
        whole.text = text
        return whole
    }
}
