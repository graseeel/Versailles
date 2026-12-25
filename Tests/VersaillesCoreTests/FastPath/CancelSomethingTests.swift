import Foundation
import Testing
@testable import VersaillesCore

/// "Cancela a reunião das três" was read as "pare", and the request was lost.
@Suite("Cancelling something is a request")
struct CancelSomethingTests {
    static let things = [
        "cancela a reunião das três", "cancela a pizza", "cancel my two o'clock with Dana", "cancela o alarme", "cancela a minha assinatura", "cancela reunião de amanhã",
        "cancel the meeting", "cancel dinner tonight", "por favor cancela a reunião das três", "pode cancelar a consulta de sexta", "please cancel my subscription",
        "cancela o pedido da pizza", "cancel that meeting", "cancela essa reunião", "cancela todos os alarmes",
        "cancela o pedido 12", "cancela meu pedido", "cancela o pedido de ontem", "cancel my order", "cancel the 3 pm meeting",
    ]
    static let stops = [
        "cancela", "cancela isso", "cancela por favor", "cancel that", "cancel", "cancela tudo", "cancela aí", "cancela agora", "cancela o pedido", "cancela a ação",
        "cancela esse pedido", "cancela o último pedido", "cancel it", "cancel it please", "cancel the request", "cancel everything", "por favor cancela",
        // In doubt it stops.
        "cancela a", "cancela não quero mais", "cancela que eu mudei de ideia", "cancela, deixa como estava", "cancela o que você está fazendo", "cancela o pedido que eu fiz",
        "cancel never mind", "cancel what you are doing", "cancela abre o Safari", "cancela eu errei", "cancela essa",
    ]

    /// Asked politely, or going on after "chega": with nothing running they are a request, and with something a stop.
    static let atRest = ["pode cancelar", "pode cancelar isso", "can you cancel?", "chega mais perto", "chega de música", "chega, para a música"]

    private final class Clock: @unchecked Sendable { var instant = ContinuousClock.now }

