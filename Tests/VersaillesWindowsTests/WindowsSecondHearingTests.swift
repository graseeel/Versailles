import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

/// V27: a pair exists only with two different local models.
@Suite struct WindowsSecondHearingTests {
    @Test func oneModelMakesNoPairAndLoadsNothing() {
        let first = WindowsVoiceModel.parakeet
        #expect(WindowsSecondHearing.otherModel(installed: [first], inUse: first) == nil)
        #expect(WindowsSecondHearing.otherModel(installed: [], inUse: first) == nil)
        #expect(WindowsSecondHearing.otherModel(installed: [first, .fluidPro], inUse: nil) == nil)
        let provider = StubProvider(), made = Locked(0)
        let chosen = WindowsSecondHearing.provider(first: provider, firstModel: first, installed: [first], fastPath: { nil },
            recentLine: { nil }, makeEngine: { _ in made.update { $0 += 1 }; return nil })
        #expect(chosen is StubProvider)
        #expect(made.value == 0)
    }

    @Test func twoDifferentModelsChooseOnlyTheOtherOne() {
        let pair = [WindowsVoiceModel.parakeet, .fluidPro]
        #expect(WindowsSecondHearing.otherModel(installed: pair, inUse: .parakeet) == .fluidPro)
        #expect(WindowsSecondHearing.otherModel(installed: pair, inUse: .fluidPro) == .parakeet)
        #expect(WindowsSecondHearing.otherModel(installed: [WindowsVoiceModel.parakeet, WindowsVoiceModel.parakeet], inUse: .parakeet) == nil)
        let provider = StubProvider()
        let chosen = WindowsSecondHearing.provider(first: provider, firstModel: .parakeet, installed: pair, fastPath: { nil },
            recentLine: { nil }, makeEngine: { model in
                #expect(model == .fluidPro)
                return StubTranscriber()
            })
        #expect(chosen is BackedSpeechToText)
    }
}

private struct StubProvider: SpeechToTextProvider {
    let id = ProviderID(rawValue: "stub")
    let kind = ProviderKind.speechToText
    let displayName = "Stub"
    let capabilities: Set<Capability> = [.speechToText]
    func supportedLocales() async -> [String] { ["pt-BR"] }
    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        throw VersaillesError.unsupported("stub")
    }
}

private struct StubTranscriber: ParakeetTranscribing {
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) { ("", nil) }
}
