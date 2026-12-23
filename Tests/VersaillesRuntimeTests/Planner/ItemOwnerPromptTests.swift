import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

@Suite("The model is told whose button each one is")
struct ItemOwnerPromptTests {
    private func prompt(_ screen: AccessibilitySnapshot) -> GenerationRequest {
        PlannerPromptBuilder().makeRequest(transcript: LoopTestFixtures.transcript("curte o que fala da lua"), snapshot: screen)
    }

    @Test func equalButtonsSayTheirItem() {
        let text = String(describing: prompt(PostScreens.feed()))
        #expect(text.contains("of=\\\"Davi Rocha\\\"") || text.contains("of=\"Davi Rocha\""))
        #expect(text.components(separatedBy: " of=").count - 1 == 12, "four actions of three posts")
    }

    @Test func aScreenWithOneOfEachSaysNothingMore() {
        #expect(!String(describing: prompt(PostScreens.repository())).contains(" of="))
    }

    /// About four tokens a button: twenty posts with four buttons each stay near three hundred.
    @Test func itCostsLittle() {
        let owners = ItemButtonFinder(PostScreens.feed()).owners().values
        let bytes = owners.map { " of=\"\($0)\"".utf8.count }.reduce(0, +)
        #expect(bytes / owners.count <= 18)
    }
}
