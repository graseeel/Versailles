import Foundation
import CWinNative
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

/// Persistent broadcast of capture RMS levels. Lives on
/// `WindowsAudioInput` (not per-capture) so subscribers attached before
/// `start()` or across restarts keep receiving levels.
final class LevelBroadcast: @unchecked Sendable {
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

/// The calls that open the microphone and the speakers. A test puts its own in their place.
struct NativeMicrophone: Sendable {
    typealias Handle = UnsafeMutableRawPointer
    /// There is one to open.
    var isThere: @Sendable () -> Bool = { versailles_win_has_microphone() != 0 }
    /// `piece`: ``WindowsAudioInput/init(piece:)``, in milliseconds.
    var start: @Sendable (_ rate: Int32, _ channels: Int32, _ piece: Int32, _ onChunk: versailles_win_audio_chunk_callback,
                          _ onError: versailles_win_audio_error_callback, _ context: UnsafeMutableRawPointer) -> Handle? = {
        versailles_win_audio_input_start($0, $1, $2, nil, nil, $3, $4, $5)
    }
    /// In nanoseconds; 0 until it opened.
    var latency: @Sendable (Handle) -> Int64 = { versailles_win_audio_input_latency($0) }
    /// Waits for the thread that listens, which hands on first what was heard until then.
    var stop: @Sendable (Handle) -> Void = { versailles_win_audio_input_stop($0) }
}

struct NativeSpeakers: Sendable {
    typealias Handle = UnsafeMutableRawPointer
    var open: @Sendable (_ rate: Int32, _ channels: Int32) -> Handle? = { versailles_win_audio_output_open($0, $1) }
    var write: @Sendable (Handle, [Int16]) -> Int32 = { versailles_win_audio_output_write($0, $1, $1.count) }
    var drain: @Sendable (Handle) -> Void = { versailles_win_audio_output_drain($0) }
    var stop: @Sendable (Handle) -> Void = { versailles_win_audio_output_stop($0) }
    var close: @Sendable (Handle) -> Void = { versailles_win_audio_output_close($0) }
}

/// WASAPI microphone capture. `level` is a broadcast stream: every access
/// returns an independent subscriber fed the same RMS values.
///
/// Each piece is stamped with the moment its last sample was heard, as the device tells it, on the clock of ``hostTimeNanos()``.
public final class WindowsAudioInput: AudioInput, @unchecked Sendable {
    /// What the thread that listens hands on to.
    private final class Capture: Sendable {
        let chunks: AsyncThrowingStream<AudioChunk, Error>.Continuation
        let levels: LevelBroadcast

        init(chunks: AsyncThrowingStream<AudioChunk, Error>.Continuation, levels: LevelBroadcast) {
            self.chunks = chunks
            self.levels = levels
        }
    }

    private let device: NativeMicrophone
    private let piece: Duration
    private let lock = NSLock()
    private var current: (handle: NativeMicrophone.Handle, capture: Capture)?
    private var lastLatency: Int64 = 0
    private let levels = LevelBroadcast()

    /// `piece`: how much sound comes together, up to 100 ms. Zero is for a request: each piece as soon as the device has it. More is
    /// for a microphone that stays open, so the recognizer receives fewer callbacks.
    public convenience init(piece: Duration = .zero) { self.init(device: NativeMicrophone(), piece: piece) }

    init(device: NativeMicrophone, piece: Duration = .zero) { (self.device, self.piece) = (device, piece) }

    // The capture thread borrows the callback context until stop returns.
    deinit { stopCapture() }

    /// This computer has one.
    var isThere: Bool { device.isThere() }

    /// Now, on the clock of the `AudioChunk.hostTimeNanos` that come from here. The one of the keys and of ``MicrophoneTail`` too: it
    /// never jumps, as the time of day does when Windows sets it right.
    public static func hostTimeNanos() -> UInt64 { versailles_win_host_time() }

    /// Of the open microphone, or of the last one: whoever let go of the shortcut asks as it closes.
    public var latency: Duration { .nanoseconds(lock.withLock { readLatency() }) }

    /// With the lock held.
    private func readLatency() -> Int64 {
        if let current { lastLatency = max(0, device.latency(current.handle)) }
        return lastLatency
    }

    public var level: AsyncStream<Float> {
        levels.subscribe()
    }

