import Foundation
import Testing
@testable import VersaillesCore

// Third independent review (21/12/2026): people stop in the middle of a sentence to think.
private struct MidSentenceCatalog: FastPathApplicationResolving {
    static let names = ["Notas", "Notes", "Spotify", "Mail", "Safari", "Calendário", "Calendar", "Mensagens", "Messages",
                        "WhatsApp", "Lembretes", "Fotos", "Música", "Music", "Google Chrome", "X", "Finder", "Ajustes", "Slack"]
    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    /// The grammar asks for a name many times per sentence, and there are thousands of sentences: the names are normalized once.
    private static let applications = Dictionary(
        names.map { (TextNormalizer.normalize($0), FastPathApplication(displayName: $0, bundleID: "test.\($0)")) },
        uniquingKeysWith: { first, _ in first })
    func resolveExactApplication(named name: String) -> FastPathApplication? { Self.applications[TextNormalizer.normalize(name)] }
}

private final class MidSentenceClock: @unchecked Sendable { var instant = ContinuousClock.now }

@Suite("Pause review: a pause that is not the end")
struct MidSentencePauseReviewTests {
    /// What is said, and what comes after the pause. The rest changes what the first part asks for.
    static let sentences: [(String, String)] = [
        // sends
        ("manda uma mensagem pra ana", "dizendo que eu vou atrasar"), ("envia esse e-mail", "só amanhã de manhã"),
        ("responde pra ela", "que eu não vou"), ("manda o relatório", "pro financeiro, não pro bruno"),
        ("envia a mensagem", "depois que eu revisar"), ("encaminha esse e-mail", "pro jurídico"),
        ("send this email", "tomorrow morning"), ("reply to anna", "that I can't make it"), ("send the message", "to the other group"),
        // deletes
        ("apaga a nota", "do mercado"), ("apaga essa conversa", "só pra mim"), ("exclui o arquivo", "duplicado"),
        ("apaga tudo", "o que eu escrevi hoje"), ("deleta a foto", "que ficou tremida"), ("arquiva a nota", "da ana"),
        ("delete the note", "about groceries"), ("delete the last", "two paragraphs"), ("remove the photo", "from the album, not the library"),
        ("esvazia o lixo", "do e-mail"), ("limpa a lista", "de compras de ontem"),
        // buys
        ("compra o livro", "usado, não o novo"), ("faz o pedido", "sem a sobremesa"), ("buy the ticket", "for friday"),
        ("confirma a compra", "só se o frete for grátis"), ("adiciona no carrinho", "duas unidades"),
        // closes
        ("fecha a janela", "da esquerda"), ("fecha o safari", "quando acabar o download"), ("fecha a aba", "do youtube"),
        ("close the tab", "on the right"), ("quit slack", "after the call"), ("sai do spotify", "daqui a pouco"),
        // opens, moves, plays
        ("abre as notas", "de ontem"), ("abre o spotify", "no navegador"), ("abre o mail", "da ana sobre o contrato"),
        ("abre o calendário", "do google"), ("abre o whatsapp", "web"), ("open messages", "from anna"), ("open the calendar", "invite from bruno"),
        ("abre o x", "ponto com"), ("abre a música", "nova da anitta"), ("abre as fotos", "da viagem no google"),
        ("rola pra baixo", "até o fim"), ("scroll down", "to the comments"), ("pausa o vídeo", "daqui a cinco minutos"),
        ("pausa a música", "quando essa acabar"), ("pause the video", "at the next scene"), ("tela cheia", "no outro monitor"),
        ("aumenta o volume", "só um pouquinho"), ("volta", "pra primeira página"), ("cria uma nota", "no caderno de trabalho"),
        ("cria um evento", "na sexta às três"), ("toca", "a playlist de foco"), ("play", "the next episode"),
    ]
    static let joints = [". ", ", ", " "]
    static let pauses = [300, 600, 1_000]

