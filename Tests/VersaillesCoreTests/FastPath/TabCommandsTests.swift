import Foundation
import Testing
@testable import VersaillesCore

/// Tabs by voice (abas, 21/12/2026): the bench of what is a request about a tab and what is not, in pt-BR and en,
/// with what the recognizer makes of them. No model is asked for any of the first list.
@Suite struct TabCommandsTests {
    let engine = FastPathEngine()

    private enum Expected: Sendable {
        case keys(String, Int)
        case intent(ScreenIntent)
    }

    private func evaluate(_ text: String, origin: RequestOrigin = .shortcut, lastAction: String? = nil) -> FastPathDecision {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let transcript = Transcript(
            id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
            providerID: "apple", origin: origin
        )
        return engine.evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: lastAction)
    }

    private static let next = "press ctrl+tab"
    private static let previous = "press ctrl+shift+tab"

    private static func named(_ name: String, _ site: String? = nil) -> Expected {
        .intent(.tab(.named(name, site: site.flatMap { URL(string: $0) })))
    }

    private static func at(_ place: Int) -> Expected { .intent(.tab(.position(place))) }

    /// 40 and more requests: the open microphone and the shortcut read them the same.
    private static let bench: [(String, Expected)] = [
        ("próxima aba", .keys(next, 1)),
        ("aba seguinte", .keys(next, 1)),
        ("passa pra próxima aba", .keys(next, 1)),
        ("Próxima ABBA.", .keys(next, 1)),
        ("vai para a próxima aba, por favor", .keys(next, 1)),
        ("a próxima guia", .keys(next, 1)),
        ("next tab", .keys(next, 1)),
        ("go to the next tab", .keys(next, 1)),
        ("avança duas abas", .keys(next, 2)),
        ("go forward two tabs", .keys(next, 2)),
        ("aba anterior", .keys(previous, 1)),
        ("volta uma aba", .keys(previous, 1)),
        ("volta para a aba anterior", .keys(previous, 1)),
        ("guia anterior", .keys(previous, 1)),
        ("previous tab", .keys(previous, 1)),
        ("go back one tab", .keys(previous, 1)),
        ("switch to the previous tab", .keys(previous, 1)),
        ("volta 3 abas", .keys(previous, 3)),
        ("aba 4", at(4)),
        ("aba quatro", at(4)),
        ("vai pra aba 4", at(4)),
        ("vai para a aba 4", at(4)),
        ("vai para a quarta aba", at(4)),
        ("primeira aba", at(1)),
        ("tab 3", at(3)),
        ("go to the second tab", at(2)),
        ("aba número 2", at(2)),
        ("clica na 3ª aba", at(3)),
        ("última aba", .intent(.tab(.last))),
        ("vai pra última aba", .intent(.tab(.last))),
        ("last tab", .intent(.tab(.last))),
        ("penúltima aba", .intent(.tab(.secondToLast))),
        ("aba do YouTube", named("youtube", "https://www.youtube.com")),
        ("vai para a aba da Wikipédia", named("wikipedia", "https://pt.wikipedia.org")),
        ("clica na aba He Did", named("he did")),
        ("vai para a aba da receita de pão", named("receita de pao")),
        ("abre a aba do GitHub", named("github", "https://github.com")),
        ("go to the YouTube tab", named("youtube", "https://www.youtube.com")),
        ("the New York Times tab", named("new york times")),
        ("switch to the tab with the recipe", named("recipe")),
        ("seleciona a aba de configurações", named("configuracoes")),
        ("muda para a aba Planilha 2", named("planilha 2")),
        ("fecha a aba do YouTube", .intent(.closeTab(name: "youtube"))),
        ("close the recipe tab", .intent(.closeTab(name: "recipe"))),
        ("fecha a aba da receita de pão, por favor", .intent(.closeTab(name: "receita de pao"))),
    ]

    @Test(arguments: [RequestOrigin.shortcut, .openMicrophone])
    func requestsAboutATabCloseLocally(_ origin: RequestOrigin) {
        #expect(Self.bench.count >= 40)
        for (text, expected) in Self.bench {
            // With no verb and a name that is no site, the open microphone may be overhearing talk.
            if origin == .openMicrophone, text == "the New York Times tab" { continue }
            let decision = evaluate(text, origin: origin)
            #expect(decision.addressed && !decision.stop, "\(text)")
            #expect(decision.route == .local, "\(text)")
            #expect(decision.clarification == nil, "\(text)")
            switch expected {
            case let .keys(line, count):
                #expect(decision.actionLines == Array(repeating: line, count: count), "\(text)")
                #expect(decision.intent == nil, "\(text)")
            case let .intent(intent):
                #expect(decision.actions.isEmpty, "\(text)")
                #expect(decision.intent == intent, "\(text)")
            }
        }
    }

    /// 20 and more that are no request about one tab: whatever they come to, it is not one.
    @Test func otherRequestsAreNotAboutATab() {
        let others = [
            "a aba do chapéu é muito larga",
            "a aba do meu boné rasgou",
            "essa aba está amassada",
            "o guia turístico chega às 4",
            "o próximo guia",
            "vai falar com o guia",
            "abre uma aba nova",
            "nova aba",
            "abre uma aba anônima",
            "abre uma aba do YouTube",
            "fecha a aba",
            "fecha essa aba",
            "close this tab",
            "fecha a aba atual",
            "fecha as outras abas",
            "fecha todas as abas",
            "abre 3 abas",
            "quantas abas estão abertas",
            "vai para a aba do YouTube e pausa o vídeo",
            "próxima página",
            "página anterior",
            "primeira",
            "aperta tab",
            "press the tab key",
            "now close the tab",
            "open another tab",
            "reopen closed tab",
            "duplicate the tab",
            "open this link in a new tab",
            "open YouTube in a private tab",
            "fecha a aba e abre o Safari",
            "a segunda opção",
            "pausa o vídeo",
        ]
        #expect(others.count >= 20)
        for text in others {
            let decision = evaluate(text, origin: .openMicrophone)
            switch decision.intent {
            case .tab, .closeTab: Issue.record("\(text) was read as a tab request")
            default: break
            }
            #expect(!decision.actionLines.contains(Self.next) && !decision.actionLines.contains(Self.previous), "\(text)")
        }
    }

    @Test func talkAboutAHatWithNoVerbIsNotForTheAssistantOnAnOpenMicrophone() {
        #expect(!evaluate("aba do chapéu", origin: .openMicrophone).addressed)
        // Said with the shortcut it was meant for the assistant: the tab strip, then the planner, answers it.
        #expect(evaluate("aba do chapéu").intent == .tab(.named("chapeu", site: nil)))
    }

    @Test func aShortFollowUpGoesOnFromAChangeOfTab() {
        for (text, line, expected) in [
            ("próxima", Self.next, Self.next),
            ("próxima", Self.previous, Self.next),
            ("a próxima", TabCommands.switchedLine, Self.next),
            ("anterior", Self.next, Self.previous),
            ("mais uma", Self.previous, Self.previous),
            ("outra", Self.next, Self.next),
            ("de novo", Self.previous, Self.previous),
        ] {
            let decision = evaluate(text, origin: .openMicrophone, lastAction: line)
            #expect(decision.route == .local, "\(text) after \(line)")
            #expect(decision.actionLines == [expected], "\(text) after \(line)")
        }
        // With no change of tab before it, "próxima" presses nothing.
        for line in [nil, "scroll focused 0 -400", "press cmd+t"] {
            #expect(evaluate("próxima", origin: .openMicrophone, lastAction: line).actions.isEmpty)
        }
    }

    /// A close never runs while the person is still speaking; a switch by name waits for the whole name.
    @Test func liveSpeechHoldsACloseByName() {
        var live = LiveSpeechCoordinator()
        let now = Date()
        var transcript = Transcript(id: UUID(), text: "fecha a aba do YouTube. abre o", isFinal: false, locale: "pt-BR",
                                    startedAt: now, updatedAt: now, providerID: "apple", origin: .shortcut)
        transcript.endsSegment = true
        _ = live.ingest(transcript)
        let requests = live.poll()
        #expect(!requests.isEmpty)
        for request in requests {
            guard case .deferred = request.kind else {
                Issue.record("a close ran before the final")
                continue
            }
        }
    }
}
