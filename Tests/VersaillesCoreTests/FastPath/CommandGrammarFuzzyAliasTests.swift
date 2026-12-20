import Foundation
import Testing
@testable import VersaillesCore

@Suite("CommandGrammarFuzzyAlias")
struct CommandGrammarFuzzyAliasTests {
    @Test func refusesTieBetweenDifferentAliasTargets() {
        let config = FastPathConfig(appAliases: [
            "notes": "Apple Notes",
            "botes": "Botes App",
        ])
        let grammar = CommandGrammar(config: config)
        // "dotes" is edit distance 1 from both "notes" and "botes".
        let match = grammar.parse(
            normalized: "abre o dotes",
            originalRemainder: nil,
            snapshot: nil,
            lastActionLine: nil
        )
        #expect(match == .decision(.unresolvedTarget))
    }

    @Test func acceptsTieWhenBothAliasKeysPointToSameTarget() {
        let config = FastPathConfig(appAliases: [
            "notes": "Notes",
            "botes": "Notes",
        ])
        let grammar = CommandGrammar(config: config)
        let match = grammar.parse(
            normalized: "abre o dotes",
            originalRemainder: nil,
            snapshot: nil,
            lastActionLine: nil
        )
        #expect(match == .local([.openApplication(name: "Notes")]))
    }

    @Test func resolvesUnambiguousFuzzyAlias() {
        let config = FastPathConfig(appAliases: [
            "chrome": "Google Chrome",
            "safari": "Safari",
        ])
        let grammar = CommandGrammar(config: config)
        let match = grammar.parse(
            normalized: "abre o chyrome",
            originalRemainder: nil,
            snapshot: nil,
            lastActionLine: nil
        )
        #expect(match == .local([.openApplication(name: "Google Chrome")]))
    }
}
