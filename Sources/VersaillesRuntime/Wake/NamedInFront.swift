import Foundation
import VersaillesCore
import VersaillesPlatform

/// Whether words the rule of the open window refused say what is written on something that is clicked in the window in
/// front: "clique em assinar o plano pessoal", with a button "Assinar o plano pessoal".
///
/// The screen is read on this Mac, once, only for a short sentence that may be a name, and only to compare words: nothing of
/// it is kept, written in a log or sent. The words asked for stay the person's; what is on the screen only lets them in.
public enum NamedInFront {
    /// What the person reads as something to click. A field is written in, and a text only read.
    private static let clicked: Set<ElementRole> = [.button, .link, .tab, .menuItem, .checkbox, .radio, .popUpButton, .row, .cell]
    /// A longer text is a passage: it has the words of any sentence.
    private static let longestName = 60

    /// `said`: the words that may be a name (`OpenMicrophoneFilter.mayBeNamed`).
    static func isNamed(_ said: (words: String, isPointed: Bool), on snapshot: AccessibilitySnapshot) -> Bool {
        let asked = TargetClickCheck.namingWords(of: said.words)
        // With no order before it, a single word is of any talk.
        guard !asked.isEmpty, said.isPointed || asked.count > 1 else { return false }
        return snapshot.elements.contains { element in
            guard clicked.contains(element.role), element.isEnabled, let name = LocalTargetWords.visibleText(element),
                  name.count <= longestName else { return false }
            let written = TargetClickCheck.namingWords(of: name)
            func has(_ words: [String], in others: [String]) -> Bool {
                words.allSatisfy { word in others.contains { TargetClickCheck.isSameWord(word, $0) } }
            }
            guard has(asked, in: written) else { return false }
            return said.isPointed && asked.count > 1 || has(written, in: asked)
        }
    }

    public static func isNamed(_ request: String, by reader: any AccessibilityReader) async -> Bool {
        guard let said = OpenMicrophoneFilter.mayBeNamed(request), !Task.isCancelled else { return false }
        var query = AccessibilityQuery(maxElements: 500, maxDepth: 32, interactiveOnly: false, includeOffscreen: false)
        // Only the controls of a page, and nothing a step points at: the reading waits for no other.
        query.controlsOnly = true
        query.record = .nothing
        guard let snapshot = try? await reader.snapshot(query) else { return false }
        return isNamed(said, on: snapshot)
    }
}
