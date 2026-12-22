import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// Going on until something shows up takes the same key as many times as it takes, one look at the screen after each.
@Suite("The same key, pressed until something is found")
struct KeyPressedUntilFoundTests {
    @Test(arguments: [
        ("desce até achar o preço e me diz", "press page-down"), ("procura a palavra garantia nessa página", "press page-down"),
        ("vai passando os slides até o último", "press right"), ("aperta tab até chegar no campo cidade", "press tab"),
    ])
    func goesOnWhileTheScreenChanges(_ request: String, _ key: String) async {
        let another: @Sendable (Int?) -> AccessibilitySnapshot = { index in
            var snapshot = LoopTestFixtures.snapshot()
            snapshot.windowTitle = "Parte \(index.map { $0 + 1 } ?? 0)"
            return snapshot
        }
        let run = await TimedPlannerModel(rounds: Array(repeating: [key], count: 5) + [["done"]], screen: another).run(request)
        withKnownIssue("The third press ends the request in silence, before what was looked for is found.") {
            #expect(run.executedVerbs.count == 5)
        }
    }
}
