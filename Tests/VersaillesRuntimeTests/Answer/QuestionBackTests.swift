import Foundation
import Testing
import VersaillesCore
import VersaillesTestSupport
@testable import VersaillesRuntime

/// "Quando foi construído?", with nothing said before: only the person knows what it is about. The model asks them, and no page
/// is opened for words that point at nothing.
@Suite("The model asks the person something back")
struct QuestionBackTests {
    private typealias Exchange = RecentConversation.Exchange
    private static let tower = Exchange(said: "Qual é a altura da Torre Eiffel?", outcome: .answered("A Torre Eiffel tem 330 metros."))
    private static let bridge = Exchange(said: "How long is the Golden Gate Bridge?", outcome: .answered("It is 2.7 kilometers long."))

    private func steps(_ request: String, _ planned: [PlannedStep], after earlier: [Exchange] = []) async throws -> [PlannedStep] {
        var steps: [PlannedStep] = []
        for try await step in UncertainAnswer.searched(makePlannedStream(planned), for: request, earlier: earlier, generation: 1) { steps.append(step) }
        return steps
    }
    /// As it comes: some of it first, and then whole.
    private func answering(_ text: String) -> [PlannedStep] {
        [.answering(PlannerAnswer(text: String(text.prefix(12)))), .control(.answer(PlannerAnswer(text: text)))]
    }
    private func search(_ query: String) throws -> PlannedStep {
        .action(ActionStep(id: UUID(), action: .openURL(try #require(SearchSites.webSearchPage(for: query))), origin: .planner,
                           provenance: StepProvenance(referencedElementIDs: [], textFromScreen: false, snapshotGeneration: 1)))
    }
    private func searched(_ steps: [PlannedStep]) -> [String] {
        steps.compactMap {
            guard case let .action(step) = $0, case let .openURL(page) = step.action else { return nil }
            return query(of: page)
        }
    }
    private func query(of page: URL?) -> String? {
        page.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value }
    }

    @Test(arguments: [
        ("Quando foi construído?", "Não sei a que você se refere. Qual construção você quer dizer?", "Qual construção você quer dizer?"),
        ("When was it built?", "I don't have a reliable date for that without knowing what \"it\" refers to. Could you tell me the name of the building or thing you mean?",
         "Could you tell me the name of the building or thing you mean?"),
        // The question names something, and there is more than one of it.
        ("Quem ganhou o jogo ontem?", "Não sei qual jogo você quer. É o do Palmeiras ou o do Santos?", "É o do Palmeiras ou o do Santos?"),
        ("How tall is St. Paul?", "I'm not sure which one you mean. Is it St. Paul in Minnesota or St. Paul's in London?",
         "Is it St. Paul in Minnesota or St. Paul's in London?"),
        ("Quem é o Paulo?", "Não tenho certeza. Você fala do Dr. Paulo ou do Prof. Paulo?", "Você fala do Dr. Paulo ou do Prof. Paulo?"),
    ])
    func thePersonGetsItAndNothingIsOpened(_ request: String, _ answer: String, _ question: String) async throws {
        #expect(try await steps(request, answering(answer)) == [.control(.ask(question))])
        #expect(try await steps(request, answering(answer), after: [Self.tower, Self.bridge]) == [.control(.ask(question))])
    }

    /// Nothing is missing: the search is what the person would answer.
    @Test(arguments: [
        ("Quem ganhou o jogo do Palmeiras ontem?", "Não sei quem ganhou."), ("Quem ganhou o jogo do Palmeiras ontem?", "Não sei quem ganhou. Quer que eu pesquise?"),
        ("Quem ganhou o jogo do Palmeiras ontem?", "Não tenho essa informação. Posso ajudar em algo mais?"),
        ("Who won the game last night?", "I don't know who won. Would you like me to search the web for it?"),
        ("Who won the game last night?", "I'm not sure. Can I help you with anything else?"),
    ])
    func anOfferIsNoQuestion(_ request: String, _ answer: String) async throws {
        let done = try await steps(request, answering(answer))
        #expect(searched(done) == [String(request.dropLast())] && done.last == .control(.done))
    }

    @Test(arguments: ["Quando foi construído?", "Quem inventou?", "Que horas abre?", "When was it built?", "Who wrote it?", "What time does it open?"])
    func whatPointsAtNothingIsNeverSearchedFor(_ request: String) async throws {
        #expect(UncertainAnswer.searchPage(for: request) == nil)
        // Neither when the model has no question of its own, nor when the search is its idea.
        let refusal = "Não sei dizer."
        #expect(try await steps(request, answering(refusal)) == [.control(.answer(PlannerAnswer(text: refusal)))])
        #expect(try await steps(request, [try search(String(request.dropLast()))]) == [.control(.cannot(SpokenMessages.requestNotUnderstood(heard: request)))])
        // A search that names what it is about is the model's to open.
        let named = [try search("Torre Eiffel")]
        #expect(try await steps(request, named) == named)
    }

    @Test func whatWasAskedBeforeSaysWhatItIsAbout() async throws {
        #expect(query(of: UncertainAnswer.searchPage(for: "E quando foi construída?", after: [Self.tower])) == "altura da Torre Eiffel quando foi construída")
        for (request, before, words) in [("Quem projetou?", Self.tower, "Torre Eiffel"), ("When was it built?", Self.bridge, "Golden Gate Bridge")] {
            let refused = searched(try await steps(request, answering(before == Self.tower ? "Não sei dizer." : "I don't know."), after: [before]))
            let copied = searched(try await steps(request, [try search(request)], after: [before]))
            #expect(refused.count == 1 && refused[0].contains(words) && refused == copied, "\(refused) \(copied)")
        }
    }

    /// About what is in front, the model's words are all there is to say, question and all.
    @Test(arguments: ["O que está escrito aqui?", "What does this page say?"])
    func whatIsOnTheScreenIsLeftAsItWasToldIt(_ request: String) async throws {
        let told = answering("Não consigo ver o texto. Pode abrir a página?")
        #expect(try await steps(request, told) == told)
    }
}
