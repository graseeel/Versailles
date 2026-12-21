import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime

// MARK: - Fixtures
//
// Audio is built from real 10 ms PCM16 chunks whose host timestamps match the
// payload size, so every duration below is physical audio time, not a number
// the test invented for the detector.

private let fixtureFormat = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
private let chunkMillis = 10

/// `durationMillis` of constant-amplitude audio starting at `startMillis`.
/// Each chunk is stamped with the host time at which it *ends*.
private func audio(amplitude: Int16, from startMillis: Int, for durationMillis: Int) -> [AudioChunk] {
    let samplesPerChunk = Int(fixtureFormat.sampleRate) * chunkMillis / 1_000
    var payload = Data(capacity: samplesPerChunk * 2)
    for _ in 0..<samplesPerChunk {
        var value = amplitude.littleEndian
        payload.append(Data(bytes: &value, count: 2))
    }
    return stride(from: startMillis, to: startMillis + durationMillis, by: chunkMillis).map { chunkStart in
        AudioChunk(
            format: fixtureFormat,
            data: payload,
            hostTimeNanos: UInt64(chunkStart + chunkMillis) * 1_000_000
        )
    }
}

/// Speech-level audio (RMS about 0.37, far above the 0.02 noise floor).
private func voice(from startMillis: Int, for durationMillis: Int) -> [AudioChunk] {
    audio(amplitude: 12_000, from: startMillis, for: durationMillis)
}

/// Digital silence.
private func quiet(from startMillis: Int, for durationMillis: Int) -> [AudioChunk] {
    audio(amplitude: 0, from: startMillis, for: durationMillis)
}

/// One continuous stream cut into chunks of `chunkMillis`, each stamped with the host time at which
/// it ends (the way the microphone tap stamps them). The last chunk is padded with silence. Every
/// channel carries the same signal. `format.sampleRate` must be a whole number.
private func stream(
    _ segments: [(amplitude: Int16, millis: Int)],
    chunkMillis: Int,
    format: AudioFormat = fixtureFormat
) -> [AudioChunk] {
    func frames(_ millis: Int) -> Int { Int((Double(millis) * format.sampleRate / 1_000).rounded()) }
    var amplitudes: [Int16] = []   // one entry per frame
    for segment in segments {
        amplitudes += [Int16](repeating: segment.amplitude, count: frames(segment.millis))
    }
    let perChunk = frames(chunkMillis)
    if amplitudes.count % perChunk != 0 {
        amplitudes += [Int16](repeating: 0, count: perChunk - amplitudes.count % perChunk)
    }
    return stride(from: 0, to: amplitudes.count, by: perChunk).map { start in
        var payload = Data()
        for amplitude in amplitudes[start..<(start + perChunk)] {
            for _ in 0..<format.channelCount {
                switch format.encoding {
                case .pcmInt16:
                    var value = amplitude.littleEndian
                    payload.append(Data(bytes: &value, count: 2))
                case .pcmFloat32:
                    var bits = (Float(amplitude) / 32_768).bitPattern.littleEndian
                    payload.append(Data(bytes: &bits, count: 4))
                }
            }
        }
        return AudioChunk(
            format: format,
            data: payload,
            hostTimeNanos: UInt64(start + perChunk) * 1_000_000_000 / UInt64(format.sampleRate)
        )
    }
}

/// An event together with the host time of the chunk whose ingestion produced it.
private struct Delivered: Equatable {
    var event: VoiceActivityEvent
    var atNanos: UInt64
}

/// Feeds `chunks` to `detector` in order and returns every event it produced.
private func feed(_ chunks: [AudioChunk], to detector: inout VoiceEndpointingDetector) -> [Delivered] {
    var delivered: [Delivered] = []
    for chunk in chunks {
        if let event = detector.ingest(chunk) {
            delivered.append(Delivered(event: event, atNanos: chunk.hostTimeNanos))
        }
    }
    return delivered
}

