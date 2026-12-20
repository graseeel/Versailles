import AVFoundation
import Foundation
import VersaillesCore
import VersaillesProviders

/// Offline, batch Parakeet Ultra speech recognition through direct CoreML inference.
public final class ParakeetSpeechToTextProvider: SpeechToTextProvider {
    public let id = ProviderID(rawValue: "parakeet-local")
    public let kind = ProviderKind.speechToText
    public let displayName = "Parakeet Ultra (local)"
    public let capabilities: Set<Capability> = [.speechToText, .audioInput]
    public var rawID: String { id.rawValue }
    private let modelManager: ParakeetModelManager
    private let inference: ParakeetCoreMLInference

    public init(modelManager: ParakeetModelManager = ParakeetModelManager(), idleTimeout: Duration = .seconds(60)) {
        self.modelManager = modelManager
        inference = ParakeetCoreMLInference(directory: modelManager.modelDirectory, idleTimeout: idleTimeout)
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

    public func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        guard await modelManager.state == .ready else {
            throw VersaillesError.providerUnavailable("Download Parakeet Ultra explicitly before using it")
        }
        let supported = await supportedLocales()
        guard supported.contains(locale) || supported.contains(where: { $0.prefix(2) == locale.prefix(2) }) else {
            throw VersaillesError.unsupported("Locale \(locale) is not supported by Parakeet Ultra")
        }
        return ParakeetSpeechSession(locale: locale, format: format, providerID: rawID, inference: inference)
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
    private let pair = AsyncThrowingStream<Transcript, Error>.makeStream(bufferingPolicy: .bufferingOldest(16))
    nonisolated var transcripts: AsyncThrowingStream<Transcript, Error> { pair.stream }

    init(locale: String, format: AudioFormat, providerID: String, inference: any ParakeetTranscribing) {
        self.locale = locale
        self.format = format
        self.providerID = providerID
        self.inference = inference
    }

    func append(_ chunk: AudioChunk) async throws {
        guard !cancelled, !finalizing else { throw VersaillesError.invalidInput("Parakeet session is not accepting audio") }
        guard chunk.format.sampleRate == format.sampleRate,
            chunk.format.channelCount == format.channelCount,
            chunk.format.encoding == format.encoding
        else { throw VersaillesError.invalidInput("Parakeet audio chunks must have a consistent format") }
        samples.append(contentsOf: try Self.convert(chunk))
    }

    /// Emits the final transcript before returning; no partial retranscription is performed.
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
