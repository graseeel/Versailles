import AVFoundation
import Foundation
import VersaillesCore
import VersaillesPlatform

/// Default speaker output: plays streamed contract chunks through AVAudioEngine.
///
/// Each chunk is converted to the engine output format when needed and queued
/// on a player node. `stop()` stops the player and the engine immediately
/// (barge-in): queued buffers are dropped and the consuming `play` call
/// returns via cancellation.
public final class EngineAudioOutput: AudioOutput, @unchecked Sendable {
    private struct State {
        var engine: AVAudioEngine?
        var player: AVAudioPlayerNode?
        var playing = false
        var playbackTask: Task<Void, any Error>?
        var generation: UInt64 = 0
    }

    private let lock = NSLock()
    private var state = State()

    private func withState<T>(_ body: (inout State) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&state)
    }

    public init() {}

    /// Whether audio is currently playing.
    public var isPlaying: Bool {
        get async {
            withState { $0.playing }
        }
    }

    /// Plays a stream of audio chunks until it finishes or is stopped.
    public func play(_ chunks: AsyncThrowingStream<AudioChunk, Error>) async throws {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.outputNode, format: player.outputFormat(forBus: 0))

        let generation = withState { state in
            state.engine = engine
            state.player = player
            state.playing = true
            state.generation += 1
            return state.generation
        }

        defer {
            let isCurrent = withState { state in
                let current = state.generation == generation
                if current {
                    state.playing = false
                    state.playbackTask = nil
                    state.engine = nil
                    state.player = nil
                }
                return current
            }
            _ = isCurrent
            player.stop()
            engine.stop()
            engine.disconnectNodeOutput(player)
            engine.detach(player)
        }

        let playbackTask = Task { [weak self] () throws -> Void in
            guard let self else { throw VersaillesError.cancelled }
            do {
                try engine.start()
            } catch {
                throw VersaillesError.providerUnavailable("Audio engine failed to start: \(error.localizedDescription)")
            }
            player.play()

            for try await chunk in chunks {
                if Task.isCancelled { throw VersaillesError.cancelled }
                let stillCurrent = self.withState { $0.generation == generation }
                guard stillCurrent else { throw VersaillesError.cancelled }

                guard let buffer = Self.buffer(from: chunk, playerFormat: player.outputFormat(forBus: 0)) else {
                    continue
                }
                Self.schedule(buffer, on: player)
            }
            if Task.isCancelled { throw VersaillesError.cancelled }

            // Schedule a short silence tail and wait asynchronously for its
            // completion callback, so `play` does not return while audio is
            // still queued. `stop()` cancels this wait immediately.
            if let tail = Self.silenceTail(playerFormat: player.outputFormat(forBus: 0)) {
                let (tailStream, tailContinuation) = AsyncStream<Void>.makeStream()
                Self.schedule(tail, on: player) {
                    tailContinuation.yield(())
                    tailContinuation.finish()
                }
                for await _ in tailStream {
                    if Task.isCancelled { throw VersaillesError.cancelled }
                }
                if Task.isCancelled { throw VersaillesError.cancelled }
            }
        }

        withState { $0.playbackTask = playbackTask }

        do {
            try await withTaskCancellationHandler {
                try await playbackTask.value
            } onCancel: {
                playbackTask.cancel()
            }
        } catch {
            if Task.isCancelled { throw VersaillesError.cancelled }
            throw error
        }
    }

    /// Stops playback immediately, dropping every queued buffer (barge-in).
    public func stop() async {
        let snapshot: (player: AVAudioPlayerNode?, engine: AVAudioEngine?, task: Task<Void, any Error>?) = withState { state in
            state.generation += 1
            state.playing = false
            let snapshot = (player: state.player, engine: state.engine, task: state.playbackTask)
            state.playbackTask = nil
            return snapshot
        }

        snapshot.player?.stop()
        snapshot.engine?.stop()
        snapshot.task?.cancel()
    }

    /// Schedules a buffer on the player, using the macOS 27 signature when
    /// available and the legacy one otherwise (deployment target is macOS 14).
    static func schedule(_ buffer: AVAudioPCMBuffer, on player: AVAudioPlayerNode, completion: (@Sendable () -> Void)? = nil) {
        if #available(macOS 27, *) {
            player.scheduleBuffer(buffer, completionCallbackType: .dataConsumed, completionHandler: completion)
        } else {
            player.scheduleBuffer(buffer, completionHandler: completion)
        }
    }

    /// A short silent buffer used to detect when the queue has drained.
    static func silenceTail(playerFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = max(1, AVAudioFrameCount(playerFormat.sampleRate * 0.05))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: playerFormat, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        if let channelData = buffer.floatChannelData {
            for ch in 0..<Int(playerFormat.channelCount) {
                for i in 0..<Int(frames) { channelData[ch][i] = 0 }
            }
        } else if let channelData = buffer.int16ChannelData {
            for ch in 0..<Int(playerFormat.channelCount) {
                for i in 0..<Int(frames) { channelData[ch][i] = 0 }
            }
        }
        return buffer
    }

    /// Decodes one contract chunk into a player-ready buffer.
    static func buffer(from chunk: AudioChunk, playerFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let sourceFormat = PCMDataEncoder.avFormat(for: chunk.format),
              let decoded = Self.decode(data: chunk.data, format: chunk.format, sourceFormat: sourceFormat) else {
            return nil
        }
        if decoded.format == playerFormat {
            return decoded
        }
        guard let converter = AVAudioConverter(from: decoded.format, to: playerFormat) else { return nil }
        let ratio = playerFormat.sampleRate / decoded.format.sampleRate
        let capacity = max(1, AVAudioFrameCount(Double(decoded.frameLength) * ratio) + 64)
        guard let converted = AVAudioPCMBuffer(pcmFormat: playerFormat, frameCapacity: capacity) else { return nil }
        var conversionError: NSError?
        // ConverterInputBox: see PCMBufferAccess.swift. The input block
        // must capture a Sendable box, not the non-Sendable buffer or a
        // captured var flag (SDK 26 @Sendable rule).
        let inputBox = ConverterInputBox(decoded)
        converter.convert(to: converted, error: &conversionError) { _, outStatus in
            if let input = inputBox.take() {
                outStatus.pointee = .haveData
                return input
            }
            outStatus.pointee = .endOfStream
            return nil
        }
        return converted.frameLength > 0 ? converted : nil
    }

    /// Decodes contract PCM bytes into a buffer in `sourceFormat`.
    static func decode(data: Data, format: AudioFormat, sourceFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        let bytesPerSample = format.encoding == .pcmInt16 ? 2 : 4
        let frameCount = data.count / max(1, bytesPerSample * format.channelCount)
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: AVAudioFrameCount(frameCount))
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(frameCount)
        let bytes = [UInt8](data)

        switch format.encoding {
        case .pcmInt16:
            guard let channelData = buffer.int16ChannelData else { return nil }
            let interleaved = buffer.format.isInterleaved
            let channels = max(1, format.channelCount)
            for i in 0..<frameCount {
                for ch in 0..<channels {
                    let offset = (i * channels + ch) * 2
                    guard offset + 1 < bytes.count else { break }
                    let bits = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
                    PCMBufferAccess.setInt16(Int16(bitPattern: bits), channelData: channelData, interleaved: interleaved, frame: i, channel: ch, channelCount: channels)
                }
            }
        case .pcmFloat32:
            guard let channelData = buffer.floatChannelData else { return nil }
            let interleaved = buffer.format.isInterleaved
            let channels = max(1, format.channelCount)
            for i in 0..<frameCount {
                for ch in 0..<channels {
                    let offset = (i * channels + ch) * 4
                    guard offset + 3 < bytes.count else { break }
                    let bits = UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8) |
                        (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 3]) << 24)
                    PCMBufferAccess.setFloat(Float(bitPattern: bits), channelData: channelData, interleaved: interleaved, frame: i, channel: ch, channelCount: channels)
                }
            }
        }
        return buffer
    }
}
