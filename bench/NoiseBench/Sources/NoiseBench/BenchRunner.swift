import Foundation
import VersaillesCore
import VersaillesRuntime

struct Measurement: Sendable {
    let noise: NoiseKind
    let requestedSNRDB: Double
    let measuredSNRDB: Double
    let utterance: UtteranceKind
    let repetition: Int
    let chunkMS: Int
    let hasSpeech: Bool
    let started: Bool
    let falseStart: Bool
    let ended: Bool
    let cutSpeech: Bool
    let endpointAfterSpeechMS: Double?
    let clippedSamples: Int
}

struct Cell: Sendable {
    let noise: NoiseKind
    let requestedSNRDB: Double
    let measuredSNRDB: Double
    let chunkMS: Int
    let runs: Int
    let controlRuns: Int
    let started: Int
    let earlyStart: Int
    let falseStart: Int
    let ended: Int
    let cutSpeech: Int
    let endpointDelaysMS: [Double]
    let clippedSamples: Int

    var endpointMedianMS: Double? {
        median(of: endpointDelaysMS)
    }
}

enum BenchRunner {
    static let snrValues = [30.0, 20, 10, 5, 0]
    static let chunkValues = [20, 100, 400]

    static func run(configuration: VoiceEndpointingConfiguration = .default) -> [Measurement] {
        var measurements: [Measurement] = []
        for noise in NoiseKind.allCases {
            for snr in snrValues {
                for utteranceKind in UtteranceKind.allCases {
                    let utterance = SyntheticAudio.utterance(utteranceKind)
                    for repetition in 0..<8 {
                        let generated = SyntheticAudio.generate(
                            utterance: utterance,
                            noise: noise,
                            snrDB: snr,
                            seed: seed(noise: noise, snr: snr, utterance: utteranceKind, repetition: repetition)
                        )
                        for chunkMS in chunkValues {
                            measurements.append(measure(
                                generated: generated,
                                utterance: utterance,
                                noise: noise,
                                snr: snr,
                                repetition: repetition,
                                chunkMS: chunkMS,
                                configuration: configuration
                            ))
                            measurements.append(measureNoiseOnly(
                                generated: generated,
                                noise: noise,
                                snr: snr,
                                repetition: repetition,
                                chunkMS: chunkMS,
                                configuration: configuration
                            ))
                        }
                    }
                }
            }
        }
        return measurements
    }

    static func cells(from measurements: [Measurement]) -> [Cell] {
        var cells: [Cell] = []
        for noise in NoiseKind.allCases {
            for snr in snrValues {
                for chunkMS in chunkValues {
                    let selected = measurements.filter {
                        $0.noise == noise && $0.requestedSNRDB == snr &&
                            $0.chunkMS == chunkMS && $0.hasSpeech
                    }
                    let controls = measurements.filter {
                        $0.noise == noise && $0.requestedSNRDB == snr &&
                            $0.chunkMS == chunkMS && !$0.hasSpeech
                    }
                    cells.append(Cell(
                        noise: noise,
                        requestedSNRDB: snr,
                        measuredSNRDB: selected.map(\.measuredSNRDB).average,
                        chunkMS: chunkMS,
                        runs: selected.count,
                        controlRuns: controls.count,
                        started: selected.filter(\.started).count,
                        earlyStart: selected.filter(\.falseStart).count,
                        falseStart: controls.filter(\.falseStart).count,
                        ended: selected.filter(\.ended).count,
                        cutSpeech: selected.filter(\.cutSpeech).count,
                        endpointDelaysMS: selected.compactMap(\.endpointAfterSpeechMS),
                        clippedSamples: (selected + controls).map(\.clippedSamples).max() ?? 0
                    ))
                }
            }
        }
        return cells
    }

