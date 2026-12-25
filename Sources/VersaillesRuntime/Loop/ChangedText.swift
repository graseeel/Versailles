import Foundation
import VersaillesCore

/// A change that a request made in a text that was there: all of it before and after, for "volta como estava" to put back.
///
/// Only in memory, with the conversation it is of (`RecentConversation`), and gone with it. It goes to no model and to no log.
struct ChangedText: Hashable, Sendable {
    let before: String, after: String
    let place: Place
    /// What was known of the text before the change, for the next request to be about it again.
    var text: RecentConversation.Text?
    /// A text of its own was written there, below what there was: "volta o primeiro", after it was changed, is of the first one of that text.
    var begins = false

    static let kept = 8
    private static let longest = 60_000

    /// Nil when nothing is another, when there was no text, and when some of it is for its owner alone.
    init?(before: String, after: String, at place: Place, text: RecentConversation.Text? = nil) {
        guard before.utf16.count <= Self.longest, after.utf16.count <= Self.longest, !Self.isBlank(before), before != after,
              WritingPlan.isFreeToLeave(before), WritingPlan.isFreeToLeave(after) else { return nil }
        (self.before, self.after, self.place, self.text) = (before, after, place, text)
    }

    /// Whether `there`, in `here`, is the text this change left. Another note has some of its words, so it has to be nearly all of them; and an
    /// empty box says nothing, so it has to be the very same one.
    func left(_ there: String, in here: Place) -> Bool {
        if Self.isBlank(after) || Self.isBlank(there) { return Self.isBlank(after) && Self.isBlank(there) && place.isSurely(here) }
        return place.mayBe(here) && (TextPlacement.isAll(after, of: there) || TextChange.isStill(after, in: there))
    }

    /// `there` without this change. Words that the person wrote around it since stay as they are, and with some in the middle of it, or
    /// with what it left there twice, nobody can say what to take: nil.
    func undone(in there: String) -> String? {
        if TextPlacement.isAll(after, of: there) || Self.isBlank(after) && Self.isBlank(there) { return before }
        return TextChange.undoing(after, from: before, in: there)
    }

    /// `there` as it was before the last of `changes`, or before the first of them, and the ones that may still be undone. Only the changes of the
    /// text that is `here` count: the ones of another note stay, for when that one is open. Nil when it is none of the texts they left, and when
    /// what goes back has a picture, which nobody can type.
    static func goBack(
        _ going: GoingBack, from there: String, in here: Place, after changes: [ChangedText]
    ) -> (whole: String, text: RecentConversation.Text?, left: [ChangedText])? {
        var left = changes, whole = there, last: ChangedText?
        for (index, change) in changes.enumerated().reversed() where change.place.mayBe(here) {
            // What the person undid with the keys is undone.
            if last == nil, TextPlacement.isAll(change.before, of: there), !TextPlacement.isAll(change.after, of: there) {
                left.remove(at: index)
                continue
            }
            guard change.left(whole, in: here) else {
                // Of this text, and with too much changed since: what was before that is no way back from here.
                if !isBlank(whole), TextChange.isAVersion(whole, of: change.after) { break }
                continue
            }
            guard last == nil || !change.begins, let undone = change.undone(in: whole) else { break }
            (whole, last) = (undone, change)
            left.remove(at: index)
            if going == .last { break }
        }
        let typed = isBlank(there) ? whole : TextChange.difference(from: there, to: whole)?.text
        guard let last, let typed, !typed.contains("\u{FFFC}") else { return nil }
        return (whole, last.text, left)
    }

