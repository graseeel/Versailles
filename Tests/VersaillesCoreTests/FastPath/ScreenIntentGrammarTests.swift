import Foundation
import Testing
@testable import VersaillesCore

/// Screen intents (full screen, media, seek, continuous scroll), the media pause that is not a stop, short
/// scroll follow-ups, and compound speech that must never collapse into one scroll.
@Suite struct ScreenIntentGrammarTests {
    let engine = FastPathEngine()

    /// Spoken with the shortcut held (session open, no wake word) or typed into the panel.
    func evaluate(_ text: String, typed: Bool = false, lastAction: String? = nil) -> FastPathDecision {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let transcript = Transcript(
            id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
            providerID: typed ? FastPathEngine.typedProviderID : "apple"
        )
        return engine.evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: lastAction)
    }

    func expectIntent(_ text: String, _ intent: ScreenIntent, sourceLocation: SourceLocation = #_sourceLocation) {
        for typed in [false, true] {
            let decision = evaluate(text, typed: typed)
            #expect(decision.stop == false, "\(text) (typed: \(typed))", sourceLocation: sourceLocation)
            #expect(decision.addressed, "\(text) (typed: \(typed))", sourceLocation: sourceLocation)
            #expect(decision.route == .local, "\(text) (typed: \(typed))", sourceLocation: sourceLocation)
            #expect(decision.actions.isEmpty, "\(text) (typed: \(typed))", sourceLocation: sourceLocation)
            #expect(decision.intent == intent, "\(text) (typed: \(typed))", sourceLocation: sourceLocation)
        }
    }

    // MARK: - Media pause is not a stop

    @Test func pausingTheVideoPausesAndDoesNotStop() {
        expectIntent("pausa o vídeo", .media(.pause))
        expectIntent("Pause the video", .media(.pause))
        expectIntent("pausar a música", .media(.pause))
        expectIntent("para o vídeo", .media(.pause))
        expectIntent("stop the music", .media(.pause))
        expectIntent("por favor pausa esse vídeo", .media(.pause))
    }

    @Test func barePauseAndWaitStillStop() {
        for text in ["pausa", "pause", "espera", "pausa tudo", "para", "stop", "wait", "pode parar"] {
            let decision = evaluate(text)
            #expect(decision.stop, "\(text)")
            #expect(decision.intent == nil, "\(text)")
        }
    }

    @Test func playingResumes() {
        expectIntent("continua o vídeo", .media(.play))
        expectIntent("play", .media(.play))
        expectIntent("resume the video", .media(.play))
        expectIntent("despausa o vídeo", .media(.play))
        expectIntent("dá play", .media(.play))
        expectIntent("unpause", .media(.play))
    }

    // MARK: - Full screen

    @Test func enteringAndLeavingFullScreen() {
        expectIntent("tela cheia", .fullScreen(enter: true))
        expectIntent("coloca em tela cheia", .fullScreen(enter: true))
        expectIntent("Enter fullscreen", .fullScreen(enter: true))
        expectIntent("full screen", .fullScreen(enter: true))
        expectIntent("go full screen", .fullScreen(enter: true))
        expectIntent("coloca o vídeo em tela cheia", .fullScreen(enter: true))
        expectIntent("sai da tela cheia", .fullScreen(enter: false))
        expectIntent("exit fullscreen", .fullScreen(enter: false))
        expectIntent("exit full screen", .fullScreen(enter: false))
    }

    @Test func leavingTheVideo() {
        expectIntent("sai do vídeo", .leaveMedia)
        expectIntent("exit the video", .leaveMedia)
    }

    @Test func fullScreenWordsInsideOtherSpeechAreNotAnIntent() {
        #expect(evaluate("a tela cheia de janelas abertas me irrita", typed: true).intent == nil)
        let maximize = switch HostSystem.current {
        case .mac: "press ctrl+cmd+f"
        case .windows: "press maximize-window"
        case .linux: "press ctrl+fn+f"
        }
        #expect(evaluate("maximiza a janela").actionLines == [maximize])
    }

    // MARK: - Seek

    @Test func seekingToAFractionOfTheMedia() {
        expectIntent("pula pra metade do vídeo", .seek(fraction: 0.5))
        expectIntent("skip to the halfway point", .seek(fraction: 0.5))
        expectIntent("can you skip to the halfway point", .seek(fraction: 0.5))
        expectIntent("vai para o meio do vídeo", .seek(fraction: 0.5))
        expectIntent("vai para 30% do vídeo", .seek(fraction: 0.3))
        expectIntent("skip to 75 percent", .seek(fraction: 0.75))
        expectIntent("pula para 25 por cento do vídeo", .seek(fraction: 0.25))
        expectIntent("volta pro começo do vídeo", .seek(fraction: 0))
        expectIntent("skip to three quarters of the video", .seek(fraction: 0.75))
    }

    @Test func anyPartOfTheMediaIsAPlace() {
        for (text, taken, whole) in [
            ("vai para um terço do vídeo", 1, 3), ("pula pra 1/3 do vídeo", 1, 3), ("pula pra 1/3", 1, 3),
            ("vai pra dois terços do filme", 2, 3), ("pula 2/3 do vídeo", 2, 3), ("coloca em 3/4 do vídeo", 3, 4),
            ("vai pra um quarto da música", 1, 4), ("pula pra três quartos", 3, 4), ("jump to two thirds of the video", 2, 3),
            ("skip to a third of the video", 1, 3), ("skip to 2/5 of the movie", 2, 5)
        ] {
            expectIntent(text, .seek(fraction: Double(taken) / Double(whole)))
        }
    }

    @Test func thePlaceIsWhatCountsHoweverItIsAskedFor() {
        for text in ["vai lá pro meio do vídeo", "pula lá pro meio", "go back to the middle of the video"] {
            expectIntent(text, .seek(fraction: 0.5))
        }
        expectIntent("volta lá pro comecinho do vídeo", .seek(fraction: 0))
        expectIntent("go back to the beginning of the video", .seek(fraction: 0))
        expectIntent("pula pro finalzinho do vídeo", .seek(fraction: 1))
        expectIntent("fast forward to the end of the video", .seek(fraction: 1))
        for text in ["pula para os 15 minutos", "vai pros 15 minutos", "vai lá pros 15 minutos do vídeo"] {
            expectIntent(text, .seekTo(seconds: 900))
        }
    }

    @Test func partsOfOtherThingsAreNotSeeks() {
        for text in ["vai pra três quartos e dois banheiros", "vai pra um terço da página", "pula duas, três vezes",
                     "pula 2, 3 vídeos", "pula 1, 2", "2/3 de 90", "vai lá pro final da página", "vai lá", "volta lá"] {
            #expect(evaluate(text, typed: true).intent == nil, "\(text)")
        }
    }

    @Test func percentagesOfOtherThingsAreNotSeeks() {
        #expect(evaluate("aumenta o volume para 50%", typed: true).intent == nil)
        #expect(evaluate("vai para o meio da página", typed: true).intent == nil)
        #expect(evaluate("zoom to 75 percent", typed: true).intent == nil)
        #expect(evaluate("skip to 150 percent", typed: true).intent == nil)
    }

    // MARK: - Continuous scroll

    @Test func scrollingUntilTold() {
        expectIntent("continua rolando pra baixo até eu falar pare", .scrollContinuously(up: false))
        expectIntent("keep scrolling down continuously until I say stop", .scrollContinuously(up: false))
        expectIntent("Can you just keep scrolling down continuously until I say stop?", .scrollContinuously(up: false))
        expectIntent("rola pra cima sem parar", .scrollContinuously(up: true))
        expectIntent("keep scrolling up", .scrollContinuously(up: true))
    }

    // MARK: - Short scroll follow-ups

    @Test func shortScrollWords() {
        #expect(evaluate("desce").actionLines == ["scroll focused 0,-400"])
        #expect(evaluate("desce mais").actionLines == ["scroll focused 0,-400"])
        #expect(evaluate("sobe").actionLines == ["scroll focused 0,400"])
        #expect(evaluate("sobe um pouco").actionLines == ["scroll focused 0,400"])
        let up = "scroll focused 0,400"
        #expect(evaluate("mais", lastAction: up).actionLines == [up])
        #expect(evaluate("more", lastAction: up).actionLines == [up])
        #expect(evaluate("mais um pouco", lastAction: "scroll focused 0,-400").actionLines == ["scroll focused 0,-400"])
        // "mais" after anything but a scroll repeats nothing.
        #expect(evaluate("mais", lastAction: "press cmd+t").actions.isEmpty)
        #expect(evaluate("mais", typed: true).actions.isEmpty)
    }

    // MARK: - Compound speech never collapses into one scroll

    @Test func compoundSpeechIsNotOneScroll() {
        let compound = [
            "rola pra baixo, rola pra baixo, rola pra cima",
            "Entra em tela cheia, pausa o vídeo, sai do vídeo, vai pro x.com, rola pra baixo, rola pra baixo",
            "Enter fullscreen, pause the video, exit the video, take me to X, scroll down, scroll down, scroll up",
            "pausa o vídeo, rola pra baixo",
            "tela cheia, rola pra baixo",
            "scroll down, click the first video",
        ]
        for text in compound {
            for typed in [false, true] {
                let decision = evaluate(text, typed: typed)
                #expect(decision.stop == false, "\(text) (typed: \(typed))")
                #expect(decision.addressed, "\(text) (typed: \(typed))")
                #expect(decision.route == .planner, "\(text) (typed: \(typed))")
                #expect(decision.reason == .compositeCommand, "\(text) (typed: \(typed))")
                #expect(decision.actions.isEmpty, "\(text) (typed: \(typed))")
                #expect(decision.intent == nil, "\(text) (typed: \(typed))")
            }
        }
    }

    @Test func singleScrollWithPolitenessStaysLocal() {
        for text in ["rola pra baixo", "por favor rola pra baixo", "rapido rola pra baixo", "please scroll down",
                     "rola para baixo agora", "scroll down please"] {
            #expect(evaluate(text).actionLines == ["scroll focused 0,-400"], "\(text)")
        }
    }
}
