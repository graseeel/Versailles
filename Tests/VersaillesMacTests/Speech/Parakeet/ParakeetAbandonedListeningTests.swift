import Foundation
import Testing
@testable import VersaillesMac

// Round 7b (21/12/2026): the model still loads the moment the shortcut is pressed, so the voice is ready if the
// person holds. When the press becomes a tap that types, or the microphone is not there, what that press loaded
// goes back at once instead of after the 60 s idle time (~600 MB of the Neural Engine, field measurement).

private final class QuietRuntime: ParakeetRuntime {
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) { ("", nil) }
}

/// A model load the test finishes by hand. Like `MLModel.load`, a load already running ignores cancellation;
/// like `ParakeetModelLoading.loadAll`, it checks for it once the load is over.
private final class HeldLoads: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var isReleased = false
    private var count = 0
    /// How many loads are held until `release`; later ones end at once.
    private let held: Int

    init(held: Int = 1) { self.held = held }

    var started: Int { lock.withLock { count } }

    func load() async throws -> any ParakeetRuntime {
        let mustWait = lock.withLock { () -> Bool in
            count += 1
            return count <= held
        }
        if mustWait {
            await withCheckedContinuation { continuation in
                // Between `started` going up and this line it may have been released already.
                let mustWait = lock.withLock { () -> Bool in
                    if !isReleased { waiting.append(continuation) }
                    return !isReleased
                }
                if !mustWait { continuation.resume() }
            }
        }
        try Task.checkCancellation()
        return QuietRuntime()
    }

    func release() {
        let continuations = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { waiting.removeAll() }
            isReleased = true
            return waiting
        }
        for continuation in continuations { continuation.resume() }
    }
}

/// The idle timer never fires in these tests: they check whether it is armed.
private let neverFires: @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3_600)) }

private func settle() async { for _ in 0..<200 { await Task.yield() } }

@Suite("Parakeet gives back what a press loaded for nothing")
struct ParakeetAbandonedListeningTests {
    @Test(.timeLimit(.minutes(5))) func aTapAfterTheColdLoadGivesTheModelBackAtOnce() async throws {
        let inference = ParakeetCoreMLInference(idleTimeout: .seconds(60), sleep: neverFires) { QuietRuntime() }
        try await inference.prepareForListening()
        #expect(await inference.isLoaded)
        #expect(await inference.unloadScheduled)

        #expect(await inference.listeningAbandoned() == .released)
        #expect(await !inference.isLoaded)
        #expect(await inference.unloadScheduled == false)
    }

    /// What the app does: the press's preparation is cancelled first, then the load is given up. The load that was
    /// running finishes (it cannot be stopped) and nothing of it is kept, nor is it started again.
    @Test(.timeLimit(.minutes(5))) func aTapDuringTheColdLoadKeepsNothingOfIt() async throws {
        let loads = HeldLoads()
        let inference = ParakeetCoreMLInference(idleTimeout: .seconds(60), sleep: neverFires) { try await loads.load() }
        let press = Task { try await inference.prepareForListening() }
        while loads.started < 1 { await Task.yield() }

        press.cancel()
        #expect(await inference.listeningAbandoned() == .released)
        loads.release()
        _ = await press.result
        await settle()

        #expect(await !inference.isLoaded)
        #expect(await inference.unloadScheduled == false)
        #expect(loads.started == 1)
    }

    /// Without the cancellation (a preparation the app could not reach), the load given up is not started again by
    /// the one still waiting for it.
    @Test(.timeLimit(.minutes(5))) func aPreparationStillWaitingDoesNotLoadAgain() async throws {
        let loads = HeldLoads()
        let inference = ParakeetCoreMLInference(idleTimeout: .seconds(60), sleep: neverFires) { try await loads.load() }
        let press = Task { try await inference.prepareForListening() }
        while loads.started < 1 { await Task.yield() }

        #expect(await inference.listeningAbandoned() == .released)
        loads.release()
        _ = await press.result
        await settle()

        #expect(loads.started == 1)
        #expect(await !inference.isLoaded)
        #expect(await inference.unloadScheduled == false)
    }

