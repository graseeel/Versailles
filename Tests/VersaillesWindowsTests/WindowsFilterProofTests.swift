import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesWindows

@Suite("the microphone through the filter")
struct WindowsFilterProofTests {
    @Test func musicOverSpeechIsQuieterWithTheFilterAndAVideoDoesNotCount() async {
        let report = await WindowsFilterProof.run()
        #expect(report.with < report.without * 0.7, "\(report.with) and not under \(report.without)")
        #expect(report.videoTookNothing)
        #expect(WindowsFilterProof.line(report).contains("com o filtro"))
    }

    /// With nothing playing to take out, the microphone goes on exactly as it came.
    @Test func withTheFilterOffTheMicrophoneGoesOnAsItCame() async throws {
        let samples = (0..<320).map { PCMBufferAccess.pcm16(fromFloat: Float($0) / 320) }
        let expected = (1...3).map { index in
            AudioChunk(format: MicrophoneLane.format, data: samples.withUnsafeBytes { Data($0) },
                       hostTimeNanos: UInt64(index) * 100_000_000)
        }
        let filtered = WindowsFilteredMicrophone(FakeMicrophone(expected), filter: MusicFilter(environment: .silent))
        let stream = try await filtered.start(.init(format: MicrophoneLane.format, voiceProcessing: false))
        var heard: [AudioChunk] = []
        for try await chunk in stream { heard.append(chunk) }
        #expect(heard == expected)
        await filtered.stop()
    }

    /// What played is read with the local recognizer, and only when its model is already loaded:
    /// a comparison is not worth loading it.
    @Test func whatPlayedIsReadWithTheLoadedLocalRecognizer() async {
        let engine = WindowsParakeet(folder: URL(fileURLWithPath: "no-such-model-folder"))
        let provider = WindowsParakeetProvider(inference: engine, reserve: nil)
        VoiceInTheRoom.compareWords(with: provider)
        #expect(VoiceInTheRoom.player(for: .request) != nil)
        #expect(await provider.readNow([Float](repeating: 0, count: 1_600)) == nil)
        VoiceInTheRoom.compareWords(with: UnavailableSpeechToTextProvider())
        #expect(VoiceInTheRoom.player(for: .request) == nil)
    }
}

/// A microphone that gives its chunks and stops: no device, no permission.
private final class FakeMicrophone: AudioInput, @unchecked Sendable {
    private let chunks: [AudioChunk]
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?

    init(_ chunks: [AudioChunk]) { self.chunks = chunks }

    var level: AsyncStream<Float> { AsyncStream { $0.finish() } }
    var latency: Duration { .zero }

    func start(_ configuration: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        let (stream, continuation) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        lock.withLock { self.continuation = continuation }
        for chunk in chunks { continuation.yield(chunk) }
        continuation.finish()
        return stream
    }

    func stop() async {
        let continuation = lock.withLock { self.continuation }
        continuation?.finish()
    }
}

extension MusicFilter.Environment {
    /// Nothing plays, nothing is captured: the filter stays off.
    static let silent = MusicFilter.Environment(
        now: { 0 },
        soundPlaying: { false },
        output: { nil },
        watchOutput: { _, _ in {} },
        reference: .init(
            mayCapture: { false }, prepare: {},
            open: { _, _ in throw VersaillesError.unsupported("no capture") }),
        makeCanceller: { EchoCanceller() },
        after: { queue, seconds, work in queue.asyncAfter(deadline: .now() + seconds, execute: work) },
        interval: nil, cleansAtRest: true,
        log: { _, _ in })
}
