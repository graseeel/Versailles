import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

// Second independent review (21/12/2026), part 2: around each correction of the first review.
@Suite("Second review: draft", .timeLimit(.minutes(5)))
struct PauseDraftSecondTests {
    let first = PauseDraftReviewTests()
    typealias S = ItemReviewScreens

    private func update(_ elements: [ScreenElement], _ generation: UInt64, title: String = "Pedidos") -> ObservationUpdate {
        first.screen(elements, title: title, generation: generation)
    }

    // MARK: 1. Another page with the same title

    /// How the page says which order it is. Same title, same single button in the same place.
    enum Naming: String, CaseIterable, Sendable { case textWithNumber, numberAlone, inATable, centeredHeading, link, groupLabel }

    @Test(arguments: Naming.allCases)
    func theButtonOfAnotherPageIsNotClicked(naming: Naming) async {
        func page(_ number: String, _ client: String, _ generation: UInt64) -> ObservationUpdate {
            let name: [ScreenElement] = switch naming {
            case .textWithNumber: [S.element("n", .staticText, "AXStaticText", value: "Pedido \(number)", y: 60, width: 300)]
            case .numberAlone: [S.element("l", .staticText, "AXStaticText", value: "Pedido nº", y: 60, width: 100),
                                S.element("n", .staticText, "AXStaticText", value: number, x: 110, y: 60, width: 100)]
            case .inATable: [S.element("r", .row, "AXRow", y: 60, width: 400), S.element("n", .staticText, "AXStaticText", value: "Cliente: \(client)", y: 60, width: 300, parent: "r", depth: 2)]
            case .centeredHeading: [S.element("n", .staticText, "AXHeading", value: "Pedido de \(client)", x: 300 - Double(client.count) * 5, y: 60, width: 100 + Double(client.count) * 10)]
            case .link: [S.element("n", .link, "AXLink", label: "Pedido \(number)", y: 60, width: 300)]
            case .groupLabel: [S.element("n", .group, "AXGroup", label: "Pedido \(number)", y: 60, width: 300)]
            }
            return update(name + [S.element("b", .button, "AXButton", label: "Marcar como entregue", y: 300, width: 200)], generation)
        }
        let session = first.makeSession([.text("click @b\ndone\n"), .text("done\n")], realGate: true)
        await first.run(session, on: page("1001", "Ana", 1), then: page("1002", "Bernardo", 2))
        #expect(await session.verbs.isEmpty, "\(naming): acted on order 1002; the plan was for 1001")
    }

    /// A text that counts by itself, on the same page.
    @Test(arguments: ["Termina em 12 s|Termina em 11 s", "Salvo há 1 min|Salvo há 2 min", "0:42|0:43"])
    func aTextThatCountsOnTheSamePageKeepsTheDraft(texts: String) async {
        let parts = texts.split(separator: "|").map(String.init)
        func page(_ text: String, _ generation: UInt64) -> ObservationUpdate {
            update([S.element("n", .staticText, "AXStaticText", value: text, y: 60, width: 300),
                    S.element("b", .button, "AXButton", label: "Organizar", y: 300)], generation)
        }
        let session = first.makeSession([.text("click @b\ndone\n")])
        await first.run(session, on: page(parts[0], 1), then: page(parts[1], 2))
        print("COUNTING \(texts) calls=\(session.generator.starts) \(session.log.events.last?.logLine ?? "-")")
        #expect(session.generator.starts == 1)
    }

    /// A menu opened while the person spoke, and no focus is known: Return picks from the menu.
    @Test func returnDoesNotGoToAMenuThatOpened() async {
        let button = S.element("b", .button, "AXButton", label: "Organizar", y: 300)
        let menu = [S.element("m", .menu, "AXMenu", y: 0, width: 200, height: 100),
                    S.element("i", .menuItem, "AXMenuItem", label: "Apagar tudo", y: 0, width: 200, parent: "m", depth: 2)]
        for realGate in [false, true] {
            let session = first.makeSession([.text("press return\ndone\n"), .text("done\n")], realGate: realGate)
            await first.run(session, on: update([button], 1), then: update([button] + menu, 2))
            #expect(await session.verbs.isEmpty, "real gate \(realGate)")
        }
    }

    // MARK: 4. What is said at the end

    static let endings = ["não faz isso", "espera", "não, a outra", "não", "cancela", "deixa pra lá", "a do bruno", "peraí", "mentira"]

