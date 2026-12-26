import Foundation
import VersaillesCore
import VersaillesRuntime

/// Speech over music, with and without the filter: what a PC with sound can also hear, and what this machine can already
/// count. Nothing is played.
public enum WindowsFilterProof {
    public struct Report: Equatable, Sendable {
        public var without: Float
        public var with: Float
        public var videoTookNothing: Bool
    }

    public static func run() async -> Report {
        let music = noise(seconds: 4, seed: 7)
        let voice = tone(seconds: 4, hertz: 140, level: 0.08, from: 2.2, to: 3.4)
        var microphone = music
        for i in microphone.indices { microphone[i] += voice[i] }
        let without = rms(Array(microphone.suffix(16_000)))
        let cleaned = cancel(microphone: microphone, played: music)
        let with = rms(Array(cleaned.suffix(min(16_000, cleaned.count))))
        // A video that talks: the same words in the room and in what played. The measure must not take them for the person.
        let video = await videoDoesNotCount()
        return Report(without: without, with: with, videoTookNothing: video)
    }

    public static func line(_ report: Report) -> String {
        let a = String(format: "%.3f", report.without)
        let b = String(format: "%.3f", report.with)
        let video = report.videoTookNothing ? "o vídeo não mandou nada" : "o vídeo ainda mandou"
        return "sem o filtro o volume é \(a); com o filtro, \(b); \(video)"
    }

    /// The canceller itself, block by block: the same music in the microphone and in what played.
    private static func cancel(microphone: [Float], played: [Float]) -> [Float] {
        let canceller = EchoCanceller(), block = EchoCanceller.blockSize
        var output = [Float](repeating: 0, count: microphone.count / block * block)
        for index in 0..<(output.count / block) {
            let range = index * block..<(index + 1) * block
            var piece = [Float](repeating: 0, count: block)
            _ = canceller.process(microphone: Array(microphone[range]), left: Array(played[range]),
                                  right: Array(played[range]), output: &piece)
            output.replaceSubrange(range, with: piece)
        }
        return output
    }

    private static func videoDoesNotCount() async -> Bool {
        let mac = ProofMac(played: tone(seconds: 8, hertz: 180, level: 0.2))
        let filter = MusicFilter(environment: mac.environment())
        let lane = filter.lane(for: .request, emit: { _, _ in })
        lane.take(chunk(mac.slice(from: mac.time, frames: 320).map { $0 * 0.5 }, at: mac.time), level: 0.07, at: mac.time)
        await mac.learn(filter)
        // The microphone hears half of what plays, chunk after chunk, until the canceller knows the room
        // (94 blocks of music) and the words are judged in a known room.
        var times: [UInt64] = []
        var steps = 0
        let wordsFrom = mac.time + 2.0
        for _ in 0..<40 {
            let begin = mac.time
            mac.play(from: begin, frames: 1_360, filter)
            let echo = mac.slice(from: begin, frames: 1_360).map { $0 * 0.5 }
            lane.take(chunk(echo, at: begin), level: 0.07, at: begin)
            if begin >= wordsFrom {
                steps += 1
                if steps % 4 == 1 { times.append(UInt64(begin * 1e9)) }
            }
            mac.advance(0.085, filter)
        }
        times.append(UInt64(mac.time * 1e9))
        let origin = filter.voiceOrigin(ofWordsAt: times, from: .request)
        lane.close()
        // Unknown would prove nothing: the room has to be known by then, and the words be the loudspeaker's.
        return origin == .loudspeaker
    }

    private static func noise(seconds: Double, seed: UInt64) -> [Float] {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        return (0..<Int(seconds * 16_000)).map { _ in
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return (Float(state >> 40) / Float(1 << 23) - 1) * 0.2
        }
    }

    private static func tone(seconds: Double, hertz: Double, level: Float, from: Double = 0, to: Double = 100) -> [Float] {
        (0..<Int(seconds * 16_000)).map { i in
            let t = Double(i) / 16_000
            guard t >= from, t < to else { return 0 }
            return level * Float(sin(2 * Double.pi * hertz * t))
        }
    }

    private static func chunk(_ samples: [Float], at time: Double) -> AudioChunk {
        let words = samples.map { PCMBufferAccess.pcm16(fromFloat: $0) }
        return AudioChunk(format: MicrophoneLane.format, data: words.withUnsafeBytes { Data($0) },
                          hostTimeNanos: UInt64((time + Double(samples.count) / 16_000) * 1e9))
    }

    private static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        return (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
    }

    /// A computer that plays what the proof says, with a clock that moves only when told.
    private final class ProofMac: @unchecked Sendable {
        let played: [Float]
        var time = 1_000.0
        private let onAudio = OSAllocatedUnfairLock<(@Sendable (PlayedAudio, Double) -> Void)?>(initialState: nil)
        private let timers = OSAllocatedUnfairLock<[(due: Double, queue: DispatchQueue, work: @Sendable () -> Void)]>(initialState: [])

        init(played: [Float]) { self.played = played }

        func environment() -> MusicFilter.Environment {
            .init(
                now: { self.time },
                soundPlaying: { true },
                output: { SystemOutput(device: 1, input: 2, isHeadphones: false, gain: 0.5) },
                watchOutput: { _, _ in {} },
                reference: .init(
                    mayCapture: { true }, prepare: {},
                    open: { onAudio, _ in
                        self.onAudio.withLock { $0 = onAudio }
                        return .init(close: { self.onAudio.withLock { $0 = nil } })
                    }),
                makeCanceller: { EchoCanceller() },
                after: { queue, seconds, work in
                    self.timers.withLock { $0.append((self.time + seconds, queue, work)) }
                },
                interval: nil, cleansAtRest: true,
                log: { _, _ in })
        }

        func learn(_ filter: MusicFilter) async {
            filter.look()
            filter.settle()
            for _ in 0..<50 where onAudio.withLock({ $0 == nil }) {
                try? await Task.sleep(for: .milliseconds(10))
                filter.settle()
            }
            play(from: time, frames: 320, filter)
        }

        func advance(_ seconds: Double, _ filter: MusicFilter) {
            time += seconds
            let due = timers.withLock { all -> [(due: Double, queue: DispatchQueue, work: @Sendable () -> Void)] in
                defer { all.removeAll { $0.due <= time + 1e-9 } }
                return all.filter { $0.due <= time + 1e-9 }
            }
            for timer in due { timer.queue.async(execute: timer.work) }
            filter.settle()
        }

        func slice(from start: Double, frames: Int) -> [Float] {
            let first = Int(((start - 1_000) * 16_000).rounded())
            return (0..<frames).map { i -> Float in
                let index = first + i
                return played.indices.contains(index) ? played[index] : 0
            }
        }

        func play(from start: Double, frames: Int, _ filter: MusicFilter) {
            onAudio.withLock { $0 }?(PlayedAudio(left: slice(from: start, frames: frames),
                                                  right: slice(from: start, frames: frames)), start)
            filter.settle()
        }
    }
}
