import Foundation
import Testing
@testable import VersaillesMac

/// Manual test, 20/12/2026 22h20 (4ª tentativa): held to talk, the pill opened over the Finder; the early
/// clauses opened Notes and created a note; at the release the pill closed and gave the front back to the Finder,
/// so the final turn found no note in front and the list went to the planner. Closing the pill gives the front
/// back only when the pill itself took it.
@Suite
struct InvocationPanelFrontTests {
    private let versailles: pid_t = 900
    private let finder: pid_t = 77
    private let notes: pid_t = 501

    @Test func aHeldPillNeverTakesTheFrontBackFromTheAppAnActionBroughtForward() {
        #expect(!InvocationPanelWindow.handsFrontBack(tookKeyboard: false, versaillesInFront: false, own: versailles,
                                                      previous: finder))
    }

    @Test func aHeldPillLeavesTheFrontAloneEvenWithNoAction() {
        // The app in front kept it the whole time: there is nothing to give back.
        #expect(!InvocationPanelWindow.handsFrontBack(tookKeyboard: false, versaillesInFront: false, own: versailles,
                                                      previous: notes))
    }

    @Test func theTypingPillClosedWithoutAnActionGivesTheFrontBack() {
        #expect(InvocationPanelWindow.handsFrontBack(tookKeyboard: true, versaillesInFront: true, own: versailles,
                                                     previous: finder))
    }

    @Test func theTypingPillClosedAfterAnActionLeavesItsAppInFront() {
        // The action brought its app forward after the pill took the keyboard: Versailles is no longer in front.
        #expect(!InvocationPanelWindow.handsFrontBack(tookKeyboard: true, versaillesInFront: false, own: versailles,
                                                      previous: finder))
    }

    @Test func versaillesNeverGivesTheFrontToItself() {
        #expect(!InvocationPanelWindow.handsFrontBack(tookKeyboard: true, versaillesInFront: true, own: versailles,
                                                      previous: versailles))
    }
}
