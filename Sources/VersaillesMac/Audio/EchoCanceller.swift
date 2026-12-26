#if canImport(Accelerate)
import Accelerate
#else
import PortableAccelerate
#endif
import Foundation

/// Takes out of the microphone what the Mac itself is playing. One call at a time.
///
/// The reference is what the Mac was playing, so the echo is the reference through an unknown room: a partitioned
/// frequency-domain filter learns that room for the two speakers. The learning step is a Kalman gain per frequency
/// bin (the model of Enzner and Vary, 2006, in the partitioned form of Kuech, Mabande and Enzner, 2014): what is
/// left in the microphone counts as noise of the measurement, so a voice over the music slows the learning down by
/// itself instead of spoiling what was learned.
///
/// The filter covers ``partitions`` blocks after the delay of the echo, which a whitened cross-correlation finds in
/// the first moments of music. Everything is allocated in `init`; `process` allocates nothing.
final class EchoCanceller {
    static let sampleRate = 16_000.0
    /// 16 ms.
    static let blockSize = 256

    struct Report: Equatable, Sendable {
        /// RMS of what was left in the microphone.
        var remaining: Float
        /// Estimated RMS of the music that was in the microphone.
        var echo: Float
        /// There is a voice besides the music.
        var personSpeaking: Bool
        var voice = VoiceTrace()
    }

    /// What one block says of who is speaking (``VoiceEvidence``).
    struct VoiceTrace: Equatable, Sendable {
        /// Decibels of what is left over what the room usually leaves: mean of the bands.
        var loudness: Float = 0
        /// How much what is left and the reference move in level, each and together: summed over some blocks, their
        /// correlation.
        var restSwing: Float = 0
        var referenceSwing: Float = 0
        var commonSwing: Float = 0
    }

    // MARK: - Sizes

    private static let fftSize = 2 * blockSize
    private static let log2Size = vDSP_Length(9)
    private static let bins = blockSize + 1
    /// 192 ms of room after the delay.
    static let partitions = 12
    /// Samples kept before the loudest arrival.
    private static let margin = 160
    /// 0 to 320 ms of delay are searched.
    private static let lagBlocks = 20
    /// 2 s, a power of two: the delay, the filter and the first moments that are gone over again.
    private static let historyBlocks = 128
    /// Middle (left + right) and side (left - right): music is mostly in the middle, so these two are much less
    /// alike than left and right, and a gain per bin that ignores their correlation loses little.
    private static let channels = 2

    // MARK: - Tuning

    /// How much of the learned room may change per block (1 - A²).
    private static let roomDrift: Float = 0.0007
    /// Memory of the error spectrum, about 10 blocks.
    private static let noiseMemory: Float = 0.9
    /// Expected size of the room at the start, next to what the levels say, and how it falls per partition.
    private static let firstDoubt: Float = 1
    private static let doubtFall: Float = 0.35
    /// For this many blocks after the delay is found, each block also learns from this many earlier ones.
    private static let eagerBlocks = 60
    private static let lessons = 2
    /// Share of this block's error that counts as noise at once: a voice that starts is noticed before the memory moves.
    private static let sudden: Float = 0.3
    /// Below this RMS nothing is playing.
    private static let quietReference: Float = 1e-4

    // MARK: - State

    /// Nil only without memory for it: nothing is taken out then.
    private let setup: FFTSetup?
    private let memory: UnsafeMutablePointer<Float>
    private let memoryCount: Int

    private let referenceFrames: UnsafeMutablePointer<Float>  // [channel][fftSize]
    private let history: Spectra  // [channel * historyBlocks]
    private let weights: Spectra  // [channel * partitions]
    private let uncertainty: UnsafeMutablePointer<Float>  // [channel * partitions][bins]
    private let cross: Spectra  // [lagBlocks]
    private let referencePower: UnsafeMutablePointer<Float>
    private let microphonePower: UnsafeMutablePointer<Float>
    private let errorPower: UnsafeMutablePointer<Float>
    private let predicted: UnsafeMutablePointer<Float>
    private let gain: UnsafeMutablePointer<Float>
    private let scratch: UnsafeMutablePointer<Float>
    private let power: UnsafeMutablePointer<Float>
    private let time: UnsafeMutablePointer<Float>
    private let packed: UnsafeMutablePointer<Float>
    private let echoSpectrum: Spectra
    private let errorSpectrum: Spectra
    private let work: Spectra

