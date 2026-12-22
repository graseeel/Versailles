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
/// The recording starts with the first opening and keeps running from then on: what "plays" while the
/// microphone is closed is lost, like the words of a person who goes on talking. After the last sample the
/// microphone keeps delivering silence, as a real one does.
public final class AgentTestAudioInput: AudioInput, @unchecked Sendable {
    /// 85 ms at 16 kHz: the block `EngineAudioInput` most often logged on the owner's machines.
    public static let blockFrames = 1360
    public static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
    static let blockMicroseconds = blockFrames * 1_000_000 / AgentTestWAV.sampleRate

    public let recording: AgentTestWAV
    private let clock: any AgentTestAudioClock
    private let lock = NSLock()
    private var anchor: Duration?
    private var generation = 0
    private var continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    private var feed: Task<Void, Never>?
    private var levels: [UUID: AsyncStream<Float>.Continuation] = [:]
    private var openings: [AgentTestSpeechSpan] = []

    public init(recording: AgentTestWAV, clock: any AgentTestAudioClock = SystemAgentTestAudioClock()) {
        self.recording = recording
        self.clock = clock
    }

    /// Whether the microphone was ever opened, which is when the recording starts.
    public var hasStarted: Bool { lock.withLock { anchor != nil } }

    /// Where the recording is now; zero before the first opening.
    public var position: Duration { lock.withLock { anchor.map { clock.now - $0 } ?? .zero } }

    public var positionMs: Int { Self.milliseconds(position) }

    static func milliseconds(_ duration: Duration) -> Int {
        let parts = duration.components
        return Int(parts.seconds) * 1000 + Int(parts.attoseconds / 1_000_000_000_000_000)
    }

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
        let now = clock.now
        let claimed: (generation: Int, anchor: Duration)? = lock.withLock {
            guard self.continuation == nil else { return nil }
            let anchor = self.anchor ?? now
            self.anchor = anchor
            self.continuation = continuation
            generation += 1
            openings.append(.init(startMs: Self.milliseconds(now - anchor), endMs: -1))
            return (generation, anchor)
        }
        guard let claimed else { throw VersaillesError.invalidInput("the microphone is already started") }
        let block = Duration.microseconds(Self.blockMicroseconds)
        let first = Self.milliseconds(now - claimed.anchor) * 1000 / Self.blockMicroseconds
        let task = Task { [weak self, clock] in
            var index = first
            while !Task.isCancelled {
                // A block is delivered once it has been "said".
                do { try await clock.sleep(until: claimed.anchor + block * (index + 1)) } catch { return }
                guard let self, deliver(block: index, generation: claimed.generation) else { return }
                index += 1
            }
        }
        lock.withLock { feed = task }
        continuation.onTermination = { [weak self] _ in self?.close(generation: claimed.generation) }
        return stream
    }

    public func stop() async {
        close(generation: lock.withLock { generation })
    }

    private func close(generation claimed: Int) {
        let now = clock.now
        let closed: (AsyncThrowingStream<AudioChunk, Error>.Continuation, Task<Void, Never>?)? = lock.withLock {
            guard generation == claimed, let continuation, let anchor else { return nil }
            self.continuation = nil
            let task = feed
            feed = nil
            openings[openings.count - 1].endMs = Self.milliseconds(now - anchor)
            return (continuation, task)
        }
        guard let closed else { return }
        closed.1?.cancel()
        closed.0.finish()
    }

    private func deliver(block index: Int, generation claimed: Int) -> Bool {
        let start = index * Self.blockFrames
        var data = Data(capacity: Self.blockFrames * 2)
        var sum = 0.0
        for offset in start..<start + Self.blockFrames {
            let sample = offset < recording.samples.count ? recording.samples[offset] : 0
            let bits = UInt16(bitPattern: sample)
            data.append(UInt8(bits & 0xFF))
            data.append(UInt8(bits >> 8))
            sum += pow(Double(sample) / 32768, 2)
        }
        let level = Float((sum / Double(Self.blockFrames)).squareRoot())
        let targets: (AsyncThrowingStream<AudioChunk, Error>.Continuation, [AsyncStream<Float>.Continuation])? =
            lock.withLock {
                guard generation == claimed, let continuation else { return nil }
                return (continuation, Array(levels.values))
            }
        guard let targets else { return false }
        for observer in targets.1 { observer.yield(level) }
        targets.0.yield(AudioChunk(format: Self.format, data: data,
                                   hostTimeNanos: UInt64(ProcessInfo.processInfo.systemUptime * 1e9)))
        return true
    }
}
