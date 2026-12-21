import Foundation
import CWinNative
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

/// Persistent broadcast of capture RMS levels. Lives on
/// `WindowsAudioInput` (not per-capture) so subscribers attached before
/// `start()` or across restarts keep receiving levels.
private final class LevelBroadcast: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [Foundation.UUID: AsyncStream<Float>.Continuation] = [:]

    func subscribe() -> AsyncStream<Float> {
        AsyncStream { continuation in
            let id = Foundation.UUID()
            continuation.onTermination = { [weak self] _ in
                self?.lock.withLock {
                    _ = self?.continuations.removeValue(forKey: id)
                }
            }
            lock.withLock {
                continuations[id] = continuation
            }
        }
    }

    func broadcast(_ level: Float) {
        let targets = lock.withLock { Array(continuations.values) }
        for continuation in targets {
            continuation.yield(level)
        }
    }

    func finishAll() {
        let targets = lock.withLock { () -> [AsyncStream<Float>.Continuation] in
            let all = Array(continuations.values)
            continuations.removeAll()
            return all
        }
        for continuation in targets {
            continuation.finish()
        }
    }
}

/// WASAPI microphone capture. `level` is a broadcast stream: every access
/// returns an independent subscriber fed the same RMS values.
public final class WindowsAudioInput: AudioInput, @unchecked Sendable {
    /// Per-capture state shared with the C callback thread.
    private final class CaptureContext: @unchecked Sendable {
        let lock = NSLock()
        var chunkContinuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
        let levels: LevelBroadcast

        init(levels: LevelBroadcast) {
            self.levels = levels
        }
    }

    private let lock = NSLock()
    private var captureHandle: UnsafeMutableRawPointer?
    private var contextPointer: UnsafeMutableRawPointer?
    private var context: CaptureContext?
    private let levels = LevelBroadcast()

    public init() {}

    public var level: AsyncStream<Float> {
        levels.subscribe()
    }

    public func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        stopCapture()
        let context = CaptureContext(levels: levels)
        let retained = Unmanaged.passRetained(context).toOpaque()
        let stream = AsyncThrowingStream<AudioChunk, Error> { continuation in
            context.lock.withLock {
                context.chunkContinuation = continuation
            }
            continuation.onTermination = { [weak self] _ in
                self?.stopCapture()
            }
        }
        let handle = versailles_win_audio_input_start(
            Int32(config.format?.sampleRate ?? 16_000),
            Int32(config.format?.channelCount ?? 1),
            Self.chunkCallback,
            Self.errorCallback,
            retained
        )
        guard let handle else {
            Unmanaged<CaptureContext>.fromOpaque(retained).release()
            throw VersaillesError.system(operation: "audio.input.start", code: 0)
        }
        lock.withLock {
            captureHandle = handle
            contextPointer = retained
            self.context = context
        }
        return stream
    }

    public func stop() async {
        stopCapture()
    }

    /// Stops the WASAPI capture thread and releases the callback context.
    /// The C side joins its thread before returning, so no callback can run
    /// afterwards.
    private func stopCapture() {
        let (handle, retained): (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) = lock.withLock {
            let h = captureHandle
            let r = contextPointer
            captureHandle = nil
            contextPointer = nil
            context = nil
            return (h, r)
        }
        if let handle {
            versailles_win_audio_input_stop(handle)
        }
        if let retained {
            Unmanaged<CaptureContext>.fromOpaque(retained).release()
        }
    }

    private static let chunkCallback: versailles_win_audio_chunk_callback = { samples, sampleCount, rms, sampleRate, channels, context in
        guard let samples, let context else { return }
        let box = Unmanaged<CaptureContext>.fromOpaque(context).takeUnretainedValue()
        box.lock.withLock {
            if let continuation = box.chunkContinuation {
                let format = AudioFormat(
                    sampleRate: Double(sampleRate),
                    channelCount: Int(channels),
                    encoding: .pcmInt16
                )
                let data = Data(bytes: UnsafeRawPointer(samples), count: Int(sampleCount) * MemoryLayout<Int16>.size)
                continuation.yield(AudioChunk(format: format, data: data, hostTimeNanos: WindowsAudioInput.nowNanos()))
            }
            box.levels.broadcast(rms)
        }
    }

    private static let errorCallback: versailles_win_audio_error_callback = { code, _, context in
        guard let context else { return }
        let box = Unmanaged<CaptureContext>.fromOpaque(context).takeUnretainedValue()
        box.lock.withLock {
            box.chunkContinuation?.finish(throwing: VersaillesError.system(operation: "audio.input", code: code))
            box.chunkContinuation = nil
        }
    }

    private static func nowNanos() -> UInt64 {
        UInt64(Date().timeIntervalSince1970 * 1_000_000_000)
    }
}

