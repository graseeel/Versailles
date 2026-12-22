import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

// Third independent review (21/12/2026): the draft that starts at a pause.
@Suite("Pause review: draft at the pause", .timeLimit(.minutes(1)))
struct PauseDraftStartTests {
    let first = PauseDraftReviewTests()
    typealias S = ItemReviewScreens

    /// Two pauses in the middle, one at the end. `|` is where the person stops.
    static let speeches = [
        "organiza os compromissos|de amanhã cedo", "responde pra ela|que eu não vou", "arquiva a nota|da ana", "apaga a nota|do mercado",
        "manda uma mensagem pra ana|dizendo que eu vou atrasar", "encaminha esse e-mail|pro jurídico", "compra o livro|usado, não o novo",
        "confirma a compra|só se o frete for grátis", "delete the note|about groceries", "reply to anna|that I can't make it",
        "apaga a conversa|do bruno|só pra mim", "marca a reunião|com o financeiro|na sexta às três", "exclui o arquivo|duplicado|da pasta de fotos",
        "manda o relatório|pro financeiro|não pro bruno", "procura a lista|de compras|da semana passada|e coloca feijão no final",
    ]

    /// The draft of the first part never acts; the whole request is planned. Counts what is paid.
    @Test func theDraftOfHalfNeverActs() async {
        var paid: [Int: [Int]] = [:]
        for speech in Self.speeches {
            let parts = speech.split(separator: "|").map(String.init)
            let session = first.makeSession([.text("click @b\ndone\n")])
            await session.observer.setObservation(first.screen([S.element("b", .button, "AXButton", label: "Organizar", y: 300)], title: "Notas", generation: 1))
            await session.coordinator.beginPanelSpeech(handsOverPartials: true)
            for count in 1...parts.count {
                let words = parts.prefix(count).joined(separator: " ")
                let before = session.generator.starts
                await session.coordinator.speculate(partial: first.spoken(words))
                _ = await waitUntil(timeout: .milliseconds(120)) { session.generator.starts > before }
                // The voice is back: the same words, without the mark.
                var again = first.spoken(words)
                again.endsSegment = false
                if count < parts.count { await session.coordinator.speculate(partial: again) }
            }
            let whole = parts.joined(separator: " ")
            await session.coordinator.runTurn(transcript: first.spoken(whole.prefix(1).uppercased() + whole.dropFirst() + ".", final: true))
            let acted = session.generator.prompts.indices.last.map { session.generator.prompts[$0].contains(whole) || session.generator.prompts[$0].lowercased().contains(whole.lowercased()) } ?? false
            let reused = session.log.events.contains { if case .reused = $0 { true } else { false } }
            print("PAUSES \(parts.count) calls=\(session.generator.starts) reused=\(reused) wholeInLastPrompt=\(acted) verbs=\(await session.verbs) | \(speech)")
            #expect(acted, "the plan that ran was made for the whole request: \(speech)")
            paid[parts.count, default: []].append(session.generator.starts)
        }
        print("PAUSES calls by number of parts \(paid.sorted { $0.key < $1.key })")
    }

    /// A clause that runs while the key is held takes the draft of a pause only when it is that whole clause.
    @Test func aDraftOfHalfIsNotTakenByAnotherClause() async {
        let session = first.makeSession([.text("click @b\ndone\n"), .text("done\n")])
        await session.observer.setObservation(first.screen([S.element("b", .button, "AXButton", label: "Organizar", y: 300)], title: "Notas", generation: 1))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        await session.coordinator.speculate(partial: first.spoken("apaga a nota"))
        #expect(await waitUntil { session.generator.starts == 1 })
        await session.coordinator.runTurn(transcript: first.spoken("Apaga a nota. Não,", final: true))
        #expect(session.generator.starts == 2)
        #expect(await session.verbs.isEmpty)
    }

    /// The page's number never reaches a prompt, a log line or a step that is kept.
    @Test func theNumberOfThePageStaysInTheSnapshot() async {
        let number = PageAddress.fingerprint(of: URL(string: "https://loja.example/pedidos/1001?cliente=ana&token=segredo")!)
        var update = first.screen([S.element("b", .button, "AXButton", label: "Organizar", y: 300)], title: "Pedidos", generation: 1)
        update.snapshot.pageFingerprint = number
        let session = first.makeSession([.text("click @b\ndone\n")])
        await first.run(session, on: update, then: update)
        #expect(await session.verbs == ["click"])
        let steps = await session.executor.executedSteps.map { String(reflecting: $0) }
        let kept = (session.generator.prompts + session.log.events.map(\.logLine) + steps).joined(separator: "\n")
        #expect(!session.generator.prompts.isEmpty)
        for word in [String(number), String(number, radix: 16), "segredo", "loja.example"] { #expect(!kept.contains(word)) }
    }
}
