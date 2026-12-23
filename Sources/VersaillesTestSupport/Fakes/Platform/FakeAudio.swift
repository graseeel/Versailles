import Foundation
import VersaillesCore
import VersaillesPlatform

/// A scripted audio input; it can load a small PCM WAV fixture from disk.
///
/// The capture ends with its script, as a recording does, unless `staysOpen`: then it is an open microphone and ends
/// only at `stop()`.
public final class FakeAudioInput: AudioInput, @unchecked Sendable {
    private struct State {
        var chunks: [AudioChunk]
        var configurations: [AudioInputConfiguration] = []
        var running = false
        var stopCount = 0
        var open: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    }

    private let state: LockedState<State>
    private let levelBroadcast = Broadcast<Float>()

    private let staysOpen: Bool

    public init(chunks: [AudioChunk] = [], staysOpen: Bool = false) {
        self.staysOpen = staysOpen
        self.state = LockedState(State(chunks: chunks))
    }

    /// Creates an input whose script is the audio data of a PCM WAV file.
    public convenience init(wavFileAt url: URL) throws {
        try self.init(chunks: Self.chunks(fromWAVAt: url))
    }

    public var level: AsyncStream<Float> {
        levelBroadcast.makeStream()
    }

    /// Gives one more chunk while the microphone stays open.
    public func deliver(_ chunk: AudioChunk) {
        _ = state.withValue { $0.running ? $0.open : nil }?.yield(chunk)
    }

    /// Returns configurations passed to `start`.
    public func recordedConfigurations() -> [AudioInputConfiguration] {
        state.withValue { $0.configurations }
    }

    /// Returns how many times capture was stopped.
    public func stopCount() -> Int {
        state.withValue { $0.stopCount }
    }

    public func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        let chunks = state.withValue { value -> [AudioChunk] in
            value.configurations.append(config)
            value.running = true
            return value.chunks
        }

