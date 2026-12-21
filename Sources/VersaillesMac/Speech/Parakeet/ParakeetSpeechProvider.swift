import AVFoundation
import Foundation
import VersaillesCore
import VersaillesProviders

/// What a press that did not become speech left of the voice model (logged as `voice model not needed … action=`).
public enum ParakeetListeningRelease: String, Sendable {
    /// The press loaded the model (or was loading it), and it went back at once.
    case released
    /// A model loaded before the press, or kept loaded by choice, stays with its idle timer.
    case kept
    /// No model was loaded or loading: nothing to give back (the log said "kept" here before round 7c).
    case nothing
}

/// Offline Parakeet Ultra speech recognition through direct CoreML inference.
///
/// The model has no streaming mode. While someone speaks, the session re-transcribes the audio gathered so far
/// about once a second (only when there is new speech, one at a time) and publishes it as a partial, so the
/// live-speech path can act before the release; the final is still one transcription of the whole utterance.
/// Measured 20/12/2026 on an M5 (warm model): 50–80 ms per partial for 1–7 s of audio, 0.34 s of CPU for the
/// seven partials of a 7 s request, no measurable memory growth.
public final class ParakeetSpeechToTextProvider: SpeechToTextProvider, SpeechPrewarming {
    public let id = ProviderID(rawValue: "parakeet-local")
    public let kind = ProviderKind.speechToText
    public let displayName = "Parakeet Ultra (local)"
    public let capabilities: Set<Capability> = [.speechToText, .audioInput]
    public var rawID: String { id.rawValue }
    private let modelManager: ParakeetModelManager
    private let inference: ParakeetCoreMLInference
    private let partials: ParakeetPartialPolicy?

    /// `livePartials`: publish re-transcribed partials while the person speaks (see the type's note).
    /// `keepLoaded`: read at every use; true keeps the model in memory (see `VoiceModelResidency`, off by default).
    public init(modelManager: ParakeetModelManager = ParakeetModelManager(), idleTimeout: Duration = .seconds(60),
                livePartials: Bool = true,
                keepLoaded: @escaping @Sendable () -> Bool = { VoiceModelResidency.keepVoiceModelLoaded() }) {
        self.modelManager = modelManager
        inference = ParakeetCoreMLInference(directory: modelManager.modelDirectory, idleTimeout: idleTimeout,
                                            keepLoaded: keepLoaded)
        partials = livePartials ? .standard : nil
    }

    public func supportedLocales() async -> [String] {
        ["pt-BR", "en-US", "de-DE", "fr-FR", "es-ES", "it-IT", "ru-RU", "uk-UA", "hr-HR", "sl-SI", "lv-LV", "lt-LT", "et-EE", "fi-FI", "sv-SE", "da-DK", "nl-NL", "pl-PL", "cs-CZ", "sk-SK", "hu-HU", "ro-RO", "bg-BG", "el-GR", "mt-MT"]
    }

    /// Loads the models and runs one second of silence so the first utterance is fast.
    ///
    /// Cancellable, and a cancelled caller returns **immediately**: the shared load task is
    /// cancelled and stops before its next model load. A `MLModel.load` already in flight cannot be
    /// interrupted, so it finishes in the background (cold, at most the encoder load, ~18 s on an
    /// M1 with an empty CoreML cache; <1 s once the system cache is warm) and the models it
    /// produced are then released; a later call waits for that unwind instead of loading twice.
    /// The adopted peak footprint during a cold preparation is about 1.3 GB (conservative ceiling;
    /// ~670 MB resident once loaded). Requires a `.ready` model; no network.
    public func warmUp() async throws {
        guard await modelManager.state == .ready else {
            throw VersaillesError.providerUnavailable("Download Parakeet Ultra explicitly before using it")
        }
        try await inference.warmUp()
    }

    /// Call after `keepVoiceModelLoaded` changes: applies it to a model that is loaded now.
    public func voiceResidencyChanged() async {
        await inference.residencyChanged()
    }

    public func prepareForListening(locale _: String) async {
        guard await modelManager.state == .ready else { return }
        try? await inference.prepareForListening()
    }

    /// The press that prepared listening did not become speech (a tap that types, or no microphone): gives back
    /// what that press loaded, at once, and stops its preparation. Returns what happened to the model.
    public func listeningNotNeeded() async -> ParakeetListeningRelease {
        await inference.listeningAbandoned()
    }

    public func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        guard await modelManager.state == .ready else {
            throw VersaillesError.providerUnavailable("Download Parakeet Ultra explicitly before using it")
        }
        let supported = await supportedLocales()
        guard supported.contains(locale) || supported.contains(where: { $0.prefix(2) == locale.prefix(2) }) else {
            throw VersaillesError.unsupported("Locale \(locale) is not supported by Parakeet Ultra")
        }
        return ParakeetSpeechSession(locale: locale, format: format, providerID: rawID, inference: inference,
                                     partials: partials)
    }
}