private func millis(_ value: UInt64) -> UInt64 { value * 1_000_000 }

@Suite("VoiceEndpointingDetector adaptive noise floor")
struct VoiceEndpointingAdaptiveNoiseTests {
    @Test(arguments: [20, 100, 400])
    func speechEndsWithNoiseAboveTheAbsoluteThreshold(chunkMillis: Int) {
        // Noise at about -32 dBFS RMS reproduces the failing condition:
        // above the old fixed 0.02 RMS floor, but well below speech at 0.25.
        var detector = VoiceEndpointingDetector()
        let chunks = stream(
            [(820, 300), (8_000, 100), (820, 40), (8_000, 160), (820, 1_500)],
            chunkMillis: chunkMillis
        )
        let events = feed(chunks, to: &detector).map(\.event)
        #expect(events.first.map(Self.isSpeechStart) == true)
        #expect(events.last.map(Self.isEndpoint) == true)
    }

    @Test(arguments: [20, 100, 400])
    func quietSpeechAfterCalibrationStillStartsAndEnds(chunkMillis: Int) {
        var detector = VoiceEndpointingDetector()
        // 0.024 RMS speech is close to the old absolute floor but comfortably
        // above this recording's measured background (about 0.008).
        let chunks = stream(
            [(256, 300), (787, 100), (256, 40), (787, 500), (256, 1_500)],
            chunkMillis: chunkMillis
        )
        let events = feed(chunks, to: &detector).map(\.event)
        #expect(events.first.map(Self.isSpeechStart) == true)
        #expect(events.last.map(Self.isEndpoint) == true)
    }

    @Test func sustainedSpeechDoesNotBecomeItsOwnNoiseFloor() {
        var detector = VoiceEndpointingDetector()
        let chunks = stream([(256, 300), (787, 2_000), (256, 1_500)], chunkMillis: 100)
        let events = feed(chunks, to: &detector).map(\.event)
        #expect(events.first.map(Self.isSpeechStart) == true)
        #expect(events.last.map(Self.isEndpoint) == true)
    }

    @Test func aNewListeningSessionCalibratesItsOwnNoiseFloor() {
        var detector = VoiceEndpointingDetector()
        _ = feed(
            stream([(820, 300), (8_000, 100), (820, 40), (8_000, 160), (820, 1_500)], chunkMillis: 100),
            to: &detector
        )
        detector.reset()
        let quiet = stream([(0, 300), (8_000, 300), (0, 1_500)], chunkMillis: 100)
        #expect(feed(quiet, to: &detector).count == 2)
    }

    private static func isSpeechStart(_ event: VoiceActivityEvent) -> Bool {
        if case .userSpeechStarted = event { true } else { false }
    }

    private static func isEndpoint(_ event: VoiceActivityEvent) -> Bool {
        if case .endpointReached = event { true } else { false }
    }
}

@Suite("VoiceEndpointingDetector endpoint latency")
struct VoiceEndpointingLatencyTests {
    @Test(arguments: [20, 100, 400])
    func endpointUsesAudioWindowsInsteadOfWholeChunks(chunkMillis: Int) {
        var detector = VoiceEndpointingDetector()
        let chunks = stream([(0, 300), (12_000, 200), (0, 1_500)], chunkMillis: chunkMillis)
        let endpoint = feed(chunks, to: &detector).first {
            if case .endpointReached = $0.event { true } else { false }
        }
        // 500 ms of audio precedes silence. The decision arrives in the chunk
        // carrying the 700 ms quiet window, rather than waiting for a whole
        // extra quiet chunk (the old 657/732/1291 ms behavior).
        // A 400 ms chunk is delivered 400 ms after the decision it contains;
        // the detector reports the chunk's stamp, as its public contract says.
        let expected = [20: 1_200, 100: 1_200, 400: 1_600][chunkMillis]!
        #expect(endpoint?.atNanos == millis(UInt64(expected)), "chunk size \(chunkMillis) ms")
    }

