import Foundation
import Testing
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

/// Short synthetic signals: "music" is colored noise with its own part in each speaker, the room is a delay, a few
/// reflections and a tail, and the "voice" is a buzz with syllables.
@Suite("EchoCanceller")
struct EchoCancellerTests {
    private static let block = EchoCanceller.blockSize
    private static let rate = Int(EchoCanceller.sampleRate)

    private struct Noise {
        private var state: UInt64
        init(_ seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
        mutating func next() -> Float {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Float(state >> 40) / Float(1 << 23) - 1
        }
    }

    private struct Recording {
        var left: [Float]
        var right: [Float]
        var echo: [Float]
        var voice: [Float]
        var microphone: [Float]

        /// `voice`: seconds with somebody talking. `silent`: seconds with nothing playing.
        init(seconds: Double, delay: Int, voice spoken: Range<Double>? = nil, silent: Range<Double>? = nil,
             seed: UInt64 = 1) {
            let count = Int(seconds * Double(rate)) / block * block
            var noise = Noise(seed)
            left = [Float](repeating: 0, count: count)
            right = left
            var shared: Float = 0
            for i in 0..<count {
                shared = 0.7 * shared + 0.3 * noise.next()
                let own = (noise.next(), noise.next())
                if let silent, silent.contains(Double(i) / Double(rate)) { continue }
                left[i] = 0.25 * shared + 0.05 * own.0
                right[i] = 0.25 * shared + 0.05 * own.1
            }
            var tail = [(at: 0, left: Float(0.5), right: Float(0.4))]
            for step in 1..<60 {
                let size = 0.25 * exp(-Float(step) / 15)
                tail.append((at: step * 23, left: size * noise.next(), right: size * noise.next()))
            }
            // Sixty paths over every sample: through pointers, or making the room takes longer than the canceller does.
            let (one, other) = (left, right)
            var heard = [Float](repeating: 0, count: count)
            heard.withUnsafeMutableBufferPointer { heard in
                one.withUnsafeBufferPointer { one in
                    other.withUnsafeBufferPointer { other in
                        guard let heard = heard.baseAddress, let one = one.baseAddress, let other = other.baseAddress else { return }
                        for path in tail {
                            let late = delay + path.at
                            for from in 0..<max(count - late, 0) { heard[from + late] += path.left * one[from] + path.right * other[from] }
                        }
                    }
                }
            }
            echo = heard
            voice = [Float](repeating: 0, count: count)
            if let spoken {
                for i in 0..<count where spoken.contains(Double(i) / Double(rate)) {
                    let t = Float(i) / Float(rate)
                    let syllable = max(0, sin(2 * .pi * 4 * t))
                    for harmonic in 1...20 {
                        voice[i] += 0.03 * syllable * sin(2 * .pi * 140 * Float(harmonic) * t + Float(harmonic * harmonic))
                    }
                }
            }
            microphone = echo
            for i in 0..<count { microphone[i] += voice[i] + 0.0005 * noise.next() }
        }
    }

    private struct Result {
        var output: [Float]
        var reports: [EchoCanceller.Report]
    }

    private func run(_ canceller: EchoCanceller, _ recording: Recording, before: ((Int) -> Void)? = nil) -> Result {
        var output = [Float](repeating: 0, count: recording.microphone.count)
        var reports: [EchoCanceller.Report] = []
        for index in 0..<(recording.microphone.count / Self.block) {
            before?(index)
            let range = index * Self.block..<(index + 1) * Self.block
            var piece = [Float](repeating: 0, count: Self.block)
            reports.append(canceller.process(microphone: Array(recording.microphone[range]), left: Array(recording.left[range]),
                                             right: Array(recording.right[range]), output: &piece))
            output.replaceSubrange(range, with: piece)
        }
        return Result(output: output, reports: reports)
    }