/// When the session re-transcribes the audio so far to publish a partial.
struct ParakeetPartialPolicy: Sendable {
    /// New audio needed before the next partial.
    var interval: Duration = .seconds(1)
    /// RMS level of a 100 ms window that counts as speech: silence never costs a transcription.
    var speechLevel: Float = 0.02
    /// Past this much audio, no more partials (each would cost more than it gives); the final still comes.
    var maximumAudio: Duration = .seconds(30)
    /// A partial that took `t` delays the next one by at least `t × loadFactor`: a slow Mac spends at most about
    /// a third of the time on partials.
    var loadFactor: Double = 3

    static let standard = ParakeetPartialPolicy()

    static func samples(_ duration: Duration) -> Int {
        Int(Double(duration.components.seconds) * 16_000 + Double(duration.components.attoseconds) * 16_000 / 1e18)
    }

    /// Whether `samples` (16 kHz mono) hold a 100 ms window louder than `speechLevel`.
    func hasSpeech(_ samples: ArraySlice<Float>) -> Bool {
        var index = samples.startIndex
        while index < samples.endIndex {
            let end = min(samples.endIndex, index + 1_600)
            var sum: Float = 0
            for sample in samples[index..<end] { sum += sample * sample }
            if (sum / Float(end - index)).squareRoot() >= speechLevel { return true }
            index = end
        }
        return false
    }
}

protocol ParakeetTranscribing: Sendable {
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?)
}
extension ParakeetCoreMLInference: ParakeetTranscribing {}

