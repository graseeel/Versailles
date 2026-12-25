import CWinNative
import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// A Parakeet model on this computer (`WindowsVoiceModel`): what is said never leaves it. It takes 800 MB to 1.2 GB of
/// memory and 1–3 s to load, so one engine serves every session.
final class WindowsParakeet: @unchecked Sendable {
    let folder: URL
    private let queue = DispatchQueue(label: "versailles.parakeet", qos: .userInitiated)
    private let lock = NSLock()
    private var handle: UnsafeMutableRawPointer?
    private var failedToLoad = false

    private final class LoadGate: @unchecked Sendable {
        private let lock = NSLock()
        private var activeLoads: [String: Int] = [:]
        private var removalBlocks: [String: Int] = [:]
        private var removalWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

        func enterLoad(key: String) -> Bool {
            lock.withLock {
                guard removalBlocks[key, default: 0] == 0 else { return false }
                activeLoads[key, default: 0] += 1
                return true
            }
        }

        func isRemovalBlocked(key: String) -> Bool {
            lock.withLock { removalBlocks[key, default: 0] > 0 }
        }

        func leaveLoad(key: String) {
            let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                let remaining = activeLoads[key, default: 0] - 1
                if remaining > 0 {
                    activeLoads[key] = remaining
                    return []
                }
                activeLoads.removeValue(forKey: key)
                return removalWaiters.removeValue(forKey: key) ?? []
            }
            for waiter in waiters { waiter.resume() }
        }