    private func level(_ samples: [Float], _ seconds: Range<Double>) -> Float {
        // The recordings end on a whole block, a little before the last second.
        let part = samples[Int(seconds.lowerBound * Double(Self.rate))..<min(samples.count, Int(seconds.upperBound * Double(Self.rate)))]
        return (part.reduce(0) { $0 + $1 * $1 } / Float(part.count)).squareRoot()
    }

    /// How much of the music came out, in dB, whatever else is in the microphone.
    private func taken(_ recording: Recording, _ result: Result, _ seconds: Range<Double>) -> Float {
        let left = recording.echo.indices.map { result.output[$0] - (recording.microphone[$0] - recording.echo[$0]) }
        return 20 * log10(level(recording.echo, seconds) / max(level(left, seconds), 1e-9))
    }

    private func blocks(_ result: Result, _ seconds: Range<Double>) -> ArraySlice<EchoCanceller.Report> {
        let perSecond = EchoCanceller.sampleRate / Double(Self.block)
        return result.reports[Int(seconds.lowerBound * perSecond)..<min(result.reports.count, Int(seconds.upperBound * perSecond))]
    }

    @Test("Learns the room in a second and a half, wherever the echo falls in 300 ms", arguments: [0, 2_400, 4_700])
    func learnsAnyDelay(delay: Int) {
        let recording = Recording(seconds: 2, delay: delay)
        let result = run(EchoCanceller(), recording)
        #expect(taken(recording, result, 1.5..<2) > 15)
    }

    @Test("A voice over the music stays, and the room is still known after it")
    func keepsTheVoice() {
        let recording = Recording(seconds: 5, delay: 752, voice: 2..<4)
        let result = run(EchoCanceller(), recording)
        #expect(taken(recording, result, 2..<4) > 12)
        #expect(taken(recording, result, 4..<4.5) > 12)
        let changed = recording.voice.indices.map { result.output[$0] - recording.voice[$0] }
        #expect(level(changed, 2..<4) < 0.35 * level(recording.voice, 2..<4))
    }

    /// Next to nothing takes the whole way, and what it adds is too small to change a sample.
    @Test("A pause of zeros is what a pause of next to nothing is, sample by sample, while it lasts and after it",
          arguments: [1e-30, Float.leastNonzeroMagnitude])
    func zerosTakeAShorterWayToTheSamePlace(almost: Float) {
        let zeros = Recording(seconds: 6, delay: 752, voice: 2.5..<3.5, silent: 2..<4)
        var faint = zeros
        for index in faint.left.indices where faint.left[index] == 0 && faint.right[index] == 0 {
            (faint.left[index], faint.right[index]) = (almost, -almost)
        }
        // In the pause the volume changes, and the microphone closes for some blocks.
        func result(_ recording: Recording, pause: Float) -> Result {
            let canceller = EchoCanceller(), played = [Float](repeating: pause, count: Self.block)
            return run(canceller, recording) { index in
                if index == 170 { canceller.outputGainChanged(by: 0.5) }
                if index == 200 { for _ in 0..<3 { canceller.playedUnheard(left: played, right: played) } }
            }
        }
        let short = result(zeros, pause: 0), whole = result(faint, pause: almost)
        #expect(short.output == whole.output)
        #expect(short.reports == whole.reports)
    }

    @Test("Says somebody is speaking only when there is a voice")
    func noticesTheVoice() {
        let result = run(EchoCanceller(), Recording(seconds: 5, delay: 752, voice: 3..<5))
        #expect(!blocks(result, 0..<3).contains { $0.personSpeaking })
        #expect(blocks(result, 3..<3.5).contains { $0.personSpeaking })
        #expect(blocks(result, 3.5..<5).count { $0.personSpeaking } > 70)
    }

    @Test("With nothing playing the microphone passes untouched")
    func nothingPlaying() {
        let recording = Recording(seconds: 1, delay: 0, voice: 0.5..<1, silent: 0..<1)
        let result = run(EchoCanceller(), recording)
        #expect(result.output == recording.microphone)
        #expect(result.reports.allSatisfy { $0.echo == 0 })
    }

