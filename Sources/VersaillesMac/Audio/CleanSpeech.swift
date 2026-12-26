#if canImport(Accelerate)
import Accelerate
#else
import PortableAccelerate
#endif

/// What the filter needs from an echo canceller.
protocol EchoCancelling: AnyObject {
    func process(microphone: UnsafePointer<Float>, left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                 output: UnsafeMutablePointer<Float>) -> EchoCanceller.Report
    func playedUnheard(left: UnsafePointer<Float>, right: UnsafePointer<Float>)
    func outputGainChanged(by factor: Float)
    func reset()
}

extension EchoCanceller: EchoCancelling {}

/// A canceller and how much it knows of the room it is in. It outlives the listenings that use it.
final class EchoRoom {
    /// Blocks of music (1.5 s) until what the canceller says of a voice can be believed.
    static let knownAfter = 94
    /// Below this RMS nothing is playing, and nothing is learned.
    private static let quietReference: Float = 1e-4

    private let canceller: any EchoCancelling
    private var learned = 0
    /// The volume the canceller knows of.
    private var volume: Float?

    init(_ canceller: any EchoCancelling) { self.canceller = canceller }

    var isKnown: Bool { learned >= Self.knownAfter }

    /// The output may hold the sound back for seconds.
    var mayBeLate = false
    /// Whether what the Mac plays is heard within the 0.3 s the canceller follows. Its own word is not enough: over a voice
    /// 2 s late it finds a delay too, a wrong one. What it takes out tells: 10 dB or more in time, and next to nothing late.
    var knowsTheDelay: Bool { !mayBeLate && takesOut }
    private var takesOut = false
    /// Energy of about the last second of music, before and after the canceller.
    private var before: Float = 0
    private var after: Float = 0
    private var followed = 0
    /// 5 dB over 1 s. With 3, a voice over a loud song, 0.8 s late, was still taken for one in time.
    private static let enoughTakenOut: Float = 3.2
    private static let followedFor = 62

    /// Another loudspeaker or microphone: everything is to be learned again.
    func forget() {
        canceller.reset()
        learned = 0
        volume = nil
        takesOut = false
        (before, after, followed) = (0, 0, 0)
    }

    /// Takes the music out of `output`, which comes with the microphone's sound; nil when there was none to take out.
    /// `isRepeat`: this moment was already learned from.
    fileprivate func clean(_ block: CleanSpeech.Block, isRepeat: Bool, output: inout [Float]) -> EchoCanceller.Report? {
        guard let reference = block.reference, block.volume != 0 else { return nil }
        if let new = block.volume, new != volume {
            if let volume { canceller.outputGainChanged(by: new / volume) }
            volume = new
        }
        for past in block.playedBefore { canceller.playedUnheard(left: past.left, right: past.right) }
        if !isRepeat, !isKnown, Self.hasMusic(block) { learned += 1 }
        let report = output.withUnsafeMutableBufferPointer {
            canceller.process(microphone: block.microphone, left: reference.left, right: reference.right,
                              output: $0.baseAddress!)
        }
        if !isRepeat, !takesOut, Self.hasMusic(block) { follow(block.microphone, left: output) }
        return report
    }

    private func follow(_ microphone: [Float], left: [Float]) {
        let keep: Float = 1 - 1 / Float(Self.followedFor)
        before = keep * before + vDSP.meanSquare(microphone)
        after = keep * after + vDSP.meanSquare(left)
        followed += 1
        takesOut = followed >= Self.followedFor && before > Self.enoughTakenOut * after
    }

    /// Whether there is something in it to learn the room from.
    fileprivate static func hasMusic(_ block: CleanSpeech.Block) -> Bool {
        guard let reference = block.reference, block.volume != 0 else { return false }
        return max(CleanSpeech.rms(reference.left), CleanSpeech.rms(reference.right)) > quietReference
    }