    private let microphoneFrames: UnsafeMutablePointer<Float>  // [historyBlocks][blockSize]
    private var head = 0
    private var blocksLearned = 0
    private var blocksWithMusic = 0
    /// In a row, up to now, with the microphone and the reference.
    private var blocksHeard = 0
    /// Blocks of the reference in a row, up to now, that are all zeros: an app that was paused keeps its output open.
    private var blocksOfZeros = 0
    /// Blocks from the reference to the first partition; nil until the delay is found.
    private var delayBlocks: Int?
    private var candidate: Int?
    private var detector = VoiceOverMusic()

    convenience init() { self.init(setup: vDSP_create_fftsetup(Self.log2Size, FFTRadix(kFFTRadix2))) }

    init(setup: FFTSetup?) {
        let bins = Self.bins, size = Self.fftSize
        let filter = Self.channels * Self.partitions
        let spectra = Self.channels * Self.historyBlocks + filter + Self.lagBlocks + 3
        let count = Self.channels * size + spectra * 2 * bins + filter * bins + 7 * bins + 2 * size + Self.historyBlocks * Self.blockSize
        memoryCount = count
        memory = .allocate(capacity: count)
        memory.initialize(repeating: 0, count: count)
        self.setup = setup

        var next = memory
        func take(_ count: Int) -> UnsafeMutablePointer<Float> {
            defer { next += count }
            return next
        }
        func takeSpectra(_ count: Int) -> Spectra {
            Spectra(real: take(count * bins), imaginary: take(count * bins))
        }
        referenceFrames = take(Self.channels * size)
        history = takeSpectra(Self.channels * Self.historyBlocks)
        weights = takeSpectra(filter)
        cross = takeSpectra(Self.lagBlocks)
        echoSpectrum = takeSpectra(1)
        errorSpectrum = takeSpectra(1)
        work = takeSpectra(1)
        uncertainty = take(filter * bins)
        referencePower = take(bins)
        microphonePower = take(bins)
        errorPower = take(bins)
        predicted = take(bins)
        gain = take(bins)
        scratch = take(bins)
        power = take(bins)
        time = take(size)
        packed = take(size)
        microphoneFrames = take(Self.historyBlocks * Self.blockSize)
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
        memory.deinitialize(count: memoryCount)
        memory.deallocate()
    }

    /// Forgets the room, the delay and the noise: another microphone or another speaker.
    func reset() {
        vDSP_vclr(memory, 1, vDSP_Length(memoryCount))
        head = 0
        blocksWithMusic = 0
        blocksHeard = 0
        blocksOfZeros = 0
        blocksLearned = 0
        delayBlocks = nil
        candidate = nil
        detector = VoiceOverMusic()
    }

    /// The output volume changed by this linear factor: what was learned is multiplied, not learned again.
    func outputGainChanged(by factor: Float) {
        guard factor.isFinite, factor > 0 else { return }
        var amplitude = factor, squared = factor * factor
        let count = vDSP_Length(Self.channels * Self.partitions * Self.bins)
        vDSP_vsmul(weights.real, 1, &amplitude, weights.real, 1, count)
        vDSP_vsmul(weights.imaginary, 1, &amplitude, weights.imaginary, 1, count)
        vDSP_vsmul(uncertainty, 1, &squared, uncertainty, 1, count)
        // The blocks still to be gone over again were heard at the old volume.
        vDSP_vsmul(microphoneFrames, 1, &amplitude, microphoneFrames, 1, vDSP_Length(Self.historyBlocks * Self.blockSize))
    }

    /// Blocks played before the next one that the filter still needs: the longest delay and the room after it.
    static let pastBlocks = lagBlocks + partitions + 2

    /// One block that was played while the microphone was not heard (it closed and opened again). Its echo is still to
    /// come: without it the next third of a second would go out with the music, and the room would be learned wrong.
    func playedUnheard(left: UnsafePointer<Float>, right: UnsafePointer<Float>) {
        guard setup != nil, Self.isUsable(left), Self.isUsable(right) else { return }
        _ = pushReference(left: left, right: right)
        blocksHeard = 0
    }

