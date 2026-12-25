import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime
@testable import VersaillesWindows

@Suite("Wake: the recognizer that waits, only on this computer")
struct WindowsWakeRecognizerTests {
    private static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

    @Test func itIsOnDeviceAndFailsLocally() async throws {
        let local = WindowsOnDeviceParakeetProvider(inference: FakeTranscriber(shouldFail: true))
        let recognizer = WindowsWakeRecognizer(provider: local)
        #expect(recognizer.isOnDevice)
        let session = try await recognizer.makeWakeSession(locale: "pt-BR", format: Self.format, contextualPhrases: ["Versailles"])
        try await session.append(AudioChunk(format: Self.format, data: Data(count: 3_200), hostTimeNanos: 0))
        // The local model failed: the error is the local one, and there is no reserve in this recognizer to call.
        await #expect(throws: VersaillesError.self) { try await session.finishInput() }
        await session.cancel()
    }

    /// Positive control of the reserve counter: a request provider, whose local model fails, does call its reserve.
    /// So a wake recognizer built that way would be caught by `reserve.sessions`, while ours has no reserve to call.
    @Test func aRequestProviderDoesFallBackToItsReserve() async throws {
        let reserve = CountingReserve()
        let provider = WindowsParakeetProvider(inference: FakeTranscriber(shouldFail: true), reserve: reserve)
        let session = try await provider.makeSession(locale: "pt-BR", format: Self.format)
        try await session.append(AudioChunk(format: Self.format, data: Data(count: 3_200), hostTimeNanos: 0))
        await #expect(throws: VersaillesError.self) { try await session.finishInput() }
        await session.cancel()
        #expect(await reserve.sessions == 1, "the counter sees the internet reserve being called")
    }

