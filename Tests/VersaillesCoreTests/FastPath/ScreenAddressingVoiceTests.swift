import Foundation
import Testing
@testable import VersaillesCore

/// Spoken in an open session, with no wake word: the verbs of the reference video are commands.
@Suite("Screen addressing by voice")
struct ScreenAddressingVoiceTests {
    private let engine = FastPathEngine()

    private func voice(_ text: String) -> FastPathDecision {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let transcript = Transcript(id: UUID(), text: text, isFinal: true, locale: "en-US",
                                    startedAt: now, updatedAt: now, providerID: "apple")
        return engine.evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    @Test func takeMeToASiteIsACommandByVoice() {
        for text in ["take me to x.com", "take me to X", "take me to the news site", "Take me to youtube.com"] {
            let decision = voice(text)
            #expect(decision.addressed, "\(text)")
            #expect(decision.route != .ignore, "\(text)")
        }
    }

    @Test func goAndContinueAreCommandsByVoice() {
        for text in ["go to x.com", "go back", "continue the video", "continua o vídeo", "continue", "play the video"] {
            let decision = voice(text)
            #expect(decision.addressed, "\(text)")
            #expect(decision.route != .ignore, "\(text)")
        }
    }

    @Test func takeAnythingElseIsStillConversation() {
        for text in ["take a look at this", "take your time", "taking a break"] {
            #expect(voice(text).route == .ignore, "\(text)")
        }
    }
}
