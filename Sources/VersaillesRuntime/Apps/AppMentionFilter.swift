import Foundation
import VersaillesCore

/// Active `@` mention query detected immediately before the caret.
public struct AppMentionTrigger: Hashable, Sendable {
    /// UTF-16 offset of the `@` character in the composer's raw text.
    public var anchorUTF16Offset: Int
    /// UTF-16 length covering `@` plus any typed filter query up to the caret.
    public var lengthUTF16: Int
    /// Filter query text after `@` (may be empty right after typing `@`).
    public var query: String

    public init(anchorUTF16Offset: Int, lengthUTF16: Int, query: String) {
        self.anchorUTF16Offset = anchorUTF16Offset
        self.lengthUTF16 = lengthUTF16
        self.query = query
    }
}

/// Pure, local-only filter for `@` application mentions.
///
/// Only installed applications from `InstalledAppsCatalog` enter this filter; files never appear.
/// Matching ignores case and diacritics, and displayed names always stay in the system language.
public struct AppMentionFilter: Sendable {
    public static let defaultLimit = 6

    private struct IndexedApp: Sendable {
        let app: InstalledApp
        let normalizedDisplay: String
        let displayWords: [String]
        let normalizedAlternates: [String]
    }

    private let indexed: [IndexedApp]

    public init(apps: [InstalledApp]) {
        indexed = apps.sortedForCatalog().map { app in
            let normalizedDisplay = AppNameMatcher.normalize(app.displayName)
            let displayWords = normalizedDisplay.split(separator: " ").map(String.init)
            var alternates: [String] = []
            for alternate in app.alternateNames {
                let normalized = AppNameMatcher.normalize(alternate)
                if !normalized.isEmpty, normalized != normalizedDisplay, !alternates.contains(normalized) {
                    alternates.append(normalized)
                }
            }
            return IndexedApp(
                app: app,
                normalizedDisplay: normalizedDisplay,
                displayWords: displayWords,
                normalizedAlternates: alternates
            )
        }
    }

    /// Returns up to `limit` installed applications matching `query`.
    public func filter(query: String, limit: Int = AppMentionFilter.defaultLimit) -> [InstalledApp] {
        guard limit > 0, !indexed.isEmpty else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return Array(indexed.prefix(limit).map(\.app))
        }
        let normalizedQuery = AppNameMatcher.normalize(trimmed)
        guard !normalizedQuery.isEmpty else { return [] }

        var ranked: [(rank: Int, index: Int, app: InstalledApp)] = []
        ranked.reserveCapacity(min(indexed.count, limit * 2))

        for (index, entry) in indexed.enumerated() {
            if let rank = matchRank(entry: entry, query: normalizedQuery) {
                ranked.append((rank, index, entry.app))
            }
        }
        ranked.sort { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            return lhs.index < rhs.index
        }
        return Array(ranked.prefix(limit).map(\.app))
    }

    private func matchRank(entry: IndexedApp, query: String) -> Int? {
        if entry.normalizedDisplay == query { return 0 }
        if entry.normalizedDisplay.hasPrefix(query) { return 1 }
        if entry.displayWords.contains(where: { $0.hasPrefix(query) }) { return 2 }
        if entry.normalizedDisplay.contains(query) { return 3 }
        if entry.normalizedAlternates.contains(where: { $0 == query || $0.hasPrefix(query) }) { return 4 }
        return nil
    }
}

/// Pure text + inline application-mention document model.
///
/// Mirrors AppKit's `NSTextStorage` representation: each tagged application occupies a single
/// object-replacement scalar (`\u{FFFC}`) in `rawText`, paired in left-to-right order with
/// `mentions`. Backspace therefore removes an entire mention atomically, and serialization produces
/// both readable text (`@DisplayName`) and structured `[MentionedApplication]` values.
public struct AppMentionComposer: Hashable, Sendable {
    public static let attachmentScalar: UnicodeScalar = "\u{FFFC}"
    public static let attachmentCharacter: Character = "\u{FFFC}"
    public static let attachmentString: String = "\u{FFFC}"
    private static let attachmentUTF16: UInt16 = 0xFFFC
    private static let atUTF16: UInt16 = 0x0040

    public private(set) var rawText: String
    public private(set) var mentions: [MentionedApplication]

    public init(rawText: String = "", mentions: [MentionedApplication] = []) {
        self.rawText = rawText
        self.mentions = mentions
    }

    /// Plain text serialized for routing and transcripts: each mention pill expands to `@DisplayName`.
    public var serializedText: String {
        guard !mentions.isEmpty else { return rawText }
        var output = ""
        output.reserveCapacity(rawText.count + mentions.count * 12)
        var mentionIndex = 0
        for scalar in rawText.unicodeScalars {
            if scalar == Self.attachmentScalar {
                if mentionIndex < mentions.count {
                    output.append("@")
                    output.append(mentions[mentionIndex].displayName)
                    mentionIndex += 1
                }
            } else {
                output.unicodeScalars.append(scalar)
            }
        }
        return output
    }

    public var isEmpty: Bool {
        rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && mentions.isEmpty
    }

