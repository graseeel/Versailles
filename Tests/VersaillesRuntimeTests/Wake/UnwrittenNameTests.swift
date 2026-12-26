import Foundation
import Testing
@testable import VersaillesCore
@testable import VersaillesRuntime

@Suite("Wake: a name written as something else")
struct UnwrittenNameTests {
    private let names = WakePhraseDetector(phrases: ["Versailles", "Hey Versailles"])
    /// Stands for the grammar: these are done at once.
    private func acts(_ text: String) -> Bool {
        ["abre o Safari", "abre um safári", "próxima aba", "volta a página", "cria uma nova aba", "uma nova aba", "nova aba"].contains(text)
    }

    @Test("worth reading: without its first words it is done at once", arguments: [
        ("Nessa abre o Safari", true), ("Ver se abre um safári", true), ("Mas ver sai volta a página", true), ("Versa, próxima aba", true),
        // An order already, with no name; talk; nothing left.
        ("cria uma nova aba", false), ("a gente vai jantar", false), ("Nessa", false), ("", false),
        // The name is three words at most.
        ("ontem à noite ela abre o Safari", false),
    ])
    func worth(text: String, isWorth: Bool) {
        #expect(UnwrittenName.isWorthReading(text, names: names, actsAtOnce: acts) == isWorth)
    }