    public func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        stopCapture()
        let (stream, chunks) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        let capture = Capture(chunks: chunks, levels: levels)
        chunks.onTermination = { [weak self, weak capture] _ in
            if let capture { self?.stopCapture(capture) }
        }
        // Under the lock: a microphone that fails at once is told to a stop that finds what it has to end.
        let started = lock.withLock { () -> Bool in
            // A concurrent start may have claimed it while the old driver was closing. Never overwrite a live context.
            guard current == nil, let handle = device.start(
                Int32(config.format?.sampleRate ?? 16_000),
                Int32(config.format?.channelCount ?? 1),
                Int32(piece / .milliseconds(1)),
                Self.chunkCallback,
                Self.errorCallback,
                Unmanaged.passUnretained(capture).toOpaque()
            ) else { return false }
            current = (handle, capture)
            return true
        }
        guard started else { throw VersaillesError.system(operation: "audio.input.start", code: 0) }
        return stream
    }

    public func stop() async {
        stopCapture()
    }

    /// `only`: nothing when another capture has taken its place.
    private func stopCapture(_ only: Capture? = nil) {
        let ended = lock.withLock { () -> (handle: NativeMicrophone.Handle, capture: Capture)? in
            guard let current, only == nil || only === current.capture else { return nil }
            _ = readLatency()
            self.current = nil
            return current
        }
        guard let ended else { return }
        // Its thread is gone when this returns: nothing reaches the capture any more.
        device.stop(ended.handle)
        ended.capture.chunks.finish()
    }

    private static let chunkCallback: versailles_win_audio_chunk_callback = { samples, sampleCount, rms, sampleRate, channels, endedAt, context in
        guard let samples, let context else { return }
        let capture = Unmanaged<Capture>.fromOpaque(context).takeUnretainedValue()
        let format = AudioFormat(
            sampleRate: Double(sampleRate),
            channelCount: Int(channels),
            encoding: .pcmInt16
        )
        let data = Data(bytes: UnsafeRawPointer(samples), count: Int(sampleCount) * MemoryLayout<Int16>.size)
        capture.chunks.yield(AudioChunk(format: format, data: data, hostTimeNanos: endedAt))
        capture.levels.broadcast(rms)
    }

    private static let errorCallback: versailles_win_audio_error_callback = { code, _, context in
        guard let context else { return }
        let capture = Unmanaged<Capture>.fromOpaque(context).takeUnretainedValue()
        // Whoever listens stops the microphone as the stream ends, and the stop waits for this very thread.
        DispatchQueue.global().async {
            capture.chunks.finish(throwing: VersaillesError.system(operation: "audio.input", code: code))
        }
    }
}

/// WASAPI shared-mode playback. Accepts `.pcmInt16` chunks directly and
/// converts `.pcmFloat32` to Int16; the output handle opens lazily on the
/// first chunk's format.
public final class WindowsAudioOutput: AudioOutput, @unchecked Sendable {
    private let device: NativeSpeakers
    private let lock = NSLock()
    /// The replies that sound. A new one may begin while the one it took the place of ends.
    private var playing: Set<NativeSpeakers.Handle> = []

    public convenience init() { self.init(device: NativeSpeakers()) }

    init(device: NativeSpeakers) { self.device = device }

    public var isPlaying: Bool {
        get async { lock.withLock { !playing.isEmpty } }
    }

    public func play(_ chunks: AsyncThrowingStream<AudioChunk, Error>) async throws {
        var opened: NativeSpeakers.Handle?
        defer {
            if let opened {
                device.drain(opened)
                // Before it is closed: `stop` never finds one that is gone.
                lock.withLock { _ = playing.remove(opened) }
                device.close(opened)
            }
        }
        for try await chunk in chunks {
            if opened == nil {
                guard let handle = device.open(Int32(chunk.format.sampleRate), Int32(chunk.format.channelCount)) else {
                    throw VersaillesError.system(operation: "audio.output.open", code: 0)
                }
                opened = handle
                lock.withLock { _ = playing.insert(handle) }
            }
            let samples = Self.int16Samples(from: chunk)
            guard !samples.isEmpty, let handle = opened else { continue }
            if device.write(handle, samples) < 0 {
                // Stopped, which is not an error, or Windows refused it.
                if lock.withLock({ playing.contains(handle) }) {
                    throw VersaillesError.system(operation: "audio.output.write", code: 0)
                }
                break
            }
        }
    }

    public func stop() async {
        // Under the lock, that a reply takes before it closes what it opened.
        lock.withLock {
            playing.forEach(device.stop)
            playing = []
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
                        hostTimeNanos: WindowsAudioInput.hostTimeNanos()
                    ))
                    offset += count
                }
                continuation.finish()
            }
        }
    }
}