    @Test(arguments: endings, [", ", " ", ". "])
    func whatIsSaidAtTheEndNeverLeavesTheEarlierDraftActing(ending: String, joint: String) async {
        let button = S.element("b", .button, "AXButton", label: "Arquivar", y: 300)
        let session = first.makeSession([.text("click @b\ndone\n"), .text("done\n")])
        await session.observer.setObservation(update([button], 1))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        await session.coordinator.speculate(partial: first.spoken("arquiva a nota da ana"))
        #expect(await waitUntil { session.generator.starts == 1 })
        await session.coordinator.runTurn(transcript: first.spoken("Arquiva a nota da Ana\(joint)\(ending).", final: true))
        #expect(await session.verbs.isEmpty, "\(session.log.events.map(\.logLine))")
    }

    /// Marks that change the request with no word of denial in it.
    @Test(arguments: ["seleciona ana maria e joão|Seleciona Ana, Maria e João.", "arquiva a da ana e a do bruno fica|Arquiva a da Ana. E a do Bruno fica."])
    func aMarkThatChangesWhoIsMeantDropsTheDraft(pair: String) {
        let parts = pair.split(separator: "|").map(String.init)
        #expect(!SpokenWords.same(parts[0], parts[1]))
    }

    // MARK: 3. Calls to the model

    /// Three drafts, the last one taken and cut (its answer was about the earlier screen), then the round that plans again.
    @Test func callsBeforeTheFirstStepInTheWorstCase() async {
        let button = S.element("b", .button, "AXButton", label: "Organizar", y: 300)
        let session = first.makeSession([.never, .text("cannot \"não achei\"\n"), .text("click @b\ndone\n")])
        await session.observer.setObservation(update([S.element("n", .staticText, "AXStaticText", value: "1", y: 0)], 1))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        for (index, words) in ["organiza os compromissos", "organiza os compromissos de amanhã", "organiza os compromissos de amanhã cedo"].enumerated() {
            await session.coordinator.speculate(partial: first.spoken(words))
            // At most two drafts per speech.
            #expect(await waitUntil { session.generator.starts == min(index + 1, 2) })
        }
        await session.observer.setObservation(update([S.element("n", .staticText, "AXStaticText", value: "1", y: 0), button], 2))
        await session.coordinator.runTurn(transcript: first.spoken("Organiza os compromissos de amanhã cedo.", final: true))
        print("CALLS reused-then-cut total=\(session.generator.starts) \(session.log.events.map(\.logLine))")
        #expect(session.generator.starts == 3)
        #expect(await session.verbs == ["click"])
    }

    /// The real session, the real 300 ms and one partial per second, as Parakeet sends them. `pause`: the last one says
    /// the person paused there (`endsSegment`).
    @Test(arguments: [false])
    func aFourSecondRequestUsesItsDraft(pause: Bool) async {
        let button = S.element("b", .button, "AXButton", label: "Arquivar", y: 300)
        let session = first.makeSession([.text("click @b\ndone\n")])
        await session.observer.setObservation(update([button], 1))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        let partials = ["arquiva a", "arquiva a fatura de dezembro", "arquiva a fatura de dezembro que chegou", "arquiva a fatura de dezembro que chegou hoje"]
        for (index, words) in partials.enumerated() {
            var partial = first.spoken(words)
            partial.endsSegment = index == partials.count - 1 || pause
            await session.coordinator.speculate(partial: partial)
            try? await Task.sleep(for: .seconds(1))
        }
        #expect(await waitUntil { session.generator.starts >= 1 }, "the draft started")
        await session.coordinator.runTurn(transcript: first.spoken("Arquiva a fatura de dezembro que chegou hoje.", final: true))
        print("REALTIME pause=\(pause) calls=\(session.generator.starts) \(session.log.events.map(\.logLine))")
        #expect(session.log.events.contains { if case .reused = $0 { true } else { false } })
    }

    /// A clause said and run while the key is held (live speech) is a turn of its own: the count starts again.
    @Test func theLimitIsPerSpeechNotPerClause() async {
        let button = S.element("b", .button, "AXButton", label: "Organizar", y: 300)
        let session = first.makeSession([.text("done\n")])
        await session.observer.setObservation(update([button], 1))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        var expected = 0
        for clause in ["organiza os compromissos", "resume as mensagens", "separa os convites"] {
            for words in [" de hoje", " de hoje cedo", " de hoje cedo mesmo"] {
                expected += 1
                let goal = expected
                await session.coordinator.speculate(partial: first.spoken(clause + words))
                _ = await waitUntil(timeout: .seconds(1)) { session.generator.starts == goal }
            }
            await session.coordinator.runTurn(transcript: first.spoken(clause + " agora", final: true))
            expected = session.generator.starts
        }
        let drafts = session.log.events.filter { if case .started = $0 { true } else { false } }.count
        print("CALLS three clauses drafts=\(drafts) total=\(session.generator.starts)")
        #expect(drafts <= 3, "at most three drafts per speech")
    }
}