    /// What the pill does with one speech: the marked partial at 270 ms of silence (200 of pause, 70 of reading), a poll at
    /// once, at 300 ms and at 1.2 s while nothing new arrives, the same words without the mark when the voice is back, then
    /// the whole sentence. Returns what ran before the release, and the final's requests.
    static func speak(_ half: String, _ whole: String, pause: Int, marks: Bool = true) -> (early: [String], final: [LiveSpeechRequest]) {
        let clock = MidSentenceClock()
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: MidSentenceCatalog()),
                                         applicationNames: { MidSentenceCatalog.names }, now: { clock.instant })
        func transcript(_ text: String, mark: Bool = false, final: Bool = false) -> Transcript {
            let now = Date(timeIntervalSince1970: 1_700_000_000)
            var made = Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now, updatedAt: now,
                                  providerID: "parakeet-local")
            made.origin = .shortcut
            #if !REVIEW_BASE
            made.endsSegment = mark
            #endif
            return made
        }
        var early: [String] = []
        func poll() {
            for request in live.poll() {
                switch request.kind {
                case let .immediate(ran): early.append("now: \(ran.text)")
                case let .clauseTurn(ran): early.append("turn: \(ran.text)")
                case let .stop(ran): early.append("stop: \(ran.text)")
                default: break
                }
            }
        }
        func written(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() + "." }
        /// The partial, and the polls of the pill until `length` later.
        func hear(_ text: String, mark: Bool, for length: Int) {
            _ = live.ingest(transcript(text, mark: mark))
            if mark { poll() }
            var spent = 0
            for step in [300, 1_200] where step <= length { clock.instant += .milliseconds(step - spent); spent = step; if step == 1_200 || !mark { poll() } }
            clock.instant += .milliseconds(length - spent)
        }
        if marks {
            hear(written(half), mark: true, for: pause - 200)
            hear(written(half), mark: false, for: 900)
            hear(whole + ".", mark: true, for: 100)
        } else {
            hear(written(half), mark: false, for: pause)
            hear(whole + ".", mark: false, for: 400)
        }
        return (early, live.ingest(transcript(whole + ".", final: true)))
    }

    static func join(_ half: String, _ rest: String, _ joint: String) -> String {
        let half = half.prefix(1).uppercased() + half.dropFirst()
        return half + joint + (joint == ". " ? rest.prefix(1).uppercased() + rest.dropFirst() : rest)
    }

    static func describe(_ requests: [LiveSpeechRequest]) -> String {
        requests.map {
            switch $0.kind {
            case let .finalTurn(turn): "final: \(turn.text)"
            case .finalHandled: "NOTHING LEFT"
            case let .clauseTurn(turn): "turn: \(turn.text)"
            case let .immediate(turn): "now: \(turn.text)"
            case let .stop(turn): "stop: \(turn.text)"
            default: "\($0.kind)"
            }
        }.joined(separator: " | ")
    }

    @Test func nothingRunsWithHalfOfTheSentence() {
        #expect(Self.sentences.count >= 40)
        for marks in [true, false] {
            var halves: Set<String> = []
            for (half, rest) in Self.sentences {
                var seen: Set<String> = []
                for joint in Self.joints {
                    for pause in Self.pauses {
                        let (early, final) = Self.speak(half, Self.join(half, rest, joint), pause: pause, marks: marks)
                        guard !early.isEmpty else { continue }
                        halves.insert(half)
                        let line = "\(early.joined(separator: " + ")) => \(Self.describe(final))"
                        if seen.insert(line).inserted { print("HALF marks=\(marks) [\(half) … \(rest)] joint=\"\(joint)\" pause=\(pause): \(line)") }
                    }
                }
            }
            #expect(halves.isDisjoint(with: Self.sentences.prefix(31).map(\.0)), "nothing that sends, deletes, buys or closes")
            print("HALF marks=\(marks) TOTAL \(halves.count) of \(Self.sentences.count)")
        }
    }

    /// The person changes their mind after the pause. What was asked first must not run.
    static let requests = ["apaga a nota do mercado", "manda uma mensagem pra ana", "fecha a janela", "compra o livro", "arquiva a fatura",
                           "abre o spotify", "pausa o vídeo", "delete the note", "send the email", "close the tab"]
    static let turns = ["não", "não, espera", "espera", "espera, cancela", "não, cancela", "cancela", "não, a outra", "não, apaga a outra",
                        "deixa pra lá", "quer dizer, a do bruno", "quer dizer, abre as notas", "não, para", "para",
                        "no", "no, wait", "wait, cancel", "no, the other one", "never mind", "actually, open notes", "no, stop"]

    /// What the grammar does by itself with the clauses above, no model asked.
    @Test func whatAnEarlyClauseDoesAlone() {
        let engine = FastPathEngine(appResolver: MidSentenceCatalog())
        for text in ["Fecha a janela", "Fecha a janela. Espera", "Fecha a janela, não", "Fecha a janela não", "Close the tab", "Close the tab. Wait", "Close the tab, no",
                     "Fecha a aba", "Arquiva a fatura", "Arquiva a fatura. Não", "Compra o livro. Não", "Delete the note. Wait", "Send the email. Wait"] {
            let now = Date(timeIntervalSince1970: 1_700_000_000)
            var transcript = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "p")
            transcript.origin = .shortcut
            let read = engine.evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
            print("ALONE \(text): \(read.route) \(read.actions)")
        }
    }

    @Test func whatWasTakenBackDoesNotRun() {
        for marks in [true, false] {
            var count = 0, total = 0, closed: Set<String> = []
            for request in Self.requests {
                for turn in Self.turns {
                    var seen: Set<String> = []
                    for joint in Self.joints {
                        for pause in Self.pauses {
                            total += 1
                            let (early, final) = Self.speak(request, Self.join(request, turn, joint), pause: pause, marks: marks)
                            guard early.contains(where: { !$0.hasPrefix("stop") }) else { continue }
                            count += 1
                            if request.hasPrefix("fecha") || request.hasPrefix("close") { closed.insert("\(request) … \(turn)") }
                            let line = "\(early.joined(separator: " + ")) => \(Self.describe(final))"
                            if seen.insert(line).inserted { print("MIND marks=\(marks) [\(request) … \(turn)] joint=\"\(joint)\": \(line)") }
                        }
                    }
                }
            }
            #expect(closed.isEmpty, "closed while the same words took it back")
            print("MIND marks=\(marks) TOTAL \(count) of \(total)")
        }
    }
}