    private static func measure(
        generated: GeneratedAudio,
        utterance: SampledUtterance,
        noise: NoiseKind,
        snr: Double,
        repetition: Int,
        chunkMS: Int,
        configuration: VoiceEndpointingConfiguration
    ) -> Measurement {
        let outcome = feed(SyntheticAudio.chunks(of: generated.speechMix, chunkMS: chunkMS), configuration: configuration)
        let cutSpeech = outcome.endpointNanos.map { $0 < utterance.endNanos } ?? false
        return Measurement(
            noise: noise,
            requestedSNRDB: snr,
            measuredSNRDB: generated.measuredSNRDB,
            utterance: utterance.kind,
            repetition: repetition,
            chunkMS: chunkMS,
            hasSpeech: true,
            started: outcome.started,
            falseStart: outcome.startNanos.map { $0 < utterance.startNanos } ?? false,
            ended: outcome.endpointNanos != nil,
            cutSpeech: cutSpeech,
            endpointAfterSpeechMS: outcome.endpointNanos.map { nanos in
                millis(nanos, subtracting: utterance.endNanos)
            },
            clippedSamples: generated.clippedSamples
        )
    }

    private static func measureNoiseOnly(
        generated: GeneratedAudio,
        noise: NoiseKind,
        snr: Double,
        repetition: Int,
        chunkMS: Int,
        configuration: VoiceEndpointingConfiguration
    ) -> Measurement {
        let outcome = feed(SyntheticAudio.chunks(of: generated.noiseOnly, chunkMS: chunkMS), configuration: configuration)
        return Measurement(
            noise: noise,
            requestedSNRDB: snr,
            measuredSNRDB: generated.measuredSNRDB,
            utterance: utterancePlaceholder,
            repetition: repetition,
            chunkMS: chunkMS,
            hasSpeech: false,
            started: outcome.started,
            falseStart: outcome.started,
            ended: outcome.endpointNanos != nil,
            cutSpeech: false,
            endpointAfterSpeechMS: nil,
            clippedSamples: generated.clippedSamples
        )
    }

    private static let utterancePlaceholder = UtteranceKind.short

    private static func feed(_ chunks: [AudioChunk], configuration: VoiceEndpointingConfiguration) -> (
        started: Bool,
        startNanos: UInt64?,
        endpointNanos: UInt64?
    ) {
        var detector = VoiceEndpointingDetector(configuration: configuration)
        var started = false
        var startNanos: UInt64?
        var endpointNanos: UInt64?
        for chunk in chunks {
            guard let event = detector.ingest(chunk) else { continue }
            switch event {
            case .userSpeechStarted(let hostTimeNanos):
                started = true
                startNanos = hostTimeNanos
            case .endpointReached(let hostTimeNanos):
                endpointNanos = hostTimeNanos
            }
        }
        return (started, startNanos, endpointNanos)
    }

    private static func seed(
        noise: NoiseKind,
        snr: Double,
        utterance: UtteranceKind,
        repetition: Int
    ) -> UInt64 {
        let noisePart: UInt64 = noise == .white ? 0 : 1
        let snrPart = UInt64(Int(snr))
        let utterancePart: UInt64
        switch utterance {
        case .short: utterancePart = 0
        case .phrase: utterancePart = 1
        case .twoPart: utterancePart = 2
        }
        // Pack the fixed-range inputs before mixing so distinct conditions cannot
        // collide through addition. SplitMix64 then decorrelates the noise seeds.
        var value = noisePart | (snrPart << 1) | (utterancePart << 8) | (UInt64(repetition) << 16)
        value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
        value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
        return value ^ (value >> 31)
    }

    private static func millis(_ value: UInt64, subtracting origin: UInt64) -> Double {
        let difference = Int64(value) - Int64(origin)
        return Double(difference) / 1_000_000
    }
}

extension Sequence where Element == Double {
    var average: Double {
        let values = Array(self)
        guard !values.isEmpty else { return .nan }
        return values.reduce(0, +) / Double(values.count)
    }
}

func median(of values: [Double]) -> Double? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    let middle = sorted.count / 2
    if sorted.count.isMultiple(of: 2) {
        return (sorted[middle - 1] + sorted[middle]) / 2
    }
    return sorted[middle]
}