    /// Empties the past of the canceller, so that a moment it already heard can come again.
    fileprivate func clearThePast() {
        let silence = [Float](repeating: 0, count: EchoCanceller.blockSize)
        var output = silence
        for _ in 0..<EchoCanceller.pastBlocks {
            output.withUnsafeMutableBufferPointer {
                _ = canceller.process(microphone: silence, left: silence, right: silence, output: $0.baseAddress!)
            }
        }
    }
}

/// One listening on its way through the canceller, block by block: the same audio comes out, in order, without the
/// music and with the start of what the person says. No clock, no queue and no device.
///
/// - **Lowers only what it knows.** A block without the person goes down to ``quietLevel``, but only in a room the
///   canceller knows: before that it takes the person for music.
/// - **Looks ahead.** The canceller needs some blocks to notice a voice, so a block is lowered only if nobody speaks in
///   the ``ahead`` after it either. That is 64 ms of wait.
/// - **Rehearses.** In a room it does not know, the first ``rehearsal`` blocks are heard twice: once to learn, once to
///   clean from the very start. Only with music to learn from: an app may keep the output open and play nothing (a call
///   where nobody speaks, a paused player), and then the start is held for ``silenceBeforeGivingUp`` blocks at most.
final class CleanSpeech {
    /// `EchoCanceller.blockSize` samples of the microphone, and what the Mac played at that moment.
    struct Block {
        var microphone: [Float]
        /// Nil when it did not come: the block goes out as it is.
        var reference: (left: [Float], right: [Float])?
        /// This capture already gave sound: zeros of one that never did may be a permission nobody gave.
        var referenceWorks = false
        /// What the Mac played right before it, in blocks, when the canceller did not get it with the block before.
        var playedBefore: [(left: [Float], right: [Float])] = []
        /// Of the loudspeaker at that moment, as a linear factor: 0 when muted, nil when it does not say.
        var volume: Float?
    }

    struct Ready {
        var samples: [Float]
        /// RMS that came in, and that the canceller left.
        var before: Float
        var after: Float
        /// Nobody spoke in it or right after it, as far as a canceller that knows the room can tell.
        var isMusicAlone: Bool
        /// ``NearbyVoice``, in it or right after it, or nobody can tell.
        var mayBeSomebodyNear: Bool
    }

    private struct Cleaned {
        var samples: [Float]
        var before: Float
        var report: EchoCanceller.Report?
        var knewTheRoom: Bool
        var mayBeSomebodyNear: Bool
    }

    private enum Phase { case idle, rehearsing, running }

    /// The level of a block without the person: below what the gate of the name and the end of a request take for
    /// silence (`WakeVoiceGateConfiguration`'s hold level, `VoiceEndpointingConfiguration`'s floor). Quieter, never
    /// mute: a syllable the canceller missed still reaches the recognizer.
    static let quietLevel: Float = 0.007
    static let ahead = 4
    /// 0.8 s.
    static let rehearsal = 50
    /// Blocks of a silent reference, 160 ms.
    static let silenceBeforeGivingUp = 10

    private let room: EchoRoom
    private let rehearses: Bool
    private let evidence: VoiceEvidence?
    private var phase = Phase.idle
    private var collected: [Block] = []
    /// Of the collected ones: whether any has music, and how many came with a reference.
    private var hasMusic = false
    private var references = 0
    private var cleaned: [Cleaned] = []
    private var gain: Float = 1
    private var nearby: NearbyVoice?

    /// `rehearses`: whether the start may wait for the rehearsal. `evidence` is told of every block, in order.
    /// `tellsWhoIsNear`: whether ``Ready/mayBeSomebodyNear`` is wanted, which takes evidence.
    init(room: EchoRoom, rehearses: Bool, evidence: VoiceEvidence? = nil, tellsWhoIsNear: Bool = false) {
        self.room = room
        self.rehearses = rehearses
        self.evidence = evidence
        nearby = tellsWhoIsNear ? NearbyVoice() : nil
    }

    /// Blocks heard twice so far.
    private(set) var rehearsed = 0
    /// Blocks that came in and did not go out yet.
    var waiting: Int { collected.count + cleaned.count }