actor ParakeetSpeechSession: SpeechToTextSession {
    private let locale: String
    private let format: AudioFormat
    private let providerID: String
    private let inference: any ParakeetTranscribing
    private var samples: [Float] = []
    private var cancelled = false
    private var finalizing = false
    private var transcriptionTask: Task<(text: String, confidence: Double?), Error>?
    private var utteranceID = UUID()
    private var startedAt = Date()
    private let partials: ParakeetPartialPolicy?
    /// Measures how long a partial took, which stretches the interval to the next one. Real time in the app; a test
    /// passes a clock its fake transcriber advances, so the outcome never depends on how loaded the machine is.
    private let clock: any Clock<Duration>
    private var partialTask: Task<Void, Never>?
    /// Samples already covered by the last partial (or found silent).
    private var samplesAtLastPartial = 0
    private var partialIntervalSamples = 16_000
    private var lastPartialText = ""
    private let pair = AsyncThrowingStream<Transcript, Error>.makeStream(bufferingPolicy: .bufferingOldest(16))
    nonisolated var transcripts: AsyncThrowingStream<Transcript, Error> { pair.stream }

    init(locale: String, format: AudioFormat, providerID: String, inference: any ParakeetTranscribing,
         partials: ParakeetPartialPolicy? = nil, clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
        self.locale = locale
        self.format = format
        self.providerID = providerID
        self.inference = inference
        self.partials = partials
        if let partials { partialIntervalSamples = ParakeetPartialPolicy.samples(partials.interval) }
    }

    func append(_ chunk: AudioChunk) async throws {
        guard !cancelled, !finalizing else { throw VersaillesError.invalidInput("Parakeet session is not accepting audio") }
        guard chunk.format.sampleRate == format.sampleRate,
            chunk.format.channelCount == format.channelCount,
            chunk.format.encoding == format.encoding
        else { throw VersaillesError.invalidInput("Parakeet audio chunks must have a consistent format") }
        samples.append(contentsOf: try Self.convert(chunk))
        startPartialIfDue()
    }

    /// Re-transcribes the utterance so far when enough new speech arrived and no partial is running.
    private func startPartialIfDue() {
        guard let partials, partialTask == nil, !finalizing, !cancelled,
              samples.count - samplesAtLastPartial >= partialIntervalSamples,
              samples.count <= ParakeetPartialPolicy.samples(partials.maximumAudio) else { return }
        let fresh = samples[samplesAtLastPartial...]
        samplesAtLastPartial = samples.count
        // Silence or noise only: nothing new to read, nothing spent.
        guard partials.hasSpeech(fresh) else { return }
        let snapshot = samples
        let id = utteranceID
        let started = startedAt
        partialTask = Task { [inference, clock] in
            var result: (text: String, confidence: Double?)?
            let took = await clock.measure { result = try? await inference.transcribe(snapshot) }
            self.partialFinished(result, id: id, started: started, took: took)
        }
    }

    private func partialFinished(_ result: (text: String, confidence: Double?)?, id: UUID, started: Date, took: Duration) {
        partialTask = nil
        if let partials {
            let base = ParakeetPartialPolicy.samples(partials.interval)
            let stretched = Int(Double(ParakeetPartialPolicy.samples(took)) * partials.loadFactor)
            partialIntervalSamples = max(base, stretched)
        }
        // A partial that finished after the final (or a cancel) is stale: never publish it.
        guard let result, !cancelled, !finalizing, id == utteranceID else { return }
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != lastPartialText else { return }
        lastPartialText = text
        pair.continuation.yield(Transcript(
            id: id, text: text, isFinal: false, locale: locale,
            confidence: result.confidence, startedAt: started, updatedAt: Date(), providerID: providerID
        ))
    }

    /// Emits the final transcript (one transcription of the whole utterance) before returning.
    ///
    /// With no buffered audio the utterance closes explicitly **without a final**: the stream stays
    /// open for the next utterance and nothing is emitted (the contract allows an utterance to
    /// close without a final, as Apple's session does), so an empty "final" can never reach the
    /// command pipeline. The utterance identity is not consumed.
    func finishInput() async throws {
        guard !cancelled else { return }
        guard !finalizing else { throw VersaillesError.invalidInput("Parakeet finalization is already running") }
        finalizing = true
        defer { finalizing = false }
        // A partial still running is dropped (it sees `finalizing`); wait so the final never races it.
        if let partialTask {
            partialTask.cancel()
            await partialTask.value
        }
        samplesAtLastPartial = 0
        lastPartialText = ""
        guard !samples.isEmpty else { return }
        let current = samples
        samples.removeAll(keepingCapacity: true)
        let id = utteranceID
        let started = startedAt
        utteranceID = UUID()
        startedAt = Date()
        let task = Task { [inference] in try await inference.transcribe(current) }
        transcriptionTask = task
        defer { transcriptionTask = nil }
        do {
            let result = try await task.value
            guard !cancelled else { return }
            pair.continuation.yield(Transcript(
                id: id, text: result.text, isFinal: true, locale: locale,
                confidence: result.confidence, startedAt: started, updatedAt: Date(), providerID: providerID
            ))
        } catch {
            // `cancel()` already closed the stream; finishing a cancelled session is not an error.
            if cancelled { return }
            pair.continuation.finish(throwing: error)
            cancelled = true
            throw error
        }
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        transcriptionTask?.cancel()
        partialTask?.cancel()
        samples.removeAll()
        pair.continuation.finish()
    }

    private static func convert(_ chunk: AudioChunk) throws -> [Float] {
        let sourceFormat: AVAudioCommonFormat = chunk.format.encoding == .pcmInt16 ? .pcmFormatInt16 : .pcmFormatFloat32
        let bytesPerSample = chunk.format.encoding == .pcmInt16 ? 2 : 4
        let frames = chunk.data.count / (bytesPerSample * chunk.format.channelCount)
        guard frames > 0 else { return [] }
        guard let source = AVAudioFormat(commonFormat: sourceFormat, sampleRate: chunk.format.sampleRate, channels: UInt32(chunk.format.channelCount), interleaved: true),
            let sourceBuffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(frames)),
            let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
            let converter = AVAudioConverter(from: source, to: target)
        else { throw VersaillesError.invalidInput("Could not create the Parakeet audio converter") }
        sourceBuffer.frameLength = AVAudioFrameCount(frames)
        chunk.data.withUnsafeBytes { bytes in
            if let channel = sourceBuffer.int16ChannelData { channel[0].update(from: bytes.bindMemory(to: Int16.self).baseAddress!, count: frames * chunk.format.channelCount) }
            if let channel = sourceBuffer.floatChannelData { channel[0].update(from: bytes.bindMemory(to: Float.self).baseAddress!, count: frames * chunk.format.channelCount) }
        }
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(ceil(Double(frames) * 16_000 / chunk.format.sampleRate) + 1)) else {
            throw VersaillesError.invalidInput("Could not allocate Parakeet audio conversion")
        }
        var error: NSError?
        let consumed = LockedFlag()
        converter.convert(to: output, error: &error) { _, status in
            guard !consumed.take() else { status.pointee = .noDataNow; return nil }
            status.pointee = .haveData
            return sourceBuffer
        }
        if let error { throw VersaillesError.invalidInput("Parakeet audio conversion failed: \(error.localizedDescription)") }
        guard let data = output.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(output.frameLength)))
    }
}

/// `@unchecked Sendable` justification: every access to `consumed` happens inside `lock`, and the
/// class has no other state. It is only handed to the synchronous `AVAudioConverter` callback.
private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var consumed = false
    func take() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if consumed { return true }
        consumed = true
        return false
    }
}