    /// Blocks of ``blockSize`` samples. `left` and `right`: what the Mac was playing at the same time of the
    /// computer's clock. The echo arrives 0 to 300 ms after the reference; the canceller finds that delay.
    func process(microphone: UnsafePointer<Float>, left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                 output: UnsafeMutablePointer<Float>) -> Report {
        let block = Self.blockSize, length = vDSP_Length(block)
        guard Self.isUsable(microphone), Self.isUsable(left), Self.isUsable(right) else {
            // One invalid sample would stay in the filter for good.
            reset()
            vDSP_vclr(output, 1, length)
            return Report(remaining: 0, echo: 0, personSpeaking: false)
        }
        guard setup != nil else {
            // As it came, and nobody can tell that it is not a voice.
            memmove(output, microphone, block * MemoryLayout<Float>.size)
            var remaining: Float = 0
            vDSP_rmsqv(output, 1, &remaining, length)
            return Report(remaining: remaining, echo: 0, personSpeaking: true)
        }
        let playing = pushReference(left: left, right: right)
        blocksHeard += 1
        memcpy(microphoneFrames + head * block, microphone, block * MemoryLayout<Float>.size)
        if playing { followDelay(microphone: microphone) }

        guard let delayBlocks else { return pass(microphone, into: output, playing: playing) }
        // Each spectrum is of a block and the one before it. With only zeros in all that the filter sees there is no echo to
        // predict: what follows would work out zeros.
        guard blocksOfZeros <= delayBlocks + Self.partitions else {
            var report = pass(microphone, into: output, playing: false)
            vDSP_vclr(gain, 1, vDSP_Length(Self.bins))
            report.voice = detector.trace(reference: gain)
            return report
        }

        // The echo the learned room predicts for this block.
        echoSpectrum[0].clear()
        for index in 0..<Self.channels * Self.partitions {
            weights[index].multiply(historySpectrum(index, delay: delayBlocks), addingTo: echoSpectrum[0])
        }
        inverse(echoSpectrum[0])
        var echo: Float = 0, remaining: Float = 0
        vDSP_rmsqv(time + block, 1, &echo, length)
        vDSP_vsub(time + block, 1, microphone, 1, output, 1, length)
        vDSP_rmsqv(output, 1, &remaining, length)

        // The echo in the same window as the error (only the new half), for the detector.
        transform(time + block, into: work[0])
        work[0].squaredMagnitudes(into: gain)
        transform(output, into: errorSpectrum[0])
        errorSpectrum[0].squaredMagnitudes(into: power)
        predictError(delay: delayBlocks)
        let speaking = detector.judge(left: power, echo: gain, doubt: predicted, playing: playing)
        historySpectrum(0, delay: delayBlocks).squaredMagnitudes(into: scratch)
        historySpectrum(Self.partitions, delay: delayBlocks).squaredMagnitudes(into: gain)
        vDSP_vadd(scratch, 1, gain, 1, gain, 1, vDSP_Length(Self.bins))
        let voice = detector.trace(reference: gain)
        if playing {
            learn(delay: delayBlocks)
            blocksLearned += 1
            if blocksLearned < Self.eagerBlocks { learnAgain(delay: delayBlocks) }
        }
        return Report(remaining: remaining, echo: echo, personSpeaking: speaking, voice: voice)
    }

    /// The microphone as it came: there is no echo to take out of it.
    private func pass(_ microphone: UnsafePointer<Float>, into output: UnsafeMutablePointer<Float>, playing: Bool) -> Report {
        memmove(output, microphone, Self.blockSize * MemoryLayout<Float>.size)
        var remaining: Float = 0
        vDSP_rmsqv(output, 1, &remaining, vDSP_Length(Self.blockSize))
        transform(output, into: errorSpectrum[0])
        errorSpectrum[0].squaredMagnitudes(into: power)
        return Report(remaining: remaining, echo: 0,
                      personSpeaking: detector.judge(left: power, echo: nil, doubt: nil, playing: playing))
    }

