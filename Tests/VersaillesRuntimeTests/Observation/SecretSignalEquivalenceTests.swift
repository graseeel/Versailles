import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Reading a page for the signs of a secret skips the comparisons that cannot find one. The answer is the one of comparing
/// every sign with every text (`SecretSignalReference`), whatever the text and however the word is written.
@Suite("Secret signs: sooner, and the same answer")
struct SecretSignalEquivalenceTests {
    typealias Policy = ObservationValuePolicy

    private static func isSecret(_ text: String) -> Bool { Policy.containsSecretSignal(text) }

    /// The texts where the two part, with their letters written out: most of these look the same when printed.
    private static func differences(_ texts: [String]) -> [String] {
        texts.filter { isSecret($0) != SecretSignalReference.containsSecretSignal($0) }.map { text in
            "\(isSecret(text)): " + text.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " ")
        }
    }

    @Test("every word of every list, plain and disguised, alone and among others", arguments: SecretTexts.Disguise.allCases)
    func everySign(_ disguise: SecretTexts.Disguise) {
        let texts = SecretTexts.signs.flatMap { SecretTexts.places(for: disguise.apply(to: $0)) }
        #expect(Self.differences(texts).isEmpty)
        if disguise == .none { #expect(SecretTexts.signs.allSatisfy(Self.isSecret)) }
    }

    @Test("texts put together at random", arguments: [1, 2, 3, 4, 5, 6] as [UInt64])
    func atRandom(seed: UInt64) {
        let texts = SecretTexts.random(1_000, seed: seed)
        #expect(Self.differences(texts).isEmpty)
        // Neither answer is rare here, so the comparison means something.
        let secret = texts.filter(Self.isSecret).count
        #expect(secret > 200 && secret < 800)
    }

    @Test("the bytes of a sign inside another letter are not the sign", arguments: [
        "कोडिंग सीखें", "🛡️ Segurança do prédio", "🔑🏽", "密码\u{301}", "ключ\u{301}и",
    ])
    func bytesAreNotEnough(_ text: String) {
        #expect(Policy.emojiAndNonLatinIndex.mayBeIn(text))
        #expect(Self.isSecret(text) == SecretSignalReference.containsSecretSignal(text))
    }

    @Test("no letter of a language written in Latin letters, accent or usual punctuation leads to the other alphabets")
    func latinTextIsNotCompared() {
        let blocks: [ClosedRange<UInt32>] = [0x00...0x36F, 0x1E00...0x1EFF, 0x2000...0x206F, 0x20A0...0x20CF, 0x2100...0x22FF]
        for block in blocks {
            var text = String.UnicodeScalarView()
            for value in block { if let scalar = Unicode.Scalar(value) { text.append(scalar) } }
            #expect(!Policy.emojiAndNonLatinIndex.mayBeIn(String(text)), "\(String(block.lowerBound, radix: 16))")
        }
        #expect((Policy.secretEmojiMarkers + Policy.nonLatinSecretSubstrings).allSatisfy(Policy.emojiAndNonLatinIndex.mayBeIn))
        #expect(Policy.latinStrongSubstrings.allSatisfy(Policy.latinStrongIndex.mayBeIn))
    }

    @Test func aPageWithAccentsCostsNearlyTheSameAsWithoutThem() async {
        func page(_ line: String) -> AccessibilitySnapshot {
            let app = AppRef(bundleID: "com.example.browser", name: "Navegador", pid: 902)
            return AccessibilitySnapshot(app: app, windowTitle: "Receitas", elements: (0..<300).map {
                ScreenElement(id: ElementID(rawValue: "p\($0)"), role: .staticText, rawRole: "AXStaticText", value: "\(line) \($0)",
                              frame: Rect(x: 40, y: Double(20 * $0), width: 600, height: 18), isEnabled: true, depth: 2, app: app)
            }, capturedAt: Date())
        }
        let pages = [page("Parágrafo de um texto comum sobre pão e açúcar, número"), page("Paragrafo de um texto comum sobre pao e acucar, numero")]
        // Processor time, not the clock: a busy machine does not count.
        let times = await fastestThreadCPUTimes(rounds: 5, pages.map { page in { @Sendable in _ = Policy.classify(page) } })
        #expect(times[0] < times[1] * 4, "with accents \(times[0]), without \(times[1])")
    }
}
