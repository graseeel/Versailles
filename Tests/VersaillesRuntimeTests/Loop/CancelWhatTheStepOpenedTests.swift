import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// "Pode cancelar isso" right after a step ends in silence, except when what is in front offers to cancel: then the step may
/// have opened the very thing the person wants cancelled.
@Suite("Cancelling what the last step opened", .timeLimit(.minutes(1)))
struct CancelWhatTheStepOpenedTests {
    private static let step = LoopTestFixtures.step(.scroll(target: .focused, dx: 0, dy: -400), origin: .fastPath)

    /// Something of a window that shows 0 to 600 of what is in it.
    private struct Thing: Sendable {
        var name: String
        var role = ElementRole.button
        var isEnabled = true
        var y = 240.0
    }

    private static func screen(_ things: [Thing]) -> AccessibilitySnapshot {
        let window = ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow", frame: Rect(x: 0, y: 0, width: 800, height: 600))
        let elements = things.enumerated().map { index, thing in
            ScreenElement(id: ElementID(rawValue: "c\(index)"), role: thing.role, rawRole: "AX", title: thing.name,
                          frame: Rect(x: 100, y: thing.y, width: 80, height: 32), isEnabled: thing.isEnabled, parent: window.id)
        }
        return LoopTestFixtures.snapshot(elements: [window] + elements)
    }

    /// Whether the words, said right after a step with `things` in front, became a turn.
    private static func isARequest(_ text: String, _ things: [Thing], _ origin: RequestOrigin = .shortcut) async -> Bool {
        var configuration = SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(120))
        // The window is on the real clock: a stalled machine takes longer than it to get to the next words.
        configuration.stopAfterStepWindow = 3_600
        let harness = LoopTestHarness(observer: FakeObserver(snapshot: screen(things)),
                                      router: FakeTurnRouter(routeHandler: { _, _ in .local(steps: [], spokenReply: nil) }), configuration: configuration)
        await harness.journal.record(step: step, outcome: .success, duration: .zero)
        var transcript = LoopTestFixtures.transcript(text)
        transcript.origin = origin
        await harness.coordinator.runTurn(transcript: transcript)
        let isRouted = await !harness.router.routedTranscripts.isEmpty
        #expect(await SignalWait.poll { await harness.coordinator.state == .idle }, "\(text)")
        await harness.coordinator.stop()
        return isRouted
    }

    @Test(arguments: [("Pode cancelar isso", "Cancelar"), ("Pode cancelar", "Cancelar pedido"), ("Versailles, pode cancelar isso", "Cancelar"),
                      ("Can you cancel it?", "Cancel"), ("Can you cancel that?", "Cancel (Esc)")])
    func aCancelInFrontSendsItToTheModel(text: String, button: String) async {
        for origin in [RequestOrigin.shortcut, .wakePhrase, .typed] {
            #expect(await Self.isARequest(text, [Thing(name: "OK"), Thing(name: button)], origin), "\(origin)")
        }
    }

    /// No button, one that cannot be pressed, one that is out of sight, and words that only mention it.
    @Test(arguments: ["Pode cancelar isso", "Can you cancel it?"])
    func withoutOneItStaysSilent(text: String) async {
        let screens = [
            [Thing(name: "Salvar"), Thing(name: "Save")],
            [Thing(name: "Cancelar", isEnabled: false), Thing(name: "Cancel", isEnabled: false)],
            [Thing(name: "Cancelar", y: 1_500), Thing(name: "Cancel", y: 1_500)],
            [Thing(name: "Como cancelar"), Thing(name: "Cancelamento", role: .link), Thing(name: "Cancel", role: .staticText)],
        ]
        for things in screens { #expect(await !Self.isARequest(text, things), "\(things.map(\.name))") }
    }

    /// In a microphone left open with no name they are said to somebody there, button or not.
    @Test(arguments: ["Pode cancelar isso", "Can you cancel it?"])
    func saidToSomebodyThereItStaysSilent(text: String) async {
        #expect(await !Self.isARequest(text, [Thing(name: "Cancelar"), Thing(name: "Cancel")], .openMicrophone))
    }

    /// The bare words stop, and never go to a model.
    @Test(arguments: ["Pare", "Para", "Stop", "Chega", "Cancela", "Cancel"])
    func aBareStopNeverDoes(text: String) async {
        #expect(await !Self.isARequest(text, [Thing(name: "Cancelar"), Thing(name: "Cancel")]))
    }
}