    private static func isUsable(_ samples: UnsafePointer<Float>) -> Bool {
        var energy: Float = 0
        vDSP_svesq(samples, 1, &energy, vDSP_Length(blockSize))
        return energy.isFinite
    }

    private static func isZeros(_ samples: UnsafePointer<Float>) -> Bool {
        var loudest: Float = 0, index: vDSP_Length = 0
        vDSP_maxmgvi(samples, 1, &loudest, &index, vDSP_Length(blockSize))
        return loudest == 0
    }

    // MARK: - Reference

    /// Returns whether something is playing, now or in the part of the past the filter still sees.
    private func pushReference(left: UnsafePointer<Float>, right: UnsafePointer<Float>) -> Bool {
        let block = Self.blockSize, length = vDSP_Length(block)
        head = (head + 1) & (Self.historyBlocks - 1)
        blocksOfZeros = Self.isZeros(left) && Self.isZeros(right) ? blocksOfZeros + 1 : 0
        if blocksOfZeros > 1 {
            vDSP_vclr(referenceFrames, 1, vDSP_Length(Self.channels * Self.fftSize))
            for channel in 0..<Self.channels { history[channel * Self.historyBlocks + head].clear() }
            return false
        }
        var half: Float = 0.5
        var loudest: Float = 0
        for channel in 0..<Self.channels {
            let frame = referenceFrames + channel * Self.fftSize
            memcpy(frame, frame + block, block * MemoryLayout<Float>.size)
            if channel == 0 {
                vDSP_vadd(left, 1, right, 1, frame + block, 1, length)
            } else {
                vDSP_vsub(right, 1, left, 1, frame + block, 1, length)
            }
            vDSP_vsmul(frame + block, 1, &half, frame + block, 1, length)
            var level: Float = 0
            vDSP_rmsqv(frame, 1, &level, vDSP_Length(Self.fftSize))
            loudest = max(loudest, level)
            memcpy(time, frame, Self.fftSize * MemoryLayout<Float>.size)
            forward(into: history[channel * Self.historyBlocks + head])
        }
        return loudest > Self.quietReference
    }

    private func historySpectrum(_ index: Int, delay: Int) -> Spectrum {
        let channel = index / Self.partitions, partition = index % Self.partitions
        return history[channel * Self.historyBlocks + ((head - delay - partition) & (Self.historyBlocks - 1))]
    }

    // MARK: - Delay

    /// Accumulates the cross-spectrum of microphone and reference and, now and then, looks for its peak.
    private func followDelay(microphone: UnsafePointer<Float>) {
        blocksWithMusic += 1
        let bins = vDSP_Length(Self.bins)
        transform(microphone, into: work[0])
        // Fast at first, then the memory of a few seconds.
        var keep: Float = delayBlocks == nil ? 0.98 : 0.995
        var fresh = 1 - keep
        work[0].squaredMagnitudes(into: scratch)
        vDSP_vsmsma(microphonePower, 1, &keep, scratch, 1, &fresh, microphonePower, 1, bins)
        history[head].squaredMagnitudes(into: scratch)
        vDSP_vsmsma(referencePower, 1, &keep, scratch, 1, &fresh, referencePower, 1, bins)
        for lag in 0..<Self.lagBlocks {
            let sum = cross[lag]
            vDSP_vsmul(sum.real, 1, &keep, sum.real, 1, bins)
            vDSP_vsmul(sum.imaginary, 1, &keep, sum.imaginary, 1, bins)
            history[(head - lag) & (Self.historyBlocks - 1)].conjugateMultiply(work[0], scale: fresh, addingTo: sum)
        }
        // Often until the first seconds are over, then about once a second.
        let interval = delayBlocks == nil ? 4 : blocksWithMusic < 200 ? 16 : 64
        guard blocksWithMusic >= 12, blocksWithMusic % interval == 0, let peak = correlationPeak() else { return }
        // The direct sound falls in the first or in the second partition: a reflection may be louder than it.
        let found = max(0, peak.lag - Self.margin) / Self.blockSize
        defer { candidate = found }
        // Twice in a row, or once without any doubt while there is little to lose.
        let clear = blocksWithMusic < 200 && peak.prominence > 12
        guard found != delayBlocks, candidate == found || clear else { return }
        if let current = delayBlocks {
            // One block later is still well inside the filter: moving it would gain nothing.
            guard found < current || found > current + 1 else { return }
        }
        startLearning(delay: found)
    }

