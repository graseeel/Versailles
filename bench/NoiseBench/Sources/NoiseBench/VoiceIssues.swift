import Foundation
import VersaillesCore
import VersaillesRuntime

enum VoiceIssues {
    private static let rate = SyntheticAudio.sampleRate
    private static let format = AudioFormat(
        sampleRate: Double(SyntheticAudio.sampleRate),
        channelCount: 1,
        encoding: .pcmInt16
    )

    static func run() -> String {
        var lines = ["issue,kind,adaptive_enabled,level_dbfs,realized_dbfs,duration_ms,minimum_ms,chunk_ms,offset_ms,started,ended,endpoint_after_end_ms"]
        for adaptiveEnabled in [false, true] {
            for level in [-32, -38] {
                for minimum in [150, 100] {
                    for chunk in BenchRunner.chunkValues {
                        for offset in stride(from: 0, to: chunk, by: 5) {
                            let result = measureTone(
                                levelDBFS: Double(level),
                                durationMS: 200,
                                minimumMS: minimum,
                                chunkMS: chunk,
                                offsetMS: offset,
                                adaptiveEnabled: adaptiveEnabled
                            )
                            lines.append(result)
                        }
                    }
                }
            }
            for duration in [20, 40, 100, 140, 200, 240] {
                for minimum in [150, 100] {
                    for chunk in BenchRunner.chunkValues {
                        for offset in stride(from: 0, to: chunk, by: 5) {
                            let result = measureTone(
                                levelDBFS: -20,
                                durationMS: duration,
                                minimumMS: minimum,
                                chunkMS: chunk,
                                offsetMS: offset,
                                kind: "short-noise",
                                adaptiveEnabled: adaptiveEnabled
                            )
                            lines.append(result)
                        }
                    }
                }
            }
            for chunk in BenchRunner.chunkValues {
                for offset in stride(from: 0, to: chunk, by: 5) {
                    let result = measureTone(
                        levelDBFS: -24,
                        durationMS: 600,
                        minimumMS: 150,
                        chunkMS: chunk,
                        offsetMS: offset,
                        kind: "chunk-latency",
                        adaptiveEnabled: adaptiveEnabled
                    )
                    lines.append(result)
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func measureTone(
        levelDBFS: Double,
        durationMS: Int,
        minimumMS: Int,
        chunkMS: Int,
        offsetMS: Int,
        kind: String = "short-word",
        adaptiveEnabled: Bool
    ) -> String {
        let totalMS = 2_500
        let startMS = 500 + offsetMS
        let endMS = startMS + durationMS
        let targetRMS = pow(10, levelDBFS / 20)
        let start = startMS * rate / 1_000
        let count = durationMS * rate / 1_000
        var random = IssueRandom(seed: UInt64(1_000 + durationMS * 100 + offsetMS + Int(-levelDBFS)))
        var samples: [Float] = []
        samples.reserveCapacity(rate * totalMS / 1_000)
        for _ in 0..<(rate * totalMS / 1_000) {
            samples.append(Float(random.nextBipolar()))
        }
        let backgroundRMS = sqrt(samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(samples.count))
        let backgroundScale = Float(pow(10, -50 / 20) / backgroundRMS)
        samples = samples.map { $0 * backgroundScale }
        var tone: [Float] = []
        tone.reserveCapacity(count)
        for index in 0..<count {
            let time = Double(index) / Double(rate)
            let envelope = min(1, Double(index) / Double(rate / 100), Double(count - 1 - index) / Double(rate / 100))
            let syllabic = 0.75 + 0.25 * sin(2 * Double.pi * 4 * time)
            let fundamental = sin(2 * Double.pi * 140 * time + 0.2)
            let second = 0.35 * sin(2 * Double.pi * 280 * time + 0.1)
            let third = 0.15 * sin(2 * Double.pi * 420 * time)
            tone.append(Float(envelope * syllabic * (fundamental + second + third) / 1.5))
        }
        let toneRMS = sqrt(tone.reduce(0.0) { $0 + Double($1 * $1) } / Double(tone.count))
        let scale = Float(targetRMS / toneRMS)
        for index in tone.indices {
            samples[start + index] += tone[index] * scale
        }
        let realizedRMS = sqrt(samples[start..<(start + count)].reduce(0.0) { $0 + Double($1 * $1) } / Double(count))
        let realizedDBFS = 20 * log10(realizedRMS)
        let configuration = VoiceEndpointingConfiguration(
            adaptiveNoiseFloorEnabled: adaptiveEnabled,
            minimumSpeechDuration: .milliseconds(minimumMS)
        )
        var detector = VoiceEndpointingDetector(configuration: configuration)
        var started = false
        var endpoint: UInt64?
        for chunk in chunks(of: samples, chunkMS: chunkMS) {
            guard let event = detector.ingest(chunk) else { continue }
            switch event {
            case .userSpeechStarted:
                started = true
            case .endpointReached(let hostTimeNanos):
                endpoint = hostTimeNanos
            }
        }
        let endNanos = UInt64(endMS) * 1_000_000
        let delay = endpoint.map { String(Double(Int64($0) - Int64(endNanos)) / 1_000_000) } ?? ""
        return [
            kind == "short-noise" ? "#28-ruido" : kind == "chunk-latency" ? "#30" : "#28-palavra",
            kind,
            adaptiveEnabled ? "1" : "0",
            String(levelDBFS),
            String(realizedDBFS),
            String(durationMS),
            String(minimumMS),
            String(chunkMS),
            String(offsetMS),
            started ? "1" : "0",
            endpoint == nil ? "0" : "1",
            delay,
        ].joined(separator: ",")
    }

    private static func chunks(of samples: [Float], chunkMS: Int) -> [AudioChunk] {
        let framesPerChunk = chunkMS * rate / 1_000
        return stride(from: 0, to: samples.count, by: framesPerChunk).map { start in
            let end = min(start + framesPerChunk, samples.count)
            var data = Data(capacity: (end - start) * 2)
            for sample in samples[start..<end] {
                var value = Int16((max(-1, min(1, sample)) * 32_767).rounded()).littleEndian
                data.append(Data(bytes: &value, count: 2))
            }
            return AudioChunk(
                format: format,
                data: data,
                hostTimeNanos: UInt64(end) * 1_000_000_000 / UInt64(rate)
            )
        }
    }
}

private struct IssueRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func nextBipolar() -> Double {
        state ^= state >> 12
        state ^= state << 25
        state ^= state >> 27
        let value = state &* 2_685_821_657_736_338_717
        return Double(value >> 40) / 16_777_216.0 * 2 - 1
    }
}
