import AVFoundation
import Foundation
import Testing
@testable import VersaillesMac
import VersaillesCore
import VersaillesPlatform

// Lifecycle tests for EngineAudioInput.
//
// The microphone permission probe is injected, so these tests run without
// hardware or TCC: a denied probe proves a start reached the permission
// stage (the start slot was free), and a slow first prompt makes
// stop-during-start deterministic. The regression test
// `stopDuringStartReleasesSlot` fails on the pre-A1 code, where stop()
// during start left the slot claimed forever and every later start threw
// invalidInput("Audio input is already started").

/// Thread-safe fake microphone permission: prompts are held until the test
/// releases them; afterwards permission is denied immediately.
private final class FakePermissionProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var heldHandlers: [@Sendable (Bool) -> Void] = []
    private var denied = false
    private(set) var requestCount = 0

    var probe: EngineAudioInput.PermissionProbe {
        EngineAudioInput.PermissionProbe(
            authorizationStatus: { [self] in status() },
            requestAccess: { [self] handler in request(handler) },
            // What is tested is who answers first, and never the time it takes.
            answerTime: 600
        )
    }

    private func status() -> AVAuthorizationStatus {
        lock.lock(); defer { lock.unlock() }
        return denied ? .denied : .notDetermined
    }

    private func request(_ handler: @escaping @Sendable (Bool) -> Void) {
        lock.lock()
        requestCount += 1
        if denied {
            lock.unlock()
            handler(false)
            return
        }
        heldHandlers.append(handler)
        lock.unlock()
    }

    private func promptCount() -> Int {
        lock.lock(); defer { lock.unlock() }
        return requestCount
    }

    /// Waits asynchronously until `targetCount` starts are parked in the
    /// (simulated slow) prompt.
    ///
    /// The latch is `requestCount` under `lock`: the wait only observes
    /// that state, and `Task.sleep` suspends instead of blocking the
    /// cooperative thread. The previous DispatchSemaphore wait blocked
    /// the test's own thread; on a low-core CI runner the blocked tests
    /// could starve the cooperative pool so the starter task never got
    /// scheduled to reach the prompt, and the wait timed out spuriously
    /// (on a many-core machine the starter always found a free thread).
    /// The deadline is a generous safety net only, never synchronization:
    /// when it fires the caller fails loudly instead of hanging the suite.
    func waitUntilPromptEntered(_ targetCount: Int = 1, timeoutSeconds: Double = 60) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(Int(timeoutSeconds))
        while promptCount() < targetCount {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return true
    }

    /// Resolves every held prompt; permission is denied from now on.
    func releaseHeldPrompt(granted: Bool) {
        lock.lock()
        let handlers = heldHandlers
        heldHandlers = []
        denied = true
        lock.unlock()
        for handler in handlers {
            handler(granted)
        }
    }

    func switchToDenied() {
        lock.lock(); denied = true; lock.unlock()
    }
}

private func deniedProbeInput() -> (EngineAudioInput, FakePermissionProbe) {
    let fake = FakePermissionProbe()
    fake.switchToDenied()
    return (EngineAudioInput(permissionProbe: fake.probe), fake)
}

private let audioConfig = AudioInputConfiguration(
    format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
    voiceProcessing: false
)

/// Runs `body` expecting it to throw; returns the error, or records an issue on success.
private func expectStartError(_ body: () async throws -> AsyncThrowingStream<AudioChunk, Error>) async -> Error? {
    do {
        _ = try await body()
        Issue.record("Expected start to throw, but it returned a stream")
        return nil
    } catch {
        return error
    }
}

