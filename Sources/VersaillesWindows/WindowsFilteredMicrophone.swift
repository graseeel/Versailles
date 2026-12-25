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
    private var pump: Task<Void, Never>?
    private var levels: [UUID: AsyncStream<Float>.Continuation] = [:]
    private let readsAReply: @Sendable () -> Bool
    /// What waits to be a whole piece, while a reply is read.
    private var waiting: AudioChunk?

    /// `readsAReply`: the assistant speaks, and this microphone hears it. The person is told from it by how loud each piece is, measured over
    /// the 85 ms that the Mac's microphone brings at a time. Windows brings 10 ms: less than a syllable takes to get loud, so the start of
    /// what the person said counted as more of the reply, and nobody could speak over it. A request goes on as it came, at once.
    init(_ base: any AudioInput, filter: MusicFilter = .shared, readsAReply: @escaping @Sendable () -> Bool = { false }) {
        self.base = base
        self.filter = filter
        self.readsAReply = readsAReply
    }

    /// Of what goes on, as on the Mac: by it a voice is told from the reply it speaks over, and the music is no voice.
    var level: AsyncStream<Float> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(16)) { listener in
            lock.withLock { levels[id] = listener }
            listener.onTermination = { [weak self] _ in
                guard let self else { return }
                lock.withLock { _ = levels.removeValue(forKey: id) }
            }
        }
    }
    var latency: Duration { base.latency }

    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        await stop()
        let incoming = try await base.start(config)
        let (stream, continuation) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        let lane = filter.lane(for: .request, voiceProcessing: config.voiceProcessing) { [weak self] chunk, level in
            guard let self else { return }
            pass(gathered(chunk, level), to: continuation)
        }
        let pump = Task {
            var failure: (any Error)?
            do {
                for try await chunk in incoming {
                    let frames = chunk.data.count / MemoryLayout<Int16>.size
                    let rate = max(chunk.format.sampleRate, 1)
                    let first = Double(chunk.hostTimeNanos) / 1e9 - Double(frames) / rate
                    lane.take(chunk, level: ChunkRMSLevel.level(of: chunk), at: first)
                }
            } catch {
                failure = error
            }
            lane.close()
            pass(lock.withLock { takeWaiting() }, to: continuation)
            continuation.finish(throwing: failure)
        }
        lock.withLock { self.pump = pump }
        continuation.onTermination = { [weak self] end in
            // One that finished is closed already, and by the time this is told another may be open.
            guard case .cancelled = end else { return }
            Task { await self?.stop(only: pump) }
        }
        return stream
    }

    /// Nil: it waits for the rest of its piece.
    private func gathered(_ chunk: AudioChunk, _ level: Float) -> (AudioChunk, Float)? {
        let isReading = readsAReply()
        return lock.withLock {
            guard isReading || waiting != nil else { return (chunk, level) }
            var piece = waiting ?? AudioChunk(format: chunk.format, data: Data(), hostTimeNanos: 0)
            piece.data += chunk.data
            piece.hostTimeNanos = chunk.hostTimeNanos
            waiting = piece
            let isWhole = Double(piece.data.count / MemoryLayout<Int16>.size) >= piece.format.sampleRate * 0.085
            return isReading && !isWhole ? nil : takeWaiting()
        }
    }

    /// With the lock held.
    private func takeWaiting() -> (AudioChunk, Float)? {
        defer { waiting = nil }
        return waiting.map { ($0, ChunkRMSLevel.level(of: $0)) }
    }

    private func pass(_ piece: (chunk: AudioChunk, level: Float)?, to microphone: AsyncThrowingStream<AudioChunk, Error>.Continuation) {
        guard let piece else { return }
        for listener in lock.withLock({ Array(levels.values) }) { listener.yield(piece.level) }
        microphone.yield(piece.chunk)
    }

    func stop() async { await stop(only: nil) }

    /// The microphone gives what it still had as it closes. That goes out too: it may be the end of what the person said.
    /// `only`: nothing when another listening has taken its place.
    private func stop(only: Task<Void, Never>?) async {
        let (isOver, pump) = lock.withLock { () -> (Bool, Task<Void, Never>?) in
            guard only == nil || only == self.pump else { return (true, nil) }
            defer { self.pump = nil }
            return (false, self.pump)
        }
        guard !isOver else { return }
        await base.stop()
        await pump?.value
    }
}