    @Test func aShortNoiseInTheFinalPauseDoesNotDelayTheWholeChunk() {
        var detector = VoiceEndpointingDetector()
        let chunks = stream([(0, 300), (12_000, 200), (0, 600), (12_000, 20), (0, 1_500)], chunkMillis: 400)
        let endpoint = feed(chunks, to: &detector).first {
            if case .endpointReached = $0.event { true } else { false }
        }
        #expect(endpoint?.atNanos == millis(2_000))
    }
}

@Suite("VoiceEndpointingDetector minimum speech time")
struct VoiceEndpointingMinimumSpeechTests {
    @Test func shortNoiseBurstDoesNotArmEndpointing() {
        var detector = VoiceEndpointingDetector()
        // A 40 ms click, then a second and a half of quiet.
        let delivered = feed(voice(from: 0, for: 40) + quiet(from: 40, for: 1_500), to: &detector)
        #expect(delivered.isEmpty)
        #expect(!detector.sawSpeech)
    }

    @Test func speechStartIsReportedOnceAfterTheMinimumAndCarriesTheOnsetTime() {
        var detector = VoiceEndpointingDetector(
            configuration: VoiceEndpointingConfiguration(minimumSpeechDuration: .milliseconds(150))
        )
        let delivered = feed(voice(from: 0, for: 600), to: &detector)
        // Reported once, when the 15th speech chunk (150 ms of voice) arrives,
        // but stamped with the host time of the first speech chunk.
        #expect(delivered == [Delivered(event: .userSpeechStarted(hostTimeNanos: millis(10)), atNanos: millis(150))])
        #expect(detector.sawSpeech)
    }

    @Test func endpointFollowsQualifiedSpeechAndCarriesTheDecidingChunkTime() {
        var detector = VoiceEndpointingDetector(
            configuration: VoiceEndpointingConfiguration(
                silenceDuration: .milliseconds(700),
                minimumSpeechDuration: .milliseconds(150)
            )
        )
        let delivered = feed(voice(from: 0, for: 300) + quiet(from: 300, for: 1_000), to: &detector)
        // Quiet audio counts from the first quiet window, including its
        // duration: 700 ms completes in the chunk stamped 1000 ms.
        #expect(delivered.map(\.event) == [
            .userSpeechStarted(hostTimeNanos: millis(10)),
            .endpointReached(hostTimeNanos: millis(1_000)),
        ])
        #expect(detector.isEnded)
    }
}

extension VoiceEndpointingMinimumSpeechTests {
    @Test func shortPausesInsideSpeechDoNotRestartTheCount() {
        var detector = VoiceEndpointingDetector(
            configuration: VoiceEndpointingConfiguration(minimumSpeechDuration: .milliseconds(150))
        )
        // "pe-s-qui-sa": voiced stretches split by 50 ms stop closures.
        let chunks = voice(from: 0, for: 100) + quiet(from: 100, for: 50)
            + voice(from: 150, for: 100) + quiet(from: 250, for: 50)
            + voice(from: 300, for: 200)
        let delivered = feed(chunks, to: &detector)
        // 100 ms of voice, a closure, then the 150 ms mark is crossed 50 ms
        // into the second stretch.
        #expect(delivered == [Delivered(event: .userSpeechStarted(hostTimeNanos: millis(10)), atNanos: millis(200))])
    }
}

extension VoiceEndpointingMinimumSpeechTests {
    @Test func clicksFurtherApartThanTheToleranceDoNotAddUpToSpeech() {
        var detector = VoiceEndpointingDetector()
        // Eight 40 ms clicks, each followed by 300 ms of quiet.
        var chunks: [AudioChunk] = []
        for index in 0..<8 {
            let start = index * 340
            chunks += voice(from: start, for: 40) + quiet(from: start + 40, for: 300)
        }
        #expect(feed(chunks, to: &detector).isEmpty)
        #expect(!detector.sawSpeech)
    }

