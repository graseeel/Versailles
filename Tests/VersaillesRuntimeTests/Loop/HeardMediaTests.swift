import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

@Suite("Music by name, and the stop right after a step")
struct HeardMediaTests {
    private func transcript(_ text: String) -> Transcript {
        Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(),
                   providerID: "test")
    }

    /// The live finding: a muted video of a feed offers Pause while the music plays in a tab behind.
    private let feed = Screens.snapshot([Screens.button("e1", "Pause")])

    @Test(arguments: ["pausa a música", "para o som", "pause the music", "pausa essa canção"])
    func musicAndSoundGoToTheMediaKeyFirst(text: String) {
        #expect(FastPathEngine().namesWhatIsHeard(transcript(text)))
        let resolved = ScreenIntentResolver().resolve(.media(.pause), on: feed, audioPlaying: true,
                                                      namesWhatIsHeard: true)
        guard case let .actions(actions) = resolved else { Issue.record("expected actions"); return }
        #expect(actions == [ScreenIntentResolver.mediaKey])
    }

    @Test(arguments: ["pausa o vídeo", "pause the video"])
    func aVideoStaysOnItsButton(text: String) {
        #expect(!FastPathEngine().namesWhatIsHeard(transcript(text)))
        let resolved = ScreenIntentResolver().resolve(.media(.pause), on: feed, audioPlaying: true)
        guard case let .actions(actions) = resolved else { Issue.record("expected actions"); return }
        #expect(actions != [ScreenIntentResolver.mediaKey])
    }

    @Test func pareAndParaAndStopAreTheAssistantsAndPausaIsNot() {
        for text in ["pare", "para", "stop", "para agora"] {
            #expect(StopPhrases.isBareAssistantStop(normalized: TextNormalizer.normalize(text), config: .default))
        }
        for text in ["pausa", "pause", "para o vídeo"] {
            #expect(!StopPhrases.isBareAssistantStop(normalized: TextNormalizer.normalize(text), config: .default))
        }
    }
}
