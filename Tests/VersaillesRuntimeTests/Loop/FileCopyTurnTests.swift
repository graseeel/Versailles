import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// "Faz uma cópia desse arquivo", which a model does in the Finder with Cmd+C and then Cmd+V. The gate takes the second for the end of that copy
/// only because the loop saw the first in this same request, and there.
@Suite("A copy of a file, made with two keys", .timeLimit(.minutes(10)))
struct FileCopyTurnTests {
    private static let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 4_207), notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 4_208)
    private static let copy = "faz uma cópia desse arquivo", both = ["cmd+c", "cmd+v"]

    private struct Silent: MediaPlaybackProbing {
        func isAudioPlaying() async -> Bool? { false }
        func isAnySoundPlaying() async -> Bool? { false }
    }

    private struct Clipboard: StepGateContextEnrichmentProvider {
        func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment {
            StepGateContextEnrichment(clipboard: ClipboardAssessment(isEmpty: false, textLength: 12, hasLineBreak: false))
        }
    }

    private static func screen(_ app: AppRef) -> ObservationUpdate {
        let row = ScreenElement(id: ElementID(rawValue: "e1"), role: .row, rawRole: "AXRow", title: "Contrato.pdf", frame: Rect(x: 10, y: 60, width: 300, height: 20),
                                isFocused: true, app: app)
        // As in a real session: what the model answers was made with the text of the screen in it.
        return ObservationUpdate(
            snapshot: AccessibilitySnapshot(app: app, windowTitle: "Documentos", elements: [row], capturedAt: Date(timeIntervalSince1970: 1_000), focusedElement: row.id),
            generation: 1, metadata: ObservationMetadata(containsScreenReadText: true))
    }

    /// The keys that ran, and what was asked. Each request is its words and what the model presses for it. `fronts`: what is in front at first,
    /// and after each key. `works`: Cmd+C does something; when it does not, the model goes on to press Cmd+V.
    private func turns(
        _ requests: [(said: String, keys: [String])], fronts: [AppRef] = [finder], origin: RequestOrigin = .openMicrophone, inDoubt: Bool = false, overSound: Bool = false,
        approves: Bool = false, works: Bool = true
    ) async throws -> (ran: [String], asked: [String]) {
        let plans = try Dictionary(uniqueKeysWithValues: requests.map { request in
            (request.said, try request.keys.map { PlannedStep.action(LoopTestFixtures.step(try #require(Action(line: "press \($0)")))) } + [.control(.done)])
        })
        let paste = PlannedStep.action(LoopTestFixtures.step(try #require(Action(line: "press cmd+v"))))
        let router = FakeTurnRouter(
            routeHandler: { words, _ in .planner(stream: makePlannedStream(plans[words.text] ?? [])) },
            continueHandler: { _, _ in makePlannedStream((works ? [] : [paste]) + [.control(.done)]) })
        let observer = FakeObserver(snapshot: Self.screen(fronts[0]).snapshot, reobserveHandler: { _, index in Self.screen(fronts[min(index + 1, fronts.count - 1)]) })
        await observer.setObservation(Self.screen(fronts[0]))
        let executor = FakeStepExecutor(customHandler: { step in
            ActionExecutionResult(step: step, outcome: works ? .success : .failed(reason: "it did nothing"), duration: .zero, effectApplied: works)
        })
        let overlay = LoopFakeOverlay(confirmationBehavior: approves ? .approve() : .deny())
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor, observer: observer, voice: FakeVoiceIO(),
                overlay: overlay, journal: ActionJournal(), eventBus: EventBus(), gateContextEnrichmentProvider: Clipboard(), mediaPlayback: Silent()),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(1), speakReplies: false, reopenListeningOnAsk: false))
        for request in requests {
            var words = LoopTestFixtures.transcript(request.said)
            words.origin = origin
            words.soundWhileSaid = overSound
            words.isJudgedRequest = !inDoubt
            words.goesOn = inDoubt ? .perhaps : nil
            await coordinator.runTurn(transcript: words)
        }
        await coordinator.stop()
        return await (executor.executedSteps.compactMap { try? $0.action.line }, overlay.confirmationRequests.map(\.summary))
    }

    @Test("both keys run, and nobody is asked", arguments: ["faz uma cópia desse arquivo", "duplica essa pasta", "make a copy of this file", "duplicate this folder"])
    func bothKeysRun(_ said: String) async throws {
        for origin in [RequestOrigin.shortcut, .wakePhrase, .openMicrophone] {
            let done = try await turns([(said, Self.both)], origin: origin)
            #expect(done.ran == ["press cmd+c", "press cmd+v"] && done.asked.isEmpty, "\(origin): \(done)")
        }
    }

    @Test("what this request did not copy there asks")
    func whatItDidNotCopyThereAsks() async throws {
        // Alone, or after a copy that another request made.
        #expect(try await turns([(Self.copy, ["cmd+v"])]).asked.count == 1)
        let later = try await turns([("copia esse arquivo", ["cmd+c"]), (Self.copy, ["cmd+v"])])
        #expect(later.ran == ["press cmd+c"] && later.asked.count == 1, "\(later)")
        // Copied in another application, or pasted in another one.
        for fronts in [[Self.notes, Self.finder], [Self.finder, Self.notes]] {
            let done = try await turns([(Self.copy, Self.both)], fronts: fronts)
            #expect(done.ran == ["press cmd+c"] && done.asked.count == 1, "\(done)")
        }
        // A copy that did not work leaves in the clipboard what was there before, and a cut puts something else there.
        let failed = try await turns([(Self.copy, ["cmd+c"])], works: false)
        #expect(failed.ran == ["press cmd+c"] && failed.asked.count == 1, "\(failed)")
        let cut = try await turns([(Self.copy, ["cmd+c", "cmd+x", "cmd+v"])], approves: true)
        #expect(cut.ran == ["press cmd+c", "press cmd+x", "press cmd+v"] && cut.asked.count == 2, "\(cut)")
    }

    @Test("words in doubt, a sound of the Mac, and a request for something else ask")
    func otherWordsAsk() async throws {
        #expect(try await turns([(Self.copy, Self.both)], inDoubt: true).ran == [])
        #expect(try await turns([(Self.copy, Self.both)], overSound: true).ran == [])
        #expect(try await turns([("abre esse arquivo", ["cmd+v"])]).asked.count == 1)
    }
}