    @Test func aRequestProviderWithAReserveIsNotOnDevice() {
        let withReserve = WindowsParakeetProvider(inference: FakeTranscriber(reading: ParakeetReading(text: "x", confidence: nil)),
                                                  reserve: CountingReserve())
        #expect(!((withReserve as any SpeechToTextProvider) is any OnDeviceSpeechRecognizing),
                "WakeListener refuses a recognizer that is not on this computer")
    }

    @Test func whyItCannotListen() async {
        let empty = WindowsVoiceModels(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                       settings: UUID().uuidString, models: [.parakeet])
        #expect(await WindowsWakeRecognizer.unavailability(locale: "ja-JP", models: empty, mayOpenMicrophone: { true })
                == .languageNotSupported)
        #expect(await WindowsWakeRecognizer.unavailability(locale: "pt-BR", models: empty, mayOpenMicrophone: { true })
                == .speechModelNotInstalled)
        #expect(await WindowsWakeRecognizer.unavailability(locale: "pt-BR", models: empty, mayOpenMicrophone: { false })
                == .microphonePermission)
        #expect(await WindowsWakeRecognizer.unavailability(locale: "pt-BR", models: empty, mayOpenMicrophone: { false },
                                                           opensMicrophone: false) == .speechModelNotInstalled)
    }

    @Test func withoutPermissionItDoesNotOpen() {
        #expect(!WindowsPermissionsProvider.microphoneMayOpen(denied: true, hasMicrophone: true))
        #expect(!WindowsPermissionsProvider.microphoneMayOpen(denied: false, hasMicrophone: false))
        #expect(WindowsPermissionsProvider.microphoneMayOpen(denied: false, hasMicrophone: true))
    }

    @Test(.timeLimit(.minutes(1))) func aCancelledDownloadEndsInsteadOfPollingForever() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let models = WindowsVoiceModels(root: root, settings: UUID().uuidString, models: [.huge])
        let downloading = Task {
            try await WindowsWakeRecognizer.download(locale: "pt-BR", models: models, progress: { _ in })
        }
        while await models.phase == .idle { try await Task.sleep(for: .milliseconds(5)) }
        downloading.cancel()
        await models.perform(.cancel)
        do {
            try await downloading.value
            Issue.record("a download that installed nothing returned as if it had succeeded")
        } catch is CancellationError {
            // The person cancelled: this is a finished task, not an endless polling loop.
        } catch {
            // The model ended without installing: the wake listening says why and can be asked again.
        }
    }

    @Test(.timeLimit(.minutes(1))) func wakeProviderAvoidsPausePartialDiscardAndKeepsLongSpeechPartials() async throws {
        // Short phrase (0.5 s silence + 0.8 s speech + 0.2 s pause): must NOT start a pause partial that finishInput discards.
        let shortGate = GatedTranscriber(text: "Que horas são?")
        let shortProvider = WindowsWakeRecognizer.onDeviceProvider(inference: shortGate)
        let shortSession = try await shortProvider.makeSession(locale: "pt-BR", format: Self.format)
        let shortTranscripts = Task {
            try await shortSession.transcripts.reduce(into: [Transcript]()) { $0.append($1) }
        }
        var nanos: UInt64 = 1_000_000_000
        for _ in 0..<6 { nanos += 80_000_000; try await shortSession.append(Self.chunk(frames: 1_280, amplitude: 0, endNanos: nanos)) }
        for _ in 0..<10 { nanos += 80_000_000; try await shortSession.append(Self.chunk(frames: 1_280, amplitude: 9_000, endNanos: nanos)) }
        for _ in 0..<3 { nanos += 80_000_000; try await shortSession.append(Self.chunk(frames: 1_280, amplitude: 0, endNanos: nanos)) }

        let finishTask = Task { try await shortSession.finishInput() }
        let releaser = Task {
            while !Task.isCancelled {
                await shortGate.waitUntilNextReadAndRelease()
            }
        }
        try await finishTask.value
        releaser.cancel()
        shortGate.stopReleaser()
        await shortSession.cancel()
        let shortResults = try await shortTranscripts.value
        #expect(shortGate.readCount == 1, "expected a single final inference without a discarded pause partial")
        #expect(shortResults.last?.isFinal == true && shortResults.last?.text == "Que horas são?")

        // Continuous speech longer than 1.5 s must still emit a periodic partial so verifyWindow (3 s) does not drop it.
        let longGate = GatedTranscriber(text: "Versailles, abre o bloco de notas")
        let longProvider = WindowsWakeRecognizer.onDeviceProvider(inference: longGate)
        let longSession = try await longProvider.makeSession(locale: "pt-BR", format: Self.format)
        let partialSeen = Task<Transcript?, Error> {
            for try await transcript in longSession.transcripts where !transcript.isFinal { return transcript }
            return nil
        }
        nanos = 1_000_000_000
        for _ in 0..<6 { nanos += 80_000_000; try await longSession.append(Self.chunk(frames: 1_280, amplitude: 0, endNanos: nanos)) }
        for _ in 0..<20 { nanos += 80_000_000; try await longSession.append(Self.chunk(frames: 1_280, amplitude: 9_000, endNanos: nanos)) }
        await longGate.waitUntilRead(1)
        longGate.releaseNext()
        let partial = try await partialSeen.value
        #expect(partial?.text == "Versailles, abre o bloco de notas")
        await longSession.cancel()
    }

    @Test(.timeLimit(.minutes(1))) func wakeRecognizerLogsRedactedOutcomeWithoutSpokenWords() async throws {
        let secret = "segredo privado aqui"
        func chunk(_ endNanos: UInt64) -> AudioChunk { Self.chunk(frames: 1_600, amplitude: 0, endNanos: endNanos) }

        // final with partial
        let finalLogs = LockedLines()
        let finalSession = ScriptedWakeSession(partial: "segredo", final: secret)
        let finalRecognizer = WindowsWakeRecognizer(provider: ScriptedWakeProvider(session: finalSession), log: { finalLogs.append($0) })
        let s1 = try await finalRecognizer.makeWakeSession(locale: "pt-BR", format: Self.format, contextualPhrases: [])
        let t1 = Task<Transcript?, Error> {
            for try await transcript in s1.transcripts where transcript.isFinal { return transcript }
            return nil
        }
        for index in 1...10 { try await s1.append(chunk(UInt64(index) * 100_000_000)) }
        try await s1.finishInput()
        _ = try await t1.value
        await s1.cancel()
        let l1 = try #require(finalLogs.all.first)
        #expect(l1.contains("end=final audioMs=1000 chunks=10 partials=1 lastPartialChars=7 finalChars=\(secret.count) finishMs="))
        #expect(!l1.contains("segredo") && !l1.contains("privado"))

        // empty final
        let emptyLogs = LockedLines()
        let emptyRecognizer = WindowsWakeRecognizer(provider: ScriptedWakeProvider(session: ScriptedWakeSession(final: "   ")), log: { emptyLogs.append($0) })
        let s2 = try await emptyRecognizer.makeWakeSession(locale: "pt-BR", format: Self.format, contextualPhrases: [])
        let t2 = Task<Transcript?, Error> {
            for try await transcript in s2.transcripts where transcript.isFinal { return transcript }
            return nil
        }
        try await s2.append(chunk(100_000_000))
        try await s2.finishInput()
        _ = try await t2.value
        await s2.cancel()
        let l2 = try #require(emptyLogs.all.first)
        #expect(l2.contains("end=empty audioMs=100 chunks=1 partials=0 lastPartialChars=0 finalChars=0 finishMs="))

        // late (cancelled while finishInput is still blocked)
        let lateLogs = LockedLines()
        let lateInner = ScriptedWakeSession(holdFinish: true)
        let lateRecognizer = WindowsWakeRecognizer(provider: ScriptedWakeProvider(session: lateInner), log: { lateLogs.append($0) })
        let s3 = try await lateRecognizer.makeWakeSession(locale: "pt-BR", format: Self.format, contextualPhrases: [])
        try await s3.append(chunk(100_000_000))
        let finishing = Task { try await s3.finishInput() }
        await lateInner.waitUntilFinishing()
        await s3.cancel()
        await lateInner.releaseFinish()
        try? await finishing.value
        let l3 = try #require(lateLogs.all.first)
        #expect(l3.contains("end=late audioMs=100 chunks=1 partials=0 lastPartialChars=0 finalChars=- finishMs="))

        // aborted before finishInput
        let abortedLogs = LockedLines()
        let abortedRecognizer = WindowsWakeRecognizer(provider: ScriptedWakeProvider(session: ScriptedWakeSession()), log: { abortedLogs.append($0) })
        let s4 = try await abortedRecognizer.makeWakeSession(locale: "pt-BR", format: Self.format, contextualPhrases: [])
        try await s4.append(chunk(100_000_000))
        await s4.cancel()
        let l4 = try #require(abortedLogs.all.first)
        #expect(l4 == "wake recognition end=aborted audioMs=100 chunks=1 partials=0 lastPartialChars=0 finalChars=- finishMs=-")
    }

    private static func chunk(frames: Int, amplitude: Int16, endNanos: UInt64) -> AudioChunk {
        var samples = [Int16](repeating: 0, count: frames)
        if amplitude != 0 {
            for index in 0..<frames { samples[index] = index.isMultiple(of: 2) ? amplitude : -amplitude }
        }
        let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        return AudioChunk(format: format, data: data, hostTimeNanos: endNanos)
    }
}

