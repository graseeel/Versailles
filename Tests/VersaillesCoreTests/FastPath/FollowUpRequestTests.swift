import Foundation
import Testing
@testable import VersaillesCore

/// "Mais 10", "de novo": words that go on with the request just done, and the talk that only sounds like them.
@Suite("Going on with the last request")
struct FollowUpRequestTests {
    private static let down = "scroll focused 0,-400"
    private static let undo = "press cmd+z", zoomIn = "press cmd+equal"

    private func evaluate(_ text: String, after line: String? = nil, locale: String = "pt-BR", origin: RequestOrigin = .openMicrophone, system: HostSystem = .current) -> FastPathDecision {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return FastPathEngine(system: system).evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: locale, startedAt: now, updatedAt: now,
                                   providerID: "apple-speech", origin: origin),
            sessionOpen: true, snapshot: nil, lastActionLine: line)
    }

    // MARK: - With nothing before

    @Test(arguments: [
        ("mais 10 segundos", 10), ("Mais dez segundos.", 10), ("10 segundos pra frente", 10), ("dez segundos para frente", 10),
        ("mais 10 segundos, por favor", 10), ("another 10 seconds", 10), ("10 more seconds", 10), ("ten more seconds", 10),
        ("10 seconds forward", 10), ("um minuto pra frente", 60),
        ("menos 10 segundos", -10), ("10 segundos pra trás", -10), ("30 segundos para trás", -30), ("10 seconds back", -10),
    ])
    func aTimeWithNoVerb(_ said: String, _ seconds: Int) {
        for origin in [RequestOrigin.openMicrophone, .shortcut] {
            #expect(evaluate(said, origin: origin).intent == .skip(seconds: seconds), "\(said)")
        }
    }

    @Test(arguments: [
        "mais", "mais um pouco", "só mais um pouquinho", "de novo", "mais uma vez", "outra vez", "again", "a bit more", "one more time", "mais 10",
        "mais um segundo", "só mais 10 segundos", "just 10 more seconds", "mais cinco minutos", "five more minutes", "another minute",
        "10 minutos atrás", "10 segundos", "mais uns 10 segundos", "about 10 more seconds",
    ])
    func withNothingBeforeItIsNoRequest(_ said: String) {
        let decision = evaluate(said)
        #expect(decision.intent == nil && decision.actions.isEmpty)
        #expect(!OpenMicrophoneFilter.isForTheAssistant(said, route: decision.route))
    }

    // MARK: - After a time

    @Test(arguments: [
        ("mais 10", 10), ("mais 5 segundos", 5), ("mais um minuto", 60), ("mais um minuto e meio", 90), ("another 5 seconds", 5),
        ("another minute", 60), ("5 more", 5), ("mais", 30), ("mais um pouco", 30), ("Só mais um pouquinho.", 30), ("de novo", 30),
        ("De novo, por favor.", 30), ("mais uma vez", 30), ("outra vez", 30), ("again", 30), ("a bit more", 30), ("one more time", 30),
        ("e mais um pouco", 30), ("Versailles, mais 10", 10), ("só mais 10 segundos", 10), ("mais uns 10 segundos", 10), ("about 10 more seconds", 10),
    ])
    func theSameWay(_ said: String, _ seconds: Int) {
        #expect(evaluate(said, after: "skip 30").intent == .skip(seconds: seconds))
        #expect(evaluate(said, after: "skip -30").intent == .skip(seconds: -seconds))
    }

    @Test(arguments: [
        ("volta 5", -5), ("volta um pouco", -30), ("volta mais um pouco", -30), ("volta 5 segundos", -5), ("menos 10 segundos", -10),
        ("volta uns dois minutos", -120), ("go back 5", -5), ("go back a bit", -30), ("avança 5", 5), ("pula mais 5", 5), ("avança um pouco", 30), ("mais 10 segundos pra frente", 10),
        ("10 segundos pra trás", -10),
    ])
    func aWayOfTheirOwn(_ said: String, _ seconds: Int) {
        for line in ["skip 30", "skip -30"] { #expect(evaluate(said, after: line).intent == .skip(seconds: seconds), "\(said) after \(line)") }
    }

    @Test func aBareReturnStillGoesBackAPage() {
        #expect(evaluate("volta", after: "skip 10").actionLines == evaluate("volta").actionLines)
        #expect(evaluate("anterior", after: "skip 10").intent == evaluate("anterior").intent)
    }

    // MARK: - After the rest

    private static let more = ["mais", "mais um pouco", "só mais um pouquinho", "de novo", "mais uma vez", "outra vez", "again", "a bit more", "one more time"]
    private static let once = ["de novo", "mais uma", "mais uma vez", "outra vez", "again", "one more", "one more time"]

    @Test(arguments: ["pt-BR", "en-US"])
    func whatHasAnAmount(locale: String) {
        for said in Self.more {
            for steps in [1, 2, 4, -1, -2, -4] {
                #expect(evaluate(said, after: "volume \(steps)", locale: locale).intent == .volume(steps: steps), "\(said) \(steps)")
            }
            for line in [Self.zoomIn, "press cmd+minus", Self.down, "scroll focused 0,400"] {
                #expect(evaluate(said, after: line, locale: locale).actionLines == [line], "\(said) after \(line)")
            }
        }
        for line in ["volume 2", Self.zoomIn, Self.down] { #expect(evaluate("mais 10", after: line).route == .ignore) }
    }

    @Test(arguments: ["pt-BR", "en-US"])
    func whatIsCounted(locale: String) throws {
        let redo = try Action.press(#require(CommonCommand.redo.keys().first)).line
        for said in Self.once {
            for named in ["heard", "media", "alone"] {
                #expect(evaluate(said, after: "track next \(named)", locale: locale).intent == .media(.next), "\(said)")
                #expect(evaluate(said, after: "track previous \(named)", locale: locale).intent == .media(.previous), "\(said)")
            }
            for line in [Self.undo, redo] { #expect(evaluate(said, after: line, locale: locale).actionLines == [line], "\(said) after \(line)") }
            for line in [TabCommands.switchedLine, "press ctrl+tab"] where TabCommands.isSwitchLine(line) {
                #expect(evaluate(said, after: line, locale: locale).actions == TabCommands.actions(offset: 1), "\(said) after \(line)")
            }
        }
        for line in ["track next media", Self.undo] { #expect(evaluate("mais", after: line).route == .ignore) }
    }

    @Test func redoFollowsOnlyItsOwnSystem() {
        let cases: [(system: HostSystem, own: String, other: String, otherSpoken: String)] = [
            (.mac, "press shift+cmd+z", "press cmd+y", "aperta command y"),
            (.windows, "press cmd+y", "press shift+cmd+z", "aperta control shift z"),
        ]
        for entry in cases {
            let otherPressed = evaluate(entry.otherSpoken, origin: .shortcut, system: entry.system)
            #expect(otherPressed.actionLines == [entry.other], "\(entry.system)")
            #expect(FollowUpRequest.line(of: otherPressed, saying: entry.otherSpoken, on: entry.system) == nil, "\(entry.system)")
            #expect(!FollowUpRequest.isKept(entry.other, on: entry.system), "\(entry.system)")
            #expect(FollowUpRequest.isKept(entry.own, on: entry.system), "\(entry.system)")
            for (redoWord, repeatWord, locale) in [("refaz", "de novo", "pt-BR"), ("redo", "again", "en-US")] {
                let redone = evaluate(redoWord, locale: locale, system: entry.system)
                #expect(FollowUpRequest.line(of: redone, saying: redoWord, on: entry.system) == entry.own, "\(entry.system) \(redoWord)")
                let repeatedOwn = evaluate(repeatWord, after: entry.own, locale: locale, system: entry.system)
                #expect(repeatedOwn.actionLines == [entry.own], "\(entry.system) \(repeatWord)")
                #expect(repeatedOwn.onlyMovesTheScreen(saying: repeatWord, after: entry.own, on: entry.system), "\(entry.system) \(repeatWord)")
                let repeatedOther = evaluate(repeatWord, after: entry.other, locale: locale, system: entry.system)
                #expect(repeatedOther.actionLines == [entry.other], "\(entry.system) \(repeatWord) after \(entry.other)")
                #expect(!repeatedOther.onlyMovesTheScreen(saying: repeatWord, after: entry.other, on: entry.system), "\(entry.system) \(repeatWord)")
            }
        }
    }

    // MARK: - What a request leaves

    @Test(arguments: [
        ("avança 10 segundos", "skip 10"), ("volta um minuto", "skip -60"), ("aumenta o volume", "volume 2"), ("abaixa um pouco o som", "volume -1"),
        ("próxima música", "track next heard"), ("vídeo anterior", "track previous media"), ("desfaz", undo), ("aumenta o zoom", zoomIn),
    ])
    func linesOfRequests(_ said: String, _ line: String) {
        #expect(FollowUpRequest.line(of: evaluate(said), saying: said) == line)
        #expect(FollowUpRequest.isKept(line))
    }

    @Test(arguments: [
        "abre o example.com", "nova aba", "fecha a aba", "fecha a janela", "clica em Enviar", "digita oi", "aperta enter", "pausa o vídeo", "tela cheia",
        "copia isso", "volta", "cria uma nota", "vai para 1:30",
    ])
    func whatLeavesNothing(_ said: String) {
        #expect(FollowUpRequest.line(of: evaluate(said, origin: .shortcut), saying: said) == nil)
    }

    @Test(arguments: ["press cmd+t", "press cmd+w", "press enter", "click element:e1", "type oi", "open Notas"])
    func neverKept(_ line: String) { #expect(!FollowUpRequest.isKept(line)) }

    // MARK: - Said while the person still speaks

    @Test func inOneBreath() {
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine())
        let now = Date()
        let requests = live.ingest(Transcript(id: UUID(), text: "avança 10 segundos, mais 10", isFinal: true, locale: "pt-BR", startedAt: now,
                                              updatedAt: now, providerID: "apple-speech", origin: .shortcut))
        #expect(!requests.isEmpty)
        // The next utterance starts with what the one before left.
        final class Clock: @unchecked Sendable { var now = ContinuousClock.now }
        let clock = Clock()
        var next = LiveSpeechCoordinator(fastPath: FastPathEngine(), recentLine: { "skip 10" }, now: { clock.now })
        _ = next.ingest(Transcript(id: UUID(), text: "mais 10", isFinal: false, locale: "pt-BR", startedAt: now, updatedAt: now,
                                   providerID: "apple-speech", origin: .shortcut))
        clock.now += LiveSpeechSegmenter.pauseDelay
        #expect(next.poll().map(\.clause) == [.screen])
    }

    // MARK: - Talk

    /// Everyday sentences with "mais", "de novo" and the like, none of them a request.
    static let talk = [
        "Mais 10 reais", "mais um pouco de café?", "de novo isso", "mais uma pessoa vem hoje", "mais ou menos", "mais tarde a gente vê",
        "mais dez minutos e eu saio", "mais um pouco e a gente chega", "mais uma vez ele atrasou", "mais uma vez, obrigado", "mais um dia normal",
        "mais 10 segundos de paciência", "mais 10 pessoas confirmaram", "mais caro que ontem", "mais alguém quer pizza", "mais nada, obrigado",
        "mais um café, por favor", "mais arroz?", "mais um pouco?", "mais uma?", "mais 10?", "de novo?", "de novo não", "de novo essa história",
        "de novo a mesma coisa", "de novo ele não veio", "de novo esse barulho", "outra vez isso", "outra vez arroz", "outra vez esse cara ligando",
        "ela chegou tarde de novo", "choveu mais uma vez", "não aguento mais", "eu quero mais", "quanto mais cedo melhor", "nunca mais eu volto lá",
        "acho que ele não vem mais", "tem mais alguém aí", "ele ligou de novo", "cada vez mais difícil", "o mais importante é a saúde",
        "um pouco mais de sal", "volta mais cedo hoje", "10 minutos atrás ele ligou",
        "more coffee?", "a bit more sugar", "one more thing", "once more, with feeling", "again with this", "not again", "another ten dollars",
        "one more beer please", "he did it again", "ten more people are coming", "five more minutes, mom", "more or less", "never again",
        "another day another dollar",
    ]

    static let lines: [String?] = [nil, "skip 10", "skip -10", "volume 2", "track next media", undo, zoomIn, down, TabCommands.switchedLine]

    @Test func talkIsNoRequest() {
        #expect(Self.talk.count >= 40)
        for line in Self.lines {
            for said in Self.talk {
                let decision = evaluate(said, after: line)
                #expect(decision.route != .local, "\(said) after \(line ?? "nothing")")
                #expect(!OpenMicrophoneFilter.isForTheAssistant(said, route: decision.route), "\(said) after \(line ?? "nothing")")
                #expect(!decision.onlyMovesTheScreen(saying: said, after: line), "\(said) after \(line ?? "nothing")")
            }
        }
    }

    @Test func goingBackToTodayIsStillARequest() {
        for said in ["volta para hoje", "volta logo", "volta"] {
            #expect(OpenMicrophoneFilter.isForTheAssistant(said, route: evaluate(said).route), "\(said)")
        }
    }

    @Test func whatGoesOnPassesOverSound() {
        for (said, line) in [("mais 10", "skip 10"), ("volta 5", "skip 10"), ("mais", "volume -2"), ("de novo", "track next alone"), ("mais", Self.down),
                             ("mais um pouco", Self.zoomIn), ("de novo", Self.undo), ("mais uma", TabCommands.switchedLine)] {
            #expect(evaluate(said, after: line).onlyMovesTheScreen(saying: said, after: line), "\(said) after \(line)")
        }
        #expect(evaluate("mais 10 segundos").onlyMovesTheScreen(saying: "mais 10 segundos"))
        #expect(!evaluate("desfaz").onlyMovesTheScreen(saying: "desfaz", after: Self.undo), "said whole, it is judged as before")
    }

    /// A video says such amounts of anything: with nobody called, they are obeyed in silence only.
    @Test func aLooseAmountDoesNotPassOverSound() {
        for said in ["volta uns vinte segundos", "avança uns dois minutos", "go back about ten seconds", "aumenta o volume cem por cento", "turn the volume up 50 percent"] {
            let decision = evaluate(said)
            #expect(decision.intent != nil && !decision.onlyMovesTheScreen(saying: said), "\(said)")
        }
        #expect(!evaluate("mais uns 10 segundos", after: "skip 10").onlyMovesTheScreen(saying: "mais uns 10 segundos", after: "skip 10"))
        for said in ["volta vinte segundos", "aumenta o volume", "aumenta um pouco o som"] { #expect(evaluate(said).onlyMovesTheScreen(saying: said), "\(said)") }
    }

    /// "Chega mais" calls somebody closer: after a scroll it is no "mais".
    @Test func comingCloserScrollsNothing() {
        let decision = evaluate("Chega mais", after: Self.down)
        #expect(decision.actions.isEmpty)
        #expect(!OpenMicrophoneFilter.isForTheAssistant("Chega mais", route: decision.route))
        #expect(evaluate("Enough, more", after: Self.down).actions.isEmpty)
        #expect(!evaluate("mais", after: Self.down).actions.isEmpty, "\"mais\" by itself still does")
    }
}