    /// The person presses again (to talk) while the given-up load is still unwinding: that press gets the model.
    @Test(.timeLimit(.minutes(5))) func aNewPressAfterAGivenUpLoadGetsTheModel() async throws {
        let loads = HeldLoads()
        let inference = ParakeetCoreMLInference(idleTimeout: .seconds(60), sleep: neverFires) { try await loads.load() }
        let tap = Task { try await inference.prepareForListening() }
        while loads.started < 1 { await Task.yield() }
        tap.cancel()
        #expect(await inference.listeningAbandoned() == .released)

        let hold = Task { try await inference.prepareForListening() }
        await settle()
        loads.release()
        try await hold.value
        // The press can return before the task that keeps the loaded model has run.
        await waitWhile { await !inference.isLoaded }

        #expect(loads.started == 2)
        #expect(await inference.isLoaded)
        #expect(await inference.unloadScheduled)
    }

    /// Loaded before the press (the person spoke a moment ago): a tap leaves it, with its idle timer.
    @Test(.timeLimit(.minutes(5))) func aModelLoadedBeforeThePressStays() async throws {
        let inference = ParakeetCoreMLInference(idleTimeout: .seconds(60), sleep: neverFires) { QuietRuntime() }
        try await inference.prepareForListening()
        try await inference.prepareForListening()

        #expect(await inference.listeningAbandoned() == .kept)
        #expect(await inference.isLoaded)
        #expect(await inference.unloadScheduled)
    }

    @Test(.timeLimit(.minutes(5))) func aModelKeptLoadedByChoiceStays() async throws {
        let inference = ParakeetCoreMLInference(idleTimeout: .seconds(60), sleep: neverFires,
                                                keepLoaded: { true }) { QuietRuntime() }
        try await inference.prepareForListening()

        #expect(await inference.listeningAbandoned() == .kept)
        #expect(await inference.isLoaded)
    }

    /// Round 7c: a second tap, or a tap that reaches the model before its press did, finds nothing loaded. The log
    /// said "kept" there, as if a model had stayed.
    @Test(.timeLimit(.minutes(5))) func aTapAfterTheModelWentBackFindsNothing() async throws {
        let inference = ParakeetCoreMLInference(idleTimeout: .seconds(60), sleep: neverFires) { QuietRuntime() }
        try await inference.prepareForListening()
        #expect(await inference.listeningAbandoned() == .released)

        #expect(await inference.listeningAbandoned() == .nothing)
        #expect(await !inference.isLoaded)
    }

    @Test func nothingLoadedNothingToGiveBack() async {
        let inference = ParakeetCoreMLInference(idleTimeout: .seconds(60), sleep: neverFires) { QuietRuntime() }
        #expect(await inference.listeningAbandoned() == .nothing)
        #expect(await !inference.isLoaded)
    }

    /// A window read while the person spoke is for nobody once the listening is given up.
    @Test(.timeLimit(.minutes(5))) func aWindowBeingReadStopsWithTheListening() async throws {
        // The first window it reads is the warm-up.
        let reader = WindowedReader(held: [1]), progress = ParakeetProgress()
        let inference = ParakeetCoreMLInference(idleTimeout: .seconds(60), sleep: neverFires) { reader }
        try await inference.prepareForListening()
        let ahead = Task { try await inference.readAhead(WindowedReader.voice(238_080), words: PersonalWords(), progress: progress) }
        try await waitUntil("the window begins") { reader.isHeld(1) }

        #expect(await inference.listeningAbandoned() == .released)
        reader.release(1)
        await #expect(throws: CancellationError.self) { try await ahead.value }
        #expect(progress.count == 0)
        #expect(await !inference.isLoaded)
        #expect(await inference.unloadScheduled == false)
    }

    /// The model left during a long silence and a window was loading it again: nobody asks for that load once more.
    @Test(.timeLimit(.minutes(5))) func aWindowWaitingForTheModelDoesNotLoadItAgain() async throws {
        let loads = HeldLoads()
        let inference = ParakeetCoreMLInference(idleTimeout: .seconds(60), sleep: neverFires) { try await loads.load() }
        let ahead = Task { try await inference.readAhead([], words: PersonalWords(), progress: ParakeetProgress()) }
        try await waitUntil("the load begins") { loads.started == 1 }

        #expect(await inference.listeningAbandoned() == .released)
        loads.release()
        await #expect(throws: CancellationError.self) { try await ahead.value }
        await settle()
        #expect(loads.started == 1)
        #expect(await !inference.isLoaded)
        #expect(await inference.unloadScheduled == false)
    }
}
