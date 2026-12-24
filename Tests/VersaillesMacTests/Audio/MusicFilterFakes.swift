import AVFoundation
import Foundation
import VersaillesCore
@testable import VersaillesMac

/// A Mac that plays what the test says, with a clock that moves only when told. No sound is captured or made.
final class FakeMusicMac: @unchecked Sendable {
    static let loudspeaker = SystemOutput(device: 1, input: 9, isHeadphones: false, gain: 0.5)
    private typealias OnAudio = @Sendable (AVAudioPCMBuffer, Double) -> Void

    let time = Locked(1_000.0)
    let playing = Locked<Bool?>(true)
    let output = Locked<SystemOutput?>(FakeMusicMac.loudspeaker)
    let allowed = Locked(true)
    let opensFail = Locked(false)
    /// Holds the capture's opening until it is false.
    let opensSlowly = Locked(false)
    /// The capture is a tap nobody allowed: it opens and gives only zeros.
    let givesZeros = Locked(false)
    /// A capture allowed to hear, whose zeros are silence.
    let saysWhenRefused = Locked(false)
    /// What the Mac plays in place of the music, by the sample: left and right.
    let signal = Locked<(@Sendable (Int) -> (Float, Float))?>(nil)
    /// Something plays that the capture may not hear.
    let unheard = Locked<String?>(nil)
    let log = Locked<[String]>([])
    let soundReadings = Locked(0)
    let opened = Locked(0)
    let closed = Locked(0)
    let prepared = Locked(0)
    let canceller = PerfectCanceller()
    let cancellersMade = Locked(0)
    private let watching = Locked<(@Sendable () -> Void)?>(nil)
    private let onAudio = Locked<OnAudio?>(nil)
    private let onStop = Locked<(@Sendable (String) -> Void)?>(nil)
    private let timers = Locked<[(due: Double, queue: DispatchQueue, work: @Sendable () -> Void)]>([])

    var isWatched: Bool { watching.value != nil }

    func environment(cleansAtRest: Bool = false, makeCanceller: (@Sendable () -> any EchoCancelling)? = nil)
        -> MusicFilter.Environment {
        .init(
            now: { self.time.value },
            soundPlaying: { self.soundReadings.update { $0 += 1 }; return self.playing.value },
            output: { self.output.value },
            watchOutput: { queue, changed in
                self.watching.value = { queue.async(execute: changed) }
                return { self.watching.value = nil }
            },
            reference: .init(
                mayCapture: { self.allowed.value },
                prepare: { self.prepared.update { $0 += 1 } },
                open: { onAudio, onStop in
                    self.opened.update { $0 += 1 }
                    while self.opensSlowly.value { try? await Task.sleep(for: .milliseconds(1)) }
                    if self.opensFail.value { throw VersaillesError.providerUnavailable("no capture") }
                    self.onAudio.value = onAudio
                    self.onStop.value = onStop
                    return .init(givesZerosWhenRefused: !self.saysWhenRefused.value, close: {
                        self.onAudio.value = nil
                        self.closed.update { $0 += 1 }
                    })
                }),
            makeCanceller: makeCanceller ?? {
                self.cancellersMade.update { $0 += 1 }
                return self.canceller
            },
            after: { queue, seconds, work in
                self.timers.update { $0.append((self.time.value + seconds, queue, work)) }
            },
            interval: nil, cleansAtRest: cleansAtRest, unheard: { _ in self.unheard.value },
            log: { line, _ in self.log.update { $0.append(line) } })
    }

    /// The canceller already heard music here.
    static func learnTheRoom(_ room: EchoRoom) {
        let speech = CleanSpeech(room: room, rehearses: false)
        let sound = (0..<EchoCanceller.blockSize).map { music($0) }
        for _ in 0..<EchoRoom.knownAfter { _ = speech.take(.init(microphone: sound, reference: (sound, sound), volume: nil)) }
    }

    /// The clock goes on, and what was due runs.
    func advance(_ seconds: Double, _ filter: MusicFilter) {
        let now = time.update { $0 += seconds; return $0 }
        let due = timers.update { all in
            defer { all.removeAll { $0.due <= now + 1e-9 } }
            return all.filter { $0.due <= now + 1e-9 }
        }
        for timer in due { timer.queue.async(execute: timer.work) }
        filter.settle()
    }

