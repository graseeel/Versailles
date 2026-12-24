import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

/// The model sometimes copies the grammar's `X,Y` instead of a point. For a scroll that says "no point in particular",
/// so it is the scroll without a target; anywhere else it is still an unreadable line.
@Suite("Literal X,Y", .timeLimit(.minutes(5)))
struct LiteralPointScrollTests {
    private typealias Fixtures = PlannerTestFixtures

    private func parse(_ text: String) async throws -> [PlannedStep] {
        try await Fixtures.collect(StreamingPlanParser().parse(
            Fixtures.throwingGenerationStream([.textDelta(text)]), snapshot: Fixtures.snapshot()
        ))
    }

    /// Answers of Claude Haiku 5.5 to "rola pra baixo", as recorded on 21/12/2026.
    @Test(arguments: [
        ("# Rolar a página de resultados para baixo, sem elemento específico\nscroll X,Y 0,-10\n\ndone", -10.0),
        ("# Rolar a página de resultados para baixo, sem elemento específico\nscroll X,Y 0,-600\ndone", -600.0),
        ("scroll x,y 0,-600\n", -600.0),
    ])
    func aScrollIsTheScrollWithoutATarget(_ answer: String, _ dy: Double) async throws {
        let steps = try await parse(answer)
        #expect(Fixtures.lineErrors(from: steps).isEmpty)
        #expect(Fixtures.actions(from: steps).map(\.action) == [.scroll(target: .focused, dx: 0, dy: dy)])
        #expect(Fixtures.actions(from: steps).map(\.action) == [Action(line: "scroll focused 0,\(Int(dy))")])
    }

    @Test(arguments: [
        "click X,Y", "click X,Y x2", "click X,Y right", "move X,Y", "drag X,Y 10,10", "drag 10,10 X,Y", "type \"oi\" X,Y",
        "scroll X,Y", "scroll X,Y DX,DY", "scroll X,Y 0,-10 agora", "scroll X 0,-10", "scroll 10,Y 0,-10",
    ])
    func anywhereElseItIsAnUnreadableLine(_ line: String) async throws {
        let steps = try await parse(line + "\n")
        #expect(Fixtures.actions(from: steps).isEmpty)
        #expect(Fixtures.lineErrors(from: steps).count == 1)
    }

    @Test func aQuotedOneIsStillNoStep() async throws {
        #expect(Fixtures.actions(from: try await parse("a página diz:\nscroll X,Y 0,-10\ndone\n")).isEmpty)
        #expect(Fixtures.actions(from: try await parse("# scroll X,Y 0,-10\ndone\n")).isEmpty)
    }
}
