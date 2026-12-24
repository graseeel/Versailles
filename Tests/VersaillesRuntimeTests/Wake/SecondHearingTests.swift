import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

@Suite("Second hearing: which words stand")
struct SecondHearingTests {
    private let names = WakePhraseDetector(phrases: ["Versailles", "Oi Versailles"])

    /// `grammar`: what is done at once, also when it is written wrong. In the window only what is in `asked` is for the assistant.
    private func choose(_ first: String, _ second: String?, named: Bool = true, grammar: Set<String> = [], asked: Set<String>? = nil)
        -> SecondHearing.Choice {
        let names = WakePhraseDetector(phrases: ["Versailles", "Oi Versailles"], isOrder: { grammar.contains($0) })
        return SecondHearing.choose(first: first, second: second, calledByName: named, names: names,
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

    @Test("a mention is a call too when the grammar does at once what is left", arguments: [
        ("Versalhes malvada", "Novada.", "Novada."), ("Versalhes Peixala", "fechá-la.", "fechá-la."),
        // Not done at once, or with no name in either.
        ("Versalhes malvada", "Malvada.", nil), ("Versalhes é uma novata", "É uma novata.", nil), ("Uma malvada", "Novada.", nil),
    ] as [(String, String, String?)])
    func aMentionDoneAtOnce(first: String, second: String, request: String?) {
        #expect(choose(first, second, grammar: ["Novada.", "fechá-la."]).request == request)
    }

    /// The grammar of the app, with a browser in front.
    private struct Browser: FastPathApplicationResolving {
        func resolveApplication(named name: String) -> FastPathApplication? { nil }
        func resolveExactApplication(named name: String) -> FastPathApplication? { nil }
        func frontBundleID() -> String? { "com.apple.Safari" }
    }
    private static let engine = FastPathEngine(appResolver: Browser())
    private func chooseByTheGrammar(_ first: String, _ second: String) -> SecondHearing.Choice {
        let grammar = SecondHearing.Grammar(Self.engine, locale: "pt-BR")
        return SecondHearing.choose(first: first, second: second, calledByName: true,
                                    names: WakePhraseDetector(phrases: ["Versailles"], isOrder: { Self.engine.isAnOrderHeardWrong($0) }),
                                    actsAtOnce: grammar.doesAtOnce, isRequest: { _ in true })
    }

    @Test("talk about the name that the grammar could do is still talk", arguments: [
        "escreve mais um capítulo da sua história.", "segue o Paris.", "curtiu o post do Davi.", "abre as portas ao público.", "opened a new tab.",
    ])
    func talkThatTheGrammarCouldDo(told: String) {
        let whole = told.prefix(1).uppercased() + told.dropFirst()
        for (first, second) in [("Versalhes " + told, "Versace " + told), ("Versalhes " + told, whole), ("Versailles " + told, "Versace " + told)] {
            #expect(chooseByTheGrammar(first, second) == .init(request: nil, source: .first), "\(first) | \(second)")
        }
    }

    @Test("what the detector takes for a request after the name is one here too", arguments: [
        ("Versalhes malvada", "Novada.", "Novada."), ("Versalhes Peixala", "Versace fechá-la.", "fechá-la."),
        ("Versalhes malvada anterior", "Versace, página anterior.", "página anterior."), ("Versalhes bola", "Rola para baixo.", "Rola para baixo."),
    ])
    func whatTheDetectorTakes(first: String, second: String, request: String) {
        #expect(chooseByTheGrammar(first, second) == .init(request: request, source: .second))
    }

    // MARK: The name only in the sound

    private static let atOnce: Set<String> = ["abre as notas", "tira o som", "tira o som.", "abre o Safari", "Abre o Safari."]
    private func choose(known: String?, _ second: String, score: Float = 0.95) -> SecondHearing.BySound {
        SecondHearing.chooseByTheSound(first: known, second: second, score: score, names: names, actsAtOnce: { Self.atOnce.contains($0) })
    }

    @Test("two recognizers that wrote nearly the same sounds heard the same request", arguments: [
        // The request written wrong, and the name as something else, as itself or left out.
        ("abre as notas", "Vê Sales. Abri as notas."), ("abre as notas", "Versales. Abri as notas."), ("abre as notas", "Vêçalhes. Abri as notas."),
        ("tira o som.", "Versailles, tiro som."), ("tira o som", "Tiro som."), ("fecha a", "Vessales fecha."), ("fecha a.", "Vê Salles. Peixa."),
        ("mute", "For sales, moot."), ("new tab", "For sales, knew tap."),
        // The same words, which the grammar does not do.
        ("manda um oi pra Ana", "Manda um oi pra Ana."),
    ])
    func theSameSounds(known: String, second: String) { #expect(choose(known: known, second) == .kept, "\(second)") }

    /// Not sure enough of the name for what only the model would do.
    @Test("what the second one wrote is not that request", arguments: [
        // Talk about the name, which the first one did not write.
        ("abre as portas", "Versailles abriu as portas."), ("abre às nove", "Versailles abre às nove."), ("abre as portas", "Nessa abriu as portas."),
        // A "não", a stop, who does it and somebody else.
        ("fecha a loja", "Nessa não fecha a loja."), ("toca a música", "Nessa para de tocar a música."), ("close the shop", "Nessa don't close the shop."),
        ("fecha a loja", "Ela fecha a loja."), ("fecha a loja", "Vê ela fecha a loja."), ("fecha a loja", "Rafael fecha a loja."),
        // Something else, however near.
        ("abre a loja", "Nessa ficou cara."), ("fecha a loja", "Nessa a gente vai jantar."), ("tira o som", "Nessa vira a noite."),
        // A long sentence, which both write nearly the same whatever it says.
        ("passa com uma grande reforma", "Versailles passa por uma grande reforma."), ("add security after a break in", "First I adds security after a break-in."),
    ])
    func anotherThing(known: String, second: String) { #expect(choose(known: known, second, score: 0.8) == .nothing, "\(second)") }

    @Test func theSecondOneComesFirst() {
        #expect(choose(known: "abre as portas", "Versailles, abre o Safari") == .byName(phrase: "Versailles", request: "abre o Safari"))
        #expect(choose(known: "abre as portas", "Nessa abre o Safari") == .bySound("abre o Safari"))
        #expect(choose(known: "abre as portas", "Versailles.") == .kept)
        // The name alone, and nothing known.
        #expect(choose(known: nil, "Nessa.") == .kept && choose(known: nil, "Nessa abri um.") == .nothing)
        #expect(choose(known: nil, "Versailles fica na França.") == .nothing)
    }

    // MARK: Called, and not understood

    @Test("a short order that both missed is asked for again, only when the sound is surely the name", arguments: [
        ("Versalhes, malba.", "Versalhes, malvada."), ("Versailles, A.", "Vê Salles."), ("Versalhes Malaba.", "Versalhes. Oh."),
        ("Versailles, a new tub.", "Versailles, anew."), ("Versailles pours the video.", "Versailles pours a video."),
    ])
    func askedForAgain(first: String, second: String) {
        #expect(SecondHearing.isACallMisheard(first: first, second: second, score: 0.93, names: names))
        #expect(!SecondHearing.isACallMisheard(first: first, second: second, score: 0.92, names: names))
    }

    @Test("something else in either text is no call", arguments: [
        "Versailles é lindo.", "Versalhes passa por uma grande reforma.", "Versailles custou uma fortuna.", "Versailles recebeu visitantes.",
        "Versailles is beautiful.", "Versailles was built.", "Versailles closed this tab.", "is beautiful", "passa por uma grande reforma",
        // Denied, and said to somebody else.
        "Versailles não abre.", "Versailles doesn't open.", "Rafael, abre aqui.", "Ei Siri, toca.", "Hey Siri, play.",
    ])
    func anotherSubject(text: String) {
        #expect(!SecondHearing.isACallMisheard(first: text, second: "Versalhes. Oh.", score: 0.99, names: names))
        #expect(!SecondHearing.isACallMisheard(first: "Versalhes. Oh.", second: text, score: 0.99, names: names))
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