    @Test("Remembers the room after a pause in the music")
    func remembersAfterSilence() {
        let recording = Recording(seconds: 5, delay: 752, silent: 2.5..<4)
        let result = run(EchoCanceller(), recording)
        #expect(taken(recording, result, 4.05..<4.2) > 15)
    }

    @Test("A known change of volume does not have to be learned again", arguments: [0.25, 1.6] as [Float])
    func volumeChange(factor: Float) {
        var recording = Recording(seconds: 3, delay: 752)
        let at = 2 * Self.rate / Self.block
        for i in (at * Self.block)..<recording.echo.count {
            recording.microphone[i] += (factor - 1) * recording.echo[i]
            recording.echo[i] *= factor
        }
        let told = EchoCanceller()
        let knows = run(told, recording) { if $0 == at { told.outputGainChanged(by: factor) } }
        let surprised = run(EchoCanceller(), recording)
        let after = 2.0..<2.1
        #expect(taken(recording, knows, after) > 15)
        #expect(taken(recording, knows, after) > taken(recording, surprised, after) + 6)
    }

    /// The microphone closes at 2 s and opens at 3 s, with the music going on.
    @Test func whatPlayedWhileTheMicrophoneWasClosedIsNotLeftInItsFirstAudio() {
        let recording = Recording(seconds: 4, delay: 752)
        func reopened(isTold: Bool) -> Float {
            let canceller = EchoCanceller(), block = Self.block, opens = 3 * Self.rate / block
            var output = [Float](repeating: 0, count: recording.microphone.count)
            for index in 0..<(recording.microphone.count / block) where index < 2 * Self.rate / block || index >= opens {
                func piece(_ samples: [Float], _ at: Int) -> [Float] { Array(samples[at * block..<(at + 1) * block]) }
                if index == opens, isTold {
                    for past in opens - EchoCanceller.pastBlocks..<opens {
                        canceller.playedUnheard(left: piece(recording.left, past), right: piece(recording.right, past))
                    }
                }
                var clean = [Float](repeating: 0, count: block)
                _ = canceller.process(microphone: piece(recording.microphone, index), left: piece(recording.left, index),
                                      right: piece(recording.right, index), output: &clean)
                output.replaceSubrange(index * block..<(index + 1) * block, with: clean)
            }
            return taken(recording, Result(output: output, reports: []), 3.02..<3.12)
        }
        #expect(reopened(isTold: true) > 15)
        #expect(reopened(isTold: true) > reopened(isTold: false) + 6)
    }

    @Test("reset starts from nothing, exactly like a new canceller")
    func resetForgets() {
        let used = EchoCanceller()
        _ = run(used, Recording(seconds: 2, delay: 2_400, voice: 1..<2, seed: 5))
        used.reset()
        let recording = Recording(seconds: 2, delay: 752)
        let again = run(used, recording), fresh = run(EchoCanceller(), recording)
        #expect(again.output == fresh.output)
        #expect(again.reports == fresh.reports)
    }

    /// With no memory for its transform it takes nothing out, and stops nothing: the app used to end there.
    @Test func withoutItsTransformTheMicrophoneGoesOnAsItCame() {
        let recording = Recording(seconds: 2, delay: 752), canceller = EchoCanceller(setup: nil)
        let silence = [Float](repeating: 0, count: Self.block)
        canceller.playedUnheard(left: silence, right: silence)
        let result = run(canceller, recording)
        #expect(result.output == Array(recording.microphone.prefix(result.output.count)))
        #expect(!result.reports.isEmpty && result.reports.allSatisfy { $0.personSpeaking && $0.echo == 0 }, "nobody can tell it from a voice")
    }

    @Test("An invalid sample does not stay in the filter")
    func invalidSample() {
        var recording = Recording(seconds: 3.5, delay: 752)
        recording.microphone[Self.rate] = .nan
        recording.left[Self.rate + 5_000] = .infinity
        let result = run(EchoCanceller(), recording)
        #expect(result.output.allSatisfy { $0.isFinite })
        #expect(taken(recording, result, 3..<3.5) > 15)
    }
}
