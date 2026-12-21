import Foundation
import Testing
import VersaillesMac
import VersaillesRuntime

/// Orchestrator, round 2 (20/12/2026): each block of the typing plan must go out as exactly one keyboard
/// event, with its surrogate pairs, accents and cedillas whole, also when a character would cross the 20-unit limit.
@Suite("Typing blocks as keyboard events (round 2)")
struct BlockTypingEventTests {
    @Test func everyBlockIsOneKeyboardEventWithItsPairsWhole() throws {
        let texts = [
            "Teste Versailles\nArroz\nFeijão\nCafé\nMaçã\nPão de queijo\nAçúcar e açaí\nLeite 🥛\nOvos",
            "Açúcar, maçã e café👍🏽 ok, ação e coração 🇧🇷 até já",
            "Açúcar, maçã e café👍 e q\u{0303} no fim",
        ]
        for text in texts {
            guard case let .groups(groups, _) = TypingPlan.make(text) else {
                Issue.record("expected blocks")
                continue
            }
            for group in groups where !TypingPlan.isLineBreak(group) {
                let chunks = UnicodeTypingChunker.chunk(group)
                #expect(chunks.count == 1, "one event for \(group)")
                #expect(chunks.first == Array(group.utf16), "the event carries the block's code units unchanged")
            }
            #expect(groups.joined() == text.precomposedStringWithCanonicalMapping)
        }
    }
}
