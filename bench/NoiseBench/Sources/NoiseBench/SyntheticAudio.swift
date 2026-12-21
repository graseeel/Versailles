import Foundation
import VersaillesCore

enum NoiseKind: String, CaseIterable, Sendable {
    case white
    case pink

    var label: String {
        switch self {
        case .white: "branco"
        case .pink: "rosa"
        }
    }
}

enum UtteranceKind: String, CaseIterable, Sendable {
    case short
    case phrase
    case twoPart

    var durationMS: Int {
        switch self {
        case .short: 600
        case .phrase: 1_400
        case .twoPart: 1_000
        }
    }
}

struct SampledUtterance: Sendable {
    let kind: UtteranceKind
    let samples: [Float]
    let activeRanges: [Range<Int>]
    let startFrame: Int
    let endFrame: Int

    func hostTimeNanos(frame: Int) -> UInt64 {
        UInt64(frame) * 1_000_000_000 / UInt64(SyntheticAudio.sampleRate)
    }

    var startNanos: UInt64 { hostTimeNanos(frame: startFrame) }
    var endNanos: UInt64 { hostTimeNanos(frame: endFrame) }
}

struct GeneratedAudio: Sendable {
    let speechMix: [Float]
    let noiseOnly: [Float]
    let measuredSNRDB: Double
    let clippedSamples: Int
}

/// Deterministic synthetic PCM source. Speech is an energy surrogate, not an
/// intelligible recording; no audio files or platform frameworks are used.
enum SyntheticAudio {
    static let sampleRate = 16_000
    static let preRollMS = 800
    static let totalMS = 4_400
    static let speechRMS = 0.0625

    private static var totalFrames: Int { sampleRate * totalMS / 1_000 }
    private static var preRollFrames: Int { sampleRate * preRollMS / 1_000 }

    static func utterance(_ kind: UtteranceKind) -> SampledUtterance {
        var local: [Float] = []
        var activeRanges: [Range<Int>] = []

        func appendSilence(ms: Int) {
            local.append(contentsOf: repeatElement(Float(0), count: frames(ms)))
        }

        func appendVoiced(ms: Int, frequency: Double, phase: Double) {
            let start = local.count
            let count = frames(ms)
            let fadeFrames = max(1, frames(30))
            for index in 0..<count {
                let time = Double(index) / Double(sampleRate)
                let fadeIn = Double(index) / Double(fadeFrames)
                let fadeOut = Double(count - 1 - index) / Double(fadeFrames)
                let envelope = min(1, fadeIn, fadeOut)
                let syllabic = 0.75 + 0.25 * sin(2 * Double.pi * 4 * time)
                let fundamental = sin(2 * Double.pi * frequency * time + phase)
                let second = 0.35 * sin(2 * Double.pi * frequency * 2 * time + phase / 2)
                let third = 0.15 * sin(2 * Double.pi * frequency * 3 * time)
                local.append(Float(envelope * syllabic * (fundamental + second + third) / 1.5))
            }
            activeRanges.append(start..<local.count)
        }

        switch kind {
        case .short:
            appendVoiced(ms: 600, frequency: 130, phase: 0.2)
        case .phrase:
            appendVoiced(ms: 300, frequency: 140, phase: 0.1)
            appendSilence(ms: 80)
            appendVoiced(ms: 360, frequency: 165, phase: 0.7)
            appendSilence(ms: 100)
            appendVoiced(ms: 560, frequency: 125, phase: 1.1)
        case .twoPart:
            appendVoiced(ms: 400, frequency: 150, phase: 0.4)
            appendSilence(ms: 200)
            appendVoiced(ms: 400, frequency: 175, phase: 0.9)
        }

        precondition(local.count == frames(kind.durationMS))
        let scale = Float(Self.speechRMS / rms(of: local, ranges: activeRanges))
        for range in activeRanges {
            for index in range {
                local[index] *= scale
            }
        }

        var samples = [Float](repeating: 0, count: totalFrames)
        for index in local.indices {
            samples[preRollFrames + index] = local[index]
        }
        let shiftedRanges = activeRanges.map {
            (preRollFrames + $0.lowerBound)..<(preRollFrames + $0.upperBound)
        }
        return SampledUtterance(
            kind: kind,
            samples: samples,
            activeRanges: shiftedRanges,
            startFrame: preRollFrames,
            endFrame: preRollFrames + local.count
        )
    }

