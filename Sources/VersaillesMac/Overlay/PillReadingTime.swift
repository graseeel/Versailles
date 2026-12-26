import Foundation
import VersaillesCore

/// How long the pill keeps the words of a state after the session that wrote them is over.
enum PillReadingTime {
    /// How long an interruption that explains itself (a safety refusal, "Não posso digitar em campos de senha")
    /// stays readable. While it shows, the end of the session ("Pronto", then hiding) waits, as for an error:
    /// the text turn used to end 0.2 s after the refusal and the pill went to "Pronto" (tests 1.5 and 7.1).
    static let explanation: Duration = .seconds(3)
    static let error: Duration = .seconds(6)

    /// The readable hold of a state, nil when it has none: an error, or an interruption with words.
    static func hold(for state: AgentState, detail: String?) -> Duration? {
        guard let detail, !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        switch state {
        case .error: return error
        case .interrupted: return isQuestion(state, detail) ? error : explanation
        default: return nil
        }
    }

    /// The assistant asked something back: read whole, for as long as an error, but with the neutral icon and nothing
    /// to try again.
    static func isQuestion(_ state: AgentState, _ detail: String?) -> Bool {
        state == .interrupted && detail?.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") == true
    }
}