        func beginRemoval(key: String) async {
            await withCheckedContinuation { continuation in
                let resumeNow = lock.withLock { () -> Bool in
                    removalBlocks[key, default: 0] += 1
                    guard activeLoads[key, default: 0] > 0 else { return true }
                    removalWaiters[key, default: []].append(continuation)
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }

        func endRemoval(key: String) {
            lock.withLock {
                let remaining = removalBlocks[key, default: 0] - 1
                if remaining > 0 { removalBlocks[key] = remaining } else { removalBlocks.removeValue(forKey: key) }
            }
        }
    }

    private static let loadGate = LoadGate()

    static func folderKey(_ folder: URL) -> String {
        folder.standardizedFileURL.path.replacingOccurrences(of: "/", with: "\\").lowercased()
    }

    static func enterLoad(key: String) -> Bool { loadGate.enterLoad(key: key) }

    private static func isRemovalBlocked(key: String) -> Bool { loadGate.isRemovalBlocked(key: key) }

    static func leaveLoad(key: String) { loadGate.leaveLoad(key: key) }

    /// Blocks new loads of `folder` and waits for any load already running to finish, so removal never races it.
    static func beginRemoval(of folder: URL) async {
        await loadGate.beginRemoval(key: folderKey(folder))
    }

    /// Allows future loads of `folder` again after removal or replacement finishes.
    static func endRemoval(of folder: URL) {
        loadGate.endRemoval(key: folderKey(folder))
    }

    var didFailToLoad: Bool { lock.withLock { failedToLoad } }

    /// Measured on Windows: 8 threads was slowest at every duration; 2–4 wins (1 s: 74 ms / 113 ms, 12 s: 639 ms / 520 ms).
    static func threadCount(cores: Int = ProcessInfo.processInfo.processorCount) -> Int32 {
        Int32(min(4, max(2, cores / 2)))
    }

    /// Starts loading at once, out of the way.
    init(folder: URL, threads: Int32 = WindowsParakeet.threadCount(), verify: (@Sendable () -> Bool)? = nil, onLoadFailed: (@Sendable () -> Void)? = nil) {
        self.folder = folder
        let key = Self.folderKey(folder)
        queue.async { [weak self] in
            guard Self.enterLoad(key: key) else { return }
            defer { Self.leaveLoad(key: key) }
            let started = Date()
            if let verify, !verify() {
                let notify = self.map { instance in
                    instance.lock.withLock { instance.failedToLoad = true }
                    return !Self.isRemovalBlocked(key: key)
                } ?? false
                WindowsTrace.log("parakeet: model files failed verification")
                if notify { onLoadFailed?() }
                return
            }
            let path = folder.path.replacingOccurrences(of: "/", with: "\\")
            // Half of an eight-core machine: with more, short sentences took no less time.
            guard let loaded = versailles_win_parakeet_load(path, threads) else {
                let notify = self.map { instance in
                    instance.lock.withLock { instance.failedToLoad = true }
                    return !Self.isRemovalBlocked(key: key)
                } ?? false
                WindowsTrace.log("parakeet: could not load the model")
                if notify { onLoadFailed?() }
                return
            }
            guard let self, !Self.isRemovalBlocked(key: key) else { return versailles_win_parakeet_unload(loaded) }
            lock.withLock { self.handle = loaded }
            WindowsTrace.log("parakeet: ready in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        }
    }

    deinit { versailles_win_parakeet_unload(handle) }

    /// Waits for the initial load attempt to finish.
    func waitUntilLoaded() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: lock.withLock { handle != nil })
            }
        }
    }

    /// The words in `chunks`; empty when there are none. While the model loads, it waits: the queue is the same.
    func words(in chunks: [AudioChunk]) async throws -> String {
        guard let format = chunks.first?.format else { return "" }
        guard chunks.allSatisfy({ $0.format == format }), format.encoding == .pcmInt16, format.channelCount > 0 else {
            throw VersaillesError.invalidInput("Parakeet cannot read this audio format")
        }
        let samples = Self.mono(chunks, channels: format.channelCount)
        return try await read(samples, sampleRate: Int32(format.sampleRate)).text
    }

    private func read(_ samples: [Float], sampleRate: Int32) async throws -> ParakeetReading {
        guard !samples.isEmpty else { return ParakeetReading(text: "") }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard let current = lock.withLock({ handle }) else {
                    return continuation.resume(throwing: VersaillesError.providerUnavailable(
                        appText("Não deu para carregar esta voz. Abra Configurações › Voz e clique em Baixar de novo.",
                                "Could not load this voice. Open Settings › Voice and click Download again.")
                    ))
                }
                var textPtr: UnsafeMutablePointer<CChar>?
                var confidence: Double = -1
                var marksPtr: UnsafeMutablePointer<Float>?
                var markCount: Int32 = 0
                guard versailles_win_parakeet_read(current, samples, Int32(samples.count), sampleRate,
                                                   &textPtr, &confidence, &marksPtr, &markCount) == 1,
                      let textPtr else {
                    return continuation.resume(throwing: VersaillesError.providerUnavailable(
                        appText("A voz não conseguiu ler o áudio. Tente baixar de novo em Configurações › Voz.",
                                "The voice could not read the audio. Try downloading it again in Settings › Voice.")
                    ))
                }
                defer {
                    versailles_win_free(textPtr)
                    if let marksPtr { versailles_win_free(marksPtr) }
                }
                let text = String(cString: textPtr).trimmingCharacters(in: .whitespacesAndNewlines)
                let marks: [Int]
                if let marksPtr, markCount > 0, sampleRate > 0 {
                    let rate = Double(sampleRate)
                    marks = UnsafeBufferPointer(start: marksPtr, count: Int(markCount)).map { seconds in
                        min(samples.count, max(0, Int((Double(seconds) * rate).rounded())))
                    }
                } else {
                    marks = []
                }
                continuation.resume(returning: ParakeetReading(
                    text: text,
                    confidence: confidence >= 0 ? confidence : nil,
                    wordMarks: marks
                ))
            }
        }
    }

    static func mono(_ chunks: [AudioChunk], channels: Int) -> [Float] {
        chunks.flatMap { chunk in
            chunk.data.withUnsafeBytes { bytes in
                let values = bytes.bindMemory(to: Int16.self)
                return stride(from: 0, to: values.count - channels + 1, by: channels).map { frame in
                    (0..<channels).reduce(Float(0)) { $0 + Float(values[frame + $1]) } / Float(channels) / 32_768
                }
            }
        }
    }
}

extension WindowsParakeet: ParakeetTranscribing {
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        let reading = try await read(samples, sampleRate: 16_000)
        return (reading.text, reading.confidence)
    }

    func read(_ samples: [Float]) async throws -> ParakeetReading {
        try await read(samples, sampleRate: 16_000)
    }
}