/// Awaits a start task with a budget so a wedged starter fails instead of
/// hanging the suite. The budget is a generous safety net only: on a slow
/// CI runner a wedged-looking start must not be timed out spuriously.
private func awaitStart(_ task: Task<AsyncThrowingStream<AudioChunk, Error>, Error>, seconds: Double = 60) async -> Result<AsyncThrowingStream<AudioChunk, Error>, Error> {
    await withTaskGroup(of: Result<AsyncThrowingStream<AudioChunk, Error>, Error>?.self) { group in
        group.addTask {
            do { return .success(try await task.value) }
            catch { return .failure(error) }
        }
        group.addTask {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        task.cancel()
        if let first { return first }
        Issue.record("start did not finish within \(seconds) s")
        return .failure(VersaillesError.timeout)
    }
}

@Suite("EngineAudioInput lifecycle (A1)")
struct EngineAudioInputLifecycleTests {
    @Test("stop before any start is a no-op and start after stop reaches the permission check")
    func stopBeforeStartThenStart() async {
        let (input, _) = deniedProbeInput()
        await input.stop()
        let error = await expectStartError { try await input.start(audioConfig) }
        #expect(error as? VersaillesError == .permissionDenied(.microphone))
    }

    @Test("double stop after a failed start is idempotent and the next start is not 'already started'")
    func doubleStop() async {
        let (input, _) = deniedProbeInput()
        let first = await expectStartError { try await input.start(audioConfig) }
        #expect(first as? VersaillesError == .permissionDenied(.microphone))
        await input.stop()
        await input.stop()
        let second = await expectStartError { try await input.start(audioConfig) }
        #expect(second as? VersaillesError == .permissionDenied(.microphone))
    }

    @Test("alternated start/stop cycles keep releasing the start slot")
    func alternatedStartStop() async {
        let (input, _) = deniedProbeInput()
        for _ in 0..<3 {
            let error = await expectStartError { try await input.start(audioConfig) }
            #expect(error as? VersaillesError == .permissionDenied(.microphone))
            await input.stop()
        }
    }

    @Test("stop during start cancels the starter and releases the slot (A1 regression)")
    func stopDuringStartReleasesSlot() async {
        let fake = FakePermissionProbe()
        let input = EngineAudioInput(permissionProbe: fake.probe)

        let starter = Task { try await input.start(audioConfig) }
        #expect(await fake.waitUntilPromptEntered())

        // Stop (twice) while the starter is parked in the permission prompt,
        // then let the prompt resolve as granted: the starter must abort.
        await input.stop()
        await input.stop()
        fake.releaseHeldPrompt(granted: true)

        let result = await awaitStart(starter)
        switch result {
        case .success:
            Issue.record("start cancelled by stop() must not publish a stream")
        case .failure(let error):
            #expect(error as? VersaillesError == .cancelled)
        }

        // The slot is free: a later start reaches the permission check
        // (now denied) instead of throwing 'already started' forever.
        let next = await expectStartError { try await input.start(audioConfig) }
        #expect(next as? VersaillesError == .permissionDenied(.microphone))
        await input.stop()
    }

    @Test("a second start while one is in flight is rejected, and start after stop works again")
    func doubleStartWhileStarting() async {
        let fake = FakePermissionProbe()
        let input = EngineAudioInput(permissionProbe: fake.probe)

        let starter = Task { try await input.start(audioConfig) }
        #expect(await fake.waitUntilPromptEntered())

        let second = await expectStartError { try await input.start(audioConfig) }
        #expect(second as? VersaillesError == .invalidInput("Audio input is already started"))

        await input.stop()
        fake.releaseHeldPrompt(granted: true)
        let result = await awaitStart(starter)
        if case .failure(let error) = result {
            #expect(error as? VersaillesError == .cancelled)
        } else {
            Issue.record("the stopped starter must throw .cancelled")
        }

        let third = await expectStartError { try await input.start(audioConfig) }
        #expect(third as? VersaillesError == .permissionDenied(.microphone))
        await input.stop()
        await input.stop()
    }

    /// C1: immediate resume — a new `start` right after
    /// `stop`, while the previous starter is still parked in the permission
    /// prompt, must claim the slot at once instead of waiting for the
    /// cancelled starter to unwind. Removing the slot release in `stop()`
    /// makes the second start throw `invalidInput("already started")`
    /// without ever reaching the prompt, which fails this test.
    @Test("immediate resume: start right after stop, before the cancelled starter unwinds (C1)")
    func immediateResumeAfterStop() async {
        let fake = FakePermissionProbe()
        let input = EngineAudioInput(permissionProbe: fake.probe)

        let starter = Task { try await input.start(audioConfig) }
        #expect(await fake.waitUntilPromptEntered())

        // Stop and immediately start again, WITHOUT releasing the first
        // prompt: the first starter is still parked when the second start
        // must already be able to claim the slot and reach its own prompt.
        await input.stop()
        let resumed = Task { try await input.start(audioConfig) }
        let resumedReachedPrompt = await fake.waitUntilPromptEntered(2)
        #expect(resumedReachedPrompt)

        // Cancel the resumed starter too, then release both held prompts as
        // granted: both starters must abort as cancelled, never publish.
        await input.stop()
        fake.releaseHeldPrompt(granted: true)

        let first = await awaitStart(starter)
        if case .failure(let error) = first {
            #expect(error as? VersaillesError == .cancelled)
        } else {
            Issue.record("the stopped starter must throw .cancelled")
        }
        let second = await awaitStart(resumed)
        if case .failure(let error) = second {
            #expect(error as? VersaillesError == .cancelled)
        } else {
            Issue.record("the immediately resumed starter must throw .cancelled after stop")
        }

        // And the slot is usable again afterwards (prompt now denied).
        let next = await expectStartError { try await input.start(audioConfig) }
        #expect(next as? VersaillesError == .permissionDenied(.microphone))
        await input.stop()
    }
}