    /// The lag, in samples, where the whitened correlation stands out; nil when none does.
    private func correlationPeak() -> (lag: Int, prominence: Float)? {
        let bins = Self.bins, block = Self.blockSize
        var floorPower: Float = 0
        for bin in 0..<bins { floorPower += referencePower[bin] * microphonePower[bin] }
        floorPower = 1e-4 * floorPower / Float(bins) + 1e-20
        for bin in 0..<bins { gain[bin] = 1 / (referencePower[bin] * microphonePower[bin] + floorPower).squareRoot() }
        var best: Float = 0, bestLag = 0, energy: Float = 0
        for lag in 0..<Self.lagBlocks {
            let sum = cross[lag]
            vDSP_vmul(sum.real, 1, gain, 1, work[0].real, 1, vDSP_Length(bins))
            vDSP_vmul(sum.imaginary, 1, gain, 1, work[0].imaginary, 1, vDSP_Length(bins))
            inverse(work[0])
            var top: Float = 0, index: vDSP_Length = 0, sumOfSquares: Float = 0
            vDSP_maxmgvi(time, 1, &top, &index, vDSP_Length(block))
            vDSP_svesq(time, 1, &sumOfSquares, vDSP_Length(block))
            energy += sumOfSquares
            if top > best {
                best = top
                bestLag = lag * block + Int(index)
            }
        }
        let typical = (energy / Float(Self.lagBlocks * block)).squareRoot()
        return best > 7 * typical ? (bestLag, best / typical) : nil
    }

    /// Starts from an empty room, or from what the filter already knew placed at the new delay. The doubt about it
    /// comes from how loud the microphone is next to the reference.
    private func startLearning(delay: Int) {
        moveWeights(by: delay - (delayBlocks ?? delay))
        delayBlocks = delay
        blocksLearned = 0
        var microphoneSum: Float = 0, referenceSum: Float = 0
        vDSP_sve(microphonePower, 1, &microphoneSum, vDSP_Length(Self.bins))
        vDSP_sve(referencePower, 1, &referenceSum, vDSP_Length(Self.bins))
        // The microphone's window is half zeros: twice its power.
        let room = Self.firstDoubt * 2 * microphoneSum / max(referenceSum, 1e-12)
        for index in 0..<Self.channels * Self.partitions {
            // A room decays: later partitions are expected to be smaller.
            var expected = room * pow(Self.doubtFall, Float(index % Self.partitions))
            vDSP_vfill(&expected, uncertainty + index * Self.bins, 1, vDSP_Length(Self.bins))
        }
        vDSP_vclr(errorPower, 1, vDSP_Length(Self.bins))
        detector.startOver()
    }

    private func moveWeights(by shift: Int) {
        guard shift != 0 else { return }
        let bytes = Self.bins * MemoryLayout<Float>.size
        for channel in 0..<Self.channels {
            for step in 0..<Self.partitions {
                // In the order that never overwrites what is still to be moved.
                let partition = shift > 0 ? step : Self.partitions - 1 - step
                let target = weights[channel * Self.partitions + partition]
                if (0..<Self.partitions).contains(partition + shift) {
                    let source = weights[channel * Self.partitions + partition + shift]
                    memcpy(target.real, source.real, bytes)
                    memcpy(target.imaginary, source.imaginary, bytes)
                } else {
                    target.clear()
                }
            }
        }
    }

    // MARK: - Learning

    /// Power of the error that comes from what is not known yet about the room.
    private func predictError(delay: Int) {
        let bins = vDSP_Length(Self.bins)
        vDSP_vclr(predicted, 1, bins)
        for index in 0..<Self.channels * Self.partitions {
            historySpectrum(index, delay: delay).squaredMagnitudes(into: scratch)
            vDSP_vma(scratch, 1, uncertainty + index * Self.bins, 1, predicted, 1, predicted, 1, bins)
        }
        // Half of the error's window is zeros.
        var half: Float = 0.5
        vDSP_vsmul(predicted, 1, &half, predicted, 1, bins)
    }

