import Foundation
import VersaillesCore
import VersaillesRuntime

/// The `@` list of the bar: what it offers for what is typed, which row is marked and what was tagged. The rules are the
/// Mac's (`AppMentionComposer`, `AppMentionFilter` and the list of its panel). The field of Windows is plain text, where a
/// tag stands as its "@Name": everything here counts in UTF-16 units, as the field does.
struct WindowsMentionPicker {
    private(set) var tags: [MentionedApplication] = []
    private(set) var suggestions: [InstalledApp] = []
    private(set) var selected = 0
    private(set) var isOpen = false
    private var composer = AppMentionComposer()
    private var trigger: AppMentionTrigger?
    /// Esc closed the list of this `@`: it stays closed while what follows it is typed.
    private var dismissed: Int?
    private var filter: AppMentionFilter?

    /// The field changed, or its caret moved. `apps` is asked for only when there is a list to show.
    mutating func typed(_ field: String, caret: Int, apps: () -> [InstalledApp]) {
        let read = Self.read(field, caret: caret, tags: tags)
        (tags, composer) = (read.composer.mentions, read.composer)
        guard let now = composer.activeTrigger(cursorUTF16Offset: read.caret) else {
            dismissed = nil
            return close()
        }
        if dismissed == now.anchorUTF16Offset {
            trigger = now
            return close(keeping: now)
        }
        dismissed = nil
        let asked = trigger?.query
        trigger = now
        let filter = self.filter ?? AppMentionFilter(apps: apps())
        self.filter = filter
        suggestions = filter.filter(query: now.query)
        if !isOpen || asked != now.query || selected >= suggestions.count { selected = 0 }
        isOpen = true
    }

    /// Up and down, around the list.
    mutating func move(_ delta: Int) {
        guard isOpen, !suggestions.isEmpty else { return }
        selected = ((selected + delta) % suggestions.count + suggestions.count) % suggestions.count
    }

    mutating func mark(_ row: Int) {
        if isOpen, suggestions.indices.contains(row) { selected = row }
    }

    /// Tags the marked app, or the one of `row`, in the place of what was typed. The field's new text and caret.
    mutating func take(_ row: Int? = nil) -> (text: String, caret: Int)? {
        let row = row ?? selected
        guard isOpen, suggestions.indices.contains(row), let trigger else { return nil }
        let app = suggestions[row]
        let mark = composer.insertMention(MentionedApplication(bundleID: app.bundleID, displayName: app.displayName), replacing: trigger)
        tags = composer.mentions
        // Each mark before the caret is a whole "@Name" in the field.
        let before = composer.rawText.utf16.prefix(mark).filter { $0 == Self.mark }.count
        let caret = mark + tags.prefix(before).reduce(0) { $0 + Self.written($1).count - 1 }
        close()
        return (composer.serializedText, caret)
    }

    /// Esc: closes the list and leaves the bar. False when there is no list.
    mutating func dismiss() -> Bool {
        guard isOpen else { return false }
        dismissed = trigger?.anchorUTF16Offset
        close(keeping: trigger)
        return true
    }

    /// The tags still whole in `text`, in the order they stand.
    func mentions(in text: String) -> [MentionedApplication] {
        Self.read(text, caret: 0, tags: tags).composer.mentions
    }

    mutating func reset() {
        self = WindowsMentionPicker()
    }

    /// How a tag stands in the field.
    static func written(_ tag: MentionedApplication) -> [UInt16] { Array(("@" + tag.displayName).utf16) }

    private static let mark: UInt16 = 0xFFFC

    private mutating func close(keeping trigger: AppMentionTrigger? = nil) {
        (isOpen, suggestions, selected, filter, self.trigger) = (false, [], 0, nil, trigger)
    }

    /// The field as the composer of the Mac sees it: one mark for each tag still whole, and the caret where that leaves it.
    /// A tag typed into is a tag no longer.
    private static func read(_ field: String, caret: Int, tags: [MentionedApplication]) -> (composer: AppMentionComposer, caret: Int) {
        let units = Array(field.utf16)
        var raw: [UInt16] = [], kept: [MentionedApplication] = [], from = 0, moved = caret
        for tag in tags {
            let written = written(tag)
            guard units.count - from >= written.count,
                  let at = (from...(units.count - written.count)).first(where: { units[$0..<($0 + written.count)].elementsEqual(written) })
            else { continue }
            raw += units[from..<at]
            raw.append(mark)
            kept.append(tag)
            from = at + written.count
            if caret >= from { moved -= written.count - 1 } else if caret > at { moved = raw.count }
        }
        raw += units[from...]
        return (AppMentionComposer(rawText: String(decoding: raw, as: UTF16.self), mentions: kept), moved)
    }
}