    @Test func aHundredMillisecondThudIsNotSpeech() {
        var detector = VoiceEndpointingDetector()
        #expect(feed(voice(from: 0, for: 100) + quiet(from: 100, for: 1_500), to: &detector).isEmpty)
    }

    @Test func aShortRealWordStartsATurnWithTheDefaults() {
        var detector = VoiceEndpointingDetector()
        // "não": 120 ms of voiced sound, a 40 ms dip, 120 ms more.
        let delivered = feed(voice(from: 0, for: 120) + quiet(from: 120, for: 40) + voice(from: 160, for: 120), to: &detector)
        #expect(delivered.map(\.event) == [.userSpeechStarted(hostTimeNanos: millis(10))])
    }

    @Test func aNewTurnAfterResetReportsTheSpeechStartAgain() {
        var detector = VoiceEndpointingDetector()
        let first = feed(voice(from: 0, for: 300) + quiet(from: 300, for: 1_000), to: &detector)
        #expect(first.count == 2)
        #expect(detector.isEnded)

        detector.reset()
        #expect(!detector.sawSpeech)
        let second = feed(voice(from: 2_000, for: 300), to: &detector)
        #expect(second.map(\.event) == [.userSpeechStarted(hostTimeNanos: millis(2_010))])
    }
}

/// The microphone tap delivers buffers of 100 to 400 ms (`AVAudioNode.h`, `installTap`), not the
/// 10 to 20 ms the thresholds were calibrated with. The minimum speech time is physical audio time,
/// so it must hold whatever size of chunk the producer uses.
@Suite("VoiceEndpointingDetector chunk size")
struct VoiceEndpointingChunkSizeTests {
    static let chunkSizes = [10, 20, 64, 100, 250, 400]

    @Test(arguments: chunkSizes)
    func aClickStraddlingTwoChunksIsStillAClick(chunkMillis: Int) {
        var detector = VoiceEndpointingDetector()
        // 30 ms of loud audio centred on a chunk boundary, then two seconds of quiet.
        let chunks = stream([(0, 3 * chunkMillis - 15), (12_000, 30), (0, 2_000)], chunkMillis: chunkMillis)
        #expect(feed(chunks, to: &detector).isEmpty)
        #expect(!detector.sawSpeech)
    }

