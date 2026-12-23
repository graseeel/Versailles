import Foundation
import Testing
@testable import VersaillesCore

private struct OriginCatalog: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        switch TextNormalizer.normalize(name) {
        case "notas", "notes": FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes")
        default: nil
        }
    }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
}

/// Whoever pressed the shortcut is talking to the assistant (voice test of 21/12/2026, 15h25: "Abro os notas no meu
/// Mac", "Crio uma nova nota" and "Abro notas" were set aside as side conversation, because the recognizer wrote
/// verbs the grammar's list does not have). These tests go straight to the engine, with no `SpokenImperatives`.
@Suite("Request origin: called or overheard")
struct RequestOriginTests {
    private let engine = FastPathEngine(appResolver: OriginCatalog())

    private func evaluate(_ text: String, _ origin: RequestOrigin?, final: Bool = true, sessionOpen: Bool = true,
                          providerID: String = "apple") -> FastPathDecision {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return engine.evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now,
                                   updatedAt: now, providerID: providerID, origin: origin),
            sessionOpen: sessionOpen, snapshot: nil, lastActionLine: nil
        )
    }

    /// Requests whose first word is no known command verb, as heard or as said.
    static let unreadRequests = [
        "Criei uma nova nota", "Abri as notas ontem",
        "o volume tá muito alto", "essa janela tá na frente de tudo", "do começo",
        "Opened the notes on my Mac", "Creating a new note", "Opens notes",
        "the volume is way too loud", "this window is in the way", "from the beginning",
    ]

    @Test("a request made with the shortcut goes on to the planner, whatever its first word", arguments: unreadRequests)
    func calledSpeechIsNeverSetAside(_ text: String) {
        for sessionOpen in [true, false] {
            let decision = evaluate(text, .shortcut, sessionOpen: sessionOpen)
            #expect(decision.addressed)
            #expect(decision.route == .planner, "\(decision)")
        }
    }

    /// "Abre" misheard, and the whole name of an installed app: opened at once, when the person called.
    @Test(arguments: ["Abro os notas no meu Mac", "Abro notas", "Abriu o Notas"])
    func aMisheardOpeningOfAnAppOpensIt(_ text: String) {
        #expect(evaluate(text, .shortcut).actions == [.openApplication(name: "Notas")])
        #expect(evaluate(text, .openMicrophone).route == .ignore)
        #expect(evaluate(text, nil).route == .ignore)
    }

    /// The order with its verb heard in the first person (`SaidRequest`).
    @Test func aFirstPersonHeardForAnOrderIsDone() {
        #expect(evaluate("Crio uma nova nota", .shortcut).actions.count == 1)
        #expect(evaluate("Crio uma nova nota", .openMicrophone).route == .ignore)
        #expect(evaluate("Crio uma nova nota", nil).route == .ignore)
    }

    @Test("the same words overheard by an open microphone are still set aside", arguments: unreadRequests)
    func overheardSpeechIsSetAside(_ text: String) {
        #expect(evaluate(text, .openMicrophone).reason == .notAddressed)
        #expect(evaluate(text, .openMicrophone).route == .ignore)
        // A transcript that does not say where it came from is overheard.
        #expect(evaluate(text, nil).reason == .notAddressed)
    }

    @Test("side conversation stays ignored with the microphone open", arguments: [
        "Versailles is really crowded today", "a Versailles de hoje está lotada de turistas",
        "minha mãe ligou ontem, parece que vai chover", "did you see what he said last night?",
    ])
    func sideConversation(_ text: String) {
        #expect(evaluate(text, .openMicrophone).route == .ignore)
        #expect(evaluate(text, .openMicrophone).addressed == false)
    }

    @Test("noise and leftovers of speech cost nothing, called or not", arguments: [
        "hum", "Hum.", "hmm", "é", "tá bom", "Tá bom.", "tá bom, valeu", "beleza", "ok", "okay", "thanks", "uh",
    ])
    func noiseIsFree(_ text: String) {
        for origin in RequestOrigin.allCases {
            let decision = evaluate(text, origin)
            #expect(decision.route == .ignore, "\(origin): \(decision)")
            #expect(decision.actions.isEmpty)
        }
        #expect(evaluate(text, .shortcut).reason == .trivialFragment)
    }

    @Test("a stop still comes before everything", arguments: ["para", "pare", "cancela", "stop", "never mind"])
    func stopComesFirst(_ text: String) {
        for origin in RequestOrigin.allCases {
            #expect(evaluate(text, origin).stop, "\(origin)")
        }
    }

    @Test("half a sentence is still answered as half a sentence")
    func incompleteStaysIncomplete() {
        #expect(evaluate("abre o", .shortcut).reason == .incompleteUtterance)
    }

    @Test("what the grammar already reads does not change with the origin")
    func theGrammarIsTheSame() {
        for text in ["abre as notas", "rola pra baixo", "tela cheia", "open notes", "scroll down"] {
            let called = evaluate(text, .shortcut), overheard = evaluate(text, .openMicrophone)
            #expect(called == overheard, "\(text)")
            #expect(called.route == .local, "\(text)")
        }
    }

    @Test("a partial is no request yet: it starts no planner draft of its own")
    func partialsKeepTheOldReading() {
        #expect(evaluate("o volume tá", .shortcut, final: false).route == .ignore)
        #expect(evaluate("abre as notas", .shortcut, final: false).route == .local)
    }

    // MARK: - The transcript carries it

    private func transcript(providerID: String, origin: RequestOrigin?) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: "oi", isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                          providerID: providerID, origin: origin)
    }

    @Test("the keyboard is typed, any other provider is overheard until someone says otherwise")
    func defaults() {
        #expect(transcript(providerID: "keyboard", origin: nil).origin == .typed)
        #expect(transcript(providerID: "apple", origin: nil).origin == .openMicrophone)
        #expect(transcript(providerID: "apple", origin: .shortcut).origin == .shortcut)
    }

    @Test("it survives coding, and transcripts written before it still decode")
    func coding() throws {
        for (provider, origin) in [("apple", RequestOrigin.shortcut), ("apple", .openMicrophone), ("keyboard", .typed)] {
            let original = transcript(providerID: provider, origin: origin)
            let decoded = try JSONDecoder().decode(Transcript.self, from: JSONEncoder().encode(original))
            #expect(decoded == original)
        }
        let plain = try JSONEncoder().encode(transcript(providerID: "apple", origin: nil))
        #expect(!String(decoding: plain, as: UTF8.self).contains("origin"))
    }
}