    /// Takes one block and gives back the ones that are ready.
    func take(_ block: Block) -> [Ready] {
        if phase == .idle { phase = rehearses && !room.isKnown ? .rehearsing : .running }
        if phase == .rehearsing {
            collected.append(block)
            if !hasMusic { hasMusic = EchoRoom.hasMusic(block) }
            if block.reference != nil { references += 1 }
            guard collected.count >= Self.rehearsal || (!hasMusic && references >= Self.silenceBeforeGivingUp)
            else { return [] }
            endRehearsal()
        } else {
            clean(block, isRepeat: false)
        }
        return release(keeping: Self.ahead)
    }

    /// Gives back everything that is still here. What comes next is a new start.
    func finish() -> [Ready] {
        if phase == .rehearsing { endRehearsal() }
        defer {
            phase = .idle
            gain = 1
            if nearby != nil { nearby = NearbyVoice() }
        }
        return release(keeping: 0)
    }

    /// Cleans what was collected, after learning from it if there is music in it. Each block brings its volume, so the
    /// second time the canceller goes back to the first one by itself.
    private func endRehearsal() {
        phase = .running
        let blocks = collected, learnsFirst = hasMusic
        collected = []
        hasMusic = false
        references = 0
        if learnsFirst {
            rehearsed += blocks.count
            for block in blocks {
                var unused = block.microphone
                _ = room.clean(block, isRepeat: false, output: &unused)
            }
            room.clearThePast()
        }
        for block in blocks { clean(block, isRepeat: learnsFirst) }
    }

    private func clean(_ block: Block, isRepeat: Bool) {
        let knewTheRoom = room.isKnown
        var output = block.microphone
        let report = room.clean(block, isRepeat: isRepeat, output: &output)
        evidence?.add(rest: output, reference: report == nil ? nil : block.reference, voice: report?.voice ?? .init(),
                      isKnown: knewTheRoom, playsNothing: report != nil && block.referenceWorks && !EchoRoom.hasMusic(block),
                      knowsTheDelay: room.knowsTheDelay)
        var mayBeSomebodyNear = true
        // With nothing playing, whatever is heard is somebody.
        if let evidence, let report, knewTheRoom, EchoRoom.hasMusic(block) {
            nearby?.hear(loudness: report.voice.loudness) { evidence.copy(inLast: NearbyVoice.looked) }
            mayBeSomebodyNear = nearby?.isNear ?? true
        }
        cleaned.append(Cleaned(samples: output, before: Self.rms(block.microphone), report: report,
                               knewTheRoom: knewTheRoom, mayBeSomebodyNear: mayBeSomebodyNear))
    }

    private func release(keeping kept: Int) -> [Ready] {
        var ready: [Ready] = []
        while cleaned.count > kept {
            // Without a report nobody knows: it counts as a voice.
            let someoneSpeaks = cleaned.prefix(Self.ahead + 1).contains { $0.report?.personSpeaking ?? true }
            let mayBeSomebodyNear = cleaned.prefix(Self.ahead + 1).contains(where: \.mayBeSomebodyNear)
            let block = cleaned.removeFirst()
            let after = Self.rms(block.samples)
            // With no echo found there is nothing to tell a voice from.
            let isMusicAlone = !someoneSpeaks && block.knewTheRoom && (block.report?.echo ?? 0) > 0
            let target = isMusicAlone && after > Self.quietLevel ? Self.quietLevel / after : 1
            ready.append(Ready(samples: faded(block.samples, to: target), before: block.before, after: after,
                               isMusicAlone: isMusicAlone, mayBeSomebodyNear: mayBeSomebodyNear))
        }
        return ready
    }

    /// Spread over the block, so the change makes no click.
    private func faded(_ samples: [Float], to target: Float) -> [Float] {
        guard gain != 1 || target != 1 else { return samples }
        var output = samples
        let step = (target - gain) / Float(samples.count)
        for index in output.indices { output[index] *= gain + step * Float(index + 1) }
        gain = target
        return output
    }

    static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var level: Float = 0
        vDSP_rmsqv(samples, 1, &level, vDSP_Length(samples.count))
        return level.isFinite ? min(1, level) : 0
    }
}
