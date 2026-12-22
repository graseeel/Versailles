import Accelerate
import AVFoundation
import Foundation
import VersaillesCore
import VersaillesRuntime

/// The moment of a resampler's output. It holds back some samples of each buffer, and gives them at the start of the
/// next one: without this the first buffer of every listening would be out of line with the ones after it, and with
/// what the canceller learned in the listening before.
struct ResamplerClock {
    /// Seconds of audio that went in and did not come out yet.
    private var heldBack = 0.0

    /// The time of the first sample that came out of a buffer whose own first sample is of `time`.
    mutating func time(of input: AVAudioPCMBuffer, at time: Double?, output: AVAudioFrameCount, rate: Double) -> Double? {
        defer { heldBack += Double(input.frameLength) / input.format.sampleRate - Double(output) / rate }
        return time.map { $0 - heldBack }
    }
}

/// One open microphone on its way through the ``MusicFilter``: 16 kHz mono chunks in, the same audio out, in order,
/// without the music while the filter is on.
///
/// Off, a chunk goes out at once, on the thread it came in. On, it waits for what the Mac was playing at that same
/// moment, at most ``patience``, and goes on without it if it did not come. No audio is ever dropped.
final class MicrophoneLane: @unchecked Sendable {
    /// How long a chunk waits for the reference.
    static let patience = 0.12
    /// The level of a block without the person: below what the gate of the name and the end of a request take for
    /// silence (`WakeVoiceGateConfiguration`'s hold level, `VoiceEndpointingConfiguration`'s floor). Quieter, never
    /// mute: a syllable the canceller missed still reaches the recognizer.
    static let quietLevel: Float = 0.007
    /// Beyond this (10 ms, steadily) the two clocks drifted apart and the reading moves; below it moving would only
    /// make the canceller learn again.
    private static let driftLimit = 160.0
    /// Beyond this (40 ms, once) audio was lost.
    private static let jumpLimit = 640
    private static let block = EchoCanceller.blockSize

    private struct Held {
        var chunk: AudioChunk
        var samples: [Float]
        var level: Float
        /// Of its first sample, on the host clock.
        var time: Double?
        var arrived: Double
        /// Where its first block starts in the reference, once known.
        var position: ReferenceRing.Position?
        var isTimed = false
    }

    let microphone: MusicFilter.Microphone
    private let filter: MusicFilter
    private let voiceProcessing: Bool
    private let emit: @Sendable (AudioChunk, Float) -> Void

    // Between the audio thread and the queue.
    private let lock = NSLock()
    private var isOpen = false
    private var isClosed = false
    /// Chunks on the way through the queue: with none, and the filter off, the audio thread sends them out itself.
    private var onTheQueue = 0
    private var holdsAudio = false

    // On the filter's queue only.
    private var held: [Held] = []
    /// Less than a block, left from the chunk before.
    private var rest: [Float] = []
    /// The last chunk sent, whose format and time a rest left alone takes.
    private var last: Held?
    private var next: ReferenceRing.Position?
    private var drift = 0.0
    private var gain: Float = 1
    /// The reference had this many samples when it last came late: it is waited for again once it has more.
    private var lateAt: Int?
    private var left = [Float](repeating: 0, count: block)
    private var right = [Float](repeating: 0, count: block)

    init(filter: MusicFilter, microphone: MusicFilter.Microphone, voiceProcessing: Bool,
         emit: @escaping @Sendable (AudioChunk, Float) -> Void) {
        self.filter = filter
        self.microphone = microphone
        self.voiceProcessing = voiceProcessing
        self.emit = emit
    }

    /// The host time of a tap's first sample, in seconds. Not the time the chunk was made: that comes a whole buffer
    /// later, shakes with the load, and is on a clock that goes on while the Mac sleeps.
    static func seconds(of time: AVAudioTime?) -> Double? {
        guard let time, time.isHostTimeValid else { return nil }
        return AVAudioTime.seconds(forHostTime: time.hostTime)
    }

    /// Takes one chunk, from the tap. `level` is the one measured on the raw buffer, `time` of its first sample.
    func take(_ chunk: AudioChunk, level: Float, at time: Double?) {
        let isFiltering = filter.isFiltering
        let (isFirst, goesDirectly) = lock.withLock { () -> (Bool, Bool) in
            let isFirst = !isOpen && !isClosed
            if isFirst { isOpen = true }
            let direct = isClosed || (!isFiltering && onTheQueue == 0 && !holdsAudio)
                || chunk.format != WakeEngineAudioSource.format
            if !direct { onTheQueue += 1 }
            return (isFirst, direct)
        }
        if isFirst { filter.queue.async { self.filter.opened(self) } }
        guard !goesDirectly else { return emit(chunk, level) }
        let arrived = filter.environment.now()
        filter.queue.async { [self] in
            held.append(Held(chunk: chunk, samples: Self.samples(of: chunk), level: level, time: time, arrived: arrived))
            lock.withLock {
                onTheQueue -= 1
                holdsAudio = true
            }
            pump()
        }
    }

    /// The microphone closed: what is still here goes out before this returns.
    func close() {
        let wasOpen = lock.withLock { () -> Bool in
            defer { isClosed = true }
            return isOpen && !isClosed
        }
        guard wasOpen else { return }
        filter.queue.sync {
            pump(isLast: true)
            filter.closed(self)
        }
    }

    // MARK: - On the queue

