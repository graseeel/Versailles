import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// `start(monitorVoice: false)` is for whoever reads the voice already (the Mac's panel, the Windows
/// `hear`): the coordinator must not so much as take `voice.events`, because taking it on the Windows
/// voice starts a second reading of the same stream and the two split what is said between them.
@Suite("Not monitoring the voice leaves its events alone")
struct MonitorVoiceFalseTests {
    @Test("monitorVoice: false does not take voice.events; true takes it once")
    func notMonitoringDoesNotTakeTheEvents() async throws {
        let (activity, _) = AsyncStream.makeStream(of: UserInputEvent.self)
        func session(_ voice: CountingVoiceIO) -> SessionCoordinator {
            SessionCoordinator(
                dependencies: SessionCoordinator.Dependencies(
                    router: FakeTurnRouter { _, _ in .planner(stream: makePlannedStream([])) },
                    gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()),
                    executor: FakeStepExecutor(), observer: FakeObserver(), voice: voice,
                    overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus(),
                    userActivity: activity),
                configuration: SessionCoordinatorConfiguration())
        }

        let held = CountingVoiceIO()
        let heldSession = session(held)
        await heldSession.start(monitorVoice: false)
        #expect(held.eventsTaken == 0, "the coordinator took the events it was told not to monitor")
        await heldSession.stop()

        let monitored = CountingVoiceIO()
        let monitoredSession = session(monitored)
        await monitoredSession.start(monitorVoice: true)
        #expect(monitored.eventsTaken == 1, "the coordinator should have taken the events once")
        await monitoredSession.stop()
    }
}

/// A voice whose `events` getter counts being taken, like the Windows one that starts reading on access.
private final class CountingVoiceIO: VoiceIO, @unchecked Sendable {
    private let stream: AsyncStream<VoiceEvent>
    private let errorsStream: AsyncStream<VersaillesError>
    private let lock = NSLock()
    private var taken = 0

    var eventsTaken: Int { lock.withLock { taken } }

    init() {
        (stream, _) = AsyncStream.makeStream(of: VoiceEvent.self)
        (errorsStream, _) = AsyncStream.makeStream(of: VersaillesError.self)
    }

    var events: AsyncStream<VoiceEvent> {
        lock.withLock { taken += 1 }
        return stream
    }

    var errors: AsyncStream<VersaillesError> { errorsStream }

    func startListening(locale: String, format: AudioFormat) async throws {}
    func stopListening() async {}
    func speak(_ text: String, voice: String?, locale: String) async throws {}
    func stopSpeaking() async {}
}
