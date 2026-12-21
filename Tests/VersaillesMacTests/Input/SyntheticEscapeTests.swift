import CoreGraphics
import Foundation
import Testing
import VersaillesCore
@testable import VersaillesMac
import VersaillesPlatform
import VersaillesRuntime

// The Escape the executor sends to cancel an interrupted drag is the agent's own event:
// it must carry the agent tag, and the interrupt detector must never see it as the person's Escape.

@Suite("Synthetic Escape of a cancelled drag")
struct SyntheticEscapeTests {
    private func escapeKeyDown(_ driver: CGEventInputDriver) throws -> CGEvent {
        let key = try #require(CGInputMapping.keyCode(forKey: "escape"))
        // The key the driver sends for "escape" is the one the classifier calls Escape.
        #expect(Int64(key) == CGUserInputClassifier.escapeKeyCode)
        return try #require(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true))
    }

    @Test func theEscapeTheDriverPostsIsTaggedAsTheAgents() throws {
        let driver = CGEventInputDriver()
        let event = driver.tagged(try escapeKeyDown(driver))
        #expect(event.getIntegerValueField(.eventSourceUserData) == driver.agentTag)
        #expect(driver.agentTag == CGInputMapping.defaultAgentEventTag)
    }

    @Test func theTaggedEscapeIsNotTheUsersEscape() throws {
        let driver = CGEventInputDriver()
        let classifier = CGUserInputClassifier(agentTag: driver.agentTag)
        let event = driver.tagged(try escapeKeyDown(driver))
        let userData = event.getIntegerValueField(.eventSourceUserData)

        #expect(classifier.classify(
            type: .keyDown, keyCode: CGUserInputClassifier.escapeKeyCode, userData: userData
        ) == nil)
        // With the source fields too, as the real tap reads them.
        #expect(classifier.classify(
            type: .keyDown, keyCode: CGUserInputClassifier.escapeKeyCode, userData: userData,
            sourceStateID: Int64(CGEventSourceStateID.hidSystemState.rawValue), sourceUnixProcessID: 1
        ) == nil)
    }

    /// The person's Escape, then our own: only one Escape reaches the detector, so no "Esc×2".
    @Test func ourEscapeNeverMakesADoubleEscapeWithThePersonsFirstOne() throws {
        let driver = CGEventInputDriver()
        let classifier = CGUserInputClassifier(agentTag: driver.agentTag)
        let tagged = driver.tagged(try escapeKeyDown(driver)).getIntegerValueField(.eventSourceUserData)
        let start = Date(timeIntervalSince1970: 1_000)
        var detector = ExecutionInterruptDetector()

        let seen = [
            classifier.classify(type: .keyDown, keyCode: CGUserInputClassifier.escapeKeyCode, userData: 0, timestamp: start),
            classifier.classify(
                type: .keyDown, keyCode: CGUserInputClassifier.escapeKeyCode, userData: tagged,
                timestamp: start.addingTimeInterval(0.2)
            ),
        ].compactMap { $0 }
        #expect(seen == [.escapePressed(start)])
        #expect(seen.compactMap { detector.consume($0) }.isEmpty)

        // Two of the person's own still stop it.
        var second = ExecutionInterruptDetector()
        let two = [start, start.addingTimeInterval(0.2)].compactMap {
            classifier.classify(type: .keyDown, keyCode: CGUserInputClassifier.escapeKeyCode, userData: 0, timestamp: $0)
        }
        #expect(two.compactMap { second.consume($0) } == [.escapeKey])
    }
}