/// Adapts a chunk closure (tests) to `ParakeetTranscribing` so every provider path shares `ParakeetSpeechSession`.
private struct ClosureTranscriber: ParakeetTranscribing {
    let hear: @Sendable ([AudioChunk]) async throws -> String

    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        var data = Data(capacity: samples.count * 2)
        for sample in samples {
            let scaled = max(-1, min(1, sample)) * 32_767
            let value = Int16(scaled.rounded()).littleEndian
            withUnsafeBytes(of: value) { data.append(contentsOf: $0) }
        }
        return (try await hear([AudioChunk(format: format, data: data, hostTimeNanos: 0)]), nil)
    }
}

/// Local-only Parakeet provider (V22b): never falls back to a network recognizer.
/// Conforms to `OnDeviceSpeechRecognizing` so wake listening, "pare" and open conversation accept only this form.
struct WindowsOnDeviceParakeetProvider: OnDeviceSpeechRecognizing {
    let id = ProviderID(rawValue: "windows-parakeet")
    let kind = ProviderKind.speechToText
    let displayName = "Parakeet (local)"
    let capabilities: Set<Capability> = [.speechToText, .audioInput]

    private let inference: any ParakeetTranscribing
    private let partials: ParakeetPartialPolicy?

    init(inference: any ParakeetTranscribing, livePartials: Bool = true) {
        self.inference = inference
        self.partials = livePartials ? .standard : nil
    }

    func supportedLocales() async -> [String] { WindowsParakeetProvider.languages.sorted() }

    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        guard WindowsParakeetProvider.languages.contains(String(locale.prefix(2)).lowercased()) else {
            throw VersaillesError.unsupported(appText(
                "Este modelo de voz não conhece o idioma \(locale)",
                "This voice model does not know the language \(locale)"
            ))
        }
        return ParakeetSpeechSession(
            locale: locale, format: format, providerID: id.rawValue,
            inference: inference, partials: partials
        )
    }
}

/// Parakeet first (with the Mac's `ParakeetSpeechSession` for live partials and word times); the recognizer set up in
/// Settings, when there is one, takes the same audio only when Parakeet fails or does not know the language.
struct WindowsParakeetProvider: SpeechToTextProvider {
    let id = ProviderID(rawValue: "windows-parakeet")
    let kind = ProviderKind.speechToText
    let displayName = "Parakeet (local)"
    let capabilities: Set<Capability> = [.speechToText, .audioInput]
    /// The languages the model was trained on; it tells them apart by itself.
    static let languages: Set<String> = [
        "bg", "hr", "cs", "da", "nl", "en", "et", "fi", "fr", "de", "el", "hu", "it", "lv", "lt", "mt", "pl", "pt", "ro",
        "sk", "sl", "es", "sv", "ru", "uk",
    ]

    private let inference: any ParakeetTranscribing
    let reserve: (any SpeechToTextProvider)?
    private let partials: ParakeetPartialPolicy?

    init(inference: any ParakeetTranscribing, reserve: (any SpeechToTextProvider)?, livePartials: Bool = true) {
        self.inference = inference
        self.reserve = reserve
        self.partials = livePartials ? .standard : nil
    }

    init(hear: @escaping @Sendable ([AudioChunk]) async throws -> String, reserve: (any SpeechToTextProvider)?, livePartials: Bool = false) {
        self.init(inference: ClosureTranscriber(hear: hear), reserve: reserve, livePartials: livePartials)
    }

    func supportedLocales() async -> [String] { await reserve?.supportedLocales() ?? Self.languages.sorted() }

    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        guard Self.languages.contains(String(locale.prefix(2)).lowercased()) else {
            guard let reserve else {
                throw VersaillesError.unsupported(appText(
                    "Este modelo de voz não conhece o idioma \(locale)",
                    "This voice model does not know the language \(locale)"
                ))
            }
            return try await reserve.makeSession(locale: locale, format: format)
        }
        let inner = ParakeetSpeechSession(
            locale: locale, format: format, providerID: id.rawValue,
            inference: inference, partials: partials
        )
        let session = ReservedParakeetSession(inner: inner, locale: locale, format: format, reserve: reserve)
        await session.begin()
        return session
    }
}

