import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

/// Forms the model writes that say something clear and used to be lost: a `cannot` written as a note, an `open` with the
/// fields of `activate`, a scroll said in a word, a text after its place, a step after a label, and one written the way the
/// history tells the ones done.
@Suite("Forms of a plan line", .timeLimit(.minutes(5)))
struct PlannerLineFormsTests {
    private typealias Fixtures = PlannerTestFixtures

    private func parse(_ text: String) async throws -> [PlannedStep] {
        try await Fixtures.collect(StreamingPlanParser().parse(
            Fixtures.throwingGenerationStream([.textDelta(text)]), snapshot: Fixtures.snapshot()
        ))
    }

    // MARK: - A cannot written as a note

    @Test(arguments: [
        ("# cannot: a página não tem um terceiro item", "a página não tem um terceiro item"),
        ("# cannot: the page has no third item\n", "the page has no third item"),
        ("# cannot \"nenhum app daqui faz isso\"\n", "nenhum app daqui faz isso"),
        ("# screen\n# Cannot: \"no app here does that\"\n", "no app here does that"),
    ])
    func aCannotWrittenAsANoteIsTheAnswerWhenNothingElseIs(_ answer: String, _ reason: String) async throws {
        #expect(try await parse(answer) == [.control(.cannot(reason))])
    }

    @Test(arguments: [
        "# cannot: não achei aqui, vou procurar\nclick @e1\ndone\n", "# cannot find it here; the search page has it\nclick @e1\ndone\n",
    ])
    func withAStepItIsOnlyANote(_ answer: String) async throws {
        let steps = try await parse(answer)
        #expect(Fixtures.actions(from: steps).map(\.action) == [Action(line: "click @e1")])
        #expect(Fixtures.controls(from: steps) == [.done])
    }

    /// A sentence that merely opens with the word, an empty reason, and an answer that also has a line nobody can read.
    @Test(arguments: ["# cannot find it here; the search page has it\n", "# cannot:\n", "# não dá: está bloqueado\n", "# cannot: não há\nclick aqui\n"])
    func aNoteThatOnlyLooksLikeOneIsNoAnswer(_ answer: String) async throws {
        #expect(Fixtures.controls(from: try await parse(answer)).isEmpty)
    }

    // MARK: - An open with the fields of activate

    @Test(arguments: [("open \"Notas\" com.example.notes 516", "Notas"), ("open \"Mail\" - 77", "Mail")])
    func anOpenWithTheFieldsOfActivateOpensTheAppItNames(_ line: String, _ name: String) async throws {
        let steps = try await parse(line + "\ndone\n")
        #expect(Fixtures.lineErrors(from: steps).isEmpty)
        #expect(Fixtures.actions(from: steps).map(\.action) == [.openApplication(name: name)])
    }

    @Test(arguments: ["open \"Notas\" agora", "open \"Notas\" com.example.notes 516 já", "open \"\" com.example.notes 516"])
    func anythingElseAfterTheNameIsStillUnreadable(_ line: String) async throws {
        let steps = try await parse(line + "\n")
        #expect(Fixtures.actions(from: steps).isEmpty)
        #expect(Fixtures.lineErrors(from: steps).count == 1)
    }

    // MARK: - A scroll in a word

    @Test(arguments: [
        ("scroll @e2 down", "scroll @e2 0,-600"), ("scroll focused up", "scroll focused 0,600"),
        ("scroll X,Y down", "scroll focused 0,-600"), ("scroll down", "scroll focused 0,-600"),
        ("scroll bottom", "scroll focused 0,-100000"), ("scroll top", "scroll focused 0,100000"),
    ])
    func aScrollSaysItsWayInAWord(_ line: String, _ canonical: String) async throws {
        let steps = try await parse(line + "\n")
        #expect(Fixtures.lineErrors(from: steps).isEmpty)
        #expect(Fixtures.actions(from: steps).map(\.action) == [Action(line: canonical)])
    }

    @Test(arguments: ["scroll", "scroll sideways", "scroll @e2", "scroll X,Y", "scroll @e2 down now", "click down"])
    func noOtherWordIsAWay(_ line: String) async throws {
        let steps = try await parse(line + "\n")
        #expect(Fixtures.actions(from: steps).isEmpty)
        #expect(Fixtures.lineErrors(from: steps).count == 1)
    }

    // MARK: - The place before the words, and a label before the step

    @Test(arguments: [
        ("type @e2 \"Bom dia, \\\"pessoal\\\"!\"", "type \"Bom dia, \\\"pessoal\\\"!\" @e2"), ("type focused \"Good morning\"", "type \"Good morning\" focused"),
        ("action: click @e1", "click @e1"), ("Action: press cmd+l", "press cmd+l"), ("action: type @e2 \"oi\"", "type \"oi\" @e2"),
        ("action click @e1", "click @e1"), ("Action press cmd+l", "press cmd+l"), ("step type @e2 \"oi\"", "type \"oi\" @e2"), ("step: click @e1", "click @e1"),
    ])
    func aStepSaidInAnotherOrderOrAfterALabelIsRead(_ line: String, _ canonical: String) async throws {
        let steps = try await parse(line + "\ndone\n")
        #expect(Fixtures.lineErrors(from: steps).isEmpty)
        #expect(Fixtures.actions(from: steps).map(\.action) == [Action(line: canonical)])
        #expect(Fixtures.controls(from: steps) == [.done])
    }