    /// The audio is counted in windows of about 20 ms and a burst counts every window it touches, so a
    /// burst near the minimum qualifies or not depending on where it falls. Far from the minimum the
    /// answer must not depend on that: a 100 ms thud never qualifies and a 200 ms word always does,
    /// at every offset (5 ms steps) of the chunk grid.
    @Test(arguments: chunkSizes)
    func aThudNeverQualifiesAndAWordAlwaysDoesAtAnyOffset(chunkMillis: Int) {
        for offset in stride(from: 0, to: chunkMillis, by: 5) {
            var thud = VoiceEndpointingDetector()
            let thudChunks = stream([(0, 1_000 + offset), (12_000, 100), (0, 1_500)], chunkMillis: chunkMillis)
            #expect(feed(thudChunks, to: &thud).isEmpty, "100 ms thud at offset \(offset) ms")

            var word = VoiceEndpointingDetector()
            let wordChunks = stream([(0, 1_000 + offset), (12_000, 200), (0, 1_500)], chunkMillis: chunkMillis)
            #expect(
                feed(wordChunks, to: &word).first.map { Self.isSpeechStart($0.event) } == true,
                "200 ms word at offset \(offset) ms"
            )
        }
    }

    @Test(arguments: [
        AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
        AudioFormat(sampleRate: 48_000, channelCount: 1, encoding: .pcmInt16),
        AudioFormat(sampleRate: 44_100, channelCount: 2, encoding: .pcmInt16),
        AudioFormat(sampleRate: 48_000, channelCount: 2, encoding: .pcmFloat32),
        AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmFloat32),
        AudioFormat(sampleRate: 8_000, channelCount: 1, encoding: .pcmInt16),
    ])
    func theMinimumIsTimedInFramesWhateverTheFormat(format: AudioFormat) {
        var thud = VoiceEndpointingDetector()
        let thudChunks = stream([(0, 1_000), (12_000, 100), (0, 1_500)], chunkMillis: 100, format: format)
        #expect(feed(thudChunks, to: &thud).isEmpty)

        var word = VoiceEndpointingDetector()
        let wordChunks = stream([(0, 1_000), (12_000, 200), (0, 1_500)], chunkMillis: 100, format: format)
        #expect(feed(wordChunks, to: &word).first.map { Self.isSpeechStart($0.event) } == true)
    }

    @Test(arguments: chunkSizes)
    func aShortDipInsideAWordIsToleratedAndALongOneIsNot(chunkMillis: Int) {
        // Two 100 ms stretches 80 ms apart are one word of 280 ms ...
        var word = VoiceEndpointingDetector()
        let joined = stream([(0, 70), (12_000, 100), (0, 80), (12_000, 100), (0, 1_500)], chunkMillis: chunkMillis)
        #expect(feed(joined, to: &word).first.map { Self.isSpeechStart($0.event) } == true)

        // ... but 140 ms apart they are two bumps, each too short on its own.
        var bumps = VoiceEndpointingDetector()
        let apart = stream([(0, 70), (12_000, 100), (0, 140), (12_000, 100), (0, 1_500)], chunkMillis: chunkMillis)
        #expect(feed(apart, to: &bumps).isEmpty)
    }

    @Test func resetForgetsASpeechRunThatWasStillBeingCounted() {
        var detector = VoiceEndpointingDetector()
        // 100 ms of voice is a candidate, not yet speech.
        #expect(feed(voice(from: 0, for: 100), to: &detector).isEmpty)
        detector.reset()
        // Another 100 ms right after counts from zero, so it is still not enough.
        #expect(feed(voice(from: 100, for: 100), to: &detector).isEmpty)
    }

    @Test(arguments: chunkSizes)
    func aShortWordIsHeardWhateverTheChunkSize(chunkMillis: Int) {
        var detector = VoiceEndpointingDetector()
        // "não": 120 ms of voiced sound, a 40 ms dip, 120 ms more, then 1.5 s of quiet.
        let chunks = stream([(0, 70), (12_000, 120), (0, 40), (12_000, 120), (0, 1_500)], chunkMillis: chunkMillis)
        let events = feed(chunks, to: &detector).map(\.event)
        #expect(events.count == 2)
        #expect(events.first.map(Self.isSpeechStart) == true)
        #expect(events.last.map(Self.isSpeechStart) == false)
    }

    @Test(arguments: chunkSizes)
    func aWordJustOverTheMinimumIsHeardWhateverTheChunkSize(chunkMillis: Int) {
        var detector = VoiceEndpointingDetector()
        // A single 180 ms word, like a soft "sim", surrounded by quiet.
        let chunks = stream([(0, 330), (12_000, 180), (0, 1_500)], chunkMillis: chunkMillis)
        #expect(feed(chunks, to: &detector).first.map { Self.isSpeechStart($0.event) } == true)
    }

    @Test func theSpeechStartIsStampedWithTheChunkThatHeldTheOnset() {
        var detector = VoiceEndpointingDetector()
        // Quiet for 130 ms, then speech. With 100 ms chunks the first speech-level one is stamped 200 ms.
        let chunks = stream([(0, 130), (12_000, 600)], chunkMillis: 100)
        let delivered = feed(chunks, to: &detector)
        #expect(delivered.map(\.event) == [.userSpeechStarted(hostTimeNanos: millis(200))])
    }

    @Test func audioOfUnknownDurationIsNotHeldBack() {
        // A format that does not say how long its audio is cannot be timed. Failing closed would stop
        // every turn from starting; failing open is the behavior from before the minimum existed.
        let unknown = AudioFormat(sampleRate: 0, channelCount: 1, encoding: .pcmInt16)
        var detector = VoiceEndpointingDetector()
        let loud = AudioChunk(format: unknown, data: voice(from: 0, for: 10)[0].data, hostTimeNanos: millis(10))
        #expect(detector.ingest(loud) == .userSpeechStarted(hostTimeNanos: millis(10)))
    }

    private static func isSpeechStart(_ event: VoiceActivityEvent) -> Bool {
        if case .userSpeechStarted = event { true } else { false }
    }
}

