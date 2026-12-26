import AVFoundation
import Foundation

/// The sounds of a room and of the Mac, made up, the same in every run. No microphone and no loudspeaker.
enum Sounds {
    static let rate = 48_000.0
    /// Goes round after this long; whole buffers of both sides fit in it.
    static let seconds = 1_024 * 20.0 / 1_000

    private struct Noise {
        var state: UInt64
        mutating func next() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(Int32(truncatingIfNeeded: state >> 32)) / Float(Int32.max)
        }
    }

    /// A quiet room: RMS 0.003.
    static func room() -> [Float] {
        var noise = Noise(state: 7)
        return (0..<Int(seconds * rate)).map { _ in noise.next() * 0.003 * 1.732 }
    }

    /// Chords, a beat and some air, in two channels that are not alike.
    static func music() -> (left: [Float], right: [Float]) {
        var noise = Noise(state: 11)
        let chords: [[Double]] = [[220, 277.2, 329.6], [196, 246.9, 293.7], [174.6, 220, 261.6], [164.8, 207.7, 246.9]]
        var left: [Float] = [], right: [Float] = []
        for index in 0..<Int(seconds * rate) {
            let time = Double(index) / rate, beat = time.truncatingRemainder(dividingBy: 0.5)
            let chord = chords[Int(time / 2) % chords.count]
            var sum = 0.0
            for (step, tone) in chord.enumerated() {
                for harmonic in 1...4 { sum += sin(2 * .pi * tone * Double(harmonic) * time + Double(step)) / Double(harmonic * harmonic) }
            }
            let drum = exp(-beat * 18) * Double(noise.next()), air = 0.05 * Double(noise.next())
            left.append(Float(0.08 * sum + 0.25 * drum + 0.02 * air))
            right.append(Float(0.08 * sum * cos(time) + 0.2 * drum - 0.02 * air))
        }
        return (left, right)
    }

    /// What a microphone near the loudspeaker hears of it: late, lower, and with a few reflections.
    static func echo(of music: (left: [Float], right: [Float]), over room: [Float]) -> [Float] {
        let paths: [(delay: Double, gain: Float)] = [(0.012, 0.3), (0.019, -0.12), (0.031, 0.08), (0.054, -0.05), (0.083, 0.03)]
        var heard = room
        let count = room.count
        for (delay, gain) in paths {
            let shift = Int(delay * rate)
            for index in 0..<count {
                let past = (index - shift + count) % count
                heard[index] += gain * 0.5 * (music.left[past] + music.right[past])
            }
        }
        return heard
    }

    /// Somebody talking without calling: bursts of a voice's harmonics, 1.6 s in every 4 s.
    static func talk(over room: [Float]) -> [Float] {
        var heard = room
        for index in heard.indices {
            let time = Double(index) / rate, phase = time.truncatingRemainder(dividingBy: 4)
            guard phase < 1.6 else { continue }
            let syllable = 0.5 + 0.5 * sin(2 * .pi * 4 * phase)
            var sum = 0.0
            for harmonic in 1...12 { sum += sin(2 * .pi * 130 * Double(harmonic) * time) / Double(harmonic) }
            heard[index] += Float(0.05 * syllable * sum)
        }
        return heard
    }
}

/// Hands over a loop of sound in pieces, each at its moment, from a thread of its own: one wake-up a piece, as the system does.
final class Player: @unchecked Sendable {
    static let lead = 8.0
    private let lock = NSLock()
    private var running = true

    /// `first`: what sounds before `channels`, in its place, for the first ``lead`` seconds.
    init(_ channels: [[Float]], after first: [[Float]]? = nil, frames: Int, named name: String, to take: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void) {
        let format = AVAudioFormat(standardFormatWithSampleRate: Sounds.rate, channels: AVAudioChannelCount(channels.count))!
        // Made before, so that only what is measured works later.
        func cut(_ channels: [[Float]]) -> [UncheckedBuffer] {
            (0..<channels[0].count / frames).map { piece in
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
                buffer.frameLength = AVAudioFrameCount(frames)
                for (index, channel) in channels.enumerated() {
                    channel.withUnsafeBufferPointer {
                        buffer.floatChannelData![index].update(from: $0.baseAddress! + piece * frames, count: frames)
                    }
                }
                return UncheckedBuffer(buffer)
            }
        }
        let pieces = cut(channels), before = first.map(cut)
        let changes = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: Self.lead)
        let step = AVAudioTime.hostTime(forSeconds: Double(frames) / Sounds.rate)
        let thread = Thread { [weak self] in
            // Both sides start on the same grid, so the echo keeps its delay.
            let grid = AVAudioTime.hostTime(forSeconds: Sounds.seconds)
            let loop = mach_absolute_time() / grid * grid
            var piece = Int((mach_absolute_time() - loop) / step) + 1
            while self?.isRunning == true {
                mach_wait_until(loop + UInt64(piece + 1) * step)
                let start = loop + UInt64(piece) * step, now = start < changes ? before ?? pieces : pieces
                autoreleasepool { take(now[piece % now.count].value, AVAudioTime(hostTime: start)) }
                piece += 1
            }
        }
        thread.name = name
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private var isRunning: Bool { lock.withLock { running } }
    func stop() { lock.withLock { running = false } }
}

struct UncheckedBuffer: @unchecked Sendable {
    let value: AVAudioPCMBuffer
    init(_ value: AVAudioPCMBuffer) { self.value = value }
}
