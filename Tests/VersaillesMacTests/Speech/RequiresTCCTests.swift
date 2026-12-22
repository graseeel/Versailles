import AVFoundation
import Foundation
import Testing
@testable import VersaillesMac
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

/// Tests that need the Microphone permission (TCC), plus the file-fed
/// transcription tests that must NOT require it.
///
/// Gates are real swift-testing skips via the `.enabled(if:)` trait
///:
/// - `liveCapture` runs only when the Microphone permission is granted
///   for this process — in practice via VersaillesTestHost in the Aqua
///   session; otherwise it is reported as skipped with the reason, never
///   as a vacuous pass.
/// - File transcription needs NO microphone: it runs only when the wav
///   fixture exists under `~/versailles-data/audio/`; otherwise it
///   is reported as skipped with the reason, never as a failure.

/// Live capture runs only with a Microphone grant for this process.
private let microphoneGrantedForLiveCapture: Bool =
    AVCaptureDevice.authorizationStatus(for: .audio) == .authorized

/// The pt01 fixture the file-transcription tests feed to the session.
private let pt01FixturePath: String =
    FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("versailles-data/audio/pt01_v1.wav")
        .path

private var pt01FixtureExists: Bool {
    FileManager.default.fileExists(atPath: pt01FixturePath)
}
@Suite("Apple speech live capture (requiresTCC)")
struct RequiresTCCTests {
    private var microphoneGranted: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    @Test("Live microphone capture yields 16 kHz mono PCM16 chunks (requiresTCC: needs Microphone grant)",
          .enabled(if: microphoneGrantedForLiveCapture, "Needs Microphone permission (TCC): run via VersaillesTestHost in Aqua with the grant."))
    func liveCapture() async throws {
        // The .enabled(if:) trait above is the gate: without the grant this
        // test is reported as skipped, never as passed without running.
        #expect(microphoneGranted)
        let input = EngineAudioInput()
        let config = AudioInputConfiguration(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16), voiceProcessing: false)
        let stream = try await input.start(config)
        let collect = Task { () throws -> Int in
            var count = 0
            for try await _ in stream {
                count += 1
                if count >= 3 { break }
            }
            return count
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        await input.stop()
        let chunks = (try? await collect.value) ?? 0
        #expect(chunks > 0)
    }
}

@Suite("Apple speech file transcription (no TCC)")
struct AppleSpeechFileTranscriptionTests {
    private var fixtureURL: URL? {
        pt01FixtureExists ? URL(fileURLWithPath: pt01FixturePath) : nil
    }

    private func feedFile(_ url: URL, to session: any SpeechToTextSession) async throws {
        let file = try AVAudioFile(forReading: url)
        let fmt = file.processingFormat
        let frames = AVAudioFrameCount(fmt.sampleRate * 0.02)
        while let buffer = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames) {
            try file.read(into: buffer)
            if buffer.frameLength == 0 { break }
            let chunkFormat = AudioFormat(sampleRate: fmt.sampleRate, channelCount: Int(fmt.channelCount), encoding: .pcmInt16)
            try await session.append(AudioChunk(format: chunkFormat, data: PCMDataEncoder.data(from: buffer, format: chunkFormat), hostTimeNanos: 0))
            if buffer.frameLength < frames { break }
        }
    }

    private func collectFinals(from session: any SpeechToTextSession, count wanted: Int) -> Task<[Transcript], any Error> {
        Task { () throws -> [Transcript] in
            var results: [Transcript] = []
            for try await transcript in session.transcripts {
                if transcript.isFinal {
                    results.append(transcript)
                    if results.count >= wanted { break }
                }
            }
            return results
        }
    }

    @Test("File transcription ends with finishInput and delivers a final (no microphone)",
          .enabled(if: pt01FixtureExists, "Fixture ~/versailles-data/audio/pt01_v1.wav not present on this machine."))
    @available(macOS 26, *)
    func fileTranscriptionSingleUtterance() async throws {
        // The .enabled(if:) trait skips this test when the fixture is
        // absent; #require only fires if the file vanishes mid-run.
        let url = try #require(fixtureURL)
        let provider = AppleSpeechProvider()
        let session = try await provider.makeSession(locale: "pt-BR", format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))

        let collect = collectFinals(from: session, count: 1)

        // Feed the whole file, THEN finish: finishInput closes the input
        // stream first, so it must not race the appends (appending after
        // the close would lose audio / throw).
        try await feedFile(url, to: session)
        try await session.finishInput()

        let transcripts = (try? await collect.value) ?? []
        await session.cancel()
        #expect(transcripts.contains { $0.isFinal })
        #expect(transcripts.first?.text.isEmpty == false)
        #expect(transcripts.first?.wordTimes?.isEmpty == false, "each word knows when it was heard")
    }

    @Test("Two utterances in one session: finishInput, then append more audio (P5)",
          .enabled(if: pt01FixtureExists, "Fixture ~/versailles-data/audio/pt01_v1.wav not present on this machine."))
    @available(macOS 26, *)
    func fileTranscriptionTwoUtterances() async throws {
        let url = try #require(fixtureURL)
        let provider = AppleSpeechProvider()
        let session = try await provider.makeSession(locale: "pt-BR", format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))

        let collect = collectFinals(from: session, count: 2)

        try await feedFile(url, to: session)
        try await session.finishInput()

        // Second utterance on the SAME session: this is the path that hung
        // forever before the fix (finalize without closing the input).
        try await feedFile(url, to: session)
        try await session.finishInput()

        let transcripts = (try? await collect.value) ?? []
        await session.cancel()
        #expect(transcripts.filter { $0.isFinal }.count == 2)
    }
}

@Suite("Apple TTS stream termination (no TCC)")
struct AppleTTSTerminationTests {
    @Test("Short utterance: stream finishes on its own within budget (P6)")
    func shortUtteranceFinishes() async throws {
        let provider = AppleTextToSpeechProvider()
        let collect = Task { () throws -> Int in
            var count = 0
            for try await _ in provider.synthesize("Olá, Versailles.", voice: nil, locale: "pt-BR") {
                count += 1
            }
            return count
        }
        // Race the collection against a 15 s budget: before the fix the
        // stream never finished (sentinel buffer never arrives).
        let result = await withTimeoutRace(seconds: 15, collect)
        #expect(result != nil)
        #expect((result ?? 0) > 0)
    }

    @Test("stopAll during a long utterance finishes the stream promptly (P6b)")
    func stopAllFinishesStream() async throws {
        let provider = AppleTextToSpeechProvider()
        let longText = String(repeating: "Versailles é um assistente de voz. ", count: 40)
        let collect = Task { () throws -> Bool in
            for try await _ in provider.synthesize(longText, voice: nil, locale: "pt-BR") {}
            return true
        }
        try await Task.sleep(nanoseconds: 500_000_000)
        provider.stopAll()
        let result = await withTimeoutRace(seconds: 5, collect)
        #expect(result == true)
    }
}

private func withTimeoutRace<T: Sendable>(seconds: Double, _ task: Task<T, any Error>) async -> T? {
    await withTaskGroup(of: T?.self) { group in
        group.addTask { try? await task.value }
        group.addTask {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        task.cancel()
        return first
    }
}