    @Test("while it is said: goes on only if it may still be a call", arguments: [
        ("Nessa abre", true), ("Ver se", true), ("Nessa abre o", true), ("Mensagem abre a calculadora", true), ("Vai lá próxima aba", true),
        ("a gente foi", false), ("O Verdo era", false), ("Passa para o próximo", false), ("O jogo de ontem", false), ("Ele disse que", false), ("Nessa", false),
        ("Ele abre", false), ("Me lembra de", false), ("Abriu a porta ontem", false),
        ("Nessa abre o Safari e depois a gente vai ver aquele filme de ontem", false),
    ])
    func partial(text: String, goesOn: Bool) { #expect(UnwrittenName.mayBeIn(partial: text, names: names) == goesOn) }

    /// What a recognizer wrote, piece by piece, of calls said by several voices: each one a sentence worth reading.
    @Test("no piece of a call gives it up", arguments: """
        Nais fec / Nais fecha / Nais fecha o / Nais fecha o YouTube / Nais fecha o YouTube. / Naisais fecha o YouTube.
        Bang que / Bang que uma / Bang que uma nova / Bang que uma nova nota / Bang que uma nova nota. / \
        Nang que uma nova nota.
        Meril fec / Meril fecha / Meril fecha essa / Meril fecha essa ab / Meril fecha essa aba / Meril fecha essa aba. / \
        Merilis fecha essa aba.
        Berça irá / Berça de / Berça irá de uma / Ber irá de uma nova / Ber irá de uma nova ab / Ber irá de uma nova aba / \
        Ber irá de uma nova aba. / Berça irá de uma nova aba.
        Nessa nova / Nessa novava. / Nessa nova água.
        Mas é / Mas é abre / Mas é abre a / Mas é abre a aba / Mas é abre a aba fec / Mas é abre a aba fechada / \
        Mas é abre a aba fechada.
        Ver s / Ver saias re / Ver saias reab / Ver saias reabre / Ver saias reabre a / Ver saias reabre a ab / \
        Ver saias reabre a aba / Ver saias reabre a aba fec / Ver saias reabre a aba fechada / \
        Ver saias reabre a aba fechada.
        Essa nova / Essa nova janela / Essa nova janela.
        Ver se / Ver se vai / Ver se vai pro / Ver se vai pro fim / Ver se vai pro fim da / Ver se vai pro fim da página / \
        Ver se vai pro fim da página.
        Mais continua / Mais continua ro / Mais continua rol / Mais continua rolando / Mais continua rolando. / \
        Mensais continua rolando.
        Py paus / Py pausa / Percy pausa.
        E só / E só paus / E só pausa / E só pausa. / E essas pausa.
        Veja se / Veja se aí / Veja se aí paus / Veja se aí pausa / Veja aí pausa
        Ver se / Ver se aí / Ver se aí av / Ver se aí avança / Ver se aí avança 30 / Ver se aí avança 30 segundos / \
        Ver se aí avança 30 segundos.
        Em Ver / Em Vers / Em Versalhes / Em Versalhes tira / Em Versalhes tira a / Em Versalhes tira a leg / \
        Em Versalhes tira a legenda / Em Versalhes tira a legenda.
        Nessa ab / Nessa abaixa / Nessa abaixe / Nessa abaixe o / Nessa abaixe o volume / Nessa abaixe o volume.
        Ver desf / V desfaz / Ver desfaz. / V desfaz.
        Vai sel / Vai selec / Verei selecion / Vai selecion / Vai seleciona tudo / Vai seleciona tudo. / \
        V seleciona tudo.
        Rais sel / Rais selec / Rais selecion / Rais seleciona tudo / R seleciona tudo
        R par / R pare / R pare.
        Viles par / Viles pare / Viles pare. / V Sales pare.
        Ver mensagem / Ver mensagem para / Mensagem para
        Universal tra / Universal traduz / Universal traduz isso / Universal traduz isso para / \
        Universal traduz isso para inglês / Universal traduz isso para inglês.
        First side / First side, / First side, open / First side, open YouTube / First side, open YouTube.
        The sa / The sail / The sails / The sails full / The sails full screen / The sails, full screen.
        First s / First s full / First s full screen / First s full screen. / First side full screen.
        First sal / First sales / First sales, / First sales, full / First sales, full screen / First sales, full screen.
        First sal / First salil / First saliles / First saliles, skip / First saliles, skip 10 / \
        First saliles, skip 10 seconds / First saliles, skip 10 seconds. / First sales, skip 10 seconds.
        First sal / First sales / First sales, / First sales, turn / First sales, turn on / First sales, turn on capt / \
        First sales, turn on captions / First sales, turn on captions.
        The sal / The sales / The sales turn / The sales turn on / The sales turn on capt / The sales turn on captions / \
        The sales turn on captions. / For sales turn on captions.
        F sa / F sail / F sails / F sails, open / F sails, open notes / F sails, open notes. / Fur sails, open notes.
        First sal / First sales / First sales create / First sales create a / First sales create a new / \
        First sales create a newote / First sales create a newote. / First sales create a new note.
        First sal / First sales / First sales, / First sales, next / First sales, next tab / First sales, next tabap / \
        First sales, next tabap. / First sales, next tab.
        For cell / For cells / For cells, / For cells, sc / For cells, scroll / For cells, scroll down / \
        For cells, scroll down.
        The sa / The sail / The sails / The sails sc / The sails scroll / The sails scroll up / The sails scroll up. / \
        Their sails scroll up.
        First I / First I sc / First I scroll / First I scrollble up / First I scrollble up. / First, I scroll up.
        First sa / First sail / First sailes / First sailes, sc / First sailes, scroll / First sailes, scroll up / \
        First sailes, scroll up. / First sails, scroll up.
        The I / The I next / The I next song / The I next song. / First, I next song.
        V sa / V sail / V sails / V sails turn / V sails turn up / V sails turn up the / V sails turn up the volume / \
        V sails turn up the volume. / Their sails turn up the volume.
        Thus I / Thus I m / Thus I mute / Thus I mute.
        First sal / First sales / First sales, / First sales, m / First sales, mute / First sales, mute. / \
        For sales, mute.
        The s / The sigh / The sigh go / The sigh go back / The sigh go back. / The sigh, go back.
        Marell, go / Marell, go back / Marell, go back. / Marcels, go back.
        """.split(separator: "\n").map(String.init))
    func pieces(written: String) {
        for piece in written.components(separatedBy: " / ") { #expect(UnwrittenName.mayBeIn(partial: piece, names: names), "\(piece)") }
    }

    @Test("a call has the name first, and a request", arguments: [
        ("Versailles, abre o Safari.", "abre o Safari."), ("Hey Versailles, próxima aba", "próxima aba"), ("Versailles.", nil),
        ("Nessa abre o Safari", nil), ("Abre o Safari, Versailles", nil), ("Versailles recebeu dez milhões", nil),
    ] as [(String, String?)])
    func call(text: String, request: String?) { #expect(UnwrittenName.call(in: text, names: names)?.request == request) }

    @Test("another name has its own sound") func anotherName() {
        let names = WakePhraseDetector(phrases: ["Penélope"])
        #expect(UnwrittenName.mayBeIn(partial: "Pe Né Lope", names: names) && !UnwrittenName.mayBeIn(partial: "Ver se ali", names: names))
    }

    private func listening(to words: String, clock: ManualWakeClock) -> WakeListeningMachine {
        var machine = WakeListeningMachine(
            settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]), clock: clock)
        machine.hearsMentionsAgain = true
        _ = machine.start()
        _ = machine.handle(.voiceStarted)
        #expect(machine.handle(.transcript(words, isFinal: false)).isEmpty && machine.state == .recognizing)
        return machine
    }

    @Test("new speech inside is heard at once; the same voice, only louder, goes on", arguments: [
        (WakeRise.Kind.louder, 1_100, true), (.loudest, 1_100, true), (.afterPause, 1_100, true), (.afterPause, 500, true),
        (.louder, 700, false), (.loudest, 700, false),
    ])
    func newSpeechInside(kind: WakeRise.Kind, after: Int, isHeardNow: Bool) {
        let clock = ManualWakeClock()
        var machine = listening(to: "Nessa abre", clock: clock)
        clock.advance(by: .milliseconds(after))
        let since = clock.now
        let effects = machine.handle(.voiceRose(WakeRise(kind: kind, since: since)))
        #expect(effects == (isHeardNow ? [.cancelRecognizer, .startRecognizerFrom(since)] : []))
        #expect(machine.wordsBefore == (isHeardNow ? "Nessa abre" : nil))
    }

    private func held(_ effects: [WakeEffect]) -> [String] {
        effects.compactMap { if case .hearAgain(let call) = $0, call.mayHoldTheName { call.request } else { nil } }
    }

    @Test("a pause inside: a call after it is a call, and the rest of the sentence is the rest of it", arguments: [
        ("Versailles", "Versailles, fecha a janela", "fecha a janela", nil), ("o Safari", "o Safari", nil, "Nessa abre o Safari"),
        ("abre o", "abre o Safari", nil, "Nessa abre o Safari"), ("a porta", "a porta do carro", nil, "Nessa abre a porta do carro"),
    ] as [(String, String, String?, String?)])
    func afterAPause(partial: String, final: String, asked: String?, whole: String?) {
        let clock = ManualWakeClock()
        var machine = listening(to: "Nessa abre", clock: clock)
        clock.advance(by: .milliseconds(600))
        _ = machine.handle(.voiceRose(WakeRise(kind: .afterPause, since: clock.now)))
        _ = machine.handle(.transcript(partial, isFinal: false))
        #expect(machine.state == .recognizing)
        let effects = machine.handle(.transcript(final, isFinal: true))
        let opened = effects.compactMap { effect -> String? in if case .openVoiceMode(let call) = effect { call.request } else { nil } }
        #expect(opened == [asked].compactMap { $0 } && held(effects) == [whole].compactMap { $0 })
        #expect(machine.takeRefusals().map(\.text) == (asked == nil ? ["Nessa abre"] : []))
    }

    @Test func whoeverCallsBeforeTheFinalTextIsHeardNow() {
        let clock = ManualWakeClock()
        var machine = listening(to: "Nessa abre a porta", clock: clock)
        clock.advance(by: .milliseconds(900))
        #expect(machine.handle(.voiceEnded) == [.finishRecognizer])
        clock.advance(by: .milliseconds(200))
        let effects = machine.handle(.voiceStarted)
        #expect(effects.prefix(2) == [.cancelRecognizer, .startRecognizer] && held(effects) == ["Nessa abre a porta"])
        let opened = machine.handle(.transcript("Versailles, abre o Safari", isFinal: true))
        #expect(opened.contains { if case .openVoiceMode(let call) = $0 { call.request == "abre o Safari" } else { false } })
    }

    @Test func aNoiseThatComesAndGoesAfterItComesToRest() {
        let clock = ManualWakeClock()
        var machine = listening(to: "Nessa abre a porta", clock: clock), read: [String] = [], isAtRest = false
        clock.advance(by: .milliseconds(900))
        _ = machine.handle(.voiceEnded)
        // Dishes: 140 ms of sound each 700 ms, for half a minute.
        for _ in 0..<43 {
            for (wait, event) in [(280, WakeEvent.tick), (280, .voiceStarted), (140, .voiceEnded)] {
                clock.advance(by: .milliseconds(wait))
                read += held(machine.handle(event))
                if machine.state != .recognizing { isAtRest = true }
            }
        }
        #expect(isAtRest && read.count <= 2, "\(read.count) readings")
    }

    @Test("two parts of one sentence", arguments: [
        (nil, "abre", "abre"), ("Nessa abre", "o Safari", "Nessa abre o Safari"), ("Nessa abre o", "abre o Safari", "Nessa abre o Safari"),
        ("Nessa, abre.", "Abre o Safari", "Nessa Abre o Safari"), ("Nessa abre", "", "Nessa abre"), ("Abre", "abre o Safari", "abre o Safari"),
    ] as [(String?, String, String)])
    func joined(before: String?, text: String, whole: String) { #expect(UnwrittenName.joined(before, text) == whole) }

    /// The gate itself, and not events made up: one person alone, in a quiet room, who gets louder after the first syllable.
    @Test("the voice of one person is one sentence", arguments: [
        [0.02, 0.05, 0.09, 0.07, 0.1, 0.06, 0.08], [0.03, 0.08, 0.004, 0.004, 0.004, 0.09, 0.07, 0.06],
    ] as [[Float]])
    func onePersonAlone(syllables: [Float]) {
        let clock = ManualWakeClock()
        var gate = WakeVoiceGate(), rises = 0, isTold = false
        var machine = WakeListeningMachine(
            settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]), clock: clock)
        machine.hearsMentionsAgain = true
        _ = machine.start()
        // Pieces of 20 ms; a syllable is 140 ms and ends lower than it began.
        let levels = [Float](repeating: 0.002, count: 50) + syllables.flatMap { [$0, $0, $0, $0, $0, $0 * 0.6, $0 * 0.4] }
        for level in levels {
            clock.advance(by: .milliseconds(20))
            switch gate.process(level: level, at: clock.now) {
            case .voiceStarted: _ = machine.handle(.voiceStarted)
            case .voiceEnded: _ = machine.handle(.voiceEnded)
            case .voiceRose(let rise):
                rises += 1
                _ = machine.handle(.voiceRose(rise))
            case .voicePaused, .voiceWentOn, nil: break
            }
            if !isTold, case .recognizing = machine.state {
                isTold = true
                _ = machine.handle(.transcript("Nessa abre", isFinal: false))
            }
        }
        #expect(rises > 0, "or this proves nothing")
        // After the pause in the second one, another recognizer hears the rest.
        let effects = machine.handle(.transcript(machine.wordsBefore == nil ? "Nessa abre o Safari" : "o Safari", isFinal: true))
        #expect(held(effects) == ["Nessa abre o Safari"])
    }