private final class GatedTranscriber: ParakeetTranscribing, @unchecked Sendable {
    private let text: String
    private let lock = NSLock()
    private var started = 0
    private var waiters: [Int: [CheckedContinuation<Void, Never>]] = [:]
    private var gates: [CheckedContinuation<Void, Never>] = []
    private var releases = 0

    init(text: String) { self.text = text }

    var readCount: Int { lock.withLock { started } }

    func waitUntilRead(_ count: Int) async {
        await withCheckedContinuation { continuation in
            let ready = lock.withLock { () -> Bool in
                if started >= count { return true }
                waiters[count, default: []].append(continuation)
                return false
            }
            if ready { continuation.resume() }
        }
    }

    func releaseNext() {
        let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            if !gates.isEmpty { return gates.removeFirst() }
            releases += 1
            return nil
        }
        waiter?.resume()
    }

    func waitUntilNextReadAndRelease() async {
        await withCheckedContinuation { continuation in
            let ready = lock.withLock { () -> (CheckedContinuation<Void, Never>?, Bool) in
                if !gates.isEmpty { return (gates.removeFirst(), false) }
                if releases < 0 { return (nil, true) }
                waiters[-1, default: []].append(continuation)
                return (nil, false)
            }
            if let waiter = ready.0 {
                waiter.resume()
                continuation.resume()
            } else if ready.1 {
                continuation.resume()
            }
        }
    }

    func stopReleaser() {
        let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            releases = -1
            return waiters.removeValue(forKey: -1) ?? []
        }
        for waiter in pending { waiter.resume() }
    }

    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        let result = try await read(samples)
        return (result.text, result.confidence)
    }

    func read(_ samples: [Float]) async throws -> ParakeetReading {
        let toWake: [CheckedContinuation<Void, Never>] = lock.withLock {
            started += 1
            return (waiters.removeValue(forKey: started) ?? [])
        }
        for waiter in toWake { waiter.resume() }
        let nextReleaser = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            waiters.removeValue(forKey: -1) ?? []
        }
        if !nextReleaser.isEmpty {
            for waiter in nextReleaser { waiter.resume() }
            return ParakeetReading(text: text, confidence: 0.9)
        }
        await withCheckedContinuation { continuation in
            let go = lock.withLock { () -> Bool in
                if releases > 0 { releases -= 1; return true }
                gates.append(continuation)
                return false
            }
            if go { continuation.resume() }
        }
        return ParakeetReading(text: text, confidence: 0.9)
    }
}