    /// The first moments of music are few: go over them again with what is known now.
    private func learnAgain(delay: Int) {
        let block = Self.blockSize
        let available = min(blocksWithMusic, blocksHeard, Self.historyBlocks - Self.partitions - Self.lagBlocks) - 1
        guard available > 4 else { return }
        for lesson in 0..<Self.lessons {
            let ago = 1 + (blocksLearned * 7 + lesson * available / Self.lessons) % available
            echoSpectrum[0].clear()
            for index in 0..<Self.channels * Self.partitions {
                weights[index].multiply(historySpectrum(index, delay: delay + ago), addingTo: echoSpectrum[0])
            }
            inverse(echoSpectrum[0])
            let past = microphoneFrames + ((head - ago) & (Self.historyBlocks - 1)) * block
            vDSP_vsub(time + block, 1, past, 1, time + block, 1, vDSP_Length(block))
            transform(time + block, into: errorSpectrum[0])
            errorSpectrum[0].squaredMagnitudes(into: power)
            predictError(delay: delay + ago)
            learn(delay: delay + ago, again: true)
        }
    }

    /// The Kalman update, one gain per bin and partition. `power` and `predicted` are this block's.
    private func learn(delay: Int, again: Bool = false) {
        let bins = Self.bins, length = vDSP_Length(bins)
        var keep = Self.noiseMemory, fresh = 1 - Self.noiseMemory
        if !again { vDSP_vsmsma(errorPower, 1, &keep, power, 1, &fresh, errorPower, 1, length) }
        // The error itself is the measurement noise: voice, room noise and what the filter cannot model.
        for bin in 0..<bins { gain[bin] = 1 / (predicted[bin] + max(errorPower[bin], Self.sudden * power[bin]) + 1e-9) }

        let drift = Self.roomDrift
        for index in 0..<Self.channels * Self.partitions {
            let reference = historySpectrum(index, delay: delay)
            let weight = weights[index]
            let doubt = uncertainty + index * bins
            // step = P / S; update = step * conj(X) * E, kept to the first half of the window.
            vDSP_vmul(doubt, 1, gain, 1, scratch, 1, length)
            work[0].clear()
            reference.conjugateMultiply(errorSpectrum[0], scale: 1, addingTo: work[0])
            vDSP_vmul(work[0].real, 1, scratch, 1, work[0].real, 1, length)
            vDSP_vmul(work[0].imaginary, 1, scratch, 1, work[0].imaginary, 1, length)
            inverse(work[0])
            vDSP_vclr(time + Self.blockSize, 1, vDSP_Length(Self.blockSize))
            forward(into: work[0])
            vDSP_vadd(weight.real, 1, work[0].real, 1, weight.real, 1, length)
            vDSP_vadd(weight.imaginary, 1, work[0].imaginary, 1, weight.imaginary, 1, length)
            // The same block twice says nothing new about how sure the filter is.
            if again { continue }
            // P = (1 - step * |X|² / 2) * P + drift * |W|²
            for bin in 0..<bins {
                let x = reference.real[bin] * reference.real[bin] + reference.imaginary[bin] * reference.imaginary[bin]
                let w = weight.real[bin] * weight.real[bin] + weight.imaginary[bin] * weight.imaginary[bin]
                doubt[bin] = (1 - 0.5 * scratch[bin] * x) * doubt[bin] + drift * w
            }
        }
    }

    // MARK: - Transforms

    /// The spectrum of one block after a block of zeros.
    private func transform(_ samples: UnsafePointer<Float>, into spectrum: Spectrum) {
        let block = Self.blockSize
        // `samples` may be the second half of `time` itself.
        memmove(time + block, samples, block * MemoryLayout<Float>.size)
        vDSP_vclr(time, 1, vDSP_Length(block))
        forward(into: spectrum)
    }

