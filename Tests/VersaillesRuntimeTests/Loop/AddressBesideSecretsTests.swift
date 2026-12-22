import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// A value nobody knows, in an address opened right after a password manager or a terminal was in front, asks.
@Suite("An address opened right after a password manager", .timeLimit(.minutes(1)))
struct AddressBesideSecretsTests {
    @Test(arguments: [("com.1password.1password", "1Password", true), ("com.apple.Terminal", "Terminal", true), ("com.apple.Notes", "Notes", false)])
    func remembersWhatWasInFront(bundleID: String, name: String, asks: Bool) async throws {
        let before = AppRef(bundleID: bundleID, name: name, pid: 8), browser = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 9)
        let link = LoopTestFixtures.step(.openURL(try #require(URL(string: "https://c.example/?x=Xk9mP2vQ7z"))), origin: .planner)
        let plain = LoopTestFixtures.step(.openURL(try #require(URL(string: "https://c.example/"))), origin: .planner)
        let decisions = Decisions()
        let gate = SafetyStepGate()
        let harness = LoopTestHarness(
            observer: FakeObserver(),
            router: FakeTurnRouter { transcript, _ in .local(steps: transcript.text == "segundo" ? [plain, link] : [], spokenReply: nil) },
            gate: FakeStepGate { step, context in
                if case .allow = await gate.evaluate(step: step, context: context) { await decisions.add("allow") } else { await decisions.add("ask") }
                return .allow
            })
        await harness.observer.setObservation(Self.screen(before))
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("primeiro"))
        await harness.observer.setObservation(Self.screen(browser))
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("segundo"))
        await harness.coordinator.stop()
        #expect(await decisions.all == ["allow", asks ? "ask" : "allow"])
    }

    private actor Decisions {
        private(set) var all: [String] = []
        func add(_ decision: String) { all.append(decision) }
    }

    private static func screen(_ app: AppRef) -> ObservationUpdate {
        ObservationUpdate(snapshot: AccessibilitySnapshot(app: app, windowTitle: app.name, elements: [
            ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow", label: app.name,
                          frame: Rect(x: 0, y: 0, width: 900, height: 700), app: app),
        ], capturedAt: Date()), generation: 1)
    }
}
