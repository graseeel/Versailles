import Foundation
import Testing
@testable import VersaillesCore

/// A request called by name with nothing playing: one set decides what it asks about before running.
@Suite("Called by name, with nothing playing")
struct CalledInSilenceTests {
    private func asks(_ speaker: RequestSpeaker, _ reason: SafetyReason, _ set: Set<SafetyReason>? = nil) -> Bool {
        let step = ActionStep(id: UUID(), action: .click(target: .element(ElementID(rawValue: "b")), button: .left, count: 1), origin: .planner)
        let context = SafetyContext(target: TargetContext(), now: Date(timeIntervalSince1970: 1_700_000_000))
        guard let set else { return ConfirmationCategoryPolicy.asks(step, askedBy: speaker, reasons: [reason], context: context) }
        return ConfirmationCategoryPolicy.asks(step, askedBy: speaker, reasons: [reason], context: context, calledInSilence: set)
    }

    @Test("as it is now, nothing more is asked", arguments: [SafetyReason.send, .submit, .sharing, .payment, .purchase, .permanentDelete])
    func itCountsAsThePerson(_ reason: SafetyReason) {
        #expect(!asks(.caller, reason))
        #expect(!asks(.person, reason))
        #expect(asks(.anyone, reason))
    }

    @Test("with the set for sending and paying, those wait, and only for a call by name")
    func theOtherAnswer() {
        let set = ConfirmationCategoryPolicy.sendingAndPaying
        for reason in [SafetyReason.send, .submit, .sharing, .payment, .purchase] {
            #expect(asks(.caller, reason, set), "\(reason)")
            #expect(!asks(.person, reason, set), "\(reason)")
        }
        #expect(!asks(.caller, .permanentDelete, set))
    }
}
