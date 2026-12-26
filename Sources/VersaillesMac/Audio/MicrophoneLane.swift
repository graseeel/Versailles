#if canImport(AVFoundation)
import AVFoundation
#endif
import Foundation
import VersaillesCore
import VersaillesRuntime

#if canImport(AVFoundation)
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
#endif

/// One open microphone on its way through the ``MusicFilter``: 16 kHz mono chunks in, the same audio out, in order,
/// without the music while the filter is on.
///
/// Off, a chunk goes out at once, on the thread it came in. On, it waits for what the Mac was playing at that same
/// moment, at most ``patience``, and goes on without it if it did not come. ``CleanSpeech`` adds its look
/// ahead of 64 ms, and holds the start of a request in a room not known yet. No audio is ever dropped.
final class MicrophoneLane: @unchecked Sendable {
    /// What it takes: 16 kHz mono PCM16.
    static let format = AudioFormat(sampleRate: EchoCanceller.sampleRate, channelCount: 1, encoding: .pcmInt16)
    /// How long a chunk waits for the reference.
    static let patience = 0.12
    /// Beyond this (10 ms, steadily) the two clocks drifted apart and the reading moves; below it moving would only
    /// make the canceller learn again.
    private static let driftLimit = 160.0
    /// Beyond this (40 ms, once) audio was lost.
    private static let jumpLimit = 640
    private static let block = EchoCanceller.blockSize
    /// The most audio in one chunk that goes out, about what one of the microphone's brings: whoever measures a level
    /// measures it over that much.
    private static let longestChunk = 6 * block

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
    /// Only the microphone of a request may hold its start: the person already pressed the shortcut or said the name.
    private lazy var speech = CleanSpeech(room: filter.room, rehearses: microphone == .request, evidence: evidence,
                                          tellsWhoIsNear: microphone == .wake)
    private var evidence: VoiceEvidence { filter.evidence(of: microphone) }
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

    #if canImport(AVFoundation)
    /// The host time of a tap's first sample, in seconds. Not the time the chunk was made: that comes a whole buffer
    /// later, shakes with the load, and is on a clock that goes on while the Mac sleeps.
    static func seconds(of time: AVAudioTime?) -> Double? {
        guard let time, time.isHostTimeValid else { return nil }
        return AVAudioTime.seconds(forHostTime: time.hostTime)
    }
    #endif

