import CoreGraphics
import Foundation
import Testing
import VersaillesMac
import VersaillesRuntime

@Suite("Fast typing and the user-activity filter")
struct FastTypingTests {
    /// The executor now posts typing as many small keyboard events in quick succession. None of them may
    /// count as the person typing, or the agent would interrupt itself (issue #59 pauses on real input).
    @Test func aBurstOfTaggedKeystrokesNeverCountsAsTheUser() {
        let classifier = CGUserInputClassifier()
        let hid = Int64(CGEventSourceStateID.hidSystemState.rawValue)
        let someoneElse: Int64 = 999_999

        for keyCode in 0..<200 {
            #expect(classifier.classify(
                type: .keyDown, keyCode: Int64(keyCode), userData: classifier.agentTag,
                sourceStateID: hid, sourceUnixProcessID: someoneElse
            ) == nil)
        }
        // The same stream without the tag is real typing.
        #expect(classifier.classify(
            type: .keyDown, keyCode: 0, userData: 0, sourceStateID: hid, sourceUnixProcessID: someoneElse
        ) == .keyPressed)
    }

    @Test func everyGroupOfTheTypingPlanFitsOneKeyboardEvent() throws {
        let text = "Não, você já fez a ação às 10h 👨‍👩‍👧‍👦 e mais um texto bem comprido para agrupar " +
            String(repeating: "abc ", count: 60)
        guard case let .groups(groups, _) = TypingPlan.make(text) else {
            Issue.record("expected a paced plan")
            return
        }
        for group in groups {
            #expect(UnicodeTypingChunker.chunk(group).count == 1)
        }
    }

    @Test func secureFieldsAreRefusedAndTerminalsAreSentAnotherWay() {
        #expect(AXTextInsertionPolicy.refusal(bundleID: "com.apple.TextEdit", role: "AXTextField", subrole: "AXSecureTextField") == .secureField)
        #expect(AXTextInsertionPolicy.refusal(bundleID: "com.apple.Terminal", role: "AXTextArea", subrole: nil) != nil)
        #expect(AXTextInsertionPolicy.refusal(bundleID: "com.googlecode.iterm2", role: "AXTextArea", subrole: nil) != nil)
        #expect(AXTextInsertionPolicy.refusal(bundleID: "com.apple.TextEdit", role: "AXTextArea", subrole: nil) == nil)
        #expect(AXTextInsertionPolicy.refusal(bundleID: nil, role: nil, subrole: nil) == nil)
    }
}