/// WASAPI shared-mode playback. Accepts `.pcmInt16` chunks directly and
/// converts `.pcmFloat32` to Int16; the output handle opens lazily on the
/// first chunk's format.
public final class WindowsAudioOutput: AudioOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var handle: UnsafeMutableRawPointer?
    private var playing = false

    public init() {}

    public var isPlaying: Bool {
        get async { lock.withLock { playing } }
    }

    public func play(_ chunks: AsyncThrowingStream<AudioChunk, Error>) async throws {
        var opened: UnsafeMutableRawPointer?
        defer {
            if let opened {
                versailles_win_audio_output_drain(opened)
                versailles_win_audio_output_close(opened)
            }
            lock.withLock {
                playing = false
                handle = nil
            }
        }
        for try await chunk in chunks {
            if opened == nil {
                guard let handle = versailles_win_audio_output_open(
                    Int32(chunk.format.sampleRate), Int32(chunk.format.channelCount)
                ) else {
                    throw VersaillesError.system(operation: "audio.output.open", code: 0)
                }
                opened = handle
                lock.withLock {
                    self.handle = handle
                    playing = true
                }
            }
            let samples = Self.int16Samples(from: chunk)
            guard !samples.isEmpty, let handle = opened else { continue }
            let written = samples.withUnsafeBufferPointer { buffer in
                versailles_win_audio_output_write(handle, buffer.baseAddress, buffer.count)
            }
            if written < 0 {
                // -1 means the stream was stopped or a WASAPI error aborted
                // the write; a user stop() is not an error.
                if lock.withLock({ playing }) {
                    throw VersaillesError.system(operation: "audio.output.write", code: 0)
                }
                break
            }
        }
    }

    public func stop() async {
        let handle = lock.withLock { () -> UnsafeMutableRawPointer? in
            playing = false
            return self.handle
        }
        if let handle {
            versailles_win_audio_output_stop(handle)
        }
    }

    /// Decodes a chunk's PCM payload to host-order Int16 samples.
    private static func int16Samples(from chunk: AudioChunk) -> [Int16] {
        let bytes = [UInt8](chunk.data)
        switch chunk.format.encoding {
        case .pcmInt16:
            var out = [Int16](repeating: 0, count: bytes.count / 2)
            for index in out.indices {
                out[index] = Int16(bitPattern: UInt16(bytes[index * 2]) | (UInt16(bytes[index * 2 + 1]) << 8))
            }
            return out
        case .pcmFloat32:
            var out = [Int16](repeating: 0, count: bytes.count / 4)
            for index in out.indices {
                let offset = index * 4
                let bits = UInt32(bytes[offset])
                    | (UInt32(bytes[offset + 1]) << 8)
                    | (UInt32(bytes[offset + 2]) << 16)
                    | (UInt32(bytes[offset + 3]) << 24)
                let value = max(-1.0, min(1.0, Float(bitPattern: bits)))
                out[index] = Int16(value * 32_767)
            }
            return out
        }
    }
}

/// SAPI text-to-speech, synthesized on a background queue into ~100 ms
/// PCM16 mono chunks.
public final class WindowsSapiTextToSpeechProvider: TextToSpeechProvider, @unchecked Sendable {
    public let id = ProviderID(rawValue: "windows-sapi-tts")
    public let kind: ProviderKind = .textToSpeech
    public let displayName = "Windows Speech (SAPI)"
    /// `.audioOutput` is not a Capability case; textToSpeech is the
    /// capability this provider satisfies.
    public let capabilities: Set<Capability> = [.textToSpeech]

    public init() {}

    public func synthesize(_ text: String, voice: String?, locale: String) -> AsyncThrowingStream<AudioChunk, Error> {
        _ = voice // SAPI voice selection by name is not exposed by the C ABI.
        return AsyncThrowingStream { continuation in
            DispatchQueue.global().async {
                var samples: UnsafeMutablePointer<Int16>?
                var sampleCount = 0
                var sampleRate: Int32 = 0
                let status = text.withCString { textPointer in
                    locale.withCString { localePointer in
                        versailles_win_sapi_synthesize(
                            textPointer,
                            locale.isEmpty ? nil : localePointer,
                            &samples,
                            &sampleCount,
                            &sampleRate
                        )
                    }
                }
                guard status == 0, let samples, sampleCount > 0, sampleRate > 0 else {
                    continuation.finish(throwing: VersaillesError.system(operation: "sapi.synthesize", code: Int32(status)))
                    return
                }
                defer { versailles_win_free(samples) }
                let format = AudioFormat(sampleRate: Double(sampleRate), channelCount: 1, encoding: .pcmInt16)
                let chunkSamples = max(1, Int(sampleRate) / 10) // ~100 ms per chunk
                var offset = 0
                while offset < sampleCount {
                    let count = min(chunkSamples, sampleCount - offset)
                    let data = Data(bytes: UnsafeRawPointer(samples.advanced(by: offset)), count: count * MemoryLayout<Int16>.size)
                    continuation.yield(AudioChunk(
                        format: format,
                        data: data,
                        hostTimeNanos: UInt64(Date().timeIntervalSince1970 * 1_000_000_000)
                    ))
                    offset += count
                }
                continuation.finish()
            }
        }
    }
}
