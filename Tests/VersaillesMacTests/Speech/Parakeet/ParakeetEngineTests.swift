import AVFoundation
@preconcurrency import CoreML
import Foundation
import Testing
@testable import VersaillesMac
import VersaillesCore
import VersaillesProviders

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    @discardableResult func increment() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

private final class Tracked: @unchecked Sendable {
    let released: Counter
    init(_ released: Counter) { self.released = released }
    deinit { released.increment() }
}

@Suite("Parakeet model loading policy", .timeLimit(.minutes(2)))
struct ParakeetLoadingTests {
    @Test func cancellationBetweenLoadsStopsAndReleasesLoadedModels() async throws {
        let calls = Counter()
        let released = Counter()
        let task = Task {
            try await ParakeetModelLoading.loadAll(["a", "b", "c", "d"]) { _ -> Tracked in
                if calls.increment() == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                return Tracked(released)
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(calls.count == 2)
        #expect(released.count == 2)
    }

    @Test func cancellationBeforeTheFirstLoadLoadsNothing() async {
        let calls = Counter()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ParakeetModelLoading.loadAll(["a", "b"]) { _ -> Int in calls.increment() }
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(calls.count == 0)
    }

    @Test func rejectedNeuralEngineFallsBackToAllUnits() async throws {
        var tried: [MLComputeUnits] = []
        let value = try await ParakeetModelLoading.load(preferred: .cpuAndNeuralEngine) { units -> String in
            tried.append(units)
            if units == .cpuAndNeuralEngine { throw VersaillesError.providerUnavailable("ANE rejected") }
            return "loaded"
        }
        #expect(value == "loaded")
        #expect(tried == [.cpuAndNeuralEngine, .all])
    }

    @Test func fallbackFailureSurfacesAndCancellationIsNotRetried() async {
        var tried: [MLComputeUnits] = []
        await #expect(throws: VersaillesError.self) {
            _ = try await ParakeetModelLoading.load(preferred: .cpuAndNeuralEngine) { units -> Int in
                tried.append(units)
                throw VersaillesError.providerUnavailable("no")
            }
        }
        #expect(tried == [.cpuAndNeuralEngine, .all])
        var cancelledTries = 0
        await #expect(throws: CancellationError.self) {
            _ = try await ParakeetModelLoading.load(preferred: .cpuAndNeuralEngine) { _ -> Int in
                cancelledTries += 1
                throw CancellationError()
            }
        }
        #expect(cancelledTries == 1)
    }
}

private actor FakeRuntime: ParakeetRuntime {
    nonisolated let delay: Duration
    init(delay: Duration = .zero) { self.delay = delay }
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        try await Task.sleep(for: delay)
        return ("\(samples.count)", 0.9)
    }
}

/// Fails every reading, each when it is told to.
private actor FailingRuntime: ParakeetRuntime {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    var readings: Int { waiting.count }
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        await withCheckedContinuation { waiting.append($0) }
        throw VersaillesError.timeout
    }
    func failOne() { waiting.removeFirst().resume() }
}

