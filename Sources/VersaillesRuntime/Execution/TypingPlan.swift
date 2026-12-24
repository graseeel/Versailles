import Foundation

/// The limits of typing.
///
/// By default text goes out in blocks, one keyboard event each, with no wait between them (goal, set on
/// 20/12/2026: a list of about 80 characters in under half a second). At 50 ms a character, 82 characters in one
/// piece took 2.3 s in Notes, and 72 arriving in pieces from the model took 3.6 s.
/// The executor still checks the focus and the application in front before every block, and every line break
/// is a Return of its own, checked like any block. Text beyond ``insertThreshold`` characters, or needing more
/// than ``maxBurstGroups`` blocks, is inserted at once instead.
///
/// A non-zero ``characterInterval`` brings back the paced mode, for whoever wants to watch the text being typed:
/// a phrase of about 50 characters then takes about 2.5 s at 50 ms, and longer text goes in larger groups so the
/// whole thing never passes ``maxDuration``.
public struct TypingPacing: Hashable, Sendable {
    /// Wait after each group. Zero (the default): blocks one right after the other.
    public var characterInterval: Duration
    /// Never wait less than this between groups; below it, the text is inserted at once.
    public var minimumInterval: Duration
    /// Ceiling for the time spent between the first group and the last.
    public var maxDuration: Duration
    /// Most UTF-16 code units in one group: macOS takes up to 20 in one keyboard event reliably
    /// (`UnicodeTypingChunker.defaultMaxUTF16Units`), so each group goes out as a single event.
    public var maxGroupUTF16Units: Int
    /// More characters than this are inserted at once.
    public var insertThreshold: Int
    /// Without waits, text that needs more blocks than this is inserted at once: each block costs a focus check.
    public var maxBurstGroups: Int

    public init(
        characterInterval: Duration = .zero,
        minimumInterval: Duration = .milliseconds(10),
        maxDuration: Duration = .seconds(3),
        maxGroupUTF16Units: Int = 20,
        insertThreshold: Int = 800,
        maxBurstGroups: Int = 300
    ) {
        self.characterInterval = max(.zero, characterInterval)
        self.minimumInterval = minimumInterval
        self.maxDuration = maxDuration
        self.maxGroupUTF16Units = max(1, maxGroupUTF16Units)
        self.insertThreshold = max(0, insertThreshold)
        self.maxBurstGroups = max(1, maxBurstGroups)
    }
}

/// How one piece of text is written, decided before anything is sent.
public enum TypingPlan: Hashable, Sendable {
    /// Type each group in order, waiting `interval` between one group and the next (not after the last; zero:
    /// no wait at all).
    case groups([String], interval: Duration)
    /// Too long to watch: insert everything at once.
    case insertAtOnce

