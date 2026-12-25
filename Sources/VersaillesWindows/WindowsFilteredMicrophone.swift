import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// The microphone, after the music of this computer has been taken out of it.
///
/// Same path as the Mac: every chunk goes through a ``MicrophoneLane`` of ``MusicFilter``. Off, the chunk goes on as it
/// came. The time given to the lane is of the first sample; `AudioChunk.hostTimeNanos` is of the last.
final class WindowsFilteredMicrophone: AudioInput, @unchecked Sendable {
    private let base: any AudioInput
    private let filter: MusicFilter
    private let lock = NSLock()
    private var lane: MicrophoneLane?
    private var pump: Task<Void, Never>?

    init(_ base: any AudioInput, filter: MusicFilter = .shared) {
        self.base = base
        self.filter = filter
    }

    var level: AsyncStream<Float> { base.level }
    var latency: Duration { base.latency }

    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        await stop()
        let incoming = try await base.start(config)
        let (stream, continuation) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        let lane = filter.lane(for: .request, voiceProcessing: config.voiceProcessing) { chunk, _ in
            continuation.yield(chunk)
        }
        lock.withLock { self.lane = lane }
        let pump = Task {
            do {
                for try await chunk in incoming {
                    let frames = chunk.data.count / MemoryLayout<Int16>.size
                    let rate = max(chunk.format.sampleRate, 1)
                    let first = Double(chunk.hostTimeNanos) / 1e9 - Double(frames) / rate
                    lane.take(chunk, level: ChunkRMSLevel.level(of: chunk), at: first)
                }
                lane.close()
                continuation.finish()
            } catch {
                lane.close()
                continuation.finish(throwing: error)
            }
        }
        lock.withLock { self.pump = pump }
        continuation.onTermination = { [weak self] _ in
            Task { await self?.stop() }
        }
        return stream
    }

    func stop() async {
        let (lane, pump) = lock.withLock { () -> (MicrophoneLane?, Task<Void, Never>?) in
            defer { self.lane = nil; self.pump = nil }
            return (self.lane, self.pump)
        }
        pump?.cancel()
        lane?.close()
        await base.stop()
    }
}