@Suite("Parakeet inference lifecycle", .timeLimit(.minutes(5)))
struct ParakeetInferenceTests {
    /// A cancelled caller on an already loaded runtime cancels the pending idle timer on entry;
    /// it must re-arm it on the way out, or the models stay resident indefinitely.
    @Test(.timeLimit(.minutes(5))) func cancelledCallerKeepsIdleUnload() async throws {
        let clock = VirtualSleeper()
        let inference = ParakeetCoreMLInference(idleTimeout: .milliseconds(150), sleep: clock.sleep) { FakeRuntime() }
        _ = try await inference.transcribe([0])
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await inference.transcribe([0])
        }
        _ = try? await cancelled.value
        #expect(await inference.isLoaded)
        await clock.waitUntilArmed(1)
        await clock.advance(.milliseconds(150))
        await waitUntil("idle unload") { await !inference.isLoaded }
    }

    /// Back-to-back calls must leave a single live timer: the one armed by the last call decides,
    /// and an earlier timer must not unload the models while the later call's window is running.
    /// Virtual clock: no real sleeping, so the outcome never depends on machine load.
    @Test(.timeLimit(.minutes(5))) func rearmingReplacesThePreviousIdleTimer() async throws {
        let clock = VirtualSleeper()
        let inference = ParakeetCoreMLInference(idleTimeout: .milliseconds(400), sleep: clock.sleep) { FakeRuntime() }
        _ = try await inference.transcribe([0])
        await clock.waitUntilArmed(1)
        await clock.advance(.milliseconds(250))
        _ = try await inference.transcribe([0])  // replaces the first timer
        await clock.waitUntilArmed(1)
        await clock.advance(.milliseconds(250))  // 500 ms after the first call, 250 after the second
        #expect(await inference.isLoaded, "the first call's timer fired after being replaced")
        await clock.advance(.milliseconds(150))  // second timer's 400 ms reached
        await waitUntil("idle unload") { await !inference.isLoaded }
    }

    @Test(.timeLimit(.minutes(5))) func idleTimeoutUnloadsAndNextCallReloads() async throws {
        let loads = Counter()
        let clock = VirtualSleeper()
        let inference = ParakeetCoreMLInference(idleTimeout: .milliseconds(150), sleep: clock.sleep) {
            loads.increment(); return FakeRuntime()
        }
        _ = try await inference.transcribe([0, 0, 0])
        #expect(await inference.isLoaded)
        await clock.waitUntilArmed(1)
        await clock.advance(.milliseconds(150))
        await waitUntil("idle unload") { await !inference.isLoaded }
        _ = try await inference.transcribe([0])
        #expect(loads.count == 2)
    }

    @Test(.timeLimit(.minutes(5))) func activityBeforeTheTimeoutKeepsModelsLoaded() async throws {
        let loads = Counter()
        let clock = VirtualSleeper()
        let inference = ParakeetCoreMLInference(idleTimeout: .milliseconds(400), sleep: clock.sleep) {
            loads.increment(); return FakeRuntime()
        }
        for _ in 0..<4 {
            _ = try await inference.transcribe([0])
            await clock.waitUntilArmed(1)
            await clock.advance(.milliseconds(150))
        }
        #expect(loads.count == 1)
        #expect(await inference.isLoaded)
        await clock.advance(.milliseconds(250))  // idle for the full 400 ms now
        await waitUntil("idle unload") { await !inference.isLoaded }
    }

    @Test(.timeLimit(.minutes(5))) func concurrentCallsShareOneLoad() async throws {
        let loads = Counter()
        let inference = ParakeetCoreMLInference(idleTimeout: UnexercisedClocks.idleTimeout) {
            loads.increment()
            try await Task.sleep(for: .milliseconds(200))
            return FakeRuntime()
        }
        async let a = inference.transcribe([0])
        async let b = inference.transcribe([0, 0])
        _ = try await (a, b)
        #expect(loads.count == 1)
    }

    /// Two readings on one load, and the later failure comes when another load is already there: that one stays.
    @Test(.timeLimit(.minutes(5))) func aLateFailureLeavesTheNextLoadAlone() async throws {
        let loads = Counter(), first = FailingRuntime()
        let inference = ParakeetCoreMLInference(idleTimeout: UnexercisedClocks.idleTimeout) { () -> any ParakeetRuntime in
            loads.increment() == 1 ? first : FakeRuntime()
        }
        let readings = (0..<2).map { _ in Task { _ = try? await inference.transcribe([0]) } }
        await waitUntil("both readings on the first load") { await first.readings == 2 }
        await first.failOne()
        await waitUntil("the first load is dropped") { await !inference.isLoaded }
        _ = try await inference.transcribe([0])
        await first.failOne()
        for reading in readings { await reading.value }
        #expect(await inference.isLoaded)
        _ = try await inference.transcribe([0])
        #expect(loads.count == 2)
    }

    /// The model that comes after, unloaded for being idle or dropped for an error of its own, may be on other units: it
    /// reads all of it, so a text is never half of one and half of the other.
    @Test(.timeLimit(.minutes(5)), arguments: [false, true]) func aModelLoadedAgainReadsEverythingItself(fails: Bool) async throws {
        let loads = Counter(), first = WindowedReader(failing: fails ? [1] : []), second = WindowedReader()
        let inference = ParakeetCoreMLInference(idleTimeout: UnexercisedClocks.idleTimeout) {
            loads.increment() == 1 ? first : second
        }
        let audio = WindowedReader.voice(600_000), windows = ParakeetWindowing.windows(totalSamples: audio.count)
        let progress = ParakeetProgress()
        try await inference.readAhead(Array(audio[windows[0]]), words: PersonalWords(), progress: progress)
        #expect(await inference.unloadScheduled, "a window read ahead leaves the idle timer armed")
        if fails {
            await #expect(throws: VersaillesError.self) {
                try await inference.readAhead(Array(audio[windows[1]]), words: PersonalWords(), progress: progress)
            }
        } else { await inference.unload() }
        #expect(await !inference.isLoaded)

        let reading = try await inference.read(audio, words: PersonalWords(), progress: progress)
        #expect(try await reading.text == WindowedReader().read(audio).text)
        #expect(loads.count == 2)
        #expect(second.started == windows)
    }

    @Test(.timeLimit(.minutes(5))) func cancellingWarmUpDuringLoadReturnsPromptlyAndLoadsNothing() async throws {
        let load = CancellableLoad()
        let inference = ParakeetCoreMLInference(idleTimeout: UnexercisedClocks.idleTimeout) {
            try await load.wait()
            return FakeRuntime()
        }
        let task = Task { try await inference.warmUp() }
        try await load.waitUntilStarted()
        task.cancel()
        try await load.waitUntilCancelled()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await !inference.isLoaded)
    }
}

