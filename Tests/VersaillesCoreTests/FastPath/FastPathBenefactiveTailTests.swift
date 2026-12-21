import Foundation
import Testing
@testable import VersaillesCore

/// "Abre o Elyra pra mim" must open the installed app without the planner (bug 1549, modo texto).
private struct ElyraCatalog: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        name == "elyra" ? FastPathApplication(displayName: "Elyra", bundleID: "dev.elyra.app") : nil
    }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
}

@Suite("FastPathBenefactiveTail")
struct FastPathBenefactiveTailTests {
    private func decide(_ text: String) -> FastPathDecision {
        let now = Date()
        let transcript = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                                    startedAt: now, updatedAt: now, providerID: "keyboard")
        return FastPathEngine(config: .default, appResolver: ElyraCatalog())
            .evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    @Test(arguments: [
        "Abre o Elyra pra mim",
        "Abre o Elyra para mim",
        "Abre o @elyra pra mim",
        "Abre o Elyra pra mim, por favor",
        "Abre o Elyra",
    ])
    func opensInstalledAppLocally(_ text: String) {
        let decision = decide(text)
        #expect(decision.route == .local, "\(text)")
        #expect(decision.actions == [.openApplication(name: "Elyra")], "\(text)")
    }
}
