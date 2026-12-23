import Foundation
import VersaillesCore
import VersaillesPlatform

/// Time as the recorded microphone sees it; injected so tests can drive it.
public protocol AgentTestAudioClock: Sendable {
    var now: Duration { get }
    func sleep(until deadline: Duration) async throws
}

public struct SystemAgentTestAudioClock: AgentTestAudioClock {
    private let origin = ContinuousClock.now
    public init() {}
    public var now: Duration { origin.duration(to: .now) }
    public func sleep(until deadline: Duration) async throws {
        try await Task.sleep(until: origin.advanced(by: deadline), clock: .continuous)
    }
}

/// A recording in the microphone's place: same port (`AudioInput`), same format and block size as
/// `EngineAudioInput`, at real time. No device is opened and no permission is read.
///
/// The recording (``AgentTestRoom``) starts with the first opening and keeps running from then on: what "plays" while the
/// microphone is closed is lost, like the words of a person who goes on talking. After the last sample the
/// microphone keeps delivering silence, as a real one does.
public final class AgentTestAudioInput: AudioInput, @unchecked Sendable {
    public static let blockFrames = AgentTestRoom.blockFrames
    public static let format = AgentTestRoom.format

    /// What it hears. Another microphone in the same room hears the same instants.
    public let room: AgentTestRoom
    private let lock = NSLock()
    private var generation = 0
    private var continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    private var leave: (@Sendable () -> Void)?
    private var levels: [UUID: AsyncStream<Float>.Continuation] = [:]
    private var openings: [AgentTestSpeechSpan] = []

    public init(room: AgentTestRoom) {
        self.room = room
    }

    public convenience init(recording: AgentTestWAV, clock: any AgentTestAudioClock = SystemAgentTestAudioClock()) {
        self.init(room: AgentTestRoom(recording: recording, clock: clock))
    }

    public var recording: AgentTestWAV { room.recording }

    /// Whether the recording started, which is when a microphone first opened.
    public var hasStarted: Bool { room.hasStarted }

    /// Where the recording is now; zero before the first opening.
    public var position: Duration { room.position }
    public var positionMs: Int { room.positionMs }

    static func milliseconds(_ duration: Duration) -> Int { AgentTestRoom.milliseconds(duration) }

    /// When the microphone was open, in the recording's time. An opening still going ends now.
    public var openedSpans: [AgentTestSpeechSpan] {
        let now = positionMs
        return lock.withLock { openings.map { $0.endMs < 0 ? .init(startMs: $0.startMs, endMs: now) : $0 } }
    }

    public var level: AsyncStream<Float> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
            lock.withLock { levels[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                lock.withLock { _ = levels.removeValue(forKey: id) }
            }
        }
    }

    public func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        guard (config.format ?? Self.format) == Self.format else {
            throw VersaillesError.invalidInput("the recorded microphone only delivers 16 kHz mono PCM16")
        }
        let (stream, continuation) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        let claimed: Int? = lock.withLock {
            guard self.continuation == nil else { return nil }
            self.continuation = continuation
            generation += 1
            openings.append(.init(startMs: room.positionMs, endMs: -1))
            return generation
        }
        guard let claimed else { throw VersaillesError.invalidInput("the microphone is already started") }
        let leave = room.listen { [weak self] chunk in self?.deliver(chunk, generation: claimed) == true }
        lock.withLock { self.leave = leave }
        continuation.onTermination = { [weak self] _ in self?.close(generation: claimed) }
        return stream
    }

    public func stop() async {
        close(generation: lock.withLock { generation })
    }

    private func close(generation claimed: Int) {
        let closed: (AsyncThrowingStream<AudioChunk, Error>.Continuation, (@Sendable () -> Void)?)? = lock.withLock {
            guard generation == claimed, let continuation else { return nil }
            self.continuation = nil
            defer { leave = nil }
            openings[openings.count - 1].endMs = room.positionMs
            return (continuation, leave)
        }
        guard let closed else { return }
        closed.1?()
        closed.0.finish()
    }

    private func deliver(_ chunk: AudioChunk, generation claimed: Int) -> Bool {
        let targets: (AsyncThrowingStream<AudioChunk, Error>.Continuation, [AsyncStream<Float>.Continuation])? =
            lock.withLock {
                guard generation == claimed, let continuation else { return nil }
                return (continuation, Array(levels.values))
            }
        guard let targets else { return false }
        let level = ChunkRMSLevel.level(of: chunk)
        for observer in targets.1 { observer.yield(level) }
        targets.0.yield(chunk)
        return true
    }
}