private actor CancellableLoad {
    private var started = false
    private var cancelled = false

    func wait() async throws {
        started = true
        do { try await Task.sleep(for: .seconds(30)) } catch { cancelled = true; throw error }
    }

    func waitUntilStarted() async throws { try await waitFor { await self.started } }
    func waitUntilCancelled() async throws { try await waitFor { await self.cancelled } }

    private func waitFor(_ condition: @Sendable () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: TestEnvironment.signalWaitLimit)
        while await !condition() {
            #expect(ContinuousClock.now < deadline, "timed out waiting for load signal")
            if ContinuousClock.now >= deadline { throw TestSignalTimeout() }
            await Task.yield()
        }
    }
}

/// A stand-in for `MLModel.load`: ignores cancellation until released, like the real call.
private final class StubbornLoad: @unchecked Sendable {
    private let lock = NSLock()
    private var releases: [CheckedContinuation<Void, Never>] = []
    private var running = 0
    private(set) var maxConcurrent = 0
    private(set) var started = 0
    private var open = false

    private func enter() { lock.lock(); started += 1; running += 1; maxConcurrent = max(maxConcurrent, running); lock.unlock() }
    private func leave() { lock.lock(); running -= 1; lock.unlock() }
    private func park(_ continuation: CheckedContinuation<Void, Never>) {
        lock.lock()
        if open { lock.unlock(); continuation.resume() } else { releases.append(continuation); lock.unlock() }
    }

    func load() async -> FakeRuntime {
        enter()
        await withCheckedContinuation { park($0) }
        leave()
        return FakeRuntime()
    }

    func release() {
        lock.lock(); open = true; let pending = releases; releases = []; lock.unlock()
        pending.forEach { $0.resume() }
    }

    func waitUntilStarted(_ count: Int) async throws {
        let deadline = ContinuousClock.now.advanced(by: TestEnvironment.signalWaitLimit)
        while lock.withLock({ started }) < count {
            #expect(ContinuousClock.now < deadline, "timed out waiting for load \(count)")
            if ContinuousClock.now >= deadline { throw TestSignalTimeout() }
            await Task.yield()
        }
    }
}

@Suite("Parakeet cancellation of an uninterruptible load", .timeLimit(.minutes(5)))
struct ParakeetStubbornLoadTests {
    @Test(.timeLimit(.minutes(5))) func cancelledCallerReturnsAtOnceAndNextCallDoesNotDoubleLoad() async throws {
        let stub = StubbornLoad()
        let inference = ParakeetCoreMLInference(idleTimeout: UnexercisedClocks.idleTimeout) {
            let runtime = await stub.load()
            try Task.checkCancellation()  // what ParakeetModelLoading.loadAll does after each load
            return runtime
        }
        let first = Task { try await inference.warmUp() }
        try await stub.waitUntilStarted(1)
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(stub.started == 1, "the cancelled caller waited for the uninterruptible load")

        // A new caller must wait for the unwinding load, never run a second one concurrently.
        let second = Task { try await inference.transcribe([0]) }
        stub.release()
        _ = try await second.value
        #expect(stub.started == 2)
        #expect(stub.maxConcurrent == 1)
        #expect(await inference.isLoaded)
    }
}