    /// Replaces the whole composer with plain text (clearing mentions).
    public mutating func setPlainText(_ text: String) {
        rawText = text
        mentions = []
    }

    /// Synchronizes directly from an external rich text view whose `\u{FFFC}` slots correspond to `mentions`.
    public mutating func replace(rawText: String, mentions: [MentionedApplication]) {
        self.rawText = rawText
        self.mentions = mentions
    }

    /// Fast O(n) trigger scan: returns `nil` immediately when there is no `@` in `rawText`.
    public func activeTrigger(cursorUTF16Offset: Int) -> AppMentionTrigger? {
        let utf16 = rawText.utf16
        guard !utf16.isEmpty else { return nil }
        let clampedCursor = min(max(cursorUTF16Offset, 0), utf16.count)
        guard clampedCursor > 0 else { return nil }

        // Performance fast path: do zero work when no `@` exists anywhere before the caret.
        let prefix = Array(utf16.prefix(clampedCursor))
        var atIndex: Int?
        for i in stride(from: prefix.count - 1, through: 0, by: -1) {
            let unit = prefix[i]
            if unit == Self.attachmentUTF16 || unit == 0x000A || unit == 0x000D {
                return nil
            }
            if unit == Self.atUTF16 {
                atIndex = i
                break
            }
        }
        guard let anchor = atIndex else { return nil }

        // Do not trigger inside email addresses or words (`user@host`); require start, whitespace, or opening punctuation.
        if anchor > 0 {
            let before = prefix[anchor - 1]
            let validBoundary = before == 0x0020 || before == 0x0009 || before == 0x000A || before == 0x000D
                || before == 0x0028 || before == 0x005B || before == 0x0022 || before == 0x0027
                || before == Self.attachmentUTF16
            if !validBoundary { return nil }
        }

        let queryStart = anchor + 1
        // A space immediately after `@` (`"@ "`) cancels the mention trigger.
        if queryStart < prefix.count, prefix[queryStart] == 0x0020 || prefix[queryStart] == 0x0009 {
            return nil
        }

        let queryUnits = Array(prefix[queryStart..<clampedCursor])
        let query = String(decoding: queryUnits, as: UTF16.self)
        return AppMentionTrigger(
            anchorUTF16Offset: anchor,
            lengthUTF16: clampedCursor - anchor,
            query: query
        )
    }

    /// Replaces `trigger` with a single `\u{FFFC}` pill token for `app` and returns the new caret UTF-16 offset.
    @discardableResult
    public mutating func insertMention(_ app: MentionedApplication, replacing trigger: AppMentionTrigger) -> Int {
        let utf16 = rawText.utf16
        let startOffset = min(max(trigger.anchorUTF16Offset, 0), utf16.count)
        let endOffset = min(max(startOffset + trigger.lengthUTF16, startOffset), utf16.count)
        let startIndex = utf16.index(utf16.startIndex, offsetBy: startOffset)
        let endIndex = utf16.index(utf16.startIndex, offsetBy: endOffset)

        let precedingMentions = utf16[utf16.startIndex..<startIndex].reduce(into: 0) { count, unit in
            if unit == Self.attachmentUTF16 { count += 1 }
        }
        let replacedMentions = utf16[startIndex..<endIndex].reduce(into: 0) { count, unit in
            if unit == Self.attachmentUTF16 { count += 1 }
        }

        rawText.replaceSubrange(startIndex..<endIndex, with: Self.attachmentString)
        let safeInsert = min(precedingMentions, mentions.count)
        let safeRemoveEnd = min(safeInsert + replacedMentions, mentions.count)
        mentions.replaceSubrange(safeInsert..<safeRemoveEnd, with: [app])
        return startOffset + 1
    }

    /// Deletes one character or an entire mention pill immediately before `cursorUTF16Offset`.
    /// Returns the new caret UTF-16 offset.
    @discardableResult
    public mutating func deleteBackward(cursorUTF16Offset: Int) -> Int {
        let utf16 = rawText.utf16
        let clamped = min(max(cursorUTF16Offset, 0), utf16.count)
        guard clamped > 0 else { return 0 }

        let endIndex = utf16.index(utf16.startIndex, offsetBy: clamped)
        let previousUnitIndex = utf16.index(before: endIndex)

        if utf16[previousUnitIndex] == Self.attachmentUTF16 {
            let mentionIndex = utf16[utf16.startIndex..<previousUnitIndex].reduce(into: 0) { count, unit in
                if unit == Self.attachmentUTF16 { count += 1 }
            }
            rawText.removeSubrange(previousUnitIndex..<endIndex)
            if mentionIndex < mentions.count {
                mentions.remove(at: mentionIndex)
            }
            return clamped - 1
        }

        let charEnd = endIndex.samePosition(in: rawText) ?? rawText.endIndex
        guard charEnd > rawText.startIndex else { return clamped }
        let charStart = rawText.index(before: charEnd)
        let removedUTF16Count = rawText.utf16.distance(from: charStart, to: charEnd)
        rawText.removeSubrange(charStart..<charEnd)
        return max(0, clamped - removedUTF16Count)
    }
}
