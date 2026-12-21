import Foundation
import Testing
@testable import VersaillesCore

/// Segmentation of the video utterance without commas, repeat words ("mais", "more", "up"), and the verbs that
/// only cut a clause when what follows is a known screen command.
@Suite("Live speech repairs")
struct LiveSpeechRepairTests {
    private let engine = FastPathEngine()

    private func transcript(_ text: String, final: Bool = false) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR",
                          startedAt: now, updatedAt: now, providerID: "apple")
    }

    private final class TestClock: @unchecked Sendable { var instant = ContinuousClock.now }

    private func make() -> (LiveSpeechCoordinator, @Sendable (Duration) -> Void) {
        let clock = TestClock()
        return (LiveSpeechCoordinator(fastPath: engine, now: { clock.instant }), { clock.instant += $0 })
    }

    private func speak(_ partials: [String], into coordinator: inout LiveSpeechCoordinator,
                       advance: @Sendable (Duration) -> Void) -> [LiveSpeechRequest] {
        var requests: [LiveSpeechRequest] = []
        for partial in partials {
            requests += coordinator.ingest(transcript(partial))
            advance(LiveSpeechSegmenter.stabilityDelay)
            requests += coordinator.poll()
        }
        advance(LiveSpeechSegmenter.pauseDelay)
        requests += coordinator.poll()
        return requests
    }

    private func growing(_ text: String) -> [String] {
        let words = text.split(separator: " ")
        return (1...words.count).map { words.prefix($0).joined(separator: " ") }
    }

    private func texts(_ requests: [LiveSpeechRequest]) -> [String] {
        requests.compactMap {
            switch $0.kind {
            case let .immediate(t), let .clauseTurn(t): t.text
            default: nil
            }
        }
    }

    // MARK: - The video utterance without commas (the recognizer rarely writes them)

    @Test func thePortugueseVideoUtteranceWithoutCommasActsOncePerClause() {
        var (coordinator, advance) = make()
        let text = "tela cheia pausa o vídeo pula pra metade sai do vídeo vai pro x.com rola pra baixo mais sobe"
        let requests = speak(growing(text), into: &coordinator, advance: advance)
        #expect(texts(requests) == ["tela cheia", "pausa o vídeo", "pula pra metade", "sai do vídeo", "vai pro x.com",
                                    "rola pra baixo", "mais", "sobe"])
        let final = coordinator.ingest(transcript("Tela cheia, pausa o vídeo, pula pra metade, sai do vídeo, vai pro x.com, "
            + "rola pra baixo, mais, sobe.", final: true))
        guard case .finalHandled? = final.first?.kind else { Issue.record("final repeated a clause: \(final)"); return }
    }

    @Test func theEnglishVideoUtteranceWithoutCommasActsOncePerClause() {
        var (coordinator, advance) = make()
        let text = "full screen pause the video skip to halfway exit the video take me to x.com scroll down more up"
        let requests = speak(growing(text), into: &coordinator, advance: advance)
        #expect(texts(requests) == ["full screen", "pause the video", "skip to halfway", "exit the video",
                                    "take me to x.com", "scroll down", "more", "scroll up"])
        let final = coordinator.ingest(transcript("Full screen, pause the video, skip to halfway, exit the video, "
            + "take me to x.com, scroll down, more, up.", final: true))
        guard case .finalHandled? = final.first?.kind else { Issue.record("final repeated a clause: \(final)"); return }
    }

    @Test func aFullScreenPhraseStartsAClauseWithoutAComma() {
        for text in ["tela cheia pausa o vídeo", "full screen pause the video", "fullscreen pause the video"] {
            var segmenter = LiveSpeechSegmenter()
            let result = segmenter.ingest(text)
            #expect(result.ready.count == 1, "\(text): \(result)")
            #expect(result.remaining.contains("pausa") || result.remaining.contains("pause"))
        }
    }

    // MARK: - Repeat words

    @Test func repeatWordsAfterAClauseOpenAClauseOfTheirOwn() {
        var pt = LiveSpeechSegmenter()
        let a = pt.ingest("rola pra baixo, mais, sobe")
        #expect(a.ready.map(\.text) == ["rola pra baixo", "mais"])
        #expect(a.remaining == "sobe")
        var en = LiveSpeechSegmenter()
        let b = en.ingest("scroll down, more, up")
        #expect(b.ready.map(\.text) == ["scroll down", "more"])
        #expect(b.remaining == "up")
        var connected = LiveSpeechSegmenter()
        let c = connected.ingest("rola pra baixo e mais um pouco e sobe")
        #expect(c.ready.map(\.text) == ["rola pra baixo", "mais um pouco"])
        var little = LiveSpeechSegmenter()
        let d = little.ingest("scroll down, a bit more, down")
        #expect(d.ready.map(\.text) == ["scroll down", "a bit more"])
    }

    @Test func aRepeatWordDoesNotCutABareScrollVerb() {
        var segmenter = LiveSpeechSegmenter()
        let result = segmenter.ingest("scroll, down")
        #expect(result.ready.isEmpty)
        var pt = LiveSpeechSegmenter()
        #expect(pt.ingest("desce mais").ready.isEmpty)
    }

    @Test func aRepeatClauseScrollsAgainAndUpAndDownScrollTheWayTheySay() {
        var (coordinator, advance) = make()
        let requests = speak(growing("rola pra baixo, mais, sobe"), into: &coordinator, advance: advance)
        #expect(requests.map(\.clause) == [.scroll, .scroll, .scroll])
        var (english, advanceEnglish) = make()
        let second = speak(growing("scroll down, more, up"), into: &english, advance: advanceEnglish)
        #expect(second.map(\.clause) == [.scroll, .scroll, .scroll])
        #expect(texts(second).last == "scroll up")
    }

    // MARK: - The new verbs cut without punctuation only before a known screen command

    @Test func aNewVerbDoesNotCutASentenceInTheMiddle() {
        for text in ["show me what I should take", "mostra o que eu preciso pula", "show me how it will go",
                     "mostra o que eu devo sai"] {
            var segmenter = LiveSpeechSegmenter()
            #expect(segmenter.ingest(text).ready.isEmpty, "\(text) was cut")
        }
    }

    @Test func aNewVerbStillCutsBeforeAKnownScreenCommand() {
        let cases: [(String, [String])] = [
            ("mostra as notas pausa o vídeo", ["mostra as notas"]),
            ("show the page scroll down", ["show the page"]),
            ("abre o Safari vai pro x.com", ["abre o Safari"]),
            ("open the page take me to x.com", ["open the page"]),
            ("abre as notas sai do vídeo", ["abre as notas"]),
            ("open settings exit the video", ["open settings"]),
        ]
        for (text, ready) in cases {
            var segmenter = LiveSpeechSegmenter()
            #expect(segmenter.ingest(text).ready.map(\.text) == ready, "\(text)")
        }
    }
}