private actor ScriptedTranscriber: ParakeetTranscribing {
    private(set) var calls: [Int] = []
    private(set) var sawCancellation = false
    private(set) var didStart = false
    let hang: Bool
    init(hang: Bool = false) { self.hang = hang }
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        calls.append(samples.count)
        if hang {
            didStart = true
            do { try await Task.sleep(for: .seconds(30)) } catch { sawCancellation = true; throw error }
        }
        return ("texto \(calls.count)", 0.8)
    }

    func waitUntilStarted() async throws { try await waitFor { await self.didStart } }
    func waitUntilCancellation() async throws { try await waitFor { await self.sawCancellation } }

    private func waitFor(_ condition: @Sendable () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: TestEnvironment.signalWaitLimit)
        while await !condition() {
            #expect(ContinuousClock.now < deadline, "timed out waiting for transcription signal")
            if ContinuousClock.now >= deadline { throw TestSignalTimeout() }
            await Task.yield()
        }
    }
}

@Suite("Parakeet session contract")
struct ParakeetSessionTests {
    private let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
    private func chunk(_ frames: Int = 1_600) -> AudioChunk {
        AudioChunk(format: format, data: Data(count: frames * 2), hostTimeNanos: 0)
    }
    private func makeSession(_ transcriber: any ParakeetTranscribing) -> ParakeetSpeechSession {
        ParakeetSpeechSession(locale: "pt-BR", format: format, providerID: "parakeet-local", inference: transcriber)
    }
    private func collect(_ session: ParakeetSpeechSession) -> Task<[Transcript], Error> {
        Task { var all: [Transcript] = []; for try await item in session.transcripts { all.append(item) }; return all }
    }

    @Test(.timeLimit(.minutes(5))) func finishInputEmitsFinalBeforeReturningAndKeepsStreamOpen() async throws {
        let session = makeSession(ScriptedTranscriber())
        let collected = collect(session)
        try await session.append(chunk())
        try await session.finishInput()
        try await session.append(chunk(3_200))  // the stream is still open: next utterance accepted
        await session.cancel()
        let all = try await collected.value
        #expect(all.count == 1)
        #expect(all[0].isFinal && all[0].text == "texto 1" && all[0].locale == "pt-BR")
    }

    @Test(.timeLimit(.minutes(5))) func twoUtterancesGetDistinctIdentifiers() async throws {
        let transcriber = ScriptedTranscriber()
        let session = makeSession(transcriber)
        let collected = collect(session)
        try await session.append(chunk())
        try await session.finishInput()
        try await session.append(chunk(3_200))
        try await session.finishInput()
        await session.cancel()
        let all = try await collected.value
        #expect(all.map(\.text) == ["texto 1", "texto 2"])
        #expect(Set(all.map(\.id)).count == 2)
        #expect(await transcriber.calls == [1_600, 3_200])
    }

    @Test(.timeLimit(.minutes(5))) func finishInputWithoutAudioClosesTheUtteranceWithoutFinalOrInference() async throws {
        let transcriber = ScriptedTranscriber()
        let session = makeSession(transcriber)
        let collected = collect(session)
        try await session.finishInput()
        try await session.append(chunk())  // stream remains open
        try await session.finishInput()
        await session.cancel()
        let all = try await collected.value
        #expect(all.map(\.text) == ["texto 1"])
        #expect(await transcriber.calls == [1_600])
    }

    @Test(.timeLimit(.minutes(5))) func cancelDuringInferenceReturnsPromptlyAndClosesStream() async throws {
        let transcriber = ScriptedTranscriber(hang: true)
        let session = makeSession(transcriber)
        let collected = collect(session)
        try await session.append(chunk())
        let finishing = Task { try await session.finishInput() }
        try await transcriber.waitUntilStarted()
        await session.cancel()
        try await transcriber.waitUntilCancellation()
        try await finishing.value  // returns normally: the session was cancelled, not failed
        #expect(try await collected.value.isEmpty)
        #expect(await transcriber.sawCancellation)
    }