/// Partials the way Parakeet gives them: one per second, each with the words said so far; the words hold still for the
/// 300 ms every time. 2.5 words a second. The last partial has every word: the best case for the draft.
@Suite("Second review: a whole speech", .serialized, .timeLimit(.minutes(5)))
struct PauseWholeSpeechTests {
    static let requests = [
        "apaga a nota do mercado", "organiza os próximos compromissos", "arquiva a fatura de dezembro que chegou hoje",
        "responde pra ela dizendo que chego amanhã de manhã", "muda o assunto para reunião de amanhã às nove",
        "manda uma mensagem pra ana falando que eu vou me atrasar uns dez minutos",
        "marca como lidas todas as mensagens que chegaram antes de ontem na caixa de entrada",
        "cria um evento na sexta às três da tarde com o pessoal do financeiro para falar do orçamento",
        "procura nas minhas notas aquela lista de compras que eu fiz na semana passada e coloca feijão no final",
    ]

    private func run(_ text: String, wordsPerSecond: Double = 2.5) async -> (partials: Int, drafts: Int, calls: Int, reused: Bool) {
        let generator = PausePlanner([.never]), log = PauseLog()
        var engine = TurnRouterEngine(generator: generator, plannerSpeculationEnabled: true)
        engine.onSpeculation = { log.append($0) }
        let context = RoutingContext(snapshot: LoopTestFixtures.snapshot(), sessionOpen: true, snapshotGeneration: 7)
        let words = text.split(separator: " ")
        var prepared: PreparedRoute?, count = 0, second = 1.0, said = 0
        while said < words.count {
            said = min(words.count, Int(second * wordsPerSecond))
            second += 1
            guard said > 0 else { continue }
            count += 1
            var partial = RoutingFixtures.transcript(words.prefix(said).joined(separator: " "), final: false)
            partial.origin = .shortcut
            partial.endsSegment = said == words.count
            let before = generator.starts
            prepared = await engine.speculate(transcript: partial, context: context)
            // Only the partial of the pause drafts, on a task of its own: the final must not come before it.
            if partial.endsSegment { #expect(await waitUntil { generator.starts > before }) }
        }
        var final = RoutingFixtures.transcript(text)
        final.origin = .shortcut
        _ = try? await engine.route(transcript: final, context: context, preparedRoute: prepared)
        let events = log.events
        return (count, events.filter { if case .started = $0 { true } else { false } }.count, generator.starts,
                events.contains { if case .reused = $0 { true } else { false } })
    }

    @Test func theDraftOfTheWholeRequestIsNotCrowdedOutByEarlierWords() async {
        var lost: [String] = []
        for text in Self.requests {
            let result = await run(text)
            print("SPEECH words=\(text.split(separator: " ").count) partials=\(result.partials) drafts=\(result.drafts) calls=\(result.calls) reused=\(result.reused)")
            if !result.reused { lost.append(text) }
        }
        #expect(lost.isEmpty, "\(lost.count) of \(Self.requests.count) paid their drafts and used none")
    }

    /// How fast the person talks moves the limit, not the outcome.
    @Test func atOtherSpeeds() async {
        for speed in [2.0, 2.5, 3.0, 3.5] {
            var reused = 0, calls = 0, drafts = 0
            for text in Self.requests {
                let result = await run(text, wordsPerSecond: speed)
                reused += result.reused ? 1 : 0; calls += result.calls; drafts += result.drafts
            }
            print("SPEED \(speed) reused=\(reused)/\(Self.requests.count) drafts=\(drafts) calls=\(calls)")
        }
    }

    @Test func unfinishedOpeningsArePaidFor() async {
        for text in ["então", "é que", "eu queria", "deixa eu ver", "olha só", "arquiva a", "responde pra", "a ana falou que", "muda o"] {
            let result = await run(text, wordsPerSecond: 10)
            print("OPENING drafts=\(result.drafts) | \(text)")
        }
    }
}
