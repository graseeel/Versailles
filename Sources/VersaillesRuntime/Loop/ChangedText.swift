import Foundation
import VersaillesCore

/// A change that a request made in a text that was there: all of it before and after, for "volta como estava" to put back.
///
/// Only in memory, with the conversation it is of (`RecentConversation`), and gone with it. It goes to no model and to no log.
struct ChangedText: Hashable, Sendable {
    let before: String, after: String
    let app: AppRef
    /// What was known of the text before the change, for the next request to be about it again.
    var text: RecentConversation.Text?
    /// A text of its own was written there, below what there was: "volta o primeiro", after it was changed, is of the first one of that text.
    var begins = false

    static let kept = 8
    private static let longest = 60_000

    /// Nil when nothing is another, when there was no text, and when some of it is for its owner alone.
    init?(before: String, after: String, app: AppRef, text: RecentConversation.Text? = nil) {
        guard before.utf16.count <= Self.longest, after.utf16.count <= Self.longest, !Self.isBlank(before), before != after,
              WritingPlan.isFreeToLeave(before), WritingPlan.isFreeToLeave(after) else { return nil }
        (self.before, self.after, self.app, self.text) = (before, after, app, text)
    }

    /// `there` without this change. Words that the person wrote around it since stay as they are, and with some in the middle of it, or
    /// with what it left there twice, nobody can say what to take: nil.
    func undone(in there: String) -> String? {
        if TextPlacement.isAll(after, of: there) || Self.isBlank(after) && Self.isBlank(there) { return before }
        guard let change = TextChange.difference(from: after, to: before) else { return nil }
        let left = String(decoding: Array(after.utf16)[change.range], as: UTF16.self), pieces = there.components(separatedBy: left)
        guard pieces.count == 2, left.filter({ $0.isLetter || $0.isNumber }).count >= 4 else { return nil }
        return pieces.joined(separator: change.text)
    }

    /// `there` as it was before the last of `changes`, or before the first of them, and the ones that may still be undone. Nil when it is none
    /// of the texts they left, and when what goes back has a picture, which nobody can type.
    static func goBack(
        _ going: GoingBack, from there: String, in app: AppRef, after changes: [ChangedText]
    ) -> (whole: String, text: RecentConversation.Text?, left: [ChangedText])? {
        var left = changes, whole = there, last: ChangedText?
        // What the person undid with the keys is undone.
        while let change = left.last, TextPlacement.isAll(change.before, of: there), !TextPlacement.isAll(change.after, of: there) { left.removeLast() }
        while let change = left.last, last == nil || !change.begins, SessionCoordinator.sameApplication(change.app, app), let undone = change.undone(in: whole) {
            (whole, last) = (undone, change)
            left.removeLast()
            if going == .last { break }
        }
        let typed = isBlank(there) ? whole : TextChange.difference(from: there, to: whole)?.text
        guard let last, let typed, !typed.contains("\u{FFFC}") else { return nil }
        return (whole, last.text, left)
    }

    static func isBlank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }
}
