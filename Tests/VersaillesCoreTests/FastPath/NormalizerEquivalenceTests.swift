import Foundation
import Testing
@testable import VersaillesCore

/// A text read in one pass comes out as it does one step after the other.
struct NormalizerEquivalenceTests {
    private static func same(_ text: String) -> Bool {
        Array(TextNormalizer.normalize(text).utf8) == Array(TextNormalizer.normalizeAnyText(text).utf8)
    }

    /// The same mix each time.
    private struct Mix {
        private var state: UInt64 = 88_172_645_463_325_252
        mutating func next(_ limit: Int) -> Int {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Int(state % UInt64(limit))
        }
    }

    @Test func everyLetterAndSignAloneAndInsideWords() {
        let different = (UInt32(0)..<0x3100).compactMap(Unicode.Scalar.init).filter { scalar in
            !Self.same(String(scalar)) || !Self.same("a\(scalar)b \(scalar)c\(scalar) \(scalar)")
        }
        #expect(different.isEmpty, "\(different.map { String($0.value, radix: 16) })")
    }

    @Test func anyLettersTogether() {
        let near = ((0..<0x260).map { $0 } + (0x300..<0x308) + (0x3A0..<0x3D0) + (0x2000..<0x2030)).compactMap { Unicode.Scalar(UInt32($0)) }
        var mix = Mix()
        for _ in 0..<20_000 {
            let text = (0..<mix.next(9)).map { _ in String(near[mix.next(near.count)]) }.joined()
            #expect(Self.same(text), "\(text.unicodeScalars.map { String($0.value, radix: 16) })")
        }
    }

    @Test func anyWordsTogether() {
        let words = [
            "dois", "vinte", "e", "um", "cem", "hundred", "two", "thousand", "and", "trinta", "nove", "três", "nada", "nova", "Título,", "AÇÃO", "3", "45",
            "e-mail", "x.com", "d'água", "“sim”", "—", "…", "½", "ª", "naïve", "İstanbul", "ΣΑΣ", "日本", "🎬", "e\u{301}", "",
        ]
        let gaps = [" ", " ", " ", "  ", ",", "\n", "\r\n", "\u{A0}"]
        var mix = Mix()
        for _ in 0..<20_000 {
            var text = ""
            for _ in 0..<mix.next(9) { text += words[mix.next(words.count)] + gaps[mix.next(gaps.count)] }
            #expect(Self.same(text), "\(text.debugDescription)")
        }
    }

    @Test func whatComesOut() {
        #expect(TextNormalizer.normalize("  Põe o VOLUME em trinta e cinco, por favor…") == "poe o volume em 35 por favor")
        #expect(TextNormalizer.normalize("“It’s two hundred”") == "it s 200")
        #expect(TextNormalizer.normalize(" —, \n") == "")
        #expect(TextNormalizer.normalize("Μουσική às nove") == "μουσικη as 9")
    }

    /// Portuguese and English are read in one pass; another alphabet and an accent on its own are not.
    @Test func whatOnePassKnows() {
        #expect(TextNormalizer.plainText("Não, já é às 9h: “Über” d’água – ok…")?.text == "nao ja e as 9h uber d agua ok")
        for text in ["Μουσική", "cafe\u{301}", "日本", "ok 👍"] { #expect(TextNormalizer.plainText(text) == nil, "\(text)") }
    }
}
