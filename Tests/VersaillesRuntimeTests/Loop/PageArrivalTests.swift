import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

private actor ScriptedSound: MediaPlaybackProbing {
    private var answers: [Bool?]
    init(_ answers: [Bool?]) { self.answers = answers }
    func isAudioPlaying() async -> Bool? { answers.count > 1 ? answers.removeFirst() : answers[0] }
    func isAnySoundPlaying() async -> Bool? { await isAudioPlaying() }
}

/// The app's log of 21/12/2026, 23h30: after `open-url` the loop never read the screen again. The query was already
/// in the search field, the tab and a text of the page, and `currentObservation()` returns what was last read.
@Suite("A page that was opened is read until its results arrive", .serialized)
struct PageArrivalTests {
    private static let search = URL(string: "https://videos.example/results?search_query=Adele+Easy+On+Me")!
    private static let resultName = "Adele - Easy On Me (official video)"

    private static func element(_ id: String, _ role: ElementRole, _ label: String, y: Double) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: role == .link ? "AXLink" : "AX" + role.rawValue,
                      label: label, frame: Rect(x: 20, y: y, width: 400, height: 30), isEnabled: true,
                      actions: ["AXPress"])
    }

    private static func page(results: Bool) -> AccessibilitySnapshot {
        var elements = [
            element("e1", .textField, "Adele Easy On Me", y: 20),
            element("e2", .staticText, "Adele Easy On Me", y: 60),
            element("e3", .button, "Pesquisar", y: 100),
        ]
        if results { elements.append(element("e4", .link, resultName, y: 200)) }
        return LoopTestFixtures.snapshot(elements: elements)
    }

    /// `arrivesAt`: the read after the opening, counted from zero, that first shows the results.
    private func run(
        arrivesAt: Int?, firstAnswer: [PlannedStep]
    ) async -> (LoopTestHarness, rounds: Int, sawResults: Bool) {
        let observer = FakeObserver(snapshot: LoopTestFixtures.snapshot(elements: []), reobserveHandler: { _, index in
            ObservationUpdate(snapshot: Self.page(results: arrivesAt.map { index >= $0 } ?? false),
                              generation: UInt64(index + 2))
        })
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream(firstAnswer)) },
            continueHandler: { _, context in
                guard context.snapshot?.elements.contains(where: { $0.label == Self.resultName }) == true else {
                    return makePlannedStream([.action(LoopTestFixtures.step(.wait(milliseconds: 2_000), origin: .planner))])
                }
                let play = LoopTestFixtures.step(.press(try KeyCombo(key: "space")), origin: .planner)
                return makePlannedStream([.action(play), .control(.done)])
            })
        // Silent until the request's last check.
        let harness = LoopTestHarness(observer: observer, router: router, mediaPlayback: ScriptedSound([false, true]))
        let clock = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2))
                harness.time.advance(by: .milliseconds(50))
            }
        }
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("coloca a música Easy On Me da Adele"))
        _ = await waitUntil { await harness.coordinator.state == .idle }
        clock.cancel()
        let contexts = await harness.router.continuationContexts
        let saw = contexts.contains { $0.snapshot?.elements.contains { $0.label == Self.resultName } == true }
        return (harness, contexts.count, saw)
    }

    @Test("The round after open-url is asked with the results, which arrive on the third read")
    func resultsAreWaitedFor() async {
        let open = LoopTestFixtures.step(.openURL(Self.search), origin: .planner)
        let (harness, rounds, sawResults) = await run(arrivesAt: 2, firstAnswer: [.action(open), .control(.done)])
        #expect(sawResults)
        #expect(rounds == 1)
        #expect(await harness.overlay.states.filter { $0.0 == .error }.isEmpty)
        await harness.coordinator.stop()
    }

    @Test("Answers of waits only, on a screen that does not change, end after three")
    func waitingForNothingEnds() async {
        let open = LoopTestFixtures.step(.openURL(Self.search), origin: .planner)
        let wait = LoopTestFixtures.step(.wait(milliseconds: 2_000), origin: .planner)
        let (harness, rounds, _) = await run(arrivesAt: nil, firstAnswer: [.action(open), .action(wait)])
        #expect(rounds <= 3)
        #expect(await harness.overlay.states.filter { $0.0 == .error }.count == 1)
        await harness.coordinator.stop()
    }
}