    @Test func whatIsHeardOnlyForTheNameIsWrittenNowhere() {
        var machine = listening(to: "Nessa abre", clock: ManualWakeClock())
        let effects = machine.handle(.transcript("Nessa abre o Safari", isFinal: true))
        #expect(effects.contains { if case .hearAgain(let call) = $0 { call.mayHoldTheName } else { false } })
        #expect(machine.takeRefusals().map(\.text) == ["Nessa abre"])
    }

    @Test func threeForNothingAndItRests() {
        var brake = UnwrittenNameBrake(), now = ContinuousClock.now
        func pass(_ seconds: Int) { now += .seconds(seconds) }
        for _ in 0..<3 { #expect(brake.mayRead(at: now)); brake.read(foundName: false, at: now); pass(1) }
        #expect(!brake.mayRead(at: now))
        pass(57)
        #expect(!brake.mayRead(at: now))
        pass(2)
        #expect(brake.mayRead(at: now))
        brake.read(foundName: false, at: now)
        pass(61)
        #expect(!brake.mayRead(at: now), "a television goes on: twice as long, or the model never leaves the memory")
        pass(60)
        #expect(brake.mayRead(at: now))
        brake.read(foundName: true, at: now)
        for _ in 0..<2 { brake.read(foundName: false, at: now) }
        #expect(brake.mayRead(at: now), "a name starts the count again")
        for _ in 0..<7 { brake.read(foundName: false, at: now) }
        pass(599)
        #expect(!brake.mayRead(at: now))
        pass(1)
        #expect(brake.mayRead(at: now), "nobody waits more than ten minutes")
        brake.read(foundName: false, at: now)
        #expect(brake.mayRead(at: now), "and the count starts again")
    }
}
