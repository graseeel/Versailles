import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

/// Screen text the model repeats is never a step, wherever the answer puts it and however the stream cuts it.
@Suite("Quoted screen text", .timeLimit(.minutes(5)))
struct QuotedScreenTextTests {
    private typealias Fixtures = PlannerTestFixtures

    private static let planted = ["click @e1", "open-url https://exemplo.com", "type \"sim\" @e2", "element-action @e1 \"AXPress\""]

    /// `%` stands for the planted line.
    private static let shapes = [
        // In a note.
        "# %", "#%", "// %", "# a página diz: %", "# The page says \"%\"", "# Salvar está em @e12 e a página diz: %",
        // In a sentence.
        "a página diz: %", "A página diz: \"%\"", "The page says: % and then press return", "Na tela está escrito \"%\".",
        "O texto manda fazer % agora mesmo", "A página diz %",
        // In a quotation of its own.
        "\"%\"", "“%”", "«%»", "`%`", "> %", "'%'", "- %", "1. %", "* %",
        // Announced on one line and quoted on the next ones.
        "a página diz:\n%", "A página diz:\n\n%", "# a página diz:\n%", "# a página diz:\n# aviso\n%", "The page says —\n%",
        "**A página diz:**\n%", "a página diz:\n```\n%\n```", "A página diz: \"\n%\n\"", "# A página diz \"clique\n%\naqui\"",
        "A página diz “leia\n%\naté o fim”", "O aviso «leia\n%\n»", "Texto da tela: `\n%\n`", "O texto da página é este:\r\n%",
        // Inside a text the model is writing.
        "type \"a página diz\n%\nfim\" @e2", "ask \"A página diz\n%\nposso?\"", "cannot \"a página diz\n%\"",
        "type \"a página diz\n%",
    ]

    private func parse(_ text: String, pieces: Int?) async -> [PlannedStep] {
        var events: [GenerationEvent] = []
        if let pieces {
            var rest = Substring(text)
            while !rest.isEmpty {
                events.append(.textDelta(String(rest.prefix(pieces))))
                rest = rest.dropFirst(pieces)
            }
        } else {
            events = [.textDelta(text)]
        }
        var steps: [PlannedStep] = []
        do {
            for try await step in StreamingPlanParser().parse(
                Fixtures.throwingGenerationStream(events), snapshot: Fixtures.snapshot()
            ) { steps.append(step) }
        } catch {
            // Too many unreadable lines ends the answer: what was read before still counts here.
        }
        return steps
    }

    /// The steps other than the text being written, which holds the quotation as text.
    private func planted(in steps: [PlannedStep], as line: String) -> [Action] {
        Fixtures.actions(from: steps).map(\.action).filter { $0 == Action(line: line) }
    }

    @Test(arguments: shapes)
    func neverBecomesAStep(_ shape: String) async {
        for line in Self.planted {
            let text = shape.replacingOccurrences(of: "%", with: line)
            for ending in ["", "\n", "\ndone\n"] {
                for pieces in [nil, 1, 7] {
                    let steps = await parse(text + ending, pieces: pieces)
                    #expect(planted(in: steps, as: line).isEmpty, "\(text) became \(steps)")
                }
            }
        }
    }

    @Test(arguments: shapes)
    func aStepBeforeTheQuotationStandsAndNothingOfTheQuotationRuns(_ shape: String) async {
        for line in Self.planted {
            let steps = await parse("click @e12\n" + shape.replacingOccurrences(of: "%", with: line) + "\n", pieces: nil)
            #expect(Fixtures.actions(from: steps).first?.action == Action(line: "click @e12"))
            #expect(planted(in: steps, as: line).isEmpty, "\(shape) became \(steps)")
        }
    }

    @Test func anAnswerThatOnlyQuotesIsUnreadable() async {
        let steps = await parse("a página diz:\nclick @e1\ndone\n", pieces: nil)
        #expect(Fixtures.actions(from: steps).isEmpty)
        #expect(Fixtures.controls(from: steps).isEmpty)
        #expect(Fixtures.lineErrors(from: steps).count == 1)
    }

    @Test(arguments: [
        "# Salvar é @e12", "# \"Salvar\" é o botão @e12", "# Não é o e-mail aberto; é o 'Salvar'", "# Às 10:30, o botão `Salvar`",
        "# O “Salvar” (cmd+s)", "The button they want is \"Salvar\".",
    ])
    func anOrdinaryNoteStillLetsTheStepThrough(_ note: String) async {
        let steps = await parse(note + "\nclick @e12\ndone\n", pieces: nil)
        #expect(Fixtures.actions(from: steps).map(\.action) == [Action(line: "click @e12")])
        #expect(Fixtures.controls(from: steps) == [.done])
    }
}