    /// Spectrum of `time`, with bin 0 and the last bin unpacked.
    private func forward(into spectrum: Spectrum) {
        let half = Self.blockSize
        var split = DSPSplitComplex(realp: packed, imagp: packed + half)
        time.withMemoryRebound(to: DSPComplex.self, capacity: half) {
            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
        }
        if let setup { vDSP_fft_zrip(setup, &split, 1, Self.log2Size, FFTDirection(kFFTDirection_Forward)) }
        var scale: Float = 0.5
        vDSP_vsmul(packed, 1, &scale, spectrum.real, 1, vDSP_Length(half))
        vDSP_vsmul(packed + half, 1, &scale, spectrum.imaginary, 1, vDSP_Length(half))
        spectrum.real[half] = spectrum.imaginary[0]
        spectrum.imaginary[0] = 0
        spectrum.imaginary[half] = 0
    }

    /// The samples of `spectrum`, into `time`.
    private func inverse(_ spectrum: Spectrum) {
        let half = Self.blockSize
        var scale = 1 / Float(Self.fftSize)
        vDSP_vsmul(spectrum.real, 1, &scale, packed, 1, vDSP_Length(half))
        vDSP_vsmul(spectrum.imaginary, 1, &scale, packed + half, 1, vDSP_Length(half))
        packed[half] = spectrum.real[half] * scale
        var split = DSPSplitComplex(realp: packed, imagp: packed + half)
        if let setup { vDSP_fft_zrip(setup, &split, 1, Self.log2Size, FFTDirection(kFFTDirection_Inverse)) }
        time.withMemoryRebound(to: DSPComplex.self, capacity: half) {
            vDSP_ztoc(&split, 1, $0, 2, vDSP_Length(half))
        }
    }

    // MARK: - Spectra

    /// One spectrum of `bins` values, in memory the canceller owns.
    private struct Spectrum {
        let real: UnsafeMutablePointer<Float>
        let imaginary: UnsafeMutablePointer<Float>

        private var length: vDSP_Length { vDSP_Length(EchoCanceller.bins) }

        func clear() {
            vDSP_vclr(real, 1, length)
            vDSP_vclr(imaginary, 1, length)
        }

        func squaredMagnitudes(into power: UnsafeMutablePointer<Float>) {
            var split = DSPSplitComplex(realp: real, imagp: imaginary)
            vDSP_zvmags(&split, 1, power, 1, length)
        }

        /// sum += self * other
        func multiply(_ other: Spectrum, addingTo sum: Spectrum) {
            var a = DSPSplitComplex(realp: real, imagp: imaginary)
            var b = DSPSplitComplex(realp: other.real, imagp: other.imaginary)
            var c = DSPSplitComplex(realp: sum.real, imagp: sum.imaginary)
            var d = c
            vDSP_zvma(&a, 1, &b, 1, &c, 1, &d, 1, length)
        }

        /// sum += scale * conj(self) * other
        func conjugateMultiply(_ other: Spectrum, scale: Float, addingTo sum: Spectrum) {
            for bin in 0..<EchoCanceller.bins {
                let a = real[bin], b = imaginary[bin], c = other.real[bin], d = other.imaginary[bin]
                sum.real[bin] += scale * (a * c + b * d)
                sum.imaginary[bin] += scale * (a * d - b * c)
            }
        }
    }

    private struct Spectra {
        let real: UnsafeMutablePointer<Float>
        let imaginary: UnsafeMutablePointer<Float>

        subscript(index: Int) -> Spectrum {
            Spectrum(real: real + index * EchoCanceller.bins, imaginary: imaginary + index * EchoCanceller.bins)
        }
    }
}

/// Whether what is left in the microphone is more than the rest of the music and the noise of the room.
///
/// The band where voices live is split in a few bands. In each one, the usual proportion between what is left and
/// the estimated echo is learned (it stays low while only the music plays, with or without a singer), and so is the
/// noise. A person speaking puts most bands above both.
struct VoiceOverMusic {
    /// Edges, in bins of 31.25 Hz: 190 Hz to 5 kHz.
    private static let edges = [6, 10, 15, 21, 28, 37, 48, 62, 80, 104, 160]
    private static let bands = edges.count - 1

    private var usualRest: SIMD16<Float> = .init(repeating: 1)
    private var noise: SIMD16<Float> = .init(repeating: 1e-3)
    private var echoTail: SIMD16<Float> = .zero
    private var rest: SIMD16<Float> = .zero
    private var above = 0
    private var hangover = 0
    /// Mean excess over the bands in the last block, in dB (the bench reads it).
    private(set) var excess: Float = 0

