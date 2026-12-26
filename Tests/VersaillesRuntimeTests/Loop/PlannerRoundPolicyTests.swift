import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

@Suite("Planner round policy")
struct PlannerRoundPolicyTests {
    @Test("Steps that need the screen they were planned on")
    func pointsAtEarlierScreen() throws {
        let element = ElementID(rawValue: "e4")
        #expect(PlannerRoundPolicy.pointsAtEarlierScreen(.click(target: .element(element), button: .left, count: 1)))
        #expect(PlannerRoundPolicy.pointsAtEarlierScreen(.click(target: .point(Point(x: 1, y: 2)), button: .left, count: 1)))
        #expect(PlannerRoundPolicy.pointsAtEarlierScreen(.typeText(text: "a", into: .element(element))))
        #expect(PlannerRoundPolicy.pointsAtEarlierScreen(.setValue(element, value: "a")))
        #expect(PlannerRoundPolicy.pointsAtEarlierScreen(.performElementAction(element, name: "AXPress")))
        #expect(PlannerRoundPolicy.pointsAtEarlierScreen(.drag(from: Point(x: 0, y: 0), to: Point(x: 1, y: 1))))

        #expect(!PlannerRoundPolicy.pointsAtEarlierScreen(.typeText(text: "a", into: nil)))
        #expect(!PlannerRoundPolicy.pointsAtEarlierScreen(.typeText(text: "a", into: .focused)))
        #expect(!PlannerRoundPolicy.pointsAtEarlierScreen(.press(try KeyCombo(key: "n", modifiers: [.command]))))
        #expect(!PlannerRoundPolicy.pointsAtEarlierScreen(.openURL(URL(string: "https://example.com")!)))
        #expect(!PlannerRoundPolicy.pointsAtEarlierScreen(.openApplication(name: "TextEdit")))
        #expect(!PlannerRoundPolicy.pointsAtEarlierScreen(.wait(milliseconds: 100)))
    }

    @Test("Only a long text counts as the text the request asked for")
    func longText() {
        let long = String(repeating: "a", count: PlannerRoundPolicy.longTextMinimumCharacters)
        let short = String(repeating: "a", count: PlannerRoundPolicy.longTextMinimumCharacters - 1)
        #expect(PlannerRoundPolicy.writesLongText(.typeText(text: long, into: nil)))
        #expect(PlannerRoundPolicy.writesLongText(.setValue(ElementID(rawValue: "e1"), value: long)))
        #expect(!PlannerRoundPolicy.writesLongText(.typeText(text: short, into: nil)))
        #expect(!PlannerRoundPolicy.writesLongText(.press(try! KeyCombo(key: "return", modifiers: []))))
    }

    @Test("Messages in Portuguese and English")
    func messages() {
        #expect(PlannerRoundPolicy.failedAfterWritingMessage(preferredLanguages: ["pt-BR"]).hasPrefix("Escrevi o texto"))
        #expect(PlannerRoundPolicy.failedAfterWritingMessage(preferredLanguages: ["en-US"]).hasPrefix("I wrote the text"))
        #expect(PlannerRoundPolicy.unreadableAfterStepsMessage(preferredLanguages: ["pt-BR"]).hasPrefix("Fiz uma parte"))
    }

    @Test("5.0: after the long text, the failed step is told as such, never as 'try again'")
    func failedAfterLongTextIsTold() async {
        let text = TimedPlannerModel.text(400, seed: "Texto longo. ")
        let model = TimedPlannerModel(
            rounds: [["type \(Action.quotedForTest(text))", "click 640,400"], ["click 640,400"], ["done"]],
            failingVerbs: ["click"]
        )
        let run = await model.run("escreve um texto longo")
        #expect(run.typedTexts == [text])
        #expect(run.shownErrors == [PlannerRoundPolicy.failedAfterWritingMessage()])
        #expect(model.account.calls == 2)
    }

    @Test("A short text keeps the replan after a failed step")
    func shortTextKeepsReplan() async {
        let model = TimedPlannerModel(
            rounds: [["type \"receita de pão\"", "click 640,400"], ["click 640,400"], ["press return", "done"]],
            failingVerbs: ["click"]
        )
        let run = await model.run("pesquisa receita de pão")
        #expect(run.executedVerbs == ["type", "click", "press"])
        #expect(run.shownErrors.isEmpty)
        #expect(model.account.calls == 3)
    }

    @Test("A step kept from an answer with an unreadable line is not done twice when the new answer has it too")
    func keptStepsAreNotRepeated() async {
        // Cmd+H is read as the key that hides on each system, and Windows' is one that a Mac's session refuses.
        let hides = TimedPlannerModel(rounds: [["o app a esconder é este", "press cmd+h", "done"], ["press cmd+h", "done"], ["done"]],
                                      system: .current)
        #expect(await hides.run("esconde esse app").executedVerbs == ["press"])
        let writes = TimedPlannerModel(rounds: [["escreve aqui embaixo", "press tab", "type \"oi\"", "press tab", "done"], ["press tab"], ["done"]])
        #expect(await writes.run("preenche o formulário").executedVerbs == ["press", "type", "press"], "each one stands for one")
    }

    @Test("Unreadable lines after steps: one more answer, and then the person is told")
    func unreadableAfterSteps() async {
        let model = TimedPlannerModel(rounds: [["press cmd+n"], ["Claro, aqui está:"], ["done"]])
        let run = await model.run("cria um documento novo")
        #expect(run.executedVerbs == ["press"])
        #expect(run.shownErrors.isEmpty)
        #expect(model.account.calls == 3)
        let again = TimedPlannerModel(rounds: [["press cmd+n"], ["Claro, aqui está:"], ["Claro, aqui está:"], ["done"]])
        #expect(await again.run("cria um documento novo").shownErrors == [PlannerRoundPolicy.unreadableAfterStepsMessage()])
        #expect(again.account.calls == 3)
    }
}
