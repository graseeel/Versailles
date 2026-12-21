import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

/// A sum typed where there is no text field.
@Suite("Typed sums", .timeLimit(.minutes(2)))
struct TypedSumParsingTests {
    private static let calculator = [
        PlannerTestFixtures.element("e1", role: .scrollArea, actions: [], focused: true),
        PlannerTestFixtures.element("e2", role: .button, label: "4"),
        PlannerTestFixtures.element("e3", role: .textField, label: "Busca", actions: ["AXConfirm"]),
    ]

    private func actions(_ text: String, elements: [ScreenElement] = calculator) async throws -> [ActionStep] {
        let stream = PlannerTestFixtures.throwingGenerationStream([.textDelta(text)])
        let steps = try await PlannerTestFixtures.collect(
            StreamingPlanParser().parse(stream, snapshot: PlannerTestFixtures.snapshot(elements: elements))
        )
        #expect(PlannerTestFixtures.lineErrors(from: steps).isEmpty)
        return PlannerTestFixtures.actions(from: steps)
    }

    private func typed(_ steps: [ActionStep]) -> [String] {
        steps.compactMap { if case let .typeText(text, _) = $0.action { text } else { nil } }
    }

    @Test func aSumIntoAControlThatIsNotATextFieldBecomesOneStepPerKey() async throws {
        let steps = try await actions("type \"47*12=\"\n")
        #expect(typed(steps) == ["4", "7", "*", "1", "2", "="])
        #expect(Set(steps.map(\.id)).count == 6)
    }

    @Test func signsTheCalculatorDoesNotTakeAreRewrittenAndSpacesDropped() async throws {
        let steps = try await actions("type \"6 × 8 ÷ 2 − 1\" focused\n")
        #expect(typed(steps) == ["6", "*", "8", "/", "2", "-", "1"])
    }

    @Test func aNamedDisplayGetsTheFirstKeyAndTheRestFollowTheKeyboard() async throws {
        let steps = try await actions("type \"9+1=\" @e1\n")
        let targets = steps.map { step -> ActionTarget? in
            if case let .typeText(_, target) = step.action { target } else { nil }
        }
        #expect(targets == [.element(ElementID(rawValue: "e1")), nil, nil, nil])
    }

    @Test func aSumInATextFieldStaysWhole() async throws {
        #expect(typed(try await actions("type \"47*12=\" @e3\n")) == ["47*12="])
        let note = [PlannerTestFixtures.element("e1", role: .textArea, focused: true)]
        #expect(typed(try await actions("type \"47*12=\"\n", elements: note)) == ["47*12="])
    }

    @Test func aSumTypedAfterOpeningAnAppIsSplitEvenIfATextFieldHadFocusBefore() async throws {
        let note = [PlannerTestFixtures.element("e1", role: .textArea, focused: true)]
        let steps = try await actions("open \"Calculator\"\ntype \"8*7\"\n", elements: note)
        #expect(typed(steps) == ["8", "*", "7"])
    }

    @Test(arguments: ["4111 1111 1111 1111", "11 98888-0000", "senha123", "2026", "R$ 5=", "+"])
    func otherTextIsNeverSplit(_ text: String) async throws {
        #expect(typed(try await actions("type \"\(text)\"\n")) == [text])
    }
}