private struct FakeTranscriber: ParakeetTranscribing {
    var reading = ParakeetReading(text: "", confidence: nil)
    var shouldFail = false
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        let result = try await read(samples)
        return (result.text, result.confidence)
    }
    func read(_ samples: [Float]) async throws -> ParakeetReading {
        if shouldFail { throw VersaillesError.providerUnavailable("boom") }
        return reading
    }
}

private actor CountingReserve: SpeechToTextProvider {
    nonisolated let id = ProviderID(rawValue: "reserve")
    nonisolated let kind = ProviderKind.speechToText
    nonisolated let displayName = "Reserve"
    nonisolated let capabilities: Set<Capability> = [.speechToText]
    private(set) var sessions = 0
    func supportedLocales() async -> [String] { ["pt-BR"] }
    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        sessions += 1
        throw VersaillesError.providerUnavailable("reserve")
    }
}

private final class LockedLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}

private struct ScriptedWakeProvider: OnDeviceSpeechRecognizing {
    let id = ProviderID(rawValue: "scripted-wake")
    let kind = ProviderKind.speechToText
    let displayName = "Scripted"
    let capabilities: Set<Capability> = [.speechToText]
    let session: ScriptedWakeSession
    func supportedLocales() async -> [String] { ["pt-BR"] }
    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession { session }
}

private actor ScriptedWakeSession: SpeechToTextSession {
    nonisolated let marksPauses = false
    private let pair = AsyncThrowingStream<Transcript, Error>.makeStream()
    nonisolated var transcripts: AsyncThrowingStream<Transcript, Error> { pair.stream }
    private let partial: String?
    private let final: String?
    private let holdFinish: Bool
    private var finishEntered = false
    private var enterWaiters: [CheckedContinuation<Void, Never>] = []
    private var finishGate: CheckedContinuation<Void, Never>?

    init(partial: String? = nil, final: String? = nil, holdFinish: Bool = false) {
        self.partial = partial
        self.final = final
        self.holdFinish = holdFinish
    }

    func append(_ chunk: AudioChunk) async throws {}

    func waitUntilFinishing() async {
        if finishEntered { return }
        await withCheckedContinuation { enterWaiters.append($0) }
    }

    func releaseFinish() {
        finishGate?.resume()
        finishGate = nil
    }

    func finishInput() async throws {
        finishEntered = true
        for waiter in enterWaiters { waiter.resume() }
        enterWaiters.removeAll()
        let now = Date()
        if let partial {
            pair.continuation.yield(Transcript(id: UUID(), text: partial, isFinal: false, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "scripted-wake"))
        }
        if holdFinish {
            await withCheckedContinuation { finishGate = $0 }
        }
        if let final {
            pair.continuation.yield(Transcript(id: UUID(), text: final, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "scripted-wake"))
        }
    }

    func cancel() async {
        releaseFinish()
        pair.continuation.finish()
    }
}