/// Wraps the shared `ParakeetSpeechSession` so a failed local transcription falls back to `reserve` with the same audio,
/// while live partials, pause marks, word times and silence (empty final) stay untouched.
private actor ReservedParakeetSession: SpeechToTextSession {
    private let inner: ParakeetSpeechSession
    private let locale: String
    private let format: AudioFormat
    private let reserve: (any SpeechToTextProvider)?
    private var chunks: [AudioChunk] = []
    private var cancelled = false
    private var innerFailed = false
    private var innerStreamClosed = false
    private var expectedFinals = 0
    private var seenFinals = 0
    private var finalWaiters: [CheckedContinuation<Void, Never>] = []
    private var forwardingTask: Task<Void, Never>?
    nonisolated let marksPauses: Bool
    private let pair = AsyncThrowingStream<Transcript, Error>.makeStream(bufferingPolicy: .bufferingOldest(64))
    nonisolated var transcripts: AsyncThrowingStream<Transcript, Error> { pair.stream }

    init(inner: ParakeetSpeechSession, locale: String, format: AudioFormat, reserve: (any SpeechToTextProvider)?) {
        self.inner = inner
        self.locale = locale
        self.format = format
        self.reserve = reserve
        self.marksPauses = inner.marksPauses
    }

    func begin() {
        forwardingTask = Task { [weak self, stream = inner.transcripts] in
            do {
                for try await transcript in stream {
                    guard let self else { break }
                    await self.forwarded(transcript)
                }
            } catch {
                // `finishInput()` handles reserve fallback or surfaces the error.
            }
            await self?.innerStreamEnded()
        }
    }

    private func forwarded(_ transcript: Transcript) {
        if !cancelled && (!transcript.isFinal || !transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            pair.continuation.yield(transcript)
        }
        if transcript.isFinal {
            seenFinals += 1
            resumeFinalWaitersIfReady()
        }
    }

    private func innerStreamEnded() {
        innerStreamClosed = true
        resumeFinalWaitersIfReady()
    }

    private func resumeFinalWaitersIfReady() {
        guard innerStreamClosed || seenFinals >= expectedFinals else { return }
        let waiters = finalWaiters
        finalWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func waitForForwardedFinal() async {
        guard !innerStreamClosed, seenFinals < expectedFinals, !cancelled else { return }
        await withCheckedContinuation { continuation in
            finalWaiters.append(continuation)
        }
    }

    func append(_ chunk: AudioChunk) async throws {
        guard !cancelled else { throw VersaillesError.invalidInput("Speech session is cancelled") }
        guard chunk.format == format else { throw VersaillesError.invalidInput("Audio chunk format changed") }
        chunks.append(chunk)
        if !innerFailed {
            try await inner.append(chunk)
        }
    }

    func finishInput() async throws {
        guard !cancelled else { throw VersaillesError.invalidInput("Speech session is cancelled") }
        let buffered = chunks
        chunks = []
        if !innerFailed {
            let expectsFinal = !buffered.isEmpty
            if expectsFinal { expectedFinals += 1 }
            do {
                try await inner.finishInput()
                // Honor the SpeechToTextSession contract: return only after the final was yielded (or dropped if empty).
                if expectsFinal { await waitForForwardedFinal() }
                return
            } catch {
                if expectsFinal { expectedFinals -= 1 }
                WindowsTrace.log("parakeet: \(error); other recognizer: \(reserve != nil)")
                guard !cancelled else { return }
                innerFailed = true
                guard reserve != nil else {
                    pair.continuation.finish(throwing: error)
                    cancelled = true
                    throw error
                }
            }
        }
        guard let reserve else { return }
        let audio = OpenAISpeechToTextSession.withoutLeadingSilence(buffered)
        guard !audio.isEmpty else { return }
        do {
            let session = try await reserve.makeSession(locale: locale, format: format)
            for chunk in audio { try await session.append(chunk) }
            try await session.finishInput()
            await session.cancel()
            for try await transcript in session.transcripts where !cancelled {
                pair.continuation.yield(transcript)
            }
        } catch {
            guard !cancelled else { return }
            pair.continuation.finish(throwing: error)
            cancelled = true
            throw error
        }
    }

    func cancel() async {
        guard !cancelled else { return }
        cancelled = true
        chunks = []
        let waiters = finalWaiters
        finalWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
        await inner.cancel()
        await forwardingTask?.value
        forwardingTask = nil
        pair.continuation.finish()
    }
}