    /// Sends out every chunk that need not wait.
    func pump(isLast: Bool = false) {
        while !held.isEmpty {
            guard filter.cleans(self) else {
                passEverything()
                break
            }
            let usable = (rest.count + held[0].samples.count) / Self.block * Self.block
            align()
            if !isLast, let position = held[0].position, usable > 0,
               filter.reference.ring.coverage(of: position, frames: usable) == .late {
                let waited = filter.environment.now() - held[0].arrived
                if waited < Self.patience, filter.referenceArrives, lateAt != filter.reference.ring.written {
                    if !held[0].isTimed {
                        held[0].isTimed = true
                        filter.environment.after(filter.queue, Self.patience - waited) { [weak self] in self?.pump() }
                    }
                    return
                }
                lateAt = filter.reference.ring.written
            }
            clean(held.removeFirst(), usable: usable)
        }
        if isLast || !filter.cleans(self) { passEverything() }
    }

    /// Everything as it came, and back to the direct way.
    private func passEverything() {
        for chunk in held { send(rest + chunk.samples, as: chunk) }
        if held.isEmpty, !rest.isEmpty, let last { send(rest, as: last) }
        held = []
        rest = []
        next = nil
        gain = 1
        lateAt = nil
        lock.withLock { holdsAudio = false }
    }

    private func send(_ samples: [Float], as chunk: Held) {
        rest = []
        emit(Self.chunk(samples, like: chunk.chunk), chunk.level)
    }

    /// Finds where the first chunk starts in the reference: right after the one before, unless the clock says
    /// otherwise for good.
    private func align() {
        guard held[0].position == nil, let time = held[0].time,
              var expected = filter.reference.ring.position(at: time) else { return }
        expected.index -= rest.count
        if let next, next.epoch == expected.epoch, abs(expected.index - next.index) <= Self.jumpLimit {
            drift += 0.05 * (Double(expected.index - next.index) - drift)
            var position = next
            if abs(drift) > Self.driftLimit {
                position.index += Int(drift.rounded())
                drift = 0
            }
            held[0].position = position
        } else {
            drift = 0
            held[0].position = expected
        }
    }

    private func clean(_ chunk: Held, usable: Int) {
        let input = rest + chunk.samples
        rest = Array(input[usable...])
        last = chunk
        guard usable > 0 else { return }
        var output = Array(input[..<usable])
        let began = ContinuousClock.now
        let start = (chunk.time ?? chunk.arrived) - Double(input.count - chunk.samples.count) / EchoCanceller.sampleRate
        for offset in stride(from: 0, to: usable, by: Self.block) {
            cleanBlock(input, &output, at: offset, position: chunk.position,
                       time: start + Double(offset) / EchoCanceller.sampleRate)
        }
        next = chunk.position.map { .init(index: $0.index + usable, epoch: $0.epoch) }
        let waited = filter.environment.now() - chunk.arrived
        filter.tally.longestWait = max(filter.tally.longestWait, waited)
        filter.tally.processing += (ContinuousClock.now - began) / .seconds(1)
        if !filter.tally.saidFirst, filter.tally.cleaned >= 125 {
            // Two seconds of it.
            filter.tally.saidFirst = true
            filter.environment.log("music filter working \(filter.tally.summary)", .info)
        }
        emit(Self.chunk(output, like: chunk.chunk), Self.rms(output[...]))
    }

    private func cleanBlock(_ input: [Float], _ output: inout [Float], at offset: Int,
                            position: ReferenceRing.Position?, time: Double) {
        let block = Self.block
        var target: Float = 1
        if var position {
            position.index += offset
            if filter.reference.ring.read(position, frames: block, left: &left, right: &right) {
                if let canceller = filter.canceller(voiceProcessing: voiceProcessing, at: time) {
                    let report = input.withUnsafeBufferPointer { input in
                        output.withUnsafeMutableBufferPointer { output in
                            canceller.process(microphone: input.baseAddress! + offset, left: left, right: right,
                                              output: output.baseAddress! + offset)
                        }
                    }
                    filter.tally.cleaned += 1
                    if !report.personSpeaking {
                        let after = Self.rms(output[offset..<(offset + block)])
                        let before = Self.rms(input[offset..<(offset + block)])
                        filter.tally.energyIn += Double(before * before)
                        filter.tally.energyOut += Double(after * after)
                        if after > Self.quietLevel { target = Self.quietLevel / after }
                    }
                }
            } else {
                filter.tally.passed += 1
            }
        } else {
            filter.tally.passed += 1
        }
        guard gain != 1 || target != 1 else { return }
        // Spread over the block, so the change makes no click.
        let step = (target - gain) / Float(block)
        for index in 0..<block { output[offset + index] *= gain + step * Float(index + 1) }
        gain = target
    }

    // MARK: - Samples

    private static func rms(_ samples: ArraySlice<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        let level = samples.withUnsafeBufferPointer { samples -> Float in
            var meanSquare: Float = 0
            vDSP_measqv(samples.baseAddress!, 1, &meanSquare, vDSP_Length(samples.count))
            return meanSquare.squareRoot()
        }
        return level.isFinite ? min(1, level) : 0
    }

    private static func samples(of chunk: AudioChunk) -> [Float] {
        chunk.data.withUnsafeBytes { bytes in
            // Little-endian, as every Mac.
            (0..<(bytes.count / 2)).map { Float(bytes.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) / 32_767 }
        }
    }

    private static func chunk(_ samples: [Float], like chunk: AudioChunk) -> AudioChunk {
        let words = samples.map { PCMBufferAccess.pcm16(fromFloat: $0) }
        return AudioChunk(format: chunk.format, data: words.withUnsafeBytes { Data($0) }, hostTimeNanos: chunk.hostTimeNanos)
    }
}
