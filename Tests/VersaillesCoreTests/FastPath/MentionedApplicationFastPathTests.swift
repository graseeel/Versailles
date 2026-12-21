import Foundation
import Testing
@testable import VersaillesCore

@Suite("MentionedApplicationFastPath")
struct MentionedApplicationFastPathTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeTranscript(
        _ text: String,
        mentions: [MentionedApplication] = []
    ) -> Transcript {
        Transcript(
            id: UUID(),
            text: text,
            isFinal: true,
            locale: "pt-BR",
            startedAt: now,
            updatedAt: now,
            providerID: "keyboard",
            mentionedApplications: mentions
        )
    }

    @Test func transcriptCodableRoundTripPreservesMentionsAndDecodesLegacyJSON() throws {
        let ardia = MentionedApplication(bundleID: "com.ardia.app", displayName: "Ardia")
        let withMentions = makeTranscript("abre @Ardia", mentions: [ardia])

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let encoded = try encoder.encode(withMentions)
        let decoded = try decoder.decode(Transcript.self, from: encoded)
        #expect(decoded == withMentions)
        #expect(decoded.mentionedApplications == [ardia])

        // Legacy JSON without `mentionedApplications` key must decode cleanly to [].
        let legacy = makeTranscript("abre o Safari")
        let legacyData = try encoder.encode(legacy)
        let legacyString = String(decoding: legacyData, as: UTF8.self)
        #expect(!legacyString.contains("mentionedApplications"))
        let decodedLegacy = try decoder.decode(Transcript.self, from: legacyData)
        #expect(decodedLegacy.mentionedApplications.isEmpty)
        #expect(decodedLegacy == legacy)
    }

    @Test func openCommandWithMentionedAppResolvesDirectlyByBundleIDWithoutNameResolver() {
        let engine = FastPathEngine(appResolver: nil)
        let ardia = MentionedApplication(bundleID: "com.ardia.app", displayName: "Ardia")

        for phrase in [
            "abre @Ardia",
            "abra o @Ardia",
            "abrir @Ardia",
            "open @Ardia",
            "vai para @Ardia",
            "go to @Ardia",
            "por favor abre o @Ardia",
            "abre @Ardia por favor",
            "abre o @Ardia pra mim",
        ] {
            let decision = engine.evaluate(
                transcript: makeTranscript(phrase, mentions: [ardia]),
                sessionOpen: true,
                snapshot: nil,
                lastActionLine: nil
            )
            #expect(decision.route == .local, "Expected local route for \(phrase)")
            #expect(decision.actions == [.openApplication(name: "com.ardia.app")], "Expected direct bundle ID for \(phrase)")
        }
    }

    @Test func compositeOrOpenEndedCommandWithMentionedAppStillRoutesToPlanner() {
        let engine = FastPathEngine(appResolver: nil)
        let ardia = MentionedApplication(bundleID: "com.ardia.app", displayName: "Ardia")

        let composite = engine.evaluate(
            transcript: makeTranscript("abre @Ardia e cria uma nova nota", mentions: [ardia]),
            sessionOpen: true,
            snapshot: nil,
            lastActionLine: nil
        )
        #expect(composite.route == .planner)

        let openEnded = engine.evaluate(
            transcript: makeTranscript("cria um lembrete no @Ardia", mentions: [ardia]),
            sessionOpen: true,
            snapshot: nil,
            lastActionLine: nil
        )
        #expect(openEnded.route == .planner)
    }
}
