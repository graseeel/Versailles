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

@Suite("Parakeet model loading policy")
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

@Suite("Parakeet inference lifecycle")
struct ParakeetInferenceTests {
    /// A cancelled caller on an already loaded runtime cancels the pending idle timer on entry;
    /// it must re-arm it on the way out, or the models stay resident indefinitely.
    @Test(.timeLimit(.minutes(1))) func cancelledCallerKeepsIdleUnload() async throws {
        let inference = ParakeetCoreMLInference(idleTimeout: .milliseconds(150)) { FakeRuntime() }
        _ = try await inference.transcribe([0])
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await inference.transcribe([0])
        }
        _ = try? await cancelled.value
        #expect(await inference.isLoaded)
        try await waitForParakeetSignal("idle unload") { await !inference.isLoaded }
    }

    /// Back-to-back calls must leave a single live timer: the one armed by the last call decides,
    /// and an earlier timer must not unload the models while the later call's window is running.
    @Test(.timeLimit(.minutes(1))) func rearmingReplacesThePreviousIdleTimer() async throws {
        let inference = ParakeetCoreMLInference(idleTimeout: .seconds(2)) { FakeRuntime() }
        _ = try await inference.transcribe([0])
        try await Task.sleep(for: .milliseconds(1_200))
        _ = try await inference.transcribe([0])
        try await Task.sleep(for: .milliseconds(1_200))  // 2.4 s after the first call, 1.2 after the second
        #expect(await inference.isLoaded, "the first call's timer fired after being replaced")
        try await waitForParakeetSignal("idle unload") { await !inference.isLoaded }
    }

    @Test(.timeLimit(.minutes(1))) func idleTimeoutUnloadsAndNextCallReloads() async throws {
        let loads = Counter()
        let inference = ParakeetCoreMLInference(idleTimeout: .milliseconds(150)) { loads.increment(); return FakeRuntime() }
        _ = try await inference.transcribe([0, 0, 0])
        #expect(await inference.isLoaded)
        try await waitForParakeetSignal("idle unload") { await !inference.isLoaded }
        _ = try await inference.transcribe([0])
        #expect(loads.count == 2)
    }

    @Test(.timeLimit(.minutes(1))) func activityBeforeTheTimeoutKeepsModelsLoaded() async throws {
        let loads = Counter()
        let inference = ParakeetCoreMLInference(idleTimeout: .seconds(2)) { loads.increment(); return FakeRuntime() }
        for _ in 0..<4 {
            _ = try await inference.transcribe([0])
            try await Task.sleep(for: .milliseconds(1_200))
        }
        #expect(loads.count == 1)
        #expect(await inference.isLoaded)
        try await waitForParakeetSignal("idle unload") { await !inference.isLoaded }
    }

    @Test(.timeLimit(.minutes(1))) func concurrentCallsShareOneLoad() async throws {
        let loads = Counter()
        let inference = ParakeetCoreMLInference(idleTimeout: .seconds(5)) {
            loads.increment()
            try await Task.sleep(for: .milliseconds(200))
            return FakeRuntime()
        }
        async let a = inference.transcribe([0])
        async let b = inference.transcribe([0, 0])
        _ = try await (a, b)
        #expect(loads.count == 1)
    }

    @Test(.timeLimit(.minutes(1))) func cancellingWarmUpDuringLoadReturnsPromptlyAndLoadsNothing() async throws {
        let load = CancellableLoad()
        let inference = ParakeetCoreMLInference(idleTimeout: .seconds(5)) {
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

    func waitUntilStarted() async throws { try await waitForParakeetSignal("load start") { await self.started } }
    func waitUntilCancelled() async throws { try await waitForParakeetSignal("load cancellation") { await self.cancelled } }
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
        try await waitForParakeetSignal("load \(count)") { self.lock.withLock { self.started >= count } }
    }
}

@Suite("Parakeet cancellation of an uninterruptible load")
struct ParakeetStubbornLoadTests {
    @Test(.timeLimit(.minutes(1))) func cancelledCallerReturnsAtOnceAndNextCallDoesNotDoubleLoad() async throws {
        let stub = StubbornLoad()
        let inference = ParakeetCoreMLInference(idleTimeout: .seconds(5)) {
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

    func waitUntilStarted() async throws { try await waitForParakeetSignal("transcription start") { await self.didStart } }
    func waitUntilCancellation() async throws { try await waitForParakeetSignal("transcription cancellation") { await self.sawCancellation } }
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

    @Test(.timeLimit(.minutes(1))) func finishInputEmitsFinalBeforeReturningAndKeepsStreamOpen() async throws {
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

    @Test(.timeLimit(.minutes(1))) func twoUtterancesGetDistinctIdentifiers() async throws {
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

    @Test(.timeLimit(.minutes(1))) func finishInputWithoutAudioClosesTheUtteranceWithoutFinalOrInference() async throws {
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

    @Test(.timeLimit(.minutes(1))) func cancelDuringInferenceReturnsPromptlyAndClosesStream() async throws {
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

    @Test(.timeLimit(.minutes(1))) func appendAfterCancelIsRejected() async throws {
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

    @Test(.timeLimit(.minutes(1))) func maliciousManifestWritesNothingOutsideAndNeverTouchesTheNetwork() async throws {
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

private struct TestSignalTimeout: Error {}

private func waitForParakeetSignal(_ description: String, condition: @Sendable () async -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: TestEnvironment.signalWaitLimit)
    while await !condition() {
        if ContinuousClock.now >= deadline {
            Issue.record("timed out waiting for \(description)")
            throw TestSignalTimeout()
        }
        await Task.yield()
    }
}
