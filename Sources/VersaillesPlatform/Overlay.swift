import Foundation
import VersaillesCore

/// A portable visual style for highlighting a rectangle.
public enum HighlightStyle: String, CaseIterable, Hashable, Codable, Sendable {
    case outline
    case fill
    case pulse
}

/// The floating, user-visible overlay controlled by the agent.
public protocol Overlay: Sendable {
    /// Shows the agent state and optional detail text.
    func show(state: AgentState, detail: String?) async
    /// Highlights a rectangle in global screen coordinates.
    func highlight(_ rect: Rect, style: HighlightStyle) async
    /// Shows where the agent intends to move or click.
    func showPointerIntent(at point: Point) async
    /// Requests user confirmation and returns false when it expires or is denied.
    func requestConfirmation(_ request: ConfirmationRequest) async -> Bool
    /// Adds one line to the question on the screen, if there is one: how to answer it. The question stays as it is.
    func showConfirmationHint(_ text: String) async
    /// Says under the question `question`, from its start, that it can be answered by voice; nil takes that back. Kept for
    /// it when it is not on the screen yet. The question does not change to make room: with none, nothing is said.
    func inviteSpokenAnswer(_ text: String?, to question: UUID) async
    /// Writes the answer to a question while it is being written: `text` is all of it so far. With `isComplete` nothing
    /// else comes, and it stays for as long as it takes to read. Plain text: nothing in it is a link or a command.
    func showAnswer(_ text: String, isComplete: Bool) async
    /// A word back to a "thank you": shown as an answer, and gone in a moment.
    func showCourtesy(_ text: String) async
    /// Hides all overlay UI.
    func hide() async
}

extension Overlay {
    public func showConfirmationHint(_ text: String) async {}
    public func inviteSpokenAnswer(_ text: String?, to question: UUID) async {}

    /// An overlay with no place for an answer shows it whole, as words that explain themselves.
    public func showAnswer(_ text: String, isComplete: Bool) async {
        if isComplete { await show(state: .interrupted, detail: text) }
    }

    public func showCourtesy(_ text: String) async { await showAnswer(text, isComplete: true) }
}