/// While the shortcut is held, a stretch the grammar does not read by itself waits for the end of the speech.
@Suite("Live speech: a stretch the grammar does not read waits")
struct LiveSpeechUnreadClauseTests {
    private final class TestClock: @unchecked Sendable { var instant = ContinuousClock.now }
    private let clock = TestClock()

    private func transcript(_ text: String, final: Bool = false) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now, updatedAt: now,
                          providerID: "apple", origin: .shortcut)
    }

    private func make() -> LiveSpeechCoordinator {
        LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: OriginCatalog()), now: { [clock] in clock.instant })
    }

    private func speak(_ partials: [String], into coordinator: inout LiveSpeechCoordinator,
                       pause: Bool = false) -> [LiveSpeechRequest] {
        var requests: [LiveSpeechRequest] = []
        for partial in partials {
            requests += coordinator.ingest(transcript(partial))
            clock.instant += pause ? LiveSpeechSegmenter.pauseDelay : LiveSpeechSegmenter.stabilityDelay
            requests += coordinator.poll()
        }
        return requests
    }

    private func ran(_ requests: [LiveSpeechRequest]) -> [Transcript] {
        requests.compactMap {
            switch $0.kind {
            case let .immediate(transcript), let .clauseTurn(transcript): transcript
            default: nil
            }
        }
    }

    @Test("it is no turn of its own, and the final reads it whole with what follows", arguments: [
        "o volume tá muito alto, abre as notas", "do começo, abre as notas",
        "the volume is too loud, open notes",
    ])
    func unreadStretchWaits(_ text: String) {
        var coordinator = make()
        let requests = speak([text], into: &coordinator)
        #expect(ran(requests).isEmpty, "\(requests)")
        guard case .deferred? = requests.first?.kind else { Issue.record("did not wait: \(requests)"); return }
        let final = coordinator.ingest(transcript(text, final: true))
        guard case let .finalTurn(whole)? = final.first?.kind, final.count == 1 else { Issue.record("\(final)"); return }
        #expect(whole.text == text)
        #expect(whole.origin == .shortcut)
    }

    @Test("said after a clause that already ran, the end takes the whole sentence, marked, and nothing runs twice")
    func unreadStretchAfterAClauseThatRan() {
        var coordinator = make()
        let requests = speak(["rola pra baixo", "rola pra baixo do começo, abre as notas"], into: &coordinator, pause: true)
        #expect(ran(requests).map(\.text) == ["rola pra baixo"], "\(requests)")
        let final = coordinator.ingest(transcript("Rola pra baixo do começo, abre as notas.", final: true))
        guard case let .finalTurn(rest)? = final.first?.kind else { Issue.record("\(final)"); return }
        #expect(rest.text == "Rola pra baixo do começo, abre as notas.")
        #expect(rest.continuesLastAction)
        #expect(rest.origin == .shortcut)
        #expect(final.first?.skippedClauses == 0)
    }

    @Test("a clause the grammar reads still runs early, and says it came from the shortcut")
    func readClausesStillRunEarly() {
        var coordinator = make()
        let requests = speak(["take me to X, rola pra baixo, sobe"], into: &coordinator)
        #expect(ran(requests).map(\.text) == ["take me to X", "rola pra baixo"], "\"sobe\" alone waits: it may be \"sobe o arquivo\"")
        #expect(ran(requests).allSatisfy { $0.origin == .shortcut })
    }

    @Test("a stop is not held back by a stretch that waits")
    func stopIsNotHeldBack() {
        var coordinator = make()
        let requests = speak(["o volume tá muito alto, para, abre as notas"], into: &coordinator)
        #expect(requests.contains { if case .stop = $0.kind { true } else { false } }, "\(requests)")
    }
}
