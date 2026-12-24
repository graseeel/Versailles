import Foundation
import VersaillesCore

/// The model was asked something it does not know and wrote so ("não consigo ver o resultado do jogo") instead of
/// searching. Those words are no answer: the person's own words are searched for in their place.
///
/// A question that goes on with the one before ("e qual é a moeda de lá?") says nothing by itself: it is searched for together
/// with the words of the question it goes on from.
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
        #"^(?:(?:infelizmente|desculpe|lamento) (?:mas )?)?(?:eu )?nao (?:tenho (?:certeza|dados)|estou cert[oa]|faco ideia)\b"#,
        #"^(?:(?:sorry|unfortunately) (?:but )?)?i a?m not (?:sure|certain)\b"#,
        // What is refused may be named first: "essa pergunta sobre … não é algo que eu consiga responder".
        #"^.{0,120}?\bnao e algo que (?:eu )?(?:consiga|possa|saiba)(?: (?:te|lhe))? ?(?:$|responder|dizer|informar|confirmar|afirmar|verificar|saber|ver|encontrar|acessar)"#,
        #"^.{0,120}?\b(?:is not|isn ?t|s not) something (?:that )?i (?:can|could|am able to|m able to)(?: \w+ly)? ?(?:$|answer|tell|say|confirm|check|verify|know|see|find|access)"#,
    ]
    /// "Não tenho certeza, mas são cerca de 450 mil" has the answer in it.
    private static let answersAnyway = #"\b(?:mas|porem|but|however)\b.{0,60}\b(?:cerca de|aproximadamente|por volta de|em torno de|acho que|acredito que|about|around|roughly|approximately|i think|i believe|probably)\b"#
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

    /// The search page for `request`; nil when the question is about the screen or the person's own things, carries what
    /// should not leave the Mac, or goes on with something and nothing in `earlier` says with what.
    static func searchPage(for request: String, after earlier: [RecentConversation.Exchange] = []) -> URL? {
        guard maySearch(request) else { return nil }
        let asked = StandaloneQuestion.searchWords(request)
        if asked.lean != .none, let before = subject(in: earlier) {
            guard !asked.naming.isEmpty, maySearch(before.said) else { return nil }
            let query = before.words + " " + asked.naming
            return maySearch(query) ? SearchSites.webSearchPage(for: query) : nil
        }
        return asked.lean == .surely ? nil : SearchSites.webSearchPage(for: asked.own)
    }

    private static func maySearch(_ text: String) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(text))
        return !words.isEmpty && aboutTheScreen.isDisjoint(with: words) && !isAboutOwnThings(text)
            && PrivacyRedactor().redactText(text).report.replacements == 0
    }

    /// The last question that names what it is about: "a capital da Austrália", past "e quantos habitantes ela tem?". A sum or
    /// something done in between is another subject.
    private static func subject(in earlier: [RecentConversation.Exchange]) -> (said: String, words: String)? {
        for exchange in earlier.reversed() {
            if case .sum? = exchange.thread { return nil }
            let words = StandaloneQuestion.searchWords(exchange.said)
            guard words.isQuestion || exchange.isAnswer else { return nil }
            if words.lean == .none { return (exchange.said, words.naming) }
        }
        return nil
    }

    /// Whether `page` is a web search for words that only point at what was said: the model copied the request instead of
    /// naming what it is about.
    private static func searchesLooseWords(_ page: URL, of request: String) -> Bool {
        guard let web = SearchSites.webSearchPage(for: "a"), page.host == web.host, page.path == web.path,
              let query = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "q" })?.value else { return false }
        let searched = StandaloneQuestion.searchWords(query.replacingOccurrences(of: "+", with: " ")), asked = StandaloneQuestion.searchWords(request)
        return asked.lean != .none
            && (searched.lean == .surely || TextNormalizer.normalize(searched.own) == TextNormalizer.normalize(asked.own))
    }

    static func declines(_ text: String) -> Bool {
        // Only how it opens: "A capital é Camberra. A população não é algo que eu saiba" has an answer.
        let first = TextNormalizer.normalize(String(firstSentence(text))), all = TextNormalizer.normalize(text)
        return declining.contains { first.range(of: $0, options: .regularExpression) != nil }
            && all.range(of: answersAnyway, options: .regularExpression) == nil
    }

    /// The same, and whatever else it says that it cannot do: nothing to tell whoever did not ask the assistant.
    static func refuses(_ text: String) -> Bool {
        declines(text) || TextNormalizer.normalize(text).range(of: #"^(?:eu )?nao (?:consigo|posso)\b|^i (?:can ?t|cannot|can not)\b"#, options: .regularExpression) != nil
    }

    private static func firstSentence(_ text: String) -> Substring {
        let text = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let end = text.range(of: #"[.!?](?=\s)|\n"#, options: .regularExpression) else { return text }
        let first = text[..<end.lowerBound]
        // "Desculpe. Não sei."
        return openings.contains(TextNormalizer.normalize(String(first))) ? text : first
    }

    /// The first words may still turn into "não consigo ver": they wait, so that is never on the pill for an instant.
    static func mayDecline(_ text: String) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(text))
        guard let first = words.first else { return true }
        if words.count == 1, ["essa", "esta", "isso", "isto", "that", "this", "it"].contains(first) { return true }
        // "Essa pergunta sobre a população de Camberra não é algo que…": what is refused comes first.
        if words.count < 14, ["essa pergunta", "esta pergunta", "essa informacao", "esta informacao", "that question", "this question", "that information"]
            .contains(words.prefix(2).joined(separator: " ")) { return true }
        if words.count < 8, ["isso nao", "isto nao", "that s", "that is", "that isn", "it s"].contains(words.prefix(2).joined(separator: " ")) {
            return words.count < 3 || words[1].hasPrefix("nao") || words.contains("not") || words[1] == "isn"
        }
        return words.count < 6 && (openings.contains(first) || (first == "eu" && words.count < 3))
    }

    static func searched(
        _ stream: AsyncThrowingStream<PlannedStep, Error>, for request: String, earlier: [RecentConversation.Exchange] = [], generation: UInt64
    ) -> AsyncThrowingStream<PlannedStep, Error> {
        let pointsAtTheScreen = !aboutTheScreen.isDisjoint(with: TextNormalizer.words(TextNormalizer.normalize(request)))
        return searched(stream, page: searchPage(for: request, after: earlier), generation: generation,
                        isLoose: { searchesLooseWords($0, of: request) },
                        otherwise: !pointsAtTheScreen && isAboutOwnThings(request) ? SpokenMessages.notFoundOnTheScreen() : nil)
    }

    static func searched(
        _ stream: AsyncThrowingStream<PlannedStep, Error>, page: URL?, generation: UInt64, isLoose: @escaping @Sendable (URL) -> Bool = { _ in false },
        otherwise: String? = nil
    ) -> AsyncThrowingStream<PlannedStep, Error> {
        guard page != nil || otherwise != nil else { return stream }
        let (steps, continuation) = AsyncThrowingStream<PlannedStep, Error>.makeStream(bufferingPolicy: .unbounded)
        @Sendable func search(_ page: URL) -> PlannedStep {
            .action(ActionStep(
                id: UUID(), action: .openURL(page), rationale: SearchSites.browserSearchRationale, origin: .fastPath,
                provenance: StepProvenance(referencedElementIDs: [], textFromScreen: false, snapshotGeneration: generation)
            ))
        }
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
                        continuation.yield(search(page))
                        continuation.yield(.control(.done))
                    case let .action(step):
                        if let page, case let .openURL(asked) = step.action, asked != page, isLoose(asked) {
                            continuation.yield(search(page))
                        } else {
                            continuation.yield(.action(step))
                        }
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
