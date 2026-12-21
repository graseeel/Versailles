import Foundation
import Testing
import VersaillesCore
@testable import VersaillesMac

private actor CountingTranscriber: ParakeetTranscribing {
    private(set) var calls: [Int] = []
    let delay: Duration
    init(delay: Duration = .zero) { self.delay = delay }
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        calls.append(samples.count)
        if delay > .zero { try? await Task.sleep(for: delay) }
        return ("texto de \(samples.count) amostras", 0.9)
    }
}

@Suite("Parakeet live partials")
struct ParakeetPartialTests {
    private let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

    /// 100 ms of a 220 Hz tone (speech-loud) or of silence.
    private func chunk(loud: Bool) -> AudioChunk {
        var data = Data(capacity: 3_200)
        for index in 0..<1_600 {
            let value = loud ? Int16(9_000 * sin(Double(index) * 2 * .pi * 220 / 16_000)) : 0
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        return AudioChunk(format: format, data: data, hostTimeNanos: 0)
    }

    private func session(_ transcriber: CountingTranscriber) -> ParakeetSpeechSession {
        ParakeetSpeechSession(locale: "pt-BR", format: format, providerID: "parakeet-local",
                              inference: transcriber, partials: .standard)
    }

    private func collect(_ session: ParakeetSpeechSession) -> Task<[Transcript], Error> {
        Task { var all: [Transcript] = []; for try await item in session.transcripts { all.append(item) }; return all }
    }

    private func waitForCalls(_ count: Int, _ transcriber: CountingTranscriber) async {
        for _ in 0..<400 where await transcriber.calls.count < count { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test(.timeLimit(.minutes(1))) func speechGetsAPartialEverySecondAndTheFinalStillCoversEverything() async throws {
        let transcriber = CountingTranscriber()
        let session = session(transcriber)
        let collected = collect(session)
        for _ in 0..<10 { try await session.append(chunk(loud: true)) }
        await waitForCalls(1, transcriber)
        for _ in 0..<10 { try await session.append(chunk(loud: true)) }
        await waitForCalls(2, transcriber)
        for _ in 0..<5 { try await session.append(chunk(loud: true)) }
        try await session.finishInput()
        await session.cancel()
        let all = try await collected.value
        #expect(all.map(\.isFinal) == [false, false, true])
        #expect(all.map(\.text) == ["texto de 16000 amostras", "texto de 32000 amostras", "texto de 40000 amostras"])
        #expect(Set(all.map(\.id)).count == 1, "partials and final belong to one utterance")
        #expect(await transcriber.calls == [16_000, 32_000, 40_000])
    }

    @Test(.timeLimit(.minutes(1))) func silenceCostsNoTranscription() async throws {
        let transcriber = CountingTranscriber()
        let session = session(transcriber)
        let collected = collect(session)
        for _ in 0..<30 { try await session.append(chunk(loud: false)) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await transcriber.calls.isEmpty)
        try await session.finishInput()
        await session.cancel()
        #expect(try await collected.value.map(\.isFinal) == [true])
    }

    @Test(.timeLimit(.minutes(1))) func aSlowMachineStretchesTheIntervalBetweenPartials() async throws {
        let transcriber = CountingTranscriber(delay: .milliseconds(500))
        let session = session(transcriber)
        for _ in 0..<10 { try await session.append(chunk(loud: true)) }
        await waitForCalls(1, transcriber)
        try await Task.sleep(for: .milliseconds(600))  // the first partial took 0.5 s: the next waits for 1.5 s of audio
        for _ in 0..<14 { try await session.append(chunk(loud: true)) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await transcriber.calls.count == 1)
        for _ in 0..<10 { try await session.append(chunk(loud: true)) }
        await waitForCalls(2, transcriber)
        let calls = await transcriber.calls
        #expect(calls.count == 2)
        #expect(calls.first == 16_000 && (calls.last ?? 0) > 38_400, "\(calls)")
        await session.cancel()
    }

    @Test(.timeLimit(.minutes(1))) func aPartialStillRunningAtTheReleaseIsNeverPublished() async throws {
        let transcriber = CountingTranscriber(delay: .milliseconds(300))
        let session = session(transcriber)
        let collected = collect(session)
        for _ in 0..<10 { try await session.append(chunk(loud: true)) }
        await waitForCalls(1, transcriber)
        try await session.finishInput()  // the partial is in flight
        await session.cancel()
        let all = try await collected.value
        #expect(all.map(\.isFinal) == [true])
    }

    @Test func withoutThePolicyNothingChanges() async throws {
        let transcriber = CountingTranscriber()
        let session = ParakeetSpeechSession(locale: "pt-BR", format: format, providerID: "parakeet-local", inference: transcriber)
        for _ in 0..<25 { try await session.append(chunk(loud: true)) }
        try await Task.sleep(for: .milliseconds(30))
        #expect(await transcriber.calls.isEmpty)
        await session.cancel()
    }
}
