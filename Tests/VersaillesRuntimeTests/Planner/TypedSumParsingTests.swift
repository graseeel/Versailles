import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

/// A sum typed where there is no text field: the plan carries it as one step, and every key of it arrives.
@Suite("Typed sums", .timeLimit(.minutes(2)))
struct TypedSumParsingTests {
    private static let app = AppRef(bundleID: "com.example.App", name: "Example", pid: 42)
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

    /// The keyboard events the executor sends for the plan, with `focused` holding the keyboard.
    private func keys(_ steps: [ActionStep], focused id: String = "e1", elements: [ScreenElement] = calculator) async throws -> [String] {
        let live = elements.map { element in
            var element = element
            element.app = Self.app
            element.isFocused = element.id.rawValue == id
            return element
        }
        var snapshot = PlannerTestFixtures.snapshot(elements: live)
        snapshot.focusedElement = ElementID(rawValue: id)
        let input = FakeInputDriver()
        let executor = ActionExecutor(
            input: input,
            applications: FakeApplicationController(runningApplications: [Self.app]),
            accessibility: FakeAccessibilityReader(snapshots: [snapshot], frontmost: Self.app),
            clock: RecordingClock(),
            style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) }
        )
        let field = try #require(live.first { $0.id.rawValue == id })
        for step in steps {
            guard case .typeText = step.action else { continue }
            #expect(await executor.execute(step, approvedTarget: field) == .success)
        }
        return input.recordedPrimitives().compactMap { if case let .typeText(text) = $0 { text } else { nil } }
    }

    @Test func aSumIntoAControlThatIsNotATextFieldArrivesKeyByKey() async throws {
        let steps = try await actions("type \"47*12=\"\n")
        #expect(steps.count == 1)
        #expect(try await keys(steps) == ["4", "7", "*", "1", "2", "="])
    }

    @Test func aLongSumIsOneStepAndArrivesWhole() async throws {
        let sum = "1234567+7654321*98765-43210/12345="
        let steps = try await actions("type \"\(sum)\"\n")
        #expect(steps.count == 1, "it must fit the turn's limit of steps")
        #expect(try await keys(steps) == sum.map { String($0) })
    }

    @Test func signsTheCalculatorDoesNotTakeAreRewrittenAndSpacesDropped() async throws {
        let steps = try await actions("type \"6 × 8 ÷ 2 − 1\" focused\n")
        #expect(try await keys(steps) == ["6", "*", "8", "/", "2", "-", "1"])
    }

    @Test func aNamedDisplayGetsTheWholeSum() async throws {
        let steps = try await actions("type \"9+1=\" @e1\n")
        #expect(steps.map(\.action) == [.typeText(text: "9+1=", into: .element(ElementID(rawValue: "e1")))])
        #expect(try await keys(steps) == ["9", "+", "1", "="])
    }

    @Test func aSumInATextFieldStaysWhole() async throws {
        #expect(try await keys(try await actions("type \"47 × 12 =\" @e3\n"), focused: "e3") == ["47 × 12 ="])
        let note = [PlannerTestFixtures.element("e1", role: .textArea, focused: true)]
        #expect(try await keys(try await actions("type \"47*12=\"\n", elements: note), elements: note) == ["47*12="])
    }

    @Test func aSumTypedAfterOpeningAnAppFollowsTheFocusOfThatApp() async throws {
        let note = [PlannerTestFixtures.element("e1", role: .textArea, focused: true)]
        let steps = try await actions("open \"Calculator\"\ntype \"8*7\"\n", elements: note)
        #expect(steps.count == 2)
        #expect(try await keys(steps) == ["8", "*", "7"])
    }

    @Test(arguments: ["4111 1111 1111 1111", "11 98888-0000", "senha123", "2026", "R$ 5=", "+"])
    func otherTextKeepsEveryCharacter(_ text: String) async throws {
        let steps = try await actions("type \"\(text)\"\n")
        #expect(steps.map(\.action) == [.typeText(text: text, into: nil)])
        #expect(try await keys(steps).joined() == text)
    }
}