    static func isBlank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }

    /// Where a text is, to know it from the same words in another window, and an empty box from the one of another conversation.
    ///
    /// Of what is on the screen around it only numbers are kept, which nobody reads back.
    struct Place: Hashable, Sendable {
        let app: AppRef
        private var window: UInt64?, page: UInt64?, title: [Int] = []
        private var role: String?, names: [Int: Int] = [:], x: Int?, width: Int?
        /// What is over the box, in its own column: whose conversation it is, and what was said there.
        private var above: Set<Int> = []
        /// What is selected in a list beside it. Nil when that is called by the first line of the text itself, as a note is.
        private var selected: Set<Int>? = []

        /// `text`: what the box holds, which may give a name to the box, to the window and to the row it is opened from.
        init(app: AppRef, field: ScreenElement? = nil, on screen: AccessibilitySnapshot? = nil, holding text: String = "") {
            self.app = app
            // "Ana, chego às dez" begins with the name of whom it is for, which is no name taken from the text.
            let line = TextNormalizer.words(TextNormalizer.normalize(text.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) }.map(String.init) ?? ""))
            func isTheLine(_ name: [String]) -> Bool { name.count >= 3 && line.starts(with: name) || line.count >= 2 && name.starts(with: line) }
            func words(_ name: String?) -> [String] { TextNormalizer.words(TextNormalizer.normalize(name ?? "")) }
            func number(_ name: String?) -> Int? {
                // One that is kept from the session says only how long it is.
                if let name, name.hasPrefix("<hidden len=") { return name.hashValue }
                // The time of a message and a count change by themselves.
                let name = words(name).filter { !$0.allSatisfy(\.isNumber) }
                return name.isEmpty || isTheLine(name) ? nil : name.hashValue
            }
            if let screen {
                (window, page) = (screen.windowIdentity, screen.pageFingerprint)
                let name = screen.windowTitle.map { PageName.lastingTitle(of: $0, in: app) } ?? []
                if !isTheLine(name) { title = name.map(\.hashValue) }
            }
            guard let field else { return }
            role = field.rawRole
            for (index, name) in [field.title, field.label, field.placeholder, field.help].enumerated() { names[index] = number(name) }
            guard let frame = field.frame else { return }
            (x, width) = (Int(frame.origin.x.rounded()), Int(frame.size.width.rounded()))
            for element in screen?.elements ?? [] where element.id != field.id {
                let name = [element.label, element.title, element.value].compactMap { $0 }.first { !$0.isEmpty }
                if element.isSelected, [.row, .cell].contains(element.role) {
                    if isTheLine(words(name)) { selected = nil } else if let number = number(name?.split(separator: ",").first.map(String.init)) { selected?.insert(number) }
                } else if [.staticText, .group, .row, .cell].contains(element.role), let place = element.frame, let number = number(name),
                          place.origin.y + place.size.height <= frame.origin.y + 2, place.origin.x < frame.origin.x + frame.size.width,
                          place.origin.x + place.size.width > frame.origin.x {
                    above.insert(number)
                }
            }
        }

        /// Whether a text there may be the one that was here: it is in no other window, on no other page and in no other sort of box.
        func mayBe(_ other: Place) -> Bool {
            func agree<Value: Equatable>(_ one: Value?, _ two: Value?) -> Bool { one == nil || two == nil || one == two }
            return SessionCoordinator.sameApplication(app, other.app) && agree(window, other.window) && agree(page, other.page) && agree(role, other.role)
        }

        /// Whether the box there is this one, with no text in it to say so: all that is known around it is as it was.
        func isSurely(_ other: Place) -> Bool {
            func isNear(_ one: Int?, _ two: Int?) -> Bool { one.flatMap { one in two.map { abs(one - $0) <= 2 } } ?? (one == two) }
            let isKnown = window != nil && other.window != nil || !title.isEmpty && !other.title.isEmpty
            return isKnown && mayBe(other) && isNear(x, other.x) && isNear(width, other.width)
                && names.allSatisfy { other.names[$0.key] == nil || other.names[$0.key] == $0.value }
                && (title.isEmpty || other.title.isEmpty || title.starts(with: other.title) || other.title.starts(with: title))
                && (selected == nil || selected == other.selected)
                // A message more moves the others up.
                && (above.isEmpty ? other.above.isEmpty : above.intersection(other.above).count * 5 >= above.count * 3)
        }
    }
}
