import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

/// Each clause said while the shortcut is held runs as a turn of its own, one at a time and in order: a clause for the
/// model no longer holds the local ones after it until the release.
@Suite("AppShell clause turns while held", .timeLimit(.minutes(3)))
@MainActor
struct HeldClauseTurnsTests {
    private actor Voice: InvocationVoiceControlling {
        nonisolated let events: AsyncStream<VoiceEvent>
        private let continuation: AsyncStream<VoiceEvent>.Continuation
        nonisolated let errors = AsyncStream<VersaillesError> { _ in }
        nonisolated let level = AsyncStream<Float> { _ in }

        init() { (events, continuation) = AsyncStream.makeStream(of: VoiceEvent.self) }
        func startListening(locale: String, format: AudioFormat) async throws {}
        func stopListening() async {}
        nonisolated func emit(_ event: VoiceEvent) { continuation.yield(event) }
    }

    /// Records the turns; the first one, when `holdFirst`, waits until the test lets it end.
    private actor Coordinator: InvocationTurnCoordinating {
        private(set) var started: [String] = []
        private(set) var finished: [String] = []
        private var gate: CheckedContinuation<Void, Never>?
        private var holdFirst: Bool

        init(holdFirst: Bool) { self.holdFirst = holdFirst }

        func runTurn(transcript: Transcript) async {
            started.append(transcript.text)
            if holdFirst {
                holdFirst = false
                await withCheckedContinuation { gate = $0 }
            }
            finished.append(transcript.text)
        }
        func release() {
            gate?.resume()
            gate = nil
        }
        var isWaiting: Bool { gate != nil }
        func interrupt() async {}
    }

    private final class Screen {
        var focusReleases = 0
    }

    private func fixture(holdFirst: Bool = false)
        -> (InvocationPanelController, InvocationPanelModel, Voice, Coordinator, Screen) {
        let model = InvocationPanelModel()
        let voice = Voice(), coordinator = Coordinator(holdFirst: holdFirst), screen = Screen()
        let controller = InvocationPanelController(
            model: model, voice: voice, coordinator: coordinator,
            // The test clocks: no timer of the panel may end the hold while a loaded machine runs the turns.
            idleTimeout: UnexercisedClocks.idleTimeout,
            audioLimit: .seconds(60), watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {}, dismiss: {}, announce: { _ in },
            releaseFocus: { screen.focusReleases += 1 },
            frontmostApplication: { "com.apple.Safari" })
        let catalog = InstalledAppsCatalog(initialApps: [])
        controller.configureLiveSpeech(fastPath: RoutingServices(registry: ProviderRegistry(), applications: catalog).fastPath)
        return (controller, model, voice, coordinator, screen)
    }

    private func transcript(_ text: String, final: Bool, pause: Bool = false) -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR",
                          startedAt: now, updatedAt: now, providerID: "test", endsSegment: pause)
    }

    private func waitFor(_ condition: @MainActor () async -> Bool) async {
        await waitWhile { await !condition() }
    }

    @Test func aClauseForTheModelRunsWhileHeldAndTheScrollAfterItToo() async {
        let (controller, model, voice, coordinator, screen) = fixture()
        controller.open(hold: true)
        voice.emit(.transcript(transcript("take me to X, rola pra baixo, rola", final: false)))
        await waitFor { await coordinator.finished.count == 2 }
        #expect(await coordinator.finished == ["take me to X", "rola pra baixo"])
        #expect(controller.isHolding)
        #expect(model.phase == .listening, "the pill keeps listening while the keys are down")
        #expect(screen.focusReleases == 0, "the held pill never took the keyboard")

        controller.endHold(.talk)
        voice.emit(.transcript(transcript("Take me to X, rola pra baixo, rola pra cima.", final: true)))
        voice.emit(.endpointReached)
        await waitFor { await coordinator.finished.count == 3 }
        // Only what did not run yet goes to the final turn.
        #expect(await coordinator.finished == ["take me to X", "rola pra baixo", "rola pra cima."])
        await controller.shutdown()
    }

    @Test func theNextClauseStartsOnlyAfterThePreviousTurnEnded() async {
        let (controller, _, voice, coordinator, _) = fixture(holdFirst: true)
        controller.open(hold: true)
        voice.emit(.transcript(transcript("take me to X, rola pra baixo, rola pra cima, rola", final: false)))
        await waitFor { await coordinator.isWaiting }
        // Give the queue every chance to run ahead; it must not.
        for _ in 0..<20 { await Task.yield() }
        #expect(await coordinator.started == ["take me to X"])
        await coordinator.release()
        await waitFor { await coordinator.finished.count == 3 }
        #expect(await coordinator.started == ["take me to X", "rola pra baixo", "rola pra cima"])
        #expect(await coordinator.finished == ["take me to X", "rola pra baixo", "rola pra cima"])
        await controller.shutdown()
    }

    /// The partial of a pause runs as it arrives. The one right behind it, with other words, ends any wait for the
    /// first: were the mark ignored, nothing would ever run.
    @Test func thePartialOfAPauseRunsWithoutWaitingToHoldStill() async {
        let (controller, _, voice, coordinator, _) = fixture()
        controller.open(hold: true)
        voice.emit(.transcript(transcript("Tela cheia.", final: false, pause: true)))
        voice.emit(.transcript(transcript("Outra coisa", final: false)))
        await waitFor { await coordinator.finished.count == 1 }
        #expect(await coordinator.finished == ["Tela cheia"])
        #expect(controller.isHolding)
        await controller.shutdown()
    }
}