/// Behaviors that predate the minimum speech time (formerly in
/// `VoicePipelineTests.swift`), restated with realistic audio.
@Suite("VoiceEndpointingDetector endpointing")
struct VoiceEndpointingEndpointTests {
    @Test func silenceBeforeAnySpeechNeverEndsTheTurn() {
        var detector = VoiceEndpointingDetector()
        let delivered = feed(quiet(from: 0, for: 2_000), to: &detector)
        #expect(delivered.isEmpty)
        #expect(!detector.sawSpeech)
    }

    @Test func endpointIsReportedExactlyOnce() {
        var detector = VoiceEndpointingDetector(
            configuration: VoiceEndpointingConfiguration(minimumSpeechDuration: .milliseconds(150))
        )
        let delivered = feed(voice(from: 0, for: 300) + quiet(from: 300, for: 3_000), to: &detector)
        #expect(delivered.filter { if case .endpointReached = $0.event { true } else { false } }.count == 1)
    }

    @Test func speechInsideTheSilenceWindowRestartsIt() {
        var detector = VoiceEndpointingDetector(
            configuration: VoiceEndpointingConfiguration(
                silenceDuration: .milliseconds(700),
                minimumSpeechDuration: .milliseconds(150)
            )
        )
        // Speech, a 100 ms pause, speech again, then silence: the window opens
        // at the first quiet window after the *second* burst (500 ms) and
        // closes 700 ms later, not 700 ms after the first pause.
        let chunks = voice(from: 0, for: 300) + quiet(from: 300, for: 100) + voice(from: 400, for: 100)
            + quiet(from: 500, for: 1_000)
        let delivered = feed(chunks, to: &detector)
        #expect(delivered.map(\.event) == [
            .userSpeechStarted(hostTimeNanos: millis(10)),
            .endpointReached(hostTimeNanos: millis(1_200)),
        ])
    }

    @Test func chunkRMSLevelDistinguishesVoiceFromSilence() {
        #expect(ChunkRMSLevel.level(of: voice(from: 0, for: 10)[0]) > 0.1)
        #expect(ChunkRMSLevel.level(of: quiet(from: 0, for: 10)[0]) == 0)
    }

    @Test func anAbsurdlyLongSilenceWindowMeansNeverEndingNotACrash() {
        // Durations are converted to nanoseconds; an effectively infinite one must saturate instead of
        // overflowing. Here the minimum is the default, so speech starts and the silence window is used.
        var detector = VoiceEndpointingDetector(
            configuration: VoiceEndpointingConfiguration(silenceDuration: .seconds(Int64.max))
        )
        let delivered = feed(voice(from: 0, for: 500) + quiet(from: 500, for: 2_000), to: &detector)
        #expect(delivered.map(\.event) == [.userSpeechStarted(hostTimeNanos: millis(10))])
        #expect(!detector.isEnded)
    }

    @Test func anAbsurdlyLongMinimumSpeechMeansNeverStartingNotACrash() {
        var detector = VoiceEndpointingDetector(
            configuration: VoiceEndpointingConfiguration(minimumSpeechDuration: .seconds(Int64.max))
        )
        let delivered = feed(voice(from: 0, for: 2_000) + quiet(from: 2_000, for: 2_000), to: &detector)
        #expect(delivered.isEmpty)
        #expect(!detector.sawSpeech)
    }
}
