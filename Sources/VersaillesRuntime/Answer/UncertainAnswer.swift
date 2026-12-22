import Foundation
import VersaillesCore

/// The model was asked something it does not know and wrote so ("não consigo ver o resultado do jogo") instead of
/// searching. Those words are no answer: the person's own words are searched for in their place.
///
/// Only the person's words go to the search page, never the model's nor anything read on the screen, and never when
/// they are about what is shown: a search would not know either, and the model's words are all there is to say. A question
/// about the person's own things ("o que tem na planilha de demissões") is told that the screen does not have it.
enum UncertainAnswer {
    private static let openings = ["nao", "i", "sorry", "desculpe", "infelizmente", "unfortunately", "lamento"]
    private static let declining = [
        #"^(?:(?:infelizmente|desculpe|lamento|sorry|unfortunately) (?:mas |but )?)?(?:eu )?nao (?:consigo|posso|da para) (?:ver|saber|dizer|encontrar|acessar|confirmar|verificar)\b"#,
        #"^(?:(?:infelizmente|desculpe|lamento) (?:mas )?)?(?:eu )?nao (?:sei|tenho (?:acesso|como|essa|esta|informac))"#,
        #"^(?:(?:sorry|unfortunately) (?:but )?)?i (?:can ?t|cannot|can not|am not able to|m not able to) (?:see|know|tell|find|access|confirm|check|verify)\b"#,
        #"^(?:(?:sorry|unfortunately) (?:but )?)?i (?:don ?t|do not) (?:know|have)\b"#,
    ]
    private static let aboutTheScreen: Set<String> = [
        "aqui", "isso", "isto", "esse", "essa", "esses", "essas", "este", "esta", "estes", "estas", "nesse", "nessa", "neste",
        "nesta", "desse", "dessa", "deste", "desta", "disso", "nisso", "tela", "pagina", "janela", "aba", "meu", "minha",
        "here", "this", "these", "that", "screen", "page", "window", "tab", "my",
    ]

    private static let ownThings: Set<String> = [
        "email", "emails", "mensagem", "mensagens", "conversa", "conversas", "planilha", "planilhas", "documento", "documentos", "contrato",
        "contratos", "arquivo", "arquivos", "nota", "notas", "agenda", "agendas", "anotacao", "anotacoes",
        "message", "messages", "conversation", "conversations", "chat", "spreadsheet", "spreadsheets", "document", "documents", "contract",
        "contracts", "file", "files", "note", "notes", "calendar", "inbox",
    ]
    /// "Como escrever um contrato", "que documentos preciso": any of them, not one of the person's.
    private static let anyOne: Set<String> = ["um", "uma", "a", "an", "que", "quais", "qual", "what", "which", "formal"]
    private static let general = [
        #"^como (?:se |eu )?(?:faz|faco|fazer|escrev\w+) uma?\b"#, #"^quanto custa uma?\b"#, #"^o que (?:e|significa) uma?\b"#,
        #"^(?:que|quais|qual) \w+ .*\b(?:preciso|necessari\w+)\b"#, #"^how (?:do i|to|much) .*\ban?\b"#, #"^what (?:is|are) an?\b"#,
        #"^(?:what|which) \w+ .*\bneed\b"#,
    ]
    /// A grade or a rating, not something written down.
    private static let grade = #"\bnotas? (?:de corte|do (?:filme|enem|jogo|livro)|da serie|no (?:imdb|enem))\b"#

    /// Whether `request` asks about an e-mail, a message, a file: what only the person's own things could answer.
    static func isAboutOwnThings(_ request: String) -> Bool {
        let text = TextNormalizer.normalize(request).replacingOccurrences(of: #"\be[- ]mail"#, with: "email", options: .regularExpression)
            .replacingOccurrences(of: grade, with: "", options: .regularExpression)
        let words = TextNormalizer.words(text)
        let named = words.indices.filter { ownThings.contains(words[$0]) }
        guard !named.isEmpty else { return false }
        let isGeneral = general.contains { text.range(of: $0, options: .regularExpression) != nil }
        return !(isGeneral && named.allSatisfy { $0 > 0 && anyOne.contains(words[$0 - 1]) })
    }

    /// The search page for `request`; nil when the question is about the screen or the person's own things, or carries what
    /// should not leave the Mac.
    static func searchPage(for request: String) -> URL? {
        let words = TextNormalizer.words(TextNormalizer.normalize(request))
        guard !words.isEmpty, aboutTheScreen.isDisjoint(with: words), !isAboutOwnThings(request),
              PrivacyRedactor().redactText(request).report.replacements == 0 else { return nil }
        return SearchSites.webSearchPage(for: request.trimmingCharacters(in: CharacterSet(charactersIn: " ?!.").union(.newlines)))
    }

    static func declines(_ text: String) -> Bool {
        let normalized = TextNormalizer.normalize(text)
        return declining.contains { normalized.range(of: $0, options: .regularExpression) != nil }
    }

    /// The first words may still turn into "não consigo ver": they wait, so that is never on the pill for an instant.
    static func mayDecline(_ text: String) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(text))
        guard let first = words.first else { return true }
        return words.count < 6 && (openings.contains(first) || (first == "eu" && words.count < 3))
    }

    static func searched(
        _ stream: AsyncThrowingStream<PlannedStep, Error>, for request: String, generation: UInt64
    ) -> AsyncThrowingStream<PlannedStep, Error> {
        let pointsAtTheScreen = !aboutTheScreen.isDisjoint(with: TextNormalizer.words(TextNormalizer.normalize(request)))
        return searched(stream, page: searchPage(for: request), generation: generation,
                        otherwise: !pointsAtTheScreen && isAboutOwnThings(request) ? SpokenMessages.notFoundOnTheScreen() : nil)
    }

    static func searched(
        _ stream: AsyncThrowingStream<PlannedStep, Error>, page: URL?, generation: UInt64, otherwise: String? = nil
    ) -> AsyncThrowingStream<PlannedStep, Error> {
        guard page != nil || otherwise != nil else { return stream }
        let (steps, continuation) = AsyncThrowingStream<PlannedStep, Error>.makeStream(bufferingPolicy: .unbounded)
        let reading = Task {
            do {
                for try await step in stream {
                    switch step {
                    case let .answering(answer) where mayDecline(answer.text) || declines(answer.text):
                        continue
                    case let .control(.answer(answer)) where declines(answer.text):
                        guard let page else {
                            continuation.yield(.control(.answer(PlannerAnswer(text: otherwise ?? answer.text))))
                            continue
                        }
                        continuation.yield(.action(ActionStep(
                            id: UUID(), action: .openURL(page), rationale: SearchSites.browserSearchRationale, origin: .fastPath,
                            provenance: StepProvenance(referencedElementIDs: [], textFromScreen: false, snapshotGeneration: generation)
                        )))
                        continuation.yield(.control(.done))
                    default:
                        continuation.yield(step)
                    }
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in reading.cancel() }
        return steps
    }
}
