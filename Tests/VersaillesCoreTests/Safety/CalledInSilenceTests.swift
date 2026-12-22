import Foundation
import Testing
@testable import VersaillesCore

/// A request called by name with nothing playing: one set decides what it asks about before running. Somebody else in the
/// room can say the name, so what reaches other people or spends waits.
@Suite("Called by name, with nothing playing")
struct CalledInSilenceTests {
    private func asks(_ speaker: RequestSpeaker, _ reason: SafetyReason, _ set: Set<SafetyReason>? = nil) -> Bool {
        let step = ActionStep(id: UUID(), action: .click(target: .element(ElementID(rawValue: "b")), button: .left, count: 1), origin: .planner)
        let context = SafetyContext(target: TargetContext(), now: Date(timeIntervalSince1970: 1_700_000_000))
        guard let set else { return ConfirmationCategoryPolicy.asks(step, askedBy: speaker, reasons: [reason], context: context) }
        return ConfirmationCategoryPolicy.asks(step, askedBy: speaker, reasons: [reason], context: context, calledInSilence: set)
    }

    @Test("sending and paying wait; a held shortcut never does", arguments: [SafetyReason.send, .submit, .sharing, .payment, .purchase])
    func whatItAsksAbout(_ reason: SafetyReason) {
        #expect(asks(.caller, reason))
        #expect(!asks(.person, reason))
        #expect(asks(.anyone, reason))
        #expect(asks(.loudspeaker, reason))
    }

    @Test func theRestRuns() {
        #expect(!asks(.caller, .permanentDelete))
        #expect(!asks(.person, .permanentDelete))
        #expect(asks(.anyone, .permanentDelete))
    }

    @Test("with an empty set, such a call counts as the person")
    func theOtherAnswer() {
        for reason in [SafetyReason.send, .submit, .sharing, .payment, .purchase, .permanentDelete] {
            #expect(!asks(.caller, reason, []), "\(reason)")
        }
    }
}
