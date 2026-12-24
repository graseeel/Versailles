import Foundation
import Testing
@testable import VersaillesCore

/// Words with no name, right after something was done: nobody can tell whether they were for the assistant at all.
@Suite("Who counts for words in doubt")
struct SpeakerOfWordsInDoubtTests {
    private func speaker(_ goesOn: GoingOn?, sound: Bool, measured: MeasuredVoice? = nil) -> RequestSpeaker {
        let now = Date(timeIntervalSince1970: 0)
        var words = Transcript(
            id: UUID(), text: "avisa ela que eu já saí", isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test",
            origin: .openMicrophone, soundWhileSaid: sound)
        words.goesOn = goesOn
        words.measured = measured
        return words.speaker(soundPlaying: sound)
    }

    /// As `anyone`, the choice in Ajustes takes the question away before they send.
    @Test("they count as overheard, in silence or measured near this Mac")
    func theyAreOverheard() {
        #expect(speaker(.perhaps, sound: false) == .overheard)
        #expect(speaker(.perhaps, sound: true, measured: .room) == .overheard)
    }

    @Test func theOthersCountAsTheyDid() {
        #expect(speaker(nil, sound: false) == .anyone)
        #expect(speaker(.surely, sound: false) == .anyone)
        #expect(speaker(.perhaps, sound: true) == .loudspeaker, "never more trusted than the sound makes them")
    }
}