    @Test(.timeLimit(.minutes(5))) func appendAfterCancelIsRejected() async throws {
        let session = makeSession(ScriptedTranscriber())
        await session.cancel()
        await #expect(throws: VersaillesError.self) { try await session.append(chunk()) }
    }
}

@Suite("Parakeet manifest path confinement", .serialized)
struct ParakeetPathGuardTests {
    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("model"), withIntermediateDirectories: true)
        return root
    }

    @Test(arguments: ["../escape.bin", "a/../../escape.bin", "/etc/passwd", "", "a//b.bin", "./a.bin", "a/./b.bin", "..", "a\\b.bin", "a/b/.."])
    func unsafePathsAreRejected(path: String) throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(throws: VersaillesError.self) { try ParakeetPathGuard.destination(for: path, in: root.appendingPathComponent("model")) }
    }

    @Test func safeNestedPathsAreAccepted() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = root.appendingPathComponent("model")
        let url = try ParakeetPathGuard.destination(for: "Encoder.mlmodelc/weights/weight.bin", in: model)
        #expect(url.path == model.appendingPathComponent("Encoder.mlmodelc/weights/weight.bin").path)
    }

    @Test func symbolicLinkComponentsAreRejected() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = root.appendingPathComponent("model")
        let outside = root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: model.appendingPathComponent("sub"), withDestinationURL: outside)
        #expect(throws: VersaillesError.self) { try ParakeetPathGuard.destination(for: "sub/file.bin", in: model) }
        // A link as the final component, and a link standing in for the .partial sibling.
        try FileManager.default.createSymbolicLink(at: model.appendingPathComponent("leaf.bin"), withDestinationURL: outside)
        #expect(throws: VersaillesError.self) { try ParakeetPathGuard.destination(for: "leaf.bin", in: model) }
        try FileManager.default.createSymbolicLink(at: model.appendingPathComponent("p.bin.partial"), withDestinationURL: outside)
        #expect(throws: VersaillesError.self) { try ParakeetPathGuard.destination(for: "p.bin", in: model) }
    }

    @Test(.timeLimit(.minutes(5))) func maliciousManifestWritesNothingOutsideAndNeverTouchesTheNetwork() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = root.appendingPathComponent("model")
        let files = [
            ParakeetModelFile(path: "ok.bin", size: 1, sha256: String(repeating: "0", count: 64)),
            ParakeetModelFile(path: "../escape.bin", size: 1, sha256: String(repeating: "0", count: 64)),
        ]
        // Port 9 (discard) refuses connections: if the guard failed the download would error differently
        // and, for the escaping file, write outside `model`.
        let manager = ParakeetModelManager(modelDirectory: model, remoteBaseURL: URL(string: "http://127.0.0.1:9")!, files: files)
        await #expect(throws: VersaillesError.self) { try await manager.download() }
        if case .error(let message) = await manager.state { #expect(message.contains("Unsafe")) } else {
            #expect(await manager.state == .notDownloaded)
        }
        let contents = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(contents == ["model"])
        #expect(!FileManager.default.fileExists(atPath: model.appendingPathComponent("ok.bin.partial").path))
    }
}

@Suite("Parakeet idle policy")
struct ParakeetIdlePolicyTests {
    @Test func defaultIdleTimeoutIsOneMinute() {
        #expect(ParakeetCoreMLInference.defaultIdleTimeout == .seconds(60))
    }
}

@Suite("Parakeet prepare on shortcut")
struct ParakeetPrepareOnShortcutTests {
    private final class Loads: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func bump() { lock.withLock { n += 1 } }
        var count: Int { lock.withLock { n } }
    }

    @Test(.timeLimit(.minutes(5))) func preparingLoadsOnceAndLaterPreparesAreFree() async throws {
        let loads = Loads()
        let inference = ParakeetCoreMLInference(idleTimeout: UnexercisedClocks.idleTimeout) { loads.bump(); return FakeRuntime() }
        try await inference.prepareForListening()
        #expect(await inference.isLoaded)
        try await inference.prepareForListening()
        _ = try await inference.transcribe([0])
        #expect(loads.count == 1)
    }

    @Test(.timeLimit(.minutes(5))) func preparingKeepsAUsedModelAliveAndAnEarlyUtteranceJoinsTheLoad() async throws {
        let loads = Loads()
        let clock = VirtualSleeper()
        let inference = ParakeetCoreMLInference(idleTimeout: .milliseconds(400), sleep: clock.sleep) { loads.bump(); return FakeRuntime() }
        async let prepared: Void = inference.prepareForListening()
        _ = try await inference.transcribe([0])
        try await prepared
        for _ in 0..<4 {
            await clock.waitUntilArmed(1)
            await clock.advance(.milliseconds(150))
            await settle()
            try await inference.prepareForListening()
        }
        #expect(loads.count == 1)
        #expect(await inference.isLoaded)
    }
}