    private func isStop(_ text: String, isAtWork: Bool) -> Bool {
        StopPhrases.isStop(normalized: TextNormalizer.normalize(text), config: .default, isAtWork: isAtWork)
    }
    private func said(_ text: String, final: Bool = true, pause: Bool = false) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "apple-speech",
                          origin: .shortcut, endsSegment: pause, soundWhileSaid: false)
    }

    @Test(arguments: things)
    func goesToTheModelWithNothingToStop(text: String) {
        #expect(!isStop(text, isAtWork: false))
        let decision = FastPathEngine().evaluate(transcript: said(text), sessionOpen: true, snapshot: nil, lastActionLine: nil)
        #expect(!decision.stop && decision.route == .planner)
    }

    @Test(arguments: things + stops)
    func stopsWhatRuns(text: String) { #expect(isStop(text, isAtWork: true)) }

    @Test(arguments: stops)
    func alwaysStops(text: String) {
        #expect(isStop(text, isAtWork: false))
        #expect(FastPathEngine().evaluate(transcript: said(text), sessionOpen: true, snapshot: nil, lastActionLine: nil).stop)
    }

    private func evaluate(_ text: String) -> FastPathDecision {
        FastPathEngine().evaluate(transcript: said(text), sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    @Test(arguments: atRest)
    func isARequestWithNothingRunning(text: String) {
        #expect(!isStop(text, isAtWork: false))
        #expect(isStop(text, isAtWork: true))
        #expect(!evaluate(text).stop)
    }

    @Test(arguments: [
        "chega", "já chega", "chega agora", "chega disso", "chega, para tudo", "chega, pode parar", "chega de agir", "pode parar", "can you stop",
        "para", "pare", "stop", "cancela", "please cancel",
    ])
    func stillStopsAtOnce(text: String) {
        #expect(isStop(text, isAtWork: false))
        #expect(evaluate(text).stop)
    }

    @Test("'chega' and an order does the order, and a word that only goes on is no order")
    func enoughThenAnOrder() {
        for (text, order) in [("Chega, para a música", "para a música"), ("Já chega, para a música", "para a música")] {
            let decision = evaluate(text), asked = evaluate(order)
            #expect(decision.route == .local && decision.intent != nil, "\(text)")
            #expect(decision.intent == asked.intent && decision.actions == asked.actions, "\(text)")
        }
        for text in ["Chega mais perto", "pode cancelar"] {
            let decision = evaluate(text)
            #expect(decision.actions.isEmpty && decision.intent == nil, "\(text)")
        }
    }

    /// Held with the shortcut, "pode cancelar" waits for the end, and "chega… mais perto" goes whole to it.
    @Test func heldRequestsAtRestWaitForTheFinal() {
        let clock = Clock()
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(), now: { clock.instant })
        _ = live.ingest(said("Pode cancelar", final: false, pause: true))
        clock.instant += .milliseconds(1_300)
        #expect(!live.poll().contains {
            switch $0.kind {
            case .stop, .clauseTurn: true
            default: false
            }
        })
        var other = LiveSpeechCoordinator(fastPath: FastPathEngine(), now: { clock.instant })
        _ = other.ingest(said("Chega", final: false, pause: true))
        clock.instant += .milliseconds(1_300)
        #expect(other.poll().contains { if case .stop = $0.kind { true } else { false } })
        guard case let .finalTurn(turn)? = other.ingest(said("Chega mais perto")).first?.kind else {
            Issue.record("no final turn")
            return
        }
        #expect(turn.text == "Chega mais perto")
    }

    @Test(arguments: ["não cancela a reunião", "ele cancela a reunião", "a reunião"])
    func isNoStopEither(text: String) {
        #expect(!isStop(text, isAtWork: false) && !isStop(text, isAtWork: true))
    }

    /// With the shortcut held, a pause after "cancela" stops at once; the words that follow make a request of the whole.
    @Test func aPauseAfterTheVerbLosesNothing() {
        let clock = Clock()
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(), now: { clock.instant })
        _ = live.ingest(said("Cancela", final: false, pause: true))
        clock.instant += .milliseconds(1_300)
        #expect(live.poll().contains { if case .stop = $0.kind { true } else { false } })
        guard case let .finalTurn(turn)? = live.ingest(said("Cancela a reunião das três")).first?.kind else {
            Issue.record("no final turn")
            return
        }
        #expect(turn.text == "Cancela a reunião das três")
    }

    /// What it does is not undone by the words that take it back, so it waits for the end.
    @Test func neverRunsBeforeTheFinal() {
        let clock = Clock()
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(), now: { clock.instant })
        _ = live.ingest(said("Cancela a reunião das três, abre as notas", final: false, pause: true))
        clock.instant += .milliseconds(1_300)
        #expect(!live.poll().contains { if case .clauseTurn = $0.kind { true } else { false } })
    }

    /// With a clause of the same speech on its way there is something to stop, and "pode cancelar" is about it.
    @Test(arguments: ["pode cancelar", "can you cancel", "chega de rolar", "chega, não quero mais"])
    func heldAfterAClauseThatRunsItStillStops(text: String) {
        let clock = Clock()
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(), now: { clock.instant })
        _ = live.ingest(said("Resume essa página e rola pra baixo", final: false, pause: true))
        #expect(live.poll().contains { if case .clauseTurn = $0.kind { true } else { false } })
        _ = live.ingest(said("Resume essa página e rola pra baixo, \(text)", final: false, pause: true))
        clock.instant += .milliseconds(1_300)
        #expect(live.poll().contains { if case .stop = $0.kind { true } else { false } }, "\(text)")
    }

    /// What there is enough of is not asked for: it is never done.
    @Test(arguments: [
        "Chega, não rola pra baixo", "Chega, não desce a página", "Chega, não fica rolando", "Chega de tela cheia", "Já chega de tela cheia",
        "Chega dessa música", "Enough, don't scroll down", "Enough full screen", "Enough of the full screen", "That's enough volume",
    ])
    func whatThereIsEnoughOfIsNeverDone(text: String) {
        let decision = evaluate(text)
        #expect(decision.actions.isEmpty && decision.intent == nil, "\(text)")
    }

    /// Nothing is asked in them: with nothing running they end there, as "chega" does.
    @Test(arguments: [
        "chega, não quero mais", "chega, deixa pra lá", "chega, já entendi", "chega, era só isso", "já chega, obrigado", "chega, vai dormir",
        "chega, para mim já deu", "enough, never mind", "enough, I got it", "that's enough, thank you", "enough of that", "chega, olha só",
        "chega mais cedo amanhã", "enough, more on that later",
    ])
    func givingUpIsNoRequest(text: String) {
        #expect(!StopPhrases.isRequestAtRest(normalized: TextNormalizer.normalize(text), config: .default), "\(text)")
        #expect(evaluate(text).stop, "\(text)")
    }

    /// An order, "mais" and where, or "de" and what: these ask for something, in both languages.
    @Test(arguments: [
        "chega mais perto", "chega mais pra cá", "chega de música", "chega dessa música", "chega com esse barulho", "chega, me mostra as notas",
        "chega, então aumenta o volume", "chega, vai pra próxima aba", "enough of the ads", "enough music", "enough, show me the notes",
        "that's enough, then turn up the volume", "enough, go back",
    ])
    func whatFollowsEnoughMayStillAsk(text: String) {
        #expect(StopPhrases.isRequestAtRest(normalized: TextNormalizer.normalize(text), config: .default), "\(text)")
        #expect(!evaluate(text).stop, "\(text)")
    }

    @Test("'enough' and an order does the order, as 'chega' does", arguments: [
        ("Enough, stop the music", "stop the music"), ("That's enough, scroll down", "scroll down"), ("Já chega, rola pra baixo", "rola pra baixo"),
        ("Chega, aumenta o volume", "aumenta o volume"), ("Enough, turn up the volume", "turn up the volume"),
        ("Chega, então aumenta o volume", "aumenta o volume"), ("That's enough, then turn up the volume", "turn up the volume"),
    ])
    func enoughThenAnOrderInBothLanguages(text: String, order: String) {
        let decision = evaluate(text), asked = evaluate(order)
        #expect(asked.route == .local && decision.route == .local, "\(text)")
        #expect(decision.intent == asked.intent && decision.actions == asked.actions, "\(text)")
    }

    /// Heard with no name and nothing running, what only tells or asks somebody is talk. With something running it is about it.
    @Test func whatIsSaidToSomebodyThere() {
        func normalized(_ text: String) -> String { TextNormalizer.normalize(text) }
        for text in ["pode cancelar", "você pode cancelar isso pra mim?", "chega de conversa", "chega, já entendi", "chega, não quero mais",
                     "chega um momento em que a gente cansa", "chega mais cedo amanhã", "could you cancel it?", "enough of that noise", "enough, I got it"] {
            #expect(StopPhrases.isTalkAtRest(normalized: normalized(text)), "\(text)")
            #expect(StopPhrases.isAboutWhatRuns(normalized: normalized(text)), "\(text)")
        }
        for text in ["chega", "já chega", "chega disso, por favor", "chega, para com isso", "chega, para a música", "enough", "enough already",
                     "enough, stop the music"] {
            #expect(!StopPhrases.isTalkAtRest(normalized: normalized(text)), "\(text)")
            #expect(StopPhrases.isAboutWhatRuns(normalized: normalized(text)), "\(text)")
        }
        // The name calls, before them or after them.
        for text in ["Versailles, pode cancelar", "Pode cancelar, Versailles", "Ei, Versailles, chega de rolar", "Versailles, can you cancel that?"] {
            #expect(!StopPhrases.isTalkAtRest(normalized: normalized(text)), "\(text)")
            #expect(StopPhrases.isAboutWhatRuns(normalized: normalized(text)), "\(text)")
            #expect(StopPhrases.isRequestAtRest(normalized: normalized(text), config: .default), "\(text)")
        }
        for text in ["cancela a reunião das três", "pode cancelar a consulta", "abre as notas", "enough people came to the party"] {
            #expect(!StopPhrases.isTalkAtRest(normalized: normalized(text)) && !StopPhrases.isAboutWhatRuns(normalized: normalized(text)), "\(text)")
        }
        for (text, stops) in [("enough scrolling up and down", true), ("enough people came to the party", false)] {
            #expect(StopPhrases.isStop(normalized: normalized(text), config: .default, isAtWork: true) == stops, "\(text)")
        }
    }

    /// Only the screen, or what runs, tells what is to be cancelled. A thing that is named tells by itself.
    @Test func askingOnlyToCancelNamesNothing() {
        func asksOnlyToCancel(_ text: String) -> Bool { StopPhrases.asksOnlyToCancel(normalized: TextNormalizer.normalize(text)) }
        for text in ["pode cancelar", "pode cancelar isso", "você pode cancelar?", "can you cancel?", "can you cancel it, please", "could you cancel that",
                     "pode cancelar esse, obrigado", "pode cancelar esse, não quero mais", "can you cancel that, thanks", "can you cancel that, I got it",
                     "can you cancel that one?", "can you cancel that for me"] {
            #expect(asksOnlyToCancel(text), "\(text)")
        }
        for text in ["pode cancelar a consulta de sexta", "can you cancel my appointment", "pode cancelar e abrir as notas", "cancela", "pode parar", "pode confirmar",
                     "pode cancelar aquele com a Dana", "can you cancel that reservation", "can you cancel that one with Dana", "can you cancel the no show"] {
            #expect(!asksOnlyToCancel(text), "\(text)")
        }
    }
}