    /// Plans `text`.
    ///
    /// Text is normalized to composed form (NFC) first, so "ã" is one visible character whether it arrived
    /// as one scalar or as "a" plus a combining tilde. Groups are cut between *characters as the person sees
    /// them* (grapheme clusters), never inside one: an accent never lands in a different group from its
    /// letter, and an emoji sequence (skin tone, family, flag) is never split.
    public static func make(_ text: String, pacing: TypingPacing = TypingPacing()) -> TypingPlan {
        let characters = Array(text.precomposedStringWithCanonicalMapping)
        guard !characters.isEmpty else { return .groups([], interval: .zero) }
        guard characters.count <= pacing.insertThreshold else { return .insertAtOnce }

        guard pacing.characterInterval > .zero else {
            let groups = blocks(characters, maxUnits: pacing.maxGroupUTF16Units)
            return groups.count <= pacing.maxBurstGroups ? .groups(groups, interval: .zero) : .insertAtOnce
        }

        let maxSteps = max(1, Int(pacing.maxDuration / pacing.characterInterval))
        // Characters per group so that the groups fit in `maxSteps` waits.
        let perGroup = max(1, (characters.count + maxSteps - 1) / maxSteps)

        var groups: [String] = []
        var current = ""
        var currentUnits = 0
        var currentCount = 0
        for character in characters {
            // A line break or a Tab is its own group, so the executor can press the key on its own and check
            // the focus right before it and right after it, like around any other group.
            if isPressedKey(character) {
                if !current.isEmpty { groups.append(current) }
                groups.append(String(character))
                current = ""
                currentUnits = 0
                currentCount = 0
                continue
            }
            let units = String(character).utf16.count
            let full = currentCount >= perGroup || currentUnits + units > pacing.maxGroupUTF16Units
            if full, !current.isEmpty {
                groups.append(current)
                current = ""
                currentUnits = 0
                currentCount = 0
            }
            current.append(character)
            currentUnits += units
            currentCount += 1
        }
        if !current.isEmpty { groups.append(current) }

        // The unit limit can make more groups than the count rule did; stretch the budget over the waits.
        let waits = max(1, groups.count - 1)
        var interval = pacing.characterInterval
        if interval * waits > pacing.maxDuration {
            interval = pacing.maxDuration / waits
        }
        guard interval >= pacing.minimumInterval else { return .insertAtOnce }
        return .groups(groups, interval: interval)
    }

    /// All of `text`, however long, in blocks for the focus to be checked before each one, with no wait. The checks are at most about
    /// ``TypingPacing/maxBurstGroups``: beyond that the blocks are larger.
    static func checkedBlocks(_ text: String, pacing: TypingPacing) -> [String] {
        let text = text.precomposedStringWithCanonicalMapping
        return blocks(Array(text), maxUnits: max(pacing.maxGroupUTF16Units, text.utf16.count / pacing.maxBurstGroups + 1))
    }

    /// The fewest blocks of whole characters, each at most `maxUnits` UTF-16 code units, with every line break
    /// and Tab on its own. A character that would cross the limit (an emoji's surrogate pair, a letter with its
    /// accent) starts the next block instead of being split.
    private static func blocks(_ characters: [Character], maxUnits: Int) -> [String] {
        var groups: [String] = []
        var current = ""
        var currentUnits = 0
        for character in characters {
            if isPressedKey(character) {
                if !current.isEmpty { groups.append(current) }
                groups.append(String(character))
                current = ""
                currentUnits = 0
                continue
            }
            let units = String(character).utf16.count
            if currentUnits + units > maxUnits, !current.isEmpty {
                groups.append(current)
                current = ""
                currentUnits = 0
            }
            current.append(character)
            currentUnits += units
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    /// Whether `text` is nothing but one line break (`\n`, `\r\n`, `\r`, ...), which is pressed as Return.
    public static func isLineBreak(_ text: String) -> Bool {
        text.count == 1 && text.first?.isNewline == true
    }

    /// Whether `text` is nothing but one Tab, which is pressed as the Tab key.
    ///
    /// Tab can move the focus to the next field (a password one, say), or be text, as in a note: either way
    /// the focus is checked before what comes after it.
    public static func isTab(_ text: String) -> Bool {
        text == "\t"
    }

    /// A character that goes out as a key of its own: a line break or a Tab.
    private static func isPressedKey(_ character: Character) -> Bool {
        character.isNewline || character == "\t"
    }

    /// Splits `text` into runs of text and single line breaks or Tabs, in order.
    public static func splittingLineBreaks(_ text: String) -> [String] {
        var pieces: [String] = []
        var current = ""
        for character in text {
            if isPressedKey(character) {
                if !current.isEmpty { pieces.append(current) }
                pieces.append(String(character))
                current = ""
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    /// Time spent waiting between groups: the whole plan lasts this plus the time to send each group.
    public var totalWait: Duration {
        switch self {
        case let .groups(groups, interval): interval * max(0, groups.count - 1)
        case .insertAtOnce: .zero
        }
    }
}
