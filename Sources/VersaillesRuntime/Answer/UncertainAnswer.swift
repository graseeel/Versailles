import Foundation
import VersaillesCore

/// The model was asked something it does not know and wrote so ("não consigo ver o resultado do jogo") instead of
/// searching. Those words are no answer: the person's own words are searched for in their place.
///
/// Only the person's words go to the search page, never the model's nor anything read on the screen, and never when
/// they are about what is shown: a search would not know either, and the model's words are all there is to say.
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

    /// The search page for `request`; nil when the question is about the screen, or carries what should not leave the Mac.
    static func searchPage(for request: String) -> URL? {
        let words = TextNormalizer.words(TextNormalizer.normalize(request))
        guard !words.isEmpty, aboutTheScreen.isDisjoint(with: words),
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
        _ stream: AsyncThrowingStream<PlannedStep, Error>, page: URL?, generation: UInt64
    ) -> AsyncThrowingStream<PlannedStep, Error> {
        guard let page else { return stream }
        let (steps, continuation) = AsyncThrowingStream<PlannedStep, Error>.makeStream(bufferingPolicy: .unbounded)
        let reading = Task {
            do {
                for try await step in stream {
                    switch step {
                    case let .answering(answer) where mayDecline(answer.text) || declines(answer.text):
                        continue
                    case let .control(.answer(answer)) where declines(answer.text):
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