    static func generate(
        utterance: SampledUtterance,
        noise: NoiseKind,
        snrDB: Double,
        seed: UInt64
    ) -> GeneratedAudio {
        var random = SeededRandom(seed: seed)
        var pink = PinkFilter()
        var noiseSamples: [Float] = []
        noiseSamples.reserveCapacity(totalFrames)
        for _ in 0..<totalFrames {
            let white = Float(random.nextBipolar())
            noiseSamples.append(noise == .white ? white : pink.next(white))
        }

        let noiseRMS = rms(of: noiseSamples, ranges: utterance.activeRanges)
        let targetNoiseRMS = Self.speechRMS / pow(10, snrDB / 20)
        let scale = Float(targetNoiseRMS / noiseRMS)
        for index in noiseSamples.indices {
            noiseSamples[index] *= scale
        }

        var speechMix = utterance.samples
        for index in speechMix.indices {
            speechMix[index] += noiseSamples[index]
        }
        let pcmSpeech = quantized(utterance.samples)
        let pcmNoise = quantized(noiseSamples)
        let realizedSpeechRMS = rms(of: pcmSpeech, ranges: utterance.activeRanges)
        let realizedNoiseRMS = rms(of: pcmNoise, ranges: utterance.activeRanges)
        let measuredSNR = 20 * log10(realizedSpeechRMS / realizedNoiseRMS)
        let clippedSamples = speechMix.reduce(into: 0) { count, sample in
            if abs(sample) > 1 { count += 1 }
        } + noiseSamples.reduce(into: 0) { count, sample in
            if abs(sample) > 1 { count += 1 }
        }
        return GeneratedAudio(
            speechMix: speechMix,
            noiseOnly: noiseSamples,
            measuredSNRDB: measuredSNR,
            clippedSamples: clippedSamples
        )
    }

    static func quantized(_ samples: [Float]) -> [Float] {
        samples.map { sample in
            let clipped = max(-1, min(1, sample))
            return Float(Int16((clipped * 32_767).rounded())) / 32_767
        }
    }

    static func chunks(of samples: [Float], chunkMS: Int) -> [AudioChunk] {
        let format = AudioFormat(
            sampleRate: Double(sampleRate),
            channelCount: 1,
            encoding: .pcmInt16
        )
        let framesPerChunk = frames(chunkMS)
        return stride(from: 0, to: samples.count, by: framesPerChunk).map { start in
            let end = min(start + framesPerChunk, samples.count)
            var data = Data(capacity: (end - start) * 2)
            for sample in quantized(Array(samples[start..<end])) {
                var value = Int16((sample * 32_767).rounded()).littleEndian
                data.append(Data(bytes: &value, count: 2))
            }
            return AudioChunk(
                format: format,
                data: data,
                hostTimeNanos: UInt64(end) * 1_000_000_000 / UInt64(sampleRate)
            )
        }
    }

    static func frames(_ milliseconds: Int) -> Int {
        sampleRate * milliseconds / 1_000
    }

    static func rms(of samples: [Float], ranges: [Range<Int>]) -> Double {
        var sumSquares = 0.0
        var count = 0
        for range in ranges {
            for index in range {
                let sample = Double(samples[index])
                sumSquares += sample * sample
                count += 1
            }
        }
        precondition(count > 0)
        return sqrt(sumSquares / Double(count))
    }
}

private struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed == 0 ? 0x4D595DF4D0F33173 : seed
    }

    mutating func nextBipolar() -> Double {
        state ^= state >> 12
        state ^= state << 25
        state ^= state >> 27
        let value = state &* 2_685_821_657_736_338_717
        return Double(value >> 40) / 16_777_216.0 * 2 - 1
    }
}

/// Paul Kellet's refined pink-noise filter, used only to shape the deterministic
/// white source. The resulting signal is normalized to the requested SNR.
private struct PinkFilter {
    private var b0 = 0.0
    private var b1 = 0.0
    private var b2 = 0.0
    private var b3 = 0.0
    private var b4 = 0.0
    private var b5 = 0.0
    private var b6 = 0.0

    mutating func next(_ white: Float) -> Float {
        let input = Double(white)
        b0 = 0.99886 * b0 + input * 0.0555179
        b1 = 0.99332 * b1 + input * 0.0750759
        b2 = 0.96900 * b2 + input * 0.1538520
        b3 = 0.86650 * b3 + input * 0.3104856
        b4 = 0.55000 * b4 + input * 0.5329522
        b5 = -0.7616 * b5 - input * 0.0168980
        let output = b0 + b1 + b2 + b3 + b4 + b5 + b6 + input * 0.5362
        b6 = input * 0.115926
        return Float(output * 0.11)
    }
}