        return AsyncThrowingStream { continuation in
            if staysOpen { state.withValue { $0.open = continuation } }
            let task = Task {
                for chunk in chunks {
                    let stillRunning = self.state.withValue { $0.running }
                    if Task.isCancelled || !stillRunning { break }
                    self.levelBroadcast.yield(Self.rmsLevel(for: chunk))
                    continuation.yield(chunk)
                }
                let stillOpen = self.staysOpen && self.state.withValue { $0.running }
                if !stillOpen { continuation.finish() }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func stop() async {
        let open = state.withValue { value in
            value.running = false
            value.stopCount += 1
            defer { value.open = nil }
            return value.open
        }
        open?.finish()
    }

    /// Parses a PCM WAV file into one audio chunk.
    public static func chunks(fromWAVAt url: URL) throws -> [AudioChunk] {
        let bytes = Array(try Data(contentsOf: url))
        guard bytes.count >= 44,
              ascii(bytes, 0, 4) == "RIFF",
              ascii(bytes, 8, 4) == "WAVE" else {
            throw VersaillesError.decoding("Not a RIFF/WAVE file")
        }

        var offset = 12
        var audioFormatCode: UInt16?
        var channelCount: UInt16?
        var sampleRate: UInt32?
        var bitsPerSample: UInt16?
        var payload: [UInt8]?

        while offset + 8 <= bytes.count {
            let chunkID = ascii(bytes, offset, 4)
            guard let chunkSize = uint32(bytes, offset + 4) else { break }
            let start = offset + 8
            let end = start + Int(chunkSize)
            guard end <= bytes.count else { break }

            if chunkID == "fmt " {
                audioFormatCode = uint16(bytes, start)
                channelCount = uint16(bytes, start + 2)
                sampleRate = uint32(bytes, start + 4)
                bitsPerSample = uint16(bytes, start + 14)
            } else if chunkID == "data" {
                payload = Array(bytes[start..<end])
            }
            offset = end + (Int(chunkSize) % 2)
        }

        guard let audioFormatCode,
              let channelCount,
              let sampleRate,
              let bitsPerSample,
              let payload else {
            throw VersaillesError.decoding("WAV file is missing fmt or data chunks")
        }

        let encoding: AudioFormat.Encoding
        switch (audioFormatCode, bitsPerSample) {
        case (1, 16): encoding = .pcmInt16
        case (3, 32): encoding = .pcmFloat32
        default:
            throw VersaillesError.unsupported("Only PCM Int16 and PCM Float32 WAV fixtures are supported")
        }

        let format = AudioFormat(
            sampleRate: Double(sampleRate),
            channelCount: Int(channelCount),
            encoding: encoding
        )
        return [AudioChunk(format: format, data: Data(payload), hostTimeNanos: 0)]
    }

    private static func rmsLevel(for chunk: AudioChunk) -> Float {
        let bytes = Array(chunk.data)
        guard !bytes.isEmpty else { return 0 }
        var sumSquares = 0.0
        var sampleCount = 0

        switch chunk.format.encoding {
        case .pcmInt16:
            var index = 0
            while index + 1 < bytes.count {
                let unsigned = UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)
                let sample = Double(Int16(bitPattern: unsigned)) / 32768.0
                sumSquares += sample * sample
                sampleCount += 1
                index += 2
            }
        case .pcmFloat32:
            var index = 0
            while index + 3 < bytes.count {
                let bits = UInt32(bytes[index]) |
                    (UInt32(bytes[index + 1]) << 8) |
                    (UInt32(bytes[index + 2]) << 16) |
                    (UInt32(bytes[index + 3]) << 24)
                let sample = Double(Float(bitPattern: bits))
                sumSquares += sample * sample
                sampleCount += 1
                index += 4
            }
        }

        guard sampleCount > 0 else { return 0 }
        return Float(min(1, sqrt(sumSquares / Double(sampleCount))))
    }

    private static func ascii(_ bytes: [UInt8], _ offset: Int, _ count: Int) -> String {
        guard offset + count <= bytes.count else { return "" }
        return String(bytes: bytes[offset..<(offset + count)], encoding: .ascii) ?? ""
    }

    private static func uint16(_ bytes: [UInt8], _ offset: Int) -> UInt16? {
        guard offset + 1 < bytes.count else { return nil }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func uint32(_ bytes: [UInt8], _ offset: Int) -> UInt32? {
        guard offset + 3 < bytes.count else { return nil }
        return UInt32(bytes[offset]) |
            (UInt32(bytes[offset + 1]) << 8) |
            (UInt32(bytes[offset + 2]) << 16) |
            (UInt32(bytes[offset + 3]) << 24)
    }
}

/// What the Mac is playing, as the test says it: silent unless told otherwise. Nothing is read or heard.
public struct FakeMediaPlayback: MediaPlaybackProbing {
    private let playing: Bool

    public init(playing: Bool = false) { self.playing = playing }

    public func isAudioPlaying() async -> Bool? { playing }
    public func isAnySoundPlaying() async -> Bool? { playing }
}

/// An audio output fake that records every chunk it plays.
public final class FakeAudioOutput: AudioOutput, @unchecked Sendable {
    private struct State {
        var chunks: [AudioChunk] = []
        var playing = false
        var playCount = 0
        var stopCount = 0
        var playbackTask: Task<Void, any Error>?
    }

    private let state = LockedState(State())

    public init() {}

    public var isPlaying: Bool {
        get async {
            state.withValue { $0.playing }
        }
    }

    /// Returns chunks consumed by playback.
    public func playedChunks() -> [AudioChunk] {
        state.withValue { $0.chunks }
    }

    /// Returns how many playback sessions started.
    public func playCount() -> Int {
        state.withValue { $0.playCount }
    }

    /// Returns how many times playback was stopped.
    public func stopCount() -> Int {
        state.withValue { $0.stopCount }
    }

    public func play(_ chunks: AsyncThrowingStream<AudioChunk, Error>) async throws {
        state.withValue { value in
            value.playing = true
            value.playCount += 1
        }

        let playbackTask = Task {
            do {
                for try await chunk in chunks {
                    if Task.isCancelled { throw VersaillesError.cancelled }
                    state.withValue { $0.chunks.append(chunk) }
                }
                if Task.isCancelled { throw VersaillesError.cancelled }
            } catch {
                if Task.isCancelled { throw VersaillesError.cancelled }
                throw error
            }
        }

        let cancelImmediately = state.withValue { value in
            value.playbackTask = playbackTask
            return !value.playing
        }
        if cancelImmediately { playbackTask.cancel() }

        defer {
            state.withValue { value in
                value.playing = false
                value.playbackTask = nil
            }
        }

        try await withTaskCancellationHandler {
            try await playbackTask.value
        } onCancel: {
            playbackTask.cancel()
        }
    }

    public func stop() async {
        state.withValue { value in
            value.playing = false
            value.stopCount += 1
            value.playbackTask?.cancel()
        }
    }
}
