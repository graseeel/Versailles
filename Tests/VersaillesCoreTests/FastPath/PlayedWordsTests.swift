import Foundation
import Testing
@testable import VersaillesCore

/// The words the microphone heard next to the ones this Mac was playing.
@Suite("Words this Mac was playing")
struct PlayedWordsTests {
    /// A word every 0.4 s from `start` on.
    private func said(_ text: String, at start: Double = 10) -> [SpokenWord] {
        text.split(separator: " ").enumerated().map { SpokenWord(String($1), at: start + 0.4 * Double($0)) }
    }

    private func origin(_ heard: String, over played: String, late: Double = 0) -> PlayedWords.Origin? {
        PlayedWords.compare(said(heard, at: 10 + late), played: said(played))?.origin
    }

    @Test("words nobody played are of somebody near", arguments: [
        ("fecha o YouTube", ""), ("fecha o YouTube", "o preço subiu no último ano"), ("close this tab", "she said she would call later"),
        ("confirmar", "vamos voltar para o começo"), ("pula 10 segundos", "pula 15 minutos agora")
    ])
    func room(heard: String, played: String) {
        #expect(origin(heard, over: played) == (heard.contains("10") ? .partly : .room))
    }

    @Test("the words played are the loudspeaker's, misheard a little or late", arguments: [
        ("fecha a janela", "feche a janela"), ("pula 10 segundos", "pula dez segundos"), ("abre o You Tube", "abre o YouTube"),
        ("open the U tab", "open a new tab"), ("confirmar", "Confirmar."), ("Música", "musica"),
    ])
    func loudspeaker(heard: String, played: String) {
        for late in [-0.3, 0, 0.3] { #expect(origin(heard, over: played, late: late) == .loudspeaker, "\(late)") }
    }

    @Test func oneWordInCommonIsNoProof() {
        #expect(origin("abre o Notas", over: "abre a massa com o rolo") == .partly)
        #expect(origin("abre o Notas", over: "coloca o arroz no fogo") == .room, "an article is nothing in common")
    }

    @Test func aWordCountsOnlyAroundItsMoment() {
        let heard = said("abre o Notas")
        func over(_ word: String, at moment: Double) -> PlayedWords.Origin? {
            PlayedWords.compare(heard, played: [SpokenWord(word, at: moment)])?.origin
        }
        #expect(over("abre", at: 9.4) == .partly && over("abre", at: 10.4) == .partly)
        #expect(over("abre", at: 9.2) == .room && over("abre", at: 10.6) == .room)
    }

    @Test func aRecognizerThatGivesOneTimeForAllTheWordsIsLookedUpInAllOfIt() throws {
        let heard = SpokenWord.words(of: "Versailles, abre o Notas", times: [10, 13])
        #expect(heard.count == 4 && heard.allSatisfy { $0.at == 10...13 })
        #expect(PlayedWords.compare(heard, played: [SpokenWord("notas", at: 12.9)])?.origin == .partly)
        #expect(SpokenWord.words(of: "abre o Notas", times: [1, 2, 3, 4]).map(\.at.lowerBound) == [1, 2, 3])
        #expect(SpokenWord.words(of: "abre", times: []).isEmpty)
    }

    /// AirPlay takes about 2 s.
    @Test("where the sound may come out late, the words are looked for further back", arguments: [0.6, 0.9, 1.5, 2, 2.9])
    func late(by delay: Double) {
        let heard = said("abre o Notas", at: 10 + delay), played = said("abre o Notas")
        #expect(PlayedWords.compare(heard, played: played, before: PlayedWords.beforeWhenLate)?.origin == .loudspeaker)
        if delay > 1.2 { #expect(PlayedWords.compare(heard, played: played)?.origin == .room) }
    }

    @Test("a number is the same with digits and with words", arguments: [
        ("volume 25", "volume vinte e cinco"), ("pula 35 segundos", "pula trinta e cinco segundos"), ("volume 25", "volume twenty five"),
        ("volume vinte e cinco", "volume 25"),
    ])
    func numbers(heard: String, played: String) {
        #expect(origin(heard, over: played) == .loudspeaker)
        #expect(origin("volume 25", over: "volume vinte e seis") == .partly)
    }

    @Test("one long word unlike all that was played is clear by itself", arguments: [
        ("Confirmar.", "o preço subiu", true), ("cancelar", "Não é bem assim que funciona", true), ("confirm", "O senhor pode repetir a pergunta?", true),
        ("cancel", "Vamos voltar para o começo.", true), ("pausa", "Ela disse que ia.", true), ("próxima", "o governo anunciou", true), ("confirmar", "", true),
        // Short: what a recognizer makes up, or writes in another way.
        ("ok", "o preço subiu", false), ("okay", "o preço subiu", false), ("yeah", "o preço subiu", false), ("não", "o preço subiu", false),
        ("tá", "o preço subiu", false), ("yes", "", false), ("no", "", false), ("12345", "o preço subiu", false),
        // Near something played, at whatever moment, or two words that make it.
        ("cancel", "se inscreve no canal", false), ("pausa", "um dois três quatro cinco seis a pause", false), ("confirma", "com firma", false),
        // Not alone.
        ("abre o Notas", "o preço subiu", false), ("a próxima", "o preço subiu", false),
    ])
    func oneClearWord(heard: String, played: String, isClear: Bool) {
        #expect(PlayedWords.compare(said(heard), played: said(played))?.isOneClearWord == isClear)
    }

    @Test func nothingHeardIsNothingToCompare() {
        #expect(PlayedWords.compare([], played: said("abre o Notas")) == nil)
        #expect(PlayedWords.compare(said("pausa a música"), played: [])?.compared == 2)
    }

    @Test func whoIsNear() {
        #expect(MeasuredVoice.room.isSomebodyNear && MeasuredVoice.silence.isSomebodyNear)
        #expect(!MeasuredVoice.loudspeaker.isSomebodyNear && !MeasuredVoice.partly.isSomebodyNear)
        var words = Transcript(id: UUID(), text: "fecha a aba", isFinal: true, locale: "pt-BR", startedAt: .distantPast, updatedAt: .distantPast,
                               providerID: "voice", origin: .openMicrophone)
        words.conversation = .playing
        for (measured, speaker) in [(MeasuredVoice.room, RequestSpeaker.anyone), (.loudspeaker, .loudspeaker), (.partly, .loudspeaker)] {
            words.measured = measured
            #expect(words.speaker(soundPlaying: true) == speaker && words.mayBeTheLoudspeaker == (speaker == .loudspeaker))
        }
    }

    @Test("an order judged by what it is about is nobody's until somebody is proven to have given it", arguments: [
        (MeasuredVoice.partly, RequestSpeaker.loudspeaker), (.mixed, .loudspeaker), (.loudspeaker, .loudspeaker), (.room, .anyone),
    ])
    func judgedInDoubt(measured: MeasuredVoice, speaker: RequestSpeaker) {
        for (conversation, isJudged) in [(nil, false), (nil, true), (ConversationSound.playing, false), (.playing, true)] {
            var words = Transcript(id: UUID(), text: "fecha a aba", isFinal: true, locale: "pt-BR", startedAt: .distantPast, updatedAt: .distantPast,
                                   providerID: "voice", origin: .openMicrophone, soundWhileSaid: true, isJudgedRequest: isJudged)
            (words.conversation, words.measured) = (conversation, measured)
            // Whatever plays by the time it is asked about.
            for playing in [true, false, nil] { #expect(words.speaker(soundPlaying: playing) == speaker) }
            #expect(words.mayBeTheLoudspeaker == (measured != .room), "and read only as it was said")
        }
        var near = Transcript(id: UUID(), text: "fecha a aba", isFinal: true, locale: "pt-BR", startedAt: .distantPast, updatedAt: .distantPast,
                              providerID: "voice", origin: .openMicrophone, soundWhileSaid: true, isJudgedRequest: true)
        (near.conversation, near.measured) = (.silence, measured)
        #expect(near.speaker(soundPlaying: false) == .person, "nothing was playing in the conversation the person opened")
    }

    @Test("the button that does an order goes by its verb", arguments: [
        ("envie a mensagem", "Enviar", true), ("envia o e-mail", "Enviar agora", true), ("apaga esse e-mail", "Apagar", true), ("exclua a foto", "Excluir", true),
        ("send the message", "Send", true), ("apaga esse e-mail", "Enviar", false), ("envia a mensagem", "Cancelar", false), ("envia a mensagem", "", false),
    ])
    func theVerbOfTheButton(order: String, button: String, isAsked: Bool) {
        #expect(OpenMicrophoneFilter.hasAConsequence(order))
        #expect(OpenMicrophoneFilter.isAsked(by: order, button: button) == isAsked)
        #expect(!OpenMicrophoneFilter.hasAConsequence("abre a mensagem"))
    }

    @Test("only a stop by itself needs no proof", arguments: [
        ("pare", true), ("para", true), ("stop", true), ("Pare agora, por favor.", true), ("pari", true),
        ("cancela", false), ("pode parar", false), ("para de rolar", false), ("espera", false), ("deu", false),
        ("Para quem não me conhece, eu sou o apresentador", false), ("Para começar, abra o aplicativo", false),
        ("Espera que eu vou te mostrar", false), ("Segura essa informação", false), ("Stop scrolling and listen", false),
        ("pausa", false), ("pause", false), ("pausa a música", false), ("fecha a aba", false),
    ])
    func stops(text: String, stops: Bool) { #expect(StopPhrases.stopsTheAssistant(text) == stops) }

    @Test("only being told to stop listening ends a conversation", arguments: [
        ("Pare de ouvir.", true), ("para de ouvir", true), ("Pode parar de ouvir", true), ("Stop listening.", true),
        ("para", false), ("stop", false), ("pare de rolar", false), ("pare de ouvir música", false), ("stop listening to music", false),
    ])
    func endsTheConversation(text: String, ends: Bool) { #expect(StopPhrases.endsTheConversation(text) == ends) }
}