@Suite("Parakeet compiled-cache stamp")
@MainActor
struct ParakeetCompiledCacheStampTests {
    @Test func emptyOrMissingCacheDirectoryCountsAsEmpty() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(ParakeetControl.compiledCacheLooksEmpty(dir))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        #expect(ParakeetControl.compiledCacheLooksEmpty(dir))
        FileManager.default.createFile(atPath: dir.appendingPathComponent("x").path, contents: Data([1]))
        #expect(!ParakeetControl.compiledCacheLooksEmpty(dir))
        try? FileManager.default.removeItem(at: dir)
        #expect(!ParakeetControl.compiledCacheLooksEmpty(nil))
    }

    @Test func staleStampWarmsOnceThenStaysQuiet() async throws {
        let calls = Loads2()
        let service = ParakeetService(
            attribution: "", size: 0, current: { .ready }, changes: { AsyncStream { $0.finish() } },
            download: {}, cancel: {}, remove: {}, warmUp: { calls.bump() }, readyProvider: { nil })
        let control = ParakeetControl(service: service)
        let defaults = UserDefaults(suiteName: "parakeet-engine-\(UUID().uuidString)")!
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: dir.appendingPathComponent("x").path, contents: Data([1]))
        await control.warmCompiledCacheIfNeeded(defaults: defaults, stamp: "v1", cacheDirectory: dir)
        await control.warmCompiledCacheIfNeeded(defaults: defaults, stamp: "v1", cacheDirectory: dir)
        #expect(calls.count == 1)
        await control.warmCompiledCacheIfNeeded(defaults: defaults, stamp: "v2", cacheDirectory: dir)
        #expect(calls.count == 2)
    }

    private final class Loads2: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func bump() { lock.withLock { n += 1 } }
        var count: Int { lock.withLock { n } }
    }
}

/// Lets already-scheduled tasks run without real time passing.
private func settle() async {
    for _ in 0..<200 { await Task.yield() }
}

private func waitUntil(_ description: String, timeout: Duration = TestEnvironment.signalWaitLimit,
                       condition: () async -> Bool) async {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while await !condition() {
        #expect(ContinuousClock.now < deadline, "timed out waiting for \(description)")
        if ContinuousClock.now >= deadline { return }
        await Task.yield()
    }
}

/// A sleep that only finishes when the test advances the virtual clock; cancellation is honoured.
private final class VirtualSleeper: @unchecked Sendable {
    private struct Waiter { let id: UUID; let deadline: Duration; let continuation: CheckedContinuation<Void, Error> }
    private let lock = NSLock()
    private var now: Duration = .zero
    private var waiters: [Waiter] = []

    var sleep: @Sendable (Duration) async throws -> Void {
        { [self] duration in try await self.wait(duration) }
    }

    private func wait(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiters.append(Waiter(id: id, deadline: now + duration, continuation: continuation))
                lock.unlock()
            }
        } onCancel: {
            lock.lock()
            let cancelled = waiters.first { $0.id == id }
            waiters.removeAll { $0.id == id }
            lock.unlock()
            cancelled?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Returns once `count` timers are waiting (cancelled ones are not counted).
    func waitUntilArmed(_ count: Int, timeout: Duration = TestEnvironment.signalWaitLimit) async {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while lock.withLock({ waiters.count }) < count {
            #expect(ContinuousClock.now < deadline, "timed out waiting for \(count) armed timers")
            if ContinuousClock.now >= deadline { return }
            await Task.yield()
        }
    }

    func advance(_ duration: Duration) async {
        let due = lock.withLock { () -> [Waiter] in
            now += duration
            let due = waiters.filter { $0.deadline <= now }
            waiters.removeAll { $0.deadline <= now }
            return due
        }
        for waiter in due { waiter.continuation.resume() }
    }
}

private struct TestSignalTimeout: Error {}