    func change(_ output: SystemOutput, _ filter: MusicFilter) {
        self.output.value = output
        watching.value?()
        filter.settle()
    }

    /// Turns the filter on: looks if nothing did, waits for the capture to open and gives it its first audio.
    func startCapture(_ filter: MusicFilter, at start: Double) async {
        filter.look()
        filter.settle()
        await waitWhile { onAudio.value == nil }
        play(from: start, seconds: 0.02, filter)
    }

    /// The Mac plays `music` for these moments, in the 20 ms pieces ScreenCaptureKit gives.
    func play(from start: Double, seconds: Double, _ filter: MusicFilter) {
        var first = Int((start * 16_000).rounded())
        let end = first + Int((seconds * 16_000).rounded())
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 2)!
        while first < end {
            let frames = min(320, end - first)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
            buffer.frameLength = AVAudioFrameCount(frames)
            let signal = signal.value
            for index in 0..<frames {
                let sample = givesZeros.value ? 0 : Self.music(first + index), both = signal?(first + index) ?? (sample, sample)
                buffer.floatChannelData![0][index] = both.0
                buffer.floatChannelData![1][index] = both.1
            }
            onAudio.value?(buffer, Double(first) / 16_000)
            first += frames
        }
        filter.settle()
    }

    func captureStops(_ filter: MusicFilter) {
        onStop.value?("stopped by the system -3805")
        filter.settle()
    }

    /// Noise that is the same at the same moment, so that one sample off is another sound.
    static func music(_ sample: Int) -> Float {
        var value = UInt64(bitPattern: Int64(sample)) &* 0x9E37_79B9_7F4A_7C15
        value ^= value >> 29
        value = value &* 0xBF58_476D_1CE4_E5B9
        value ^= value >> 32
        return Float(value & 0xFFFF) / 65_535 * 0.6 - 0.3
    }

    /// What the microphone hears of the music: half of it.
    static func heard(from start: Double, frames: Int, gain: Float = 0.5) -> AudioChunk {
        let first = Int((start * 16_000).rounded())
        let words = (0..<frames).map { PCMBufferAccess.pcm16(fromFloat: music(first + $0) * gain) }
        return AudioChunk(format: WakeEngineAudioSource.format, data: words.withUnsafeBytes { Data($0) },
                          hostTimeNanos: UInt64(start * 1e9))
    }
}

/// Knows the room (half of the music, no delay): what it leaves is zero only when the reference is aligned to the sample.
final class PerfectCanceller: EchoCancelling, @unchecked Sendable {
    let gain = Locked<Float>(0.5)
    let factors = Locked<[Float]>([])
    let resets = Locked(0)
    /// What was played while the microphone was not heard.
    let unheard = Locked<[[Float]]>([])
    let blocks = Locked(0)
    let personSpeaking = Locked(true)
    let voice = Locked(EchoCanceller.VoiceTrace())
    /// Leaves everything, to see what the filter does with a report of nobody speaking.
    let leavesTheMusic = Locked(false)

    func process(microphone: UnsafePointer<Float>, left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                 output: UnsafeMutablePointer<Float>) -> EchoCanceller.Report {
        blocks.update { $0 += 1 }
        let gain = leavesTheMusic.value ? 0 : gain.value
        for index in 0..<EchoCanceller.blockSize { output[index] = microphone[index] - gain * left[index] }
        return .init(remaining: 0, echo: 0.1, personSpeaking: personSpeaking.value, voice: voice.value)
    }
    func playedUnheard(left: UnsafePointer<Float>, right: UnsafePointer<Float>) {
        let block = Array(UnsafeBufferPointer(start: left, count: EchoCanceller.blockSize))
        unheard.update { $0.append(block) }
    }
    func outputGainChanged(by factor: Float) {
        factors.update { $0.append(factor) }
        gain.update { $0 *= factor }
    }
    func reset() { resets.update { $0 += 1 } }
}

/// What came out of a microphone.
final class HeardAudio: Sendable {
    let chunks = Locked<[(chunk: AudioChunk, level: Float)]>([])
    var emit: @Sendable (AudioChunk, Float) -> Void { { chunk, level in self.chunks.update { $0.append((chunk, level)) } } }
    var samples: Int { chunks.value.reduce(0) { $0 + $1.chunk.data.count / 2 } }
    var loudest: Float { chunks.value.map { RMSLevel.level(of: $0.chunk) }.max() ?? 0 }
}
