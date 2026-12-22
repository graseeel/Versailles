import Foundation
import Testing
@testable import VersaillesRuntime

/// Replays `text` word by word as growing partial text, as the recognizer sends it.
private func partials(of text: String) -> [String] {
    let words = text.split(separator: " ", omittingEmptySubsequences: true)
    return (1...words.count).map { words.prefix($0).joined(separator: " ") }
}

@Suite("WakePhraseDetector")
struct WakePhraseDetectorTests {
    static let portugueseDetector = WakePhraseDetector(phrases: WakeCorpus.portuguesePhrases)
    static let englishDetector = WakePhraseDetector(phrases: WakeCorpus.englishPhrases)

    // MARK: Corpus, final text

    @Test(arguments: WakeCorpus.portuguese + WakeCorpus.portugueseNegatives)
    func portugueseFinalText(_ sample: WakeCorpusCase) {
        check(sample, with: Self.portugueseDetector)
    }

    @Test(arguments: WakeCorpus.english + WakeCorpus.englishNegatives)
    func englishFinalText(_ sample: WakeCorpusCase) {
        check(sample, with: Self.englishDetector)
    }

    private func check(_ sample: WakeCorpusCase, with detector: WakePhraseDetector) {
        let result = detector.evaluate(sample.text, isFinal: true)
        if sample.wakes {
            guard case .match(_, let request) = result else {
                Issue.record("expected a call: \(sample.text) → \(result)")
                return
            }
            #expect(request == sample.request)
        } else {
            #expect(result == .noMatch, "\(sample.note)")
        }
    }

    // MARK: Corpus, growing partial text

    /// A true call must never be rejected early on a partial (the recognizer would be stopped
    /// before the name arrives), and a mention must never be taken for a call on a partial.
    @Test(arguments: WakeCorpus.portuguese + WakeCorpus.portugueseNegatives + WakeCorpus.english + WakeCorpus.englishNegatives)
    func partialsNeverDecideWrong(_ sample: WakeCorpusCase) {
        let detector = WakeCorpus.portuguese.contains(where: { $0.text == sample.text })
            || WakeCorpus.portugueseNegatives.contains(where: { $0.text == sample.text })
            ? Self.portugueseDetector : Self.englishDetector
        var everMatched = false
        for partial in partials(of: sample.text) {
            let result = detector.evaluate(partial, isFinal: false)
            if sample.wakes {
                #expect(result != .noMatch, "rejected early at “\(partial)”")
            }
            if case .match = result { everMatched = true }
        }
        if !sample.wakes {
            // A negative may look like a call for a moment only if the final text says no.
            if everMatched {
                #expect(detector.evaluate(sample.text, isFinal: true) == .noMatch)
            }
        } else {
            #expect(everMatched)
        }
    }

    /// The mid-sentence mention is rejected within the first words, so the recognizer stops
    /// at once in a conversation that does not call the app. ("o" alone waits: it may still
    /// grow into "oi".)
    @Test func midSentenceMentionIsRejectedOnTheFirstWords() {
        #expect(Self.portugueseDetector.evaluate("o", isFinal: false) == .pending)
        #expect(Self.portugueseDetector.evaluate("o time", isFinal: false) == .noMatch)
        #expect(Self.portugueseDetector.evaluate("eu falei", isFinal: false) == .noMatch)
        #expect(Self.englishDetector.evaluate("the", isFinal: false) == .noMatch)
    }

    // MARK: Phrases come from the settings

    @Test func phrasesComeFromTheListOnly() {
        let detector = WakePhraseDetector(phrases: ["Computador"])
        #expect(detector.evaluate("Computador, abre o Mail", isFinal: true) == .match(phrase: "Computador", request: "abre o Mail"))
        #expect(detector.evaluate("Versailles, abre o Mail", isFinal: true) == .noMatch)
    }

    @Test func anEmptyListNeverWakes() {
        let detector = WakePhraseDetector(phrases: [])
        #expect(detector.evaluate("Versailles, abre o Mail", isFinal: true) == .noMatch)
        #expect(detector.evaluate("Versailles", isFinal: false) == .noMatch)
    }

    @Test func theLongestPhraseIsReported() {
        let detector = WakePhraseDetector(phrases: ["Versailles", "Oi Versailles"])
        #expect(detector.evaluate("Oi Versailles abre o Mail", isFinal: true) == .match(phrase: "Oi Versailles", request: "abre o Mail"))
        #expect(detector.evaluate("Versailles abre o Mail", isFinal: true) == .match(phrase: "Versailles", request: "abre o Mail"))
    }

    @Test func aTwoWordPhraseNeedsItsGreetingWhenAlone() {
        let detector = WakePhraseDetector(phrases: ["Hey Versailles"])
        #expect(detector.evaluate("hey Versailles open Mail", isFinal: true) == .match(phrase: "Hey Versailles", request: "open Mail"))
        // Without the greeting it is not the phrase.
        #expect(detector.evaluate("Versailles open Mail", isFinal: true) == .noMatch)
        // A wrong greeting is not the phrase either (short words must match exactly).
        #expect(detector.evaluate("hay Versailles open Mail", isFinal: true) == .noMatch)
    }

