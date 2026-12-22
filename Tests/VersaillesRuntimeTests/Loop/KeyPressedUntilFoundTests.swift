import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// Going on until something shows up takes the same key as many times as it takes, one look at the screen after each.
@Suite("The same key, pressed until something is found")
struct KeyPressedUntilFoundTests {
    private static func part(_ number: Int) -> AccessibilitySnapshot {
        var snapshot = LoopTestFixtures.snapshot()
        snapshot.windowTitle = "Parte \(number)"
        return snapshot
    }

    @Test(arguments: [
        ("desce até achar o preço e me diz", "press page-down"), ("procura a palavra garantia nessa página", "press page-down"),
        ("vai passando os slides até o último", "press right"), ("aperta tab até chegar no campo cidade", "press tab"),
        ("encontra o telefone da loja", "press page-down"), ("scroll until you see the price", "press page-down"), ("find the refund rules", "press page-down"),
    ])
    func goesOnWhileTheScreenChanges(_ request: String, _ key: String) async {
        let rounds = Array(repeating: [key], count: 5) + [["done"]]
        let run = await TimedPlannerModel(rounds: rounds) { Self.part($0.map { $0 + 1 } ?? 0) }.run(request)
        #expect(run.executedVerbs.count == 5)
        #expect(run.shownErrors.isEmpty)
    }

    @Test("at the end of the page nothing changes any more, and it ends as any other request")
    func endsWhenTheScreenStops() async {
        let rounds = Array(repeating: ["press page-down"], count: 9) + [["done"]]
        let run = await TimedPlannerModel(rounds: rounds) { Self.part(min(4, $0.map { $0 + 1 } ?? 0)) }.run("desce até achar o preço")
        #expect(run.executedVerbs.count == 5)
    }

    @Test("a page with no end stops at the limit of the turn")
    func neverGoesOnForEver() async {
        let run = await TimedPlannerModel(rounds: Array(repeating: ["press page-down"], count: 40)) { Self.part($0.map { $0 + 1 } ?? 0) }
            .run("desce até achar o preço")
        #expect(run.executedVerbs.count == SessionCoordinatorConfiguration().maxStepsPerTurn)
    }
}
