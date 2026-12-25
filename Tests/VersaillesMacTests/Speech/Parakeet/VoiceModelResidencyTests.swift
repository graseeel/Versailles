import Foundation
import Testing
@testable import VersaillesMac
import VersaillesProviders

private actor ResidentRuntime: ParakeetRuntime {
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) { ("\(samples.count)", 0.9) }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ value: Bool) { self.value = value }
    var current: Bool { lock.withLock { value } }
    func set(_ new: Bool) { lock.withLock { value = new } }
}

/// Virtual idle timer: `sleep` returns only when the test advances past its deadline.
private final class ResidencySleeper: @unchecked Sendable {
    private struct Waiter { let id: UUID; let deadline: Duration; let continuation: CheckedContinuation<Void, Error> }
    private let lock = NSLock()
    private var now: Duration = .zero
    private var waiters: [Waiter] = []

    var sleep: @Sendable (Duration) async throws -> Void { { [self] in try await wait($0) } }
    var armed: Int { lock.withLock { waiters.count } }

    private func wait(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if Task.isCancelled { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
                waiters.append(Waiter(id: id, deadline: now + duration, continuation: continuation))
                lock.unlock()
            }
        } onCancel: {
            let cancelled = lock.withLock { () -> Waiter? in
                let found = waiters.first { $0.id == id }
                waiters.removeAll { $0.id == id }
                return found
            }
            cancelled?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(_ duration: Duration) {
        let due = lock.withLock { () -> [Waiter] in
            now += duration
            let due = waiters.filter { $0.deadline <= now }
            waiters.removeAll { $0.deadline <= now }
            return due
        }
        for waiter in due { waiter.continuation.resume() }
    }
}

private func settle() async { for _ in 0..<200 { await Task.yield() } }

@Suite("Voice model residency")
struct VoiceModelResidencyTests {
    @Test func offByDefault() {
        let defaults = UserDefaults(suiteName: "residency.\(UUID().uuidString)")!
        #expect(VoiceModelResidency.keepVoiceModelLoaded(in: defaults) == false)
        VoiceModelResidency.setKeepVoiceModelLoaded(true, in: defaults)
        #expect(VoiceModelResidency.keepVoiceModelLoaded(in: defaults) == true)
        #expect(VoiceModelResidency.keepVoiceModelLoadedKey == "Versailles.keepVoiceModelLoaded")
    }

    @Test(.timeLimit(.minutes(5))) func offTheModelLeavesAfterTheIdleTimeout() async throws {
        let clock = ResidencySleeper()
        let inference = ParakeetCoreMLInference(idleTimeout: .seconds(60), sleep: clock.sleep,
                                                keepLoaded: { false }) { ResidentRuntime() }
        _ = try await inference.transcribe([0])
        try #require(await inference.unloadScheduled)
        await waitWhile { clock.armed < 1 }
        clock.advance(.seconds(60))
        await waitWhile { await inference.isLoaded }
        #expect(await !inference.isLoaded)
    }

    /// The order of the tasks decides who sees the end of a load first, so it takes many cold loads to catch.
    @Test(.timeLimit(.minutes(5))) func theLoadIsSettledByTheTimeTheReadingReturns() async {
        let late = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<5_000 {
                group.addTask {
                    let fails = Flag(true)
                    let inference = ParakeetCoreMLInference(idleTimeout: UnexercisedClocks.idleTimeout) {
                        guard fails.current else { return ResidentRuntime() }
                        fails.set(false)
                        throw CocoaError(.fileNoSuchFile)
                    }
                    _ = try? await inference.transcribe([0])
                    // The retry loads again, and returns with the model kept and its idle timer armed.
                    let retried = (try? await inference.transcribe([0])) != nil
                    let timed = await inference.unloadScheduled
                    await inference.unload()
                    return !retried || !timed
                }
            }
            return await group.reduce(into: 0) { if $1 { $0 += 1 } }
        }
        #expect(late == 0)
    }

    @Test(.timeLimit(.minutes(5))) func onTheModelStaysWithNoTimerAtAll() async throws {
        let clock = ResidencySleeper()
        let inference = ParakeetCoreMLInference(idleTimeout: .seconds(60), sleep: clock.sleep,
                                                keepLoaded: { true }) { ResidentRuntime() }
        _ = try await inference.transcribe([0])
        try await inference.prepareForListening()
        await settle()
        #expect(await inference.unloadScheduled == false)
        #expect(clock.armed == 0)
        clock.advance(.seconds(3_600))
        await settle()
        #expect(await inference.isLoaded)
    }

    @Test(.timeLimit(.minutes(5))) func turningItOffFreesTheIdleModelAfterTheTimeout() async throws {
        let clock = ResidencySleeper()
        let keep = Flag(true)
        let inference = ParakeetCoreMLInference(idleTimeout: .seconds(60), sleep: clock.sleep,
                                                keepLoaded: { keep.current }) { ResidentRuntime() }
        _ = try await inference.transcribe([0])
        #expect(await inference.unloadScheduled == false)
        keep.set(false)
        await inference.residencyChanged()
        try #require(await inference.unloadScheduled)
        await waitWhile { clock.armed < 1 }
        clock.advance(.seconds(60))
        await waitWhile { await inference.isLoaded }
        #expect(await !inference.isLoaded)
    }

    @Test(.timeLimit(.minutes(5))) func turningItOnDropsThePendingUnload() async throws {
        let clock = ResidencySleeper()
        let keep = Flag(false)
        let inference = ParakeetCoreMLInference(idleTimeout: .seconds(60), sleep: clock.sleep,
                                                keepLoaded: { keep.current }) { ResidentRuntime() }
        _ = try await inference.transcribe([0])
        while clock.armed < 1 { await Task.yield() }
        keep.set(true)
        await inference.residencyChanged()
        await settle()
        #expect(await inference.unloadScheduled == false)
        clock.advance(.seconds(600))
        await settle()
        #expect(await inference.isLoaded)
    }

    @Test func residencyChangeOnAnUnloadedModelDoesNothing() async {
        let inference = ParakeetCoreMLInference(idleTimeout: .seconds(60), keepLoaded: { false }) { ResidentRuntime() }
        await inference.residencyChanged()
        #expect(await !inference.isLoaded)
        #expect(await inference.unloadScheduled == false)
    }

    @Test func appleSpeechIsPreparedWhenTheShortcutIsPressed() {
        // The shortcut calls `ShellModel.prewarmVoice`, which prepares any `SpeechPrewarming` recognizer:
        // Apple Speech is one, like Parakeet.
        #expect((AppleSpeechProvider() as any SpeechToTextProvider) is any SpeechPrewarming)
        #expect((ParakeetSpeechToTextProvider(keepLoaded: { false }) as any SpeechToTextProvider) is any SpeechPrewarming)
    }
}
