import Foundation
import Testing
@testable import VersaillesRuntime

/// What the app is told to show while the person still speaks. Whatever it is, only the final text calls.
@Suite("Wake: the call while it is still being said")
struct CallStillBeingSaidTests {
    struct Language: Sendable, CustomTestStringConvertible {
        var locale: String
        var phrases: [String]
        var request: [String]
        var mention: String
        var talk: String
        var testDescription: String { locale }
    }
    static let languages = [
        Language(locale: "pt-BR", phrases: WakeCorpus.portuguesePhrases, request: ["abre", "o", "YouTube", "e", "toca", "uma", "música"],
                 mention: "Versailles é lindo na primavera", talk: "o jogo de ontem"),
        Language(locale: "en-US", phrases: WakeCorpus.englishPhrases, request: ["open", "YouTube", "and", "play", "a", "song"],
                 mention: "Versailles was built in the 17th century", talk: "the game last night"),
    ]
    private let clock = ManualWakeClock()

    private func machine(_ language: Language, window: Bool = false) -> WakeListeningMachine {
        var machine = WakeListeningMachine(settings: WakeSettings(
            isEnabled: true, phrases: language.phrases, followUpEnabled: true, followUpSeconds: 60,
            preferredLanguages: [language.locale]), clock: clock)
        _ = machine.start()
        if window {
            _ = machine.handle(.requestStarted)
            _ = machine.handle(.requestFinished)
        }
        _ = machine.handle(.voiceStarted)
        return machine
    }
    private func shown(_ effects: [WakeEffect]) -> [String?] {
        effects.compactMap { if case .prepareVoiceMode(let call) = $0 { .some(call.request) } else { nil } }
    }
    private func called(_ effects: [WakeEffect]) -> [WakeActivation] {
        effects.compactMap { if case .openVoiceMode(let call) = $0 { call } else { nil } }
    }

    @Test(arguments: languages) func aShortCall(language: Language) {
        var machine = machine(language)
        #expect(shown(machine.handle(.transcript("Versailles", isFinal: false))) == [nil])
        #expect(machine.handle(.transcript("Versailles", isFinal: false)).isEmpty, "the same words are not told twice")
        let end = machine.handle(.transcript("Versailles.", isFinal: true))
        #expect(!end.contains(.dismissPreparedVoiceMode))
        #expect(called(end).map(\.request) == [nil])
    }

    @Test(arguments: languages, [false, true]) func theWordsGrowAndTheFinalCalls(language: Language, window: Bool) {
        var machine = machine(language, window: window)
        var told = shown(machine.handle(.transcript("Versailles", isFinal: false)))
        for count in 1...language.request.count {
            clock.advance(by: .milliseconds(300))
            let effects = machine.handle(.transcript("Versailles, " + language.request.prefix(count).joined(separator: " "), isFinal: false))
            #expect(called(effects).isEmpty, "nothing runs before the final")
            told += shown(effects)
        }
        #expect(told.first == .some(nil))
        #expect(told.last == language.request.joined(separator: " "))
        #expect(told.count > language.request.count / 2)
        let whole = language.request.joined(separator: " ")
        let end = machine.handle(.transcript("Versailles, \(whole)", isFinal: true))
        #expect(!end.contains(.dismissPreparedVoiceMode))
        #expect(called(end).map(\.request) == [whole])
        #expect(called(end).first?.phrase == "Versailles")
    }

    @Test(arguments: languages, [false, true]) func aMentionIsTakenBackOnce(language: Language, window: Bool) {
        var machine = machine(language, window: window)
        var effects = machine.handle(.transcript("Versailles", isFinal: false))
        let words = language.mention.split(separator: " ")
        for count in 2...words.count {
            effects += machine.handle(.transcript(words.prefix(count).joined(separator: " "), isFinal: false))
        }
        // Even if the recognizer changes its mind.
        effects += machine.handle(.transcript("Versailles, \(language.request.joined(separator: " "))", isFinal: false))
        #expect(shown(effects).count == 1)
        #expect(effects.count { $0 == .dismissPreparedVoiceMode } == 1)
        effects = machine.handle(.transcript(language.mention, isFinal: true))
        #expect(called(effects).isEmpty)
        #expect(!effects.contains(.dismissPreparedVoiceMode))
    }

    @Test(arguments: languages) func inTheWindowOnlyTheNameShowsBeforeTheEnd(language: Language) {
        var machine = machine(language, window: true)
        let whole = language.request.joined(separator: " ")
        #expect(machine.handle(.transcript(whole, isFinal: false)).isEmpty)
        #expect(machine.handle(.transcript("\(language.talk) Versailles", isFinal: false)).isEmpty, "the name has to open it")
        #expect(called(machine.handle(.transcript(whole, isFinal: true))).map(\.request) == [whole], "and it is still a request")
    }

    @Test(arguments: languages) func aRecognizerThatFailsTakesItBack(language: Language) {
        var machine = machine(language)
        _ = machine.handle(.transcript("Versailles", isFinal: false))
        #expect(machine.handle(.recognizerFailed).contains(.dismissPreparedVoiceMode))
    }

    @Test(arguments: languages) func aRecognizerThatGoesSilentStillEnds(language: Language) {
        var machine = machine(language)
        _ = machine.handle(.transcript("Versailles", isFinal: false))
        var effects: [WakeEffect] = [], waited = Duration.zero
        while called(effects).isEmpty, waited < .seconds(10) {
            clock.advance(by: .milliseconds(200))
            waited += .milliseconds(200)
            effects += machine.handle(.tick)
        }
        #expect(called(effects).count == 1)
        #expect(waited < .seconds(3))
    }

    @Test(arguments: languages) func twoCallsInARow(language: Language) {
        var machine = machine(language)
        for window in [false, true] {
            #expect(shown(machine.handle(.transcript("Versailles", isFinal: false))) == [nil], "window=\(window)")
            #expect(called(machine.handle(.transcript("Versailles", isFinal: true))).count == 1)
            _ = machine.handle(.requestFinished)
            _ = machine.handle(.voiceStarted)
        }
    }

    /// Word by word, the worst case: the name alone always looks like a call.
    @Test func whatIsNoCallNeverStaysOnTheScreen() {
        for (language, cases) in zip(Self.languages, [WakeCorpus.portugueseNegatives, WakeCorpus.englishNegatives]) {
            for item in cases {
                var machine = machine(language)
                let words = item.text.split(separator: " ")
                var effects: [WakeEffect] = []
                for count in 1...words.count {
                    effects += machine.handle(.transcript(words.prefix(count).joined(separator: " "), isFinal: false))
                }
                effects += machine.handle(.transcript(item.text, isFinal: true))
                let times = effects.count { $0 == .dismissPreparedVoiceMode }
                #expect(times == (shown(effects).isEmpty ? 0 : 1), "\(item.text)")
                #expect(called(effects).isEmpty, "\(item.text)")
                // "O Versailles" may be somebody calling it: "ô, Versailles".
                if !item.text.hasPrefix("Versailles"), !item.text.hasPrefix("o Versailles") { #expect(times == 0, "\(item.text)") }
            }
        }
    }
}
