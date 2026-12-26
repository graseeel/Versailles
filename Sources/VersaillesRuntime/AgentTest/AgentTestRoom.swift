import Foundation
import VersaillesCore

/// The recording as the sound of a room: it plays once, at real time, and every microphone open at a moment hears that
/// same moment of it.
///
/// It starts with the first microphone that opens and never starts again. A block is the same for whoever listens, its
/// moment (`AudioChunk.hostTimeNanos`) included, so what joins two microphones (``MicrophoneTail``) finds in it what it
/// finds in the devices: the same instants, heard twice and kept once. After the last sample the room is silent.
public final class AgentTestRoom: @unchecked Sendable {
    /// 85 ms at 16 kHz: the block `EngineAudioInput` most often logged on real Macs.
    public static let blockFrames = 1360
    public static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
    static let block = Duration.microseconds(blockFrames * 1_000_000 / AgentTestWAV.sampleRate)

    public let recording: AgentTestWAV
    private let clock: any AgentTestAudioClock
    private let hostTime: @Sendable () -> UInt64
    private let lock = NSLock()
    private var start: (time: Duration, host: UInt64)?
    /// The open microphones, in the order they opened, each from the block being played then.
    private var listeners: [(id: Int, from: Int, heard: @Sendable (AudioChunk) -> Bool)] = []
    private var opened = 0
    private var isPlaying = false
    private var next = 0

    /// `hostTime`: the clock of `AudioChunk.hostTimeNanos`, read once, when the recording starts.
    public init(recording: AgentTestWAV, clock: any AgentTestAudioClock = SystemAgentTestAudioClock(),
                hostTime: @escaping @Sendable () -> UInt64 = AgentTestRoom.monotonicNanos) {
        self.recording = recording
        self.clock = clock
        self.hostTime = hostTime
    }

    /// The same clock as the device's audio. Not the uptime, which stops while the Mac sleeps.
    public static let monotonicNanos: @Sendable () -> UInt64 = {
        #if os(Windows)
        return DispatchTime.now().uptimeNanoseconds
        #else
        var time = timespec()
        clock_gettime(CLOCK_MONOTONIC, &time)
        return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
        #endif
    }

    public var hasStarted: Bool { lock.withLock { start != nil } }

    /// Where the recording is now; zero before the first microphone opens.
    public var position: Duration { lock.withLock { start.map { clock.now - $0.time } ?? .zero } }
    public var positionMs: Int { Self.milliseconds(position) }

    /// Where in the recording something heard at `moment` was said; nil before it starts.
    public func positionMs(ofHostTime moment: UInt64) -> Int? {
        lock.withLock { start }.map { Int((Int64(clamping: moment) - Int64(clamping: $0.host)) / 1_000_000) }
    }

    static func milliseconds(_ duration: Duration) -> Int {
        let parts = duration.components
        return Int(parts.seconds) * 1000 + Int(parts.attoseconds / 1_000_000_000_000_000)
    }

    /// One microphone, open until the returned closure is called or `heard` returns false. It hears from the block being
    /// played now, each one once it has been "said". All of them get a block in the same step: a busy Mac may delay the
    /// room, and never one microphone behind another.
    public func listen(_ heard: @escaping @Sendable (AudioChunk) -> Bool) -> @Sendable () -> Void {
        let now = clock.now
        let (id, plays) = lock.withLock { () -> (Int, Bool) in
            let start = self.start ?? (now, hostTime())
            self.start = start
            let from = Int((now - start.time) / Self.block)
            opened += 1
            listeners.append((opened, from, heard))
            defer { isPlaying = true }
            if !isPlaying { next = from }
            return (opened, !isPlaying)
        }
        if plays { Task { [self] in await play() } }
        return { [weak self] in self?.close(id) }
    }

    private func close(_ id: Int) { lock.withLock { listeners.removeAll { $0.id == id } } }

    /// Runs while a microphone is open.
    private func play() async {
        while let (index, start) = lock.withLock({ () -> (Int, (time: Duration, host: UInt64))? in
            guard !listeners.isEmpty, let start else {
                isPlaying = false
                return nil
            }
            return (next, start)
        }) {
            try? await clock.sleep(until: start.time + Self.block * (index + 1))
            let listening = lock.withLock {
                next = index + 1
                return listeners.filter { $0.from <= index }
            }
            guard !listening.isEmpty else { continue }
            let chunk = chunk(index, startedAt: start.host)
            for listener in listening where !listener.heard(chunk) { close(listener.id) }
        }
    }

    private func chunk(_ index: Int, startedAt host: UInt64) -> AudioChunk {
        let first = index * Self.blockFrames
        var data = Data(capacity: Self.blockFrames * 2)
        for offset in first..<first + Self.blockFrames {
            let bits = UInt16(bitPattern: offset < recording.samples.count ? recording.samples[offset] : 0)
            data.append(UInt8(bits & 0xFF))
            data.append(UInt8(bits >> 8))
        }
        return AudioChunk(format: Self.format, data: data,
                          hostTimeNanos: host + UInt64(index + 1) * UInt64(Self.block / .nanoseconds(1)))
    }
}
