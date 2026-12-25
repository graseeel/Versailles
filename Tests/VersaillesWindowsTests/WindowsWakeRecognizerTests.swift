import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime
@testable import VersaillesWindows

@Suite("Wake: the recognizer that waits, only on this computer")
struct WindowsWakeRecognizerTests {
    private static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

    @Test func itIsOnDeviceAndFailsLocally() async throws {
        let local = WindowsOnDeviceParakeetProvider(inference: FakeTranscriber(shouldFail: true))
        let recognizer = WindowsWakeRecognizer(provider: local)
        #expect(recognizer.isOnDevice)
        let session = try await recognizer.makeWakeSession(locale: "pt-BR", format: Self.format, contextualPhrases: ["Versailles"])
        try await session.append(AudioChunk(format: Self.format, data: Data(count: 3_200), hostTimeNanos: 0))
        // The local model failed: the error is the local one, and there is no reserve in this recognizer to call.
        await #expect(throws: VersaillesError.self) { try await session.finishInput() }
        await session.cancel()
    }

    /// Positive control of the reserve counter: a request provider, whose local model fails, does call its reserve.
    /// So a wake recognizer built that way would be caught by `reserve.sessions`, while ours has no reserve to call.
    @Test func aRequestProviderDoesFallBackToItsReserve() async throws {
        let reserve = CountingReserve()
        let provider = WindowsParakeetProvider(inference: FakeTranscriber(shouldFail: true), reserve: reserve)
        let session = try await provider.makeSession(locale: "pt-BR", format: Self.format)
        try await session.append(AudioChunk(format: Self.format, data: Data(count: 3_200), hostTimeNanos: 0))
        await #expect(throws: VersaillesError.self) { try await session.finishInput() }
        await session.cancel()
        #expect(await reserve.sessions == 1, "the counter sees the internet reserve being called")
    }

    @Test func aRequestProviderWithAReserveIsNotOnDevice() {
        let withReserve = WindowsParakeetProvider(inference: FakeTranscriber(reading: ParakeetReading(text: "x", confidence: nil)),
                                                  reserve: CountingReserve())
        #expect(!((withReserve as any SpeechToTextProvider) is any OnDeviceSpeechRecognizing),
                "WakeListener refuses a recognizer that is not on this computer")
    }

    @Test func whyItCannotListen() async {
        let empty = WindowsVoiceModels(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                       settings: UUID().uuidString, models: [.parakeet])
        #expect(await WindowsWakeRecognizer.unavailability(locale: "ja-JP", models: empty, mayOpenMicrophone: { true })
                == .languageNotSupported)
        #expect(await WindowsWakeRecognizer.unavailability(locale: "pt-BR", models: empty, mayOpenMicrophone: { true })
                == .speechModelNotInstalled)
        #expect(await WindowsWakeRecognizer.unavailability(locale: "pt-BR", models: empty, mayOpenMicrophone: { false })
                == .microphonePermission)
        #expect(await WindowsWakeRecognizer.unavailability(locale: "pt-BR", models: empty, mayOpenMicrophone: { false },
                                                           opensMicrophone: false) == .speechModelNotInstalled)
    }

    @Test func withoutPermissionItDoesNotOpen() {
        #expect(!WindowsPermissionsProvider.microphoneMayOpen(denied: true, hasMicrophone: true))
        #expect(!WindowsPermissionsProvider.microphoneMayOpen(denied: false, hasMicrophone: false))
        #expect(WindowsPermissionsProvider.microphoneMayOpen(denied: false, hasMicrophone: true))
    }
}

private struct FakeTranscriber: ParakeetTranscribing {
    var reading = ParakeetReading(text: "", confidence: nil)
    var shouldFail = false
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        let result = try await read(samples)
        return (result.text, result.confidence)
    }
    func read(_ samples: [Float]) async throws -> ParakeetReading {
        if shouldFail { throw VersaillesError.providerUnavailable("boom") }
        return reading
    }
}

private actor CountingReserve: SpeechToTextProvider {
    nonisolated let id = ProviderID(rawValue: "reserve")
    nonisolated let kind = ProviderKind.speechToText
    nonisolated let displayName = "Reserve"
    nonisolated let capabilities: Set<Capability> = [.speechToText]
    private(set) var sessions = 0
    func supportedLocales() async -> [String] { ["pt-BR"] }
    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        sessions += 1
        throw VersaillesError.providerUnavailable("reserve")
    }
}