    /// Two texts, a place that is none, another word before the step, and the label alone, which may announce what a page says.
    @Test(arguments: ["type \"oi\" \"olá\"", "type here \"hello\"", "type @e2 oi", "reaction: click @e1", "action:\nclick @e1", "action needed", "step two is next"])
    func whatDoesNotSayTheStepStaysUnreadable(_ line: String) async throws {
        let steps = try await parse(line + "\n")
        #expect(Fixtures.actions(from: steps).isEmpty)
        #expect(Fixtures.lineErrors(from: steps).count == 1)
    }

    // MARK: - An element told by its role and name

    private static let named = [
        Fixtures.element("e1", role: .button, label: "Add Time"), Fixtures.element("e2", role: .menuItem, label: "Amanhã"),
        Fixtures.element("e3", role: .checkbox, label: "Concluir"), Fixtures.element("e4", role: .checkbox, label: "Concluir"),
        Fixtures.element("e5", role: .textField, label: "Título"), Fixtures.element("e6", role: .staticText, value: "Bigger text"),
        Fixtures.element("e7", role: .button, label: "Bigger text"), Fixtures.element("e8", role: .button, label: "Say \"hi\" to everybody in the whole team"),
    ]

    private func parseNamed(_ line: String) async throws -> [PlannedStep] {
        try await Fixtures.collect(StreamingPlanParser().parse(
            Fixtures.throwingGenerationStream([.textDelta(line + "\n")]), snapshot: Fixtures.snapshot(elements: Self.named)
        ))
    }

    @Test(arguments: [
        ("click button \"Add Time\"", "click @e1"), ("click menuItem \"amanhã\"", "click @e2"), ("click checkbox \"Concluir\" @e4", "click @e4"),
        ("click menuItem \"Amanhã\" (@e2)", "click @e2"), ("click \"Bigger text\" (@e6) x3", "click @e6 x3"),
        ("click \"Bigger text\"", "click @e7"), ("click text \"Bigger text\" x3", "click @e6 x3"), ("click button \"Add Time\" right", "click @e1 right"),
        ("click button \"Say \\\"hi\\\" to every…\"", "click @e8"), ("type \"Comprar pão\" textField \"Título\"", "type \"Comprar pão\" @e5"),
        ("set-value textField \"Título\" \"Comprar pão\"", "set-value @e5 \"Comprar pão\""),
    ])
    func aStepMayTellItsElementByRoleAndName(_ line: String, _ canonical: String) async throws {
        let steps = try await parseNamed(line)
        #expect(Fixtures.lineErrors(from: steps).isEmpty)
        #expect(Fixtures.actions(from: steps).map(\.action) == [Action(line: canonical)])
    }

    /// Two of them, none, the name with another role, and a text that may be either of two things.
    @Test(arguments: [
        "click checkbox \"Concluir\"", "click \"Concluir\"", "click button \"Add Date\"", "click button \"Amanhã\"", "click button \"Add…\" agora",
        "type \"Comprar pão\" \"Título\"", "click button Add Time", "click checkbox \"Concluir\" @e99", "click checkbox \"Concluir\" (the first)",
    ])
    func whatIsNotTheOnlyOneStaysUnreadable(_ line: String) async throws {
        let steps = try await parseNamed(line)
        #expect(Fixtures.actions(from: steps).isEmpty)
        #expect(Fixtures.lineErrors(from: steps).count == 1)
    }

    /// The numbers, whose sign the model gets wrong, are not shown back to it.
    @Test func theHistorySpeaksOfAScrollInWords() {
        func request(_ line: String) -> [String] {
            let entry = JournalEntry(redactedLine: line, outcome: .success, duration: .zero, undoStrategy: .none(reason: "test"),
                                     scene: StepScene(targetRole: .textField, targetName: "Mensagem", effect: .screenChanged))
            return PlannerPromptBuilder().makeRequest(
                transcript: Fixtures.transcript("desce até o fim"), snapshot: Fixtures.snapshot(), actionHistory: [entry]
            ).messages.flatMap(\.content).compactMap { if case let .text(text) = $0 { text } else { nil } }
        }
        #expect(request("scroll focused 0,-400")[1].contains("- scroll focused down (worked)"))
        #expect(request("scroll @e2 0,300")[1].contains(#"- scroll textField "Mensagem" up (worked)"#))
        #expect(request("scroll focused 0,-100000")[1].contains("- scroll focused bottom (worked)"))
        #expect(request("scroll focused 200,0")[1].contains("- scroll focused 200,0 (worked)"), "sideways has no word")
    }
}