    /// Takes one chunk, from the tap. `level` is the one measured on the raw buffer, `time` of its first sample.
    func take(_ chunk: AudioChunk, level: Float, at time: Double?) {
        let isFiltering = filter.isFiltering
        let (isFirst, goesDirectly) = lock.withLock { () -> (Bool, Bool) in
            let isFirst = !isOpen && !isClosed
            if isFirst { isOpen = true }
            let direct = isClosed || (!isFiltering && onTheQueue == 0 && !holdsAudio)
                || chunk.format != Self.format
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
        if let last {
            // A rest with nothing after it goes with what was still being cleaned.
            send(finished(), rest: held.isEmpty ? rest : [], as: last)
            if held.isEmpty { rest = [] }
        }
        for chunk in held {
            emit(Self.chunk(rest + chunk.samples, like: chunk.chunk), chunk.level)
            rest = []
        }
        held = []
        rest = []
        next = nil
        last = nil
        lateAt = nil
        lock.withLock { holdsAudio = false }
    }

    /// Sends cleaned audio and a `rest` that was not, whose last sample is `behind` samples before the last one of `chunk`.
    private func send(_ ready: [CleanSpeech.Ready], rest: [Float] = [], as chunk: Held, behind: Int = 0) {
        evidence.sent(ready.count, endingAt: Double(chunk.chunk.hostTimeNanos)
            - Double(behind + rest.count) / EchoCanceller.sampleRate * 1e9)
        let samples = ready.flatMap(\.samples) + rest
        for start in stride(from: 0, to: samples.count, by: Self.longestChunk) {
            let end = min(start + Self.longestChunk, samples.count)
            let piece = Array(samples[start..<end])
            var out = Self.chunk(piece, like: chunk.chunk)
            let late = UInt64(Double(behind + samples.count - end) / EchoCanceller.sampleRate * 1e9)
            out.hostTimeNanos -= min(late, out.hostTimeNanos)
            emit(out, level(of: piece, from: ready[min(start / Self.block, ready.count)..<min(end / Self.block, ready.count)]))
        }
    }

    /// What the gate of the name hears: over music it opens for somebody near, not for what was left of the song. The
    /// audio goes on as it is, and with it the start of what they say.
    private func level(of piece: [Float], from blocks: ArraySlice<CleanSpeech.Ready>) -> Float {
        let level = CleanSpeech.rms(piece)
        guard microphone == .wake, !blocks.isEmpty, !blocks.contains(where: \.mayBeSomebodyNear) else { return level }
        return min(level, CleanSpeech.quietLevel)
    }

    /// What the canceller still had here.
    private func finished() -> [CleanSpeech.Ready] {
        let ready = speech.finish()
        count(ready)
        return ready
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
        let began = ContinuousClock.now
        let start = (chunk.time ?? chunk.arrived) - Double(input.count - chunk.samples.count) / EchoCanceller.sampleRate
        var output: [CleanSpeech.Ready] = []
        for offset in stride(from: 0, to: usable, by: Self.block) {
            var block = CleanSpeech.Block(microphone: Array(input[offset..<(offset + Self.block)]))
            if var position = chunk.position {
                position.index += offset
                if filter.reference.ring.read(position, frames: Self.block, left: &left, right: &right),
                   let isAnotherRoom = filter.isAnotherRoom(voiceProcessing: voiceProcessing) {
                    if isAnotherRoom {
                        output += finished()
                        filter.enterRoom(voiceProcessing: voiceProcessing)
                    }
                    block.reference = (left, right)
                    block.referenceWorks = filter.reference.hasHeard
                    block.volume = filter.volume(at: start + Double(offset) / EchoCanceller.sampleRate)
                    if block.volume != 0 {
                        if filter.heardUpTo != position { block.playedBefore = played(before: position) }
                        position.index += Self.block
                        filter.heardUpTo = position
                    }
                }
            }
            if block.reference == nil { filter.tally.passed += 1 } else if block.volume != 0 { filter.tally.cleaned += 1 }
            let ready = speech.take(block)
            count(ready)
            output += ready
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
        send(output, as: chunk, behind: speech.waiting * Self.block)
    }

    /// What the Mac played before a block that does not follow the last one: silence where it is not known.
    private func played(before position: ReferenceRing.Position) -> [(left: [Float], right: [Float])] {
        var left = [Float](repeating: 0, count: Self.block), right = left
        return (1...EchoCanceller.pastBlocks).reversed().map { ago in
            let start = ReferenceRing.Position(index: position.index - ago * Self.block, epoch: position.epoch)
            guard filter.reference.ring.read(start, frames: Self.block, left: &left, right: &right) else {
                let silence = [Float](repeating: 0, count: Self.block)
                return (silence, silence)
            }
            return (left, right)
        }
    }

    private func count(_ ready: [CleanSpeech.Ready]) {
        for block in ready where block.isMusicAlone {
            filter.tally.energyIn += Double(block.before * block.before)
            filter.tally.energyOut += Double(block.after * block.after)
        }
        filter.tally.rehearsed = speech.rehearsed
    }

    // MARK: - Samples

    private static func samples(of chunk: AudioChunk) -> [Float] {
        chunk.data.withUnsafeBytes { bytes in
            // Little-endian, as every Mac and every PC.
            (0..<(bytes.count / 2)).map { Float(bytes.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) / 32_767 }
        }
    }

    private static func chunk(_ samples: [Float], like chunk: AudioChunk) -> AudioChunk {
        let words = samples.map { PCMBufferAccess.pcm16(fromFloat: $0) }
        return AudioChunk(format: chunk.format, data: words.withUnsafeBytes { Data($0) }, hostTimeNanos: chunk.hostTimeNanos)
    }
}