    @Test func partialTextWaitsOnACutName() {
        #expect(Self.portugueseDetector.evaluate("Ver", isFinal: false) == .pending)
        #expect(Self.portugueseDetector.evaluate("Versa", isFinal: false) == .pending)
        #expect(Self.portugueseDetector.evaluate("Oi", isFinal: false) == .pending)
        #expect(Self.portugueseDetector.evaluate("Ver", isFinal: true) == .noMatch)
        #expect(Self.portugueseDetector.evaluate("", isFinal: false) == .pending)
        #expect(Self.portugueseDetector.evaluate("", isFinal: true) == .noMatch)
    }

    @Test func tooManyFillersIsNotACall() {
        #expect(Self.portugueseDetector.evaluate("então ok bom Versailles abre o Mail", isFinal: true) == .noMatch)
    }

    // MARK: Said again

    @Test("the name said again is one call", arguments: [
        ("Versailles, Versailles", nil), ("Versailles… oi Versailles", nil), ("Versailles oi Versailles Versailles", nil),
        ("Oi Versailles, oi Versailles, Versailles, Versailles", nil), ("Versailles, Versalhes, hey Versailles.", nil),
        ("Versailles, Versailles, abre o YouTube", "abre o YouTube"),
        ("Versailles oi Versailles que horas são", "que horas são"),
    ] as [(String, String?)])
    func theNameSaidAgain(text: String, request: String?) {
        guard case .match(_, let heard) = Self.portugueseDetector.evaluate(text, isFinal: true) else {
            Issue.record("expected a call: \(text)")
            return
        }
        #expect(heard == request)
        for partial in partials(of: text) {
            #expect(Self.portugueseDetector.evaluate(partial, isFinal: false) != .noMatch, "rejected early at “\(partial)”")
        }
    }

    @Test("the name said again and talked about is no call", arguments: [
        "Versailles, Versailles é lindo", "Versailles é Versailles", "Versailles, o Versailles é lindo",
        "Versailles e Versailles são duas cidades",
    ])
    func theNameSaidAgainInAMention(text: String) {
        #expect(Self.portugueseDetector.evaluate(text, isFinal: true) == .noMatch)
    }

    @Test func aTwoWordPhraseSaidAgain() {
        let detector = WakePhraseDetector(phrases: ["Oi Versailles"])
        #expect(detector.evaluate("Oi Versailles, oi Versailles, abre o Mail", isFinal: true) == .match(phrase: "Oi Versailles", request: "abre o Mail"))
    }

    // MARK: Sensitivity

    @Test func strictAcceptsOnlyTheWrittenName() {
        let detector = WakePhraseDetector(phrases: ["Versailles"], sensitivity: .strict)
        #expect(detector.evaluate("VERSAILLES abre", isFinal: true) == .match(phrase: "Versailles", request: "abre"))
        #expect(detector.evaluate("Versalhes abre", isFinal: true) == .noMatch)
    }

    @Test func accentsAndCaseAreIgnored() {
        let detector = WakePhraseDetector(phrases: ["Olá Versailles"], sensitivity: .strict)
        #expect(detector.evaluate("ola versailles abre", isFinal: true) == .match(phrase: "Olá Versailles", request: "abre"))
    }

    @Test func lenientReachesFurtherThanBalanced() {
        let balanced = WakePhraseDetector(phrases: ["Versailles"], sensitivity: .balanced)
        let lenient = WakePhraseDetector(phrases: ["Versailles"], sensitivity: .lenient)
        // Three edits away, same sound skeleton.
        #expect(balanced.wordMatches("versalhes", "versailles"))
        #expect(!balanced.wordMatches("bersales", "versailles"))
        #expect(lenient.wordMatches("bersales", "versailles"))
    }

    @Test func lenientStillRejectsOrdinaryWords() {
        let lenient = WakePhraseDetector(phrases: ["Versailles"], sensitivity: .lenient)
        for word in ["versão", "conversa", "versace", "verses", "vessels", "versatile", "versa"] {
            #expect(!lenient.wordMatches(WakeText.normalize(word), "versailles"), "\(word)")
        }
    }

    // MARK: Open window helper

    @Test func removingTheLeadingPhrase() {
        #expect(Self.portugueseDetector.removingLeadingPhrase(from: "Versailles, abre o Mail") == "abre o Mail")
        #expect(Self.portugueseDetector.removingLeadingPhrase(from: " abre o Mail ") == "abre o Mail")
        #expect(Self.portugueseDetector.removingLeadingPhrase(from: "Versailles") == "")
    }

    // MARK: Text helpers

    @Test func soundKeyFoldsTheUsualSpellings() {
        for spelling in ["versailles", "versalhes", "versales", "versalles"] {
            #expect(WakeText.soundKey(spelling) == "vrsls", "\(spelling)")
        }
    }

    @Test func editDistanceCountsASwapOnce() {
        #expect(WakeText.editDistance("versailles", "versailles") == 0)
        #expect(WakeText.editDistance("versaille", "versailles") == 1)
        #expect(WakeText.editDistance("vresailles", "versailles") == 1)
        #expect(WakeText.editDistance("", "abc") == 3)
    }
}
