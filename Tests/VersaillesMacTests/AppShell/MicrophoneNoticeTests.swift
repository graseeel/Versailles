import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
@testable import VersaillesMac

/// 21/12/2026: a tap on the shortcut while the microphone was still opening gave the typing field, and 6 s later
/// "O microfone não respondeu. Tente de novo." took it away. A warning about the microphone is for who is about to talk:
/// it never touches the typing field, nor another opening.
@Suite("Microphone warnings and the typing field", .timeLimit(.minutes(5)))
@MainActor
struct MicrophoneNoticeTests {
    private struct Fixture {
        let controller: InvocationPanelController
        let model: InvocationPanelModel
        let voice: OpeningMicrophone
        let limits: Limits
    }

    /// `hanging`: how many openings, from the first, only return when the test says so.
    private func fixture(hanging: Int = 1) -> Fixture {
        let model = InvocationPanelModel(), voice = OpeningMicrophone(hanging: hanging), limits = Limits()
        let controller = InvocationPanelController(
            model: model, voice: voice, coordinator: IdleCoordinator(),
            idleTimeout: UnexercisedClocks.idleTimeout, failureHold: .seconds(30),
            watchdogSleep: { _ in await limits.wait() },
            present: {}, dismiss: {}, announce: { _ in })
        return Fixture(controller: controller, model: model, voice: voice, limits: limits)
    }

    private func settle() async {
        try? await Task.sleep(for: .milliseconds(30))
        for _ in 0..<50 { await Task.yield() }
    }

    @Test func aTapWhileTheMicrophoneOpensOutlivesItsLimit() async {
        let f = fixture()
        f.controller.open(hold: true)
        await waitWhile { await f.voice.starts < 1 || f.limits.waiting < 1 }
        f.controller.endHold(.tap)
        #expect(f.model.phase == .typing)
        f.model.draft = "abre as notas"

        f.limits.expireAll()
        await settle()
        #expect(f.model.phase == .typing, "\(f.model.announcement ?? "")")
        #expect(f.model.draft == "abre as notas")
        #expect(!f.controller.isShowingFailure)
        f.controller.cancel()
    }

    /// The pill opened from the menu listens too, until the first key.
    @Test func typingWhileTheMicrophoneOpensOutlivesItsLimit() async {
        let f = fixture()
        f.controller.open()
        await waitWhile { await f.voice.starts < 1 || f.limits.waiting < 1 }
        f.controller.keyPressed()
        f.model.draft = "abre"
        f.limits.expireAll()
        await settle()
        #expect(f.model.phase == .typing, "\(f.model.announcement ?? "")")
        #expect(!f.controller.isShowingFailure)
        f.controller.cancel()
    }

    /// The tap lands after the microphone returned and before the panel asked whether it really listens: by then it was
    /// told to stop, and "não abriu" would be the panel's own doing.
    @Test func aTapWhileThePanelChecksTheMicrophoneIsNoFailure() async {
        let f = fixture(hanging: 0)
        await f.voice.holdTheCheck()
        f.controller.open(hold: true)
        await waitWhile { await !f.voice.isChecked }
        f.controller.endHold(.tap)
        await f.voice.answerTheCheck(listening: false)
        await settle()
        #expect(f.model.phase == .typing, "\(f.model.announcement ?? "")")
        #expect(!f.controller.isShowingFailure)
        #expect(!f.controller.microphoneListeningForTesting)
        f.controller.cancel()
    }

    @Test func theLimitOfAnAbandonedOpeningLeavesTheNextOneAlone() async {
        let f = fixture()
        f.controller.open(hold: true)
        await waitWhile { await f.voice.starts < 1 || f.limits.waiting < 1 }
        f.controller.cancel()
        f.controller.open(hold: true)
        await waitWhile { !f.controller.microphoneListeningForTesting }

        f.limits.expireFirst()
        await settle()
        #expect(f.model.phase == .listening, "\(f.model.announcement ?? "")")
        #expect(!f.controller.isShowingFailure)

        // It returns at last: the microphone open now is not its own to close.
        let stops = await f.voice.stops
        await f.voice.returnFromOpening()
        await settle()
        #expect(await f.voice.stops == stops)
        f.controller.cancel()
    }

    /// The warning itself stays, for who holds the key to talk.
    @Test func whoIsHoldingToTalkIsStillTold() async {
        let f = fixture()
        f.controller.open(hold: true)
        await waitWhile { await f.voice.starts < 1 || f.limits.waiting < 1 }
        f.limits.expireAll()
        await waitWhile { f.model.phase != .failed }
        #expect(f.model.announcement == appText("O microfone não respondeu. Tente de novo.", "The microphone didn't respond. Try again."))
        f.controller.cancel()
    }
}

/// The limits pass when the test says so, cancelled or not: a cancelled wait that still ends must do no harm.
private final class Limits: @unchecked Sendable {
    private let lock = NSLock()
    private var waits: [CheckedContinuation<Void, Never>] = []

    var waiting: Int { lock.withLock { waits.count } }
    func wait() async { await withCheckedContinuation { wait in lock.withLock { waits.append(wait) } } }
    func expireFirst() { lock.withLock { waits.isEmpty ? nil : waits.removeFirst() }?.resume() }
    func expireAll() {
        let all = lock.withLock { let all = waits; waits = []; return all }
        for wait in all { wait.resume() }
    }
    deinit { expireAll() }
}

private actor OpeningMicrophone: InvocationVoiceControlling {
    nonisolated let events = AsyncStream<VoiceEvent> { _ in }
    nonisolated let errors = AsyncStream<VersaillesError> { _ in }
    nonisolated let level = AsyncStream<Float> { $0.yield(0.2) }
    private(set) var starts = 0
    private(set) var stops = 0
    private let hanging: Int
    private var opening: [CheckedContinuation<Void, Never>] = []
    private var checkIsHeld = false
    private var check: CheckedContinuation<Bool, Never>?

    init(hanging: Int) { self.hanging = hanging }

    func startListening(locale: String, format: AudioFormat) async throws {
        starts += 1
        if starts <= hanging { await withCheckedContinuation { opening.append($0) } }
    }

    func stopListening() async { stops += 1 }

    var isListeningNow: Bool {
        get async { checkIsHeld ? await withCheckedContinuation { check = $0 } : true }
    }

    func returnFromOpening() {
        opening.forEach { $0.resume() }
        opening = []
    }

    func holdTheCheck() { checkIsHeld = true }
    var isChecked: Bool { check != nil }
    func answerTheCheck(listening: Bool) { check.take()?.resume(returning: listening) }
}

private actor IdleCoordinator: InvocationTurnCoordinating {
    func runTurn(transcript: Transcript) async {}
    func interrupt() async {}
}
