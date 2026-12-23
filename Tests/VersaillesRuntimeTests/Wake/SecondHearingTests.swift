import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

@Suite("Second hearing: which words stand")
struct SecondHearingTests {
    private let names = WakePhraseDetector(phrases: ["Versailles", "Oi Versailles"])

    /// `grammar`: what is done at once. In the window only what is in `asked` is for the assistant.
    private func choose(_ first: String, _ second: String?, named: Bool = true, grammar: Set<String> = [], asked: Set<String>? = nil)
        -> SecondHearing.Choice {
        SecondHearing.choose(first: first, second: second, calledByName: named, names: names,
                             actsAtOnce: { grammar.contains($0) }, isRequest: { asked?.contains($0) ?? true })
    }

    @Test func aCommandDoneAtOnceStands() {
        let choice = choose("Versailles, abre o Safari", "Versailles, abre o Safári novo", grammar: ["abre o Safari"])
        #expect(choice == .init(request: "abre o Safari", source: .first))
    }

    @Test("what the second one wrote is asked, without the name however it wrote it", arguments: [
        "Versailles, abre o WhatsApp.", "Versalhes, abre o WhatsApp.", "Oi, Versailles, abre o WhatsApp.",
        "Versace, abre o WhatsApp.", "abre o WhatsApp.", "Versailles, Versailles, abre o WhatsApp.",
    ])
    func theNameGoes(second: String) {
        #expect(choose("Versailles abre um app", second) == .init(request: "abre o WhatsApp.", source: .second))
    }

    @Test("the name written as a mention is a call when the second one heard a request", arguments: [
        "Versailles abriu a página", "Versalhes e", "Versalhes re",
    ])
    func aMentionThatWasARequest(first: String) {
        #expect(choose(first, "Versailles, abre a página.") == .init(request: "abre a página.", source: .second))
        #expect(choose(first, nil) == .init(request: nil, source: .first))
    }

    @Test("talking about the name asks nothing, whoever writes it", arguments: [
        "Versailles recebeu dez milhões de visitantes.", "Versace recebeu dez milhões de visitantes.", "Recebeu dez milhões de visitantes.",
        "Versailles é lindo.", "Versailles.", "", " ", "...",
    ])
    func aMentionStays(second: String) {
        #expect(choose("Versailles recebeu dez milhões de visitantes", second) == .init(request: nil, source: .first))
    }

    @Test("a mention is a call only when what is left is a clear order", arguments: [
        ("O Versalhes aí fica muito legal entendeu?", "Versailles. Aí fica muito legal, entendeu?", nil),
        ("O Versalhes é bem melhor né?", "Versailles, bem melhor, né?", nil),
        ("The Versailles was great right?", "Versailles, great, right?", nil),
        ("Versalhes abriu a página", "Versailles, abre a página.", "abre a página."),
        ("Versalhes foi esse post", "Versailles, curte esse post.", "curte esse post."),
        ("Versalhes era horas", "Versailles, que horas são?", "que horas são?"),
        ("Versailles was the page", "Versailles, close the page.", "close the page."),
        // "Ó Versailles", the call, written with the article.
        ("O Versailles, abre o app", "O Versailles, abre o YouTube.", "abre o YouTube."),
    ] as [(String, String, String?)])
    func aMentionNeedsAClearOrder(first: String, second: String, request: String?) {
        #expect(choose(first, second).request == request)
    }

    /// Both wrong, or the second one with nothing to say: what is done is what the first one's words always did.
    @Test func withoutARequestInTheSecondTheFirstStands() {
        #expect(choose("Versailles, abre um app", "Versailles é um app") == .init(request: "abre um app", source: .first))
        #expect(choose("a data anterior", "A data anterior.", named: false, asked: []) == .init(request: "a data anterior", source: .first))
    }

    @Test func inTheWindow() {
        #expect(choose("a data anterior", "Aba anterior.", named: false, asked: ["Aba anterior."]) == .init(request: "Aba anterior.", source: .second))
        // The name the first one did not hear gives the words nothing more; it only leaves them.
        #expect(choose("sales aba anterior", "Versailles, aba anterior.", named: false, asked: ["aba anterior."])
            == .init(request: "aba anterior.", source: .second))
        #expect(choose("a gente vai jantar", "A gente vai jantar.", named: false, asked: []).source == .first)
        #expect(choose("Versailles é lindo", "Versailles é lindo.", named: false) == .init(request: nil, source: .first))
    }

    @Test func theNameRewrittenHasToBeHeardByTheSecond() {
        #expect(choose("Versil fecha o YouTube", "Versailles, fecha o YouTube.") == .init(request: "fecha o YouTube.", source: .second))
        #expect(choose("Ver se fecha a porta", "Fecha a porta.") == .init(request: nil, source: .first))
    }

    @Test func aNameAloneIsNoRequest() {
        #expect(choose("Versalhes", "Versailles.") == .init(request: nil, source: .first))
        #expect(choose("Versalhes", "Versailles, abre o YouTube.") == .init(request: "abre o YouTube.", source: .second))
    }
}

@Suite("Second hearing: the sound of a sentence")
struct SoundOfASentenceTests {
    private func chunk(_ tenths: UInt64, rate: Double = 16_000) -> AudioChunk {
        AudioChunk(format: AudioFormat(sampleRate: rate, channelCount: 1, encoding: .pcmInt16), data: Data(count: 2 * Int(rate / 10)),
                   hostTimeNanos: tenths * 100_000_000)
    }

    @Test func allOfItUpToTheLimitAndThenNothing() {
        var sound = SoundOfASentence((1...149).map { chunk($0) })
        #expect(sound.whole?.count == 149)
        #expect(sound.whole?.first?.hostTimeNanos == 100_000_000)
        sound.append(chunk(150))
        sound.append(chunk(151))
        #expect(sound.whole == nil && sound.isTooLong)
        sound.append(chunk(152))
        #expect(sound.whole == nil, "never only the end")
    }

    @Test func nothingHeardAndAnotherMicrophone() {
        #expect(SoundOfASentence().whole == nil)
        #expect(SoundOfASentence([chunk(1), chunk(2, rate: 48_000)]).whole == nil)
    }
}