    /// Per band: what is usually left in the quiet moments, the reference and its ring, and the slow means of the
    /// two levels, in decibels.
    private var floor: SIMD16<Float> = .init(repeating: 1e-3)
    private var reference: SIMD16<Float> = .zero
    private var referenceTail: SIMD16<Float> = .zero
    private var restMean: SIMD16<Float> = .zero
    private var referenceMean: SIMD16<Float> = .zero

    /// Compares what ``judge(left:echo:doubt:playing:)`` just saw with the reference of the same moment.
    mutating func trace(reference power: UnsafePointer<Float>) -> EchoCanceller.VoiceTrace {
        var trace = EchoCanceller.VoiceTrace()
        // About 0.4 s: slower than the syllables, faster than the phrases of a song.
        let pace: Float = 1.0 / 24
        for band in 0..<Self.bands {
            let start = Self.edges[band], count = Self.edges[band + 1] - start
            var now: Float = 0
            vDSP_meanv(power + start, 1, &now, vDSP_Length(count))
            reference[band] = 0.5 * reference[band] + 0.5 * now
            referenceTail[band] = max(reference[band], 0.8 * referenceTail[band])
            // Fast down, slow up (1.6 dB per second): it follows the quiet moments.
            floor[band] = rest[band] < floor[band] ? 0.7 * floor[band] + 0.3 * rest[band] : floor[band] * 1.006
            trace.loudness += min(20, max(-5, 10 * log10((rest[band] + 1e-9) / (floor[band] + 1e-9)))) / Float(Self.bands)
            let restSwing = 10 * log10(rest[band] + floor[band] + 1e-9) - restMean[band]
            let referenceSwing = 10 * log10(referenceTail[band] + 1e-4) - referenceMean[band]
            restMean[band] += pace * restSwing
            referenceMean[band] += pace * referenceSwing
            trace.restSwing += restSwing * restSwing
            trace.referenceSwing += referenceSwing * referenceSwing
            trace.commonSwing += restSwing * referenceSwing
        }
        return trace
    }

    /// The room is being learned again.
    mutating func startOver() {
        usualRest = .init(repeating: 1)
    }

    mutating func judge(left power: UnsafePointer<Float>, echo: UnsafePointer<Float>?, doubt: UnsafePointer<Float>?,
                        playing: Bool) -> Bool {
        var total: Float = 0
        let known = echo != nil || !playing
        for band in 0..<Self.bands {
            let start = Self.edges[band], count = Self.edges[band + 1] - start
            var now: Float = 0, music: Float = 0, unsure: Float = 0
            vDSP_meanv(power + start, 1, &now, vDSP_Length(count))
            if let echo { vDSP_meanv(echo + start, 1, &music, vDSP_Length(count)) }
            if let doubt { vDSP_meanv(doubt + start, 1, &unsure, vDSP_Length(count)) }
            rest[band] = 0.5 * rest[band] + 0.5 * now
            // The room rings after the filter's end: the echo is let go slowly.
            echoTail[band] = max(music, 0.8 * echoTail[band])
            let expected = usualRest[band] * echoTail[band] + unsure + noise[band]
            let ratio = 10 * log10((rest[band] + 1e-9) / (expected + 1e-9))
            total += min(max(ratio, -5), 20)

            // Slow up, fast down: both follow the quiet moments.
            if playing {
                let proportion = rest[band] / (echoTail[band] + 1e-9)
                let up: Float = hangover > 0 ? 1.0005 : 1.01
                usualRest[band] = proportion < usualRest[band]
                    ? 0.9 * usualRest[band] + 0.1 * proportion : min(1, usualRest[band] * up)
            } else {
                noise[band] = rest[band] < noise[band]
                    ? 0.8 * noise[band] + 0.2 * rest[band] : noise[band] * (hangover > 0 ? 1.001 : 1.01)
            }
        }
        excess = total / Float(Self.bands)
        above = known && excess > 7 ? above + 1 : 0
        if above >= 3 { hangover = 15 } else if hangover > 0 { hangover -= 1 }
        return hangover > 0
    }
}
