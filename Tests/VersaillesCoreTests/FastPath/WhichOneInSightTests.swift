import Foundation
import Testing
@testable import VersaillesCore

/// Of the few items in sight, which one the words say: by its place, by what it shows, with no noun at all. The sentences are invented.
@Suite("Which of the items in sight")
struct WhichOneInSightTests {
    @Test(arguments: [
        ("Dá um like no post de cima.", ItemRequest.Action.like, ItemRequest.Place.top), ("Curte o post lá de baixo", .like, .bottom), ("Curte o post que tá lá em cima", .like, .top),
        ("Curte aquele tweet ali embaixo", .like, .bottom), ("Dá like na foto do meio, por favor", .like, .middle), ("Curte o post do topo da página", .like, .top),
        ("Curte o outro post", .like, .other), ("Você pode curtir o vídeo de baixo?", .like, .bottom), ("Dá like no post da parte de cima da tela", .like, .top),
        ("Mete um like nesse post de cima aí", .like, .top), ("Salva o post de baixo pra mim", .save, .bottom), ("Guarda a foto do centro", .save, .middle),
        ("Tira o like do post de baixo", .like, .bottom), ("Reposta o post de cima", .repost, .top), ("Like the top post", .like, .top), ("Like the post at the bottom, please", .like, .bottom),
        ("Can you like the middle photo?", .like, .middle), ("Save the other video", .save, .other), ("Bookmark the post below", .save, .bottom), ("Unlike the post right above", .like, .top),
        ("Curte essa publicação mais abaixo", .like, .bottom),
    ])
    func aPlaceOnTheScreen(_ said: String, _ action: ItemRequest.Action, _ place: ItemRequest.Place) throws {
        let request = try #require(ItemRequest.read(said))
        #expect(request.action == action && request.which == .place(place), "\(request)")
    }

    /// Recognizers write "posto" for "post": of the one below nobody fills a tank.
    @Test(arguments: ["Dá like no posto de baixo.", "Curte o posto lá embaixo", "Dá um like no outro posto", "Curte o primeiro posto", "Dá like no posto."])
    func aPostHeardAsAnotherWord(_ said: String) { #expect(ItemRequest.read(said)?.thing == .post, "\(said)") }

    @Test(arguments: [
        ("Curte o de baixo", ItemRequest.Which.place(.bottom)), ("Dá like no do meio", .place(.middle)), ("Dá um like no de cima", .place(.top)), ("Curte o segundo", .position(2)),
        ("Curte o último", .position(ItemRequest.last)), ("Curte o outro", .place(.other)), ("Curte o do Davi", .of(["davi"])), ("Dá like na da Joana", .of(["joana"])),
        ("Curte o que fala de foguete", .about(["foguete"])), ("Dá like no que tem um gato", .about(["gato"])), ("Like the bottom one", .place(.bottom)),
        ("Like the one below", .place(.bottom)), ("Like Davi's", .of(["davi"])), ("Like the one about rockets", .about(["rockets"])), ("Like this one", .this),
    ])
    func withNoNoun(_ said: String, _ which: ItemRequest.Which) { #expect(ItemRequest.read(said)?.which == which, "\(said)") }

    @Test(arguments: [
        ("Curte o post da foto do gato", ["gato"]), ("Curte o post com o foguete", ["foguete"]), ("Dá like no post que tem uma bicicleta", ["bicicleta"]),
        ("Curte o post do vídeo da cachoeira", ["cachoeira"]), ("Like the post with the red kite", ["red", "kite"]), ("Like the photo that shows a boat", ["boat"]),
    ])
    func whatItShows(_ said: String, _ words: [String]) { #expect(ItemRequest.read(said)?.which == .about(words), "\(said)") }

    /// "O post" and "esse post" are not the same: only the second one points.
    @Test(arguments: [("Dá like no post", true), ("Curte o post", true), ("Like the post", true), ("Dá like no vídeo", true), ("Dá like nesse post", false), ("Curte essa foto", false),
                      ("Like this post", false), ("Curte o post de cima", false)])
    func whetherItPoints(_ said: String, isUnpointed: Bool) { #expect(ItemRequest.read(said)?.isUnpointed == isUnpointed, "\(said)") }

    /// Close to it, and about something else.
    @Test(arguments: [
        "Encontro você no posto de baixo", "Enche o tanque no posto do centro", "Eu gostei do post de cima", "O post de baixo é melhor", "Curte a vida", "Curte o show", "Like the last one",
        "It's like the other one", "Curte Davi", "Curte esse", "Curte o meio ambiente", "Salva isso", "Salva essa", "Curte o de baixo e abre o Safari", "Não curte o de baixo",
        "Segue o de baixo", "Marca o primeiro", "Curte lá em cima da mesa",
    ])
    func isNoneOfThose(_ said: String) { #expect(ItemRequest.read(said) == nil, "\(said)") }

    /// The place ends the item by itself, and what comes after it is the comment.
    @Test(arguments: [
        ("Comenta no post de baixo que lindo", ItemRequest.Place.bottom, "Que lindo"), ("Comenta no post de cima: boa sorte", .top, "Boa sorte"),
        ("Comenta no post lá embaixo parabéns pela receita", .bottom, "Parabéns pela receita"), ("Comment on the post below nice shot", .bottom, "Nice shot"),
        ("Comenta no outro post: adorei", .other, "Adorei"),
    ])
    func aCommentOnTheOneInAPlace(_ said: String, _ place: ItemRequest.Place, _ text: String) throws {
        let request = try #require(ItemRequest.read(said))
        #expect(request.which == .place(place) && request.text == text, "\(request)")
    }

    @Test func aPlaceIsNoTopic() {
        #expect(ItemRequest.read("Comenta no post do meio ambiente: muito bom")?.which == .of(["meio", "ambiente"]))
        #expect(ItemRequest.read("Curte o post do meio ambiente")?.which == .of(["meio", "ambiente"]))
        #expect(ItemRequest.Place(["de", "cima", "pra", "baixo"]) == nil)
    }
}

extension WhichOneInSightTests {
    @Test func theOtherOneMayHaveAPlaceToo() {
        #expect(ItemRequest.Place(["o", "outro", "de", "baixo"]) == .bottom && ItemRequest.Place(["the", "other", "one", "above"]) == .top)
        #expect(ItemRequest.Place(["de", "cima", "pra", "baixo"]) == nil && ItemRequest.Place(["o", "de", "cima", "e", "o", "de", "baixo"]) == nil)
    }
}

@Suite("One of the videos in sight")
struct VideoRequestTests {
    @Test(arguments: [
        ("Dá play no vídeo do Davi", VideoRequest(.play, .of(["davi"]))), ("Toca o vídeo de baixo", VideoRequest(.play, .place(.bottom))),
        ("Bota o vídeo da Joana pra rodar", VideoRequest(.play, .of(["joana"]))), ("Dá um play no primeiro vídeo", VideoRequest(.play, .position(1))),
        ("Dá play no vídeo desse post", VideoRequest(.play, .this, isOfThePost: true)), ("Toca o vídeo do post de cima", VideoRequest(.play, .place(.top), isOfThePost: true)),
        ("Pausa o vídeo do Davi Rocha", VideoRequest(.pause, .of(["davi", "rocha"]))), ("Pausa o de baixo", VideoRequest(.pause, .place(.bottom))),
        ("Para o vídeo de cima", VideoRequest(.pause, .place(.top))), ("Coloca o vídeo do Davi em tela cheia", VideoRequest(.fullScreen, .of(["davi"]))),
        ("Deixa o vídeo de baixo na tela toda", VideoRequest(.fullScreen, .place(.bottom))), ("Coloca em tela cheia o vídeo da Joana", VideoRequest(.fullScreen, .of(["joana"]))),
        ("Tela cheia no vídeo de cima", VideoRequest(.fullScreen, .place(.top))), ("Coloque esse vídeo em tela cheia.", VideoRequest(.fullScreen)),
        ("Põe o de cima em tela cheia, por favor", VideoRequest(.fullScreen, .place(.top))), ("Tira o som do vídeo do Davi", VideoRequest(.mute, .of(["davi"]))),
        ("Deixa o vídeo de baixo sem som", VideoRequest(.mute, .place(.bottom))), ("Liga o som do vídeo da Joana", VideoRequest(.unmute, .of(["joana"]))),
        ("Dá um clique no vídeo.", VideoRequest(.click, isUnpointed: true)), ("Clica no vídeo do Davi", VideoRequest(.click, .of(["davi"]))),
        ("Clica no vídeo que fala de foguete", VideoRequest(.click, .about(["foguete"]))), ("Play the bottom video", VideoRequest(.play, .place(.bottom))),
        ("Play Davi's video", VideoRequest(.play, .of(["davi"]))), ("Pause the video in the top post", VideoRequest(.pause, .place(.top), isOfThePost: true)),
        ("Make that video full screen", VideoRequest(.fullScreen)), ("Put the video by Davi in full screen", VideoRequest(.fullScreen, .of(["davi"]))),
        ("Mute the top video", VideoRequest(.mute, .place(.top))), ("Unmute the other video", VideoRequest(.unmute, .place(.other))), ("Click the video below", VideoRequest(.click, .place(.bottom))),
        ("Você pode colocar o vídeo do Davi em tela cheia?", VideoRequest(.fullScreen, .of(["davi"]))),
        ("Coloca o vídeo da Joana Reis", VideoRequest(.play, .of(["joana", "reis"]))), ("Bota o clipe da Joana aí", VideoRequest(.play, .of(["joana"]))),
        ("Põe o vídeo de baixo, por favor", VideoRequest(.play, .place(.bottom))), ("Você pode colocar o vídeo que fala de foguete?", VideoRequest(.play, .about(["foguete"]))),
        ("Coloque o segundo vídeo", VideoRequest(.play, .position(2))), ("Ponha o vídeo desse post", VideoRequest(.play, .this, isOfThePost: true)),
        ("Bota esse vídeo", VideoRequest(.play)), ("Coloca o vídeo", VideoRequest(.play, isUnpointed: true)), ("Coloca o vídeo do Davi sem som", VideoRequest(.mute, .of(["davi"]))),
        ("Put on Davi's video", VideoRequest(.play, .of(["davi"]))), ("Put on the video by Davi", VideoRequest(.play, .of(["davi"]))),
        ("Can you put the top video on?", VideoRequest(.play, .place(.top))), ("Please put on that clip", VideoRequest(.play)),
    ])
    func asked(_ said: String, _ wanted: VideoRequest) { #expect(VideoRequest.read(said) == wanted, "\(said): \(String(describing: VideoRequest.read(said)))") }

    /// Of a person, of the page, of something else that plays, or no request at all.
    @Test(arguments: [
        "Abre o perfil do Davi", "Entra no perfil do Davi", "Abre o vídeo do Davi", "Clica no post de baixo", "Clica no de baixo", "Clica no Davi", "Toca a música de baixo", "Toca o segundo",
        "Toca o vídeo mais alto", "Deixa o vídeo mais baixo", "O vídeo de baixo é melhor", "Fecha o vídeo de baixo", "Eu coloquei o vídeo em tela cheia", "Limpa a tela toda",
        "Tira o vídeo da tela cheia", "Tira o som", "Play", "Pausa", "Dá play", "Para", "Toca Davi", "Coloca a janela de baixo em tela cheia", "Dá play no vídeo do Davi e curte",
        "Pausa o vídeo. Curte o post.", "Manda o vídeo do Davi pra Joana", "Para de falar", "Para de seguir a Ana luz", "Para do lado da casa", "Toca do Davi",
        // Where it goes, how it is shown, from where it starts: not which one.
        "Coloca o vídeo no meio", "Põe o vídeo lá em cima", "Bota o vídeo mais pra baixo", "Coloca o vídeo na pasta Viagem", "Bota o vídeo na lixeira", "Coloca o vídeo com legenda",
        "Coloca o vídeo do começo", "Bota o vídeo de novo", "Toca o vídeo do início", "Put the video on the left", "Put on the video from the start", "Put this video in the folder",
        // Only a video is put on like this.
        "Coloca o post do Davi", "Bota o do Davi", "Põe o de baixo", "Coloca a música da Joana", "Deixa o vídeo do Davi", "Coloca o perfil do Davi", "Put on the red shirt",
        "Coloca o vídeo do Davi e curte", "Coloca o vídeo do Davi pra baixar",
    ])
    func isNoneOfThose(_ said: String) { #expect(VideoRequest.read(said) == nil, "\(said): \(String(describing: VideoRequest.read(said)))") }

    private func read(_ said: String, by origin: RequestOrigin = .openMicrophone) -> FastPathDecision {
        let now = Date()
        return FastPathEngine().evaluate(
            transcript: Transcript(id: UUID(), text: said, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test", origin: origin, soundWhileSaid: false),
            sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    @Test(arguments: [
        "Coloque esse vídeo em tela cheia.", "Põe esse vídeo na tela toda", "Bota essa música em tela cheia", "Quero ver esse filme em tela cheia",
        "Deixa aquele vídeo em tela inteira", "Make that video full screen", "Put this movie on full screen", "Coloca o clipe em tela cheia pra mim",
    ])
    func theOneInFrontFillsTheScreen(_ said: String) { #expect(read(said).intent == .fullScreen(enter: true), "\(said)") }

    @Test(arguments: ["Fecha a tela toda", "Limpa a tela inteira", "Coloca a janela em tela inteira", "Olha a tela toda", "Minha tela inteira ficou preta"])
    func anotherWholeScreen(_ said: String) { #expect(read(said).intent == nil, "\(said)") }

    @Test func leavingItIsStillLeaving() { #expect(read("Tira esse vídeo da tela cheia").intent == .fullScreen(enter: false)) }

    /// "Pausa" stops the assistant, and with a player said it does not. "Para o de baixo" may still be for the assistant.
    @Test func aPauseOfOneOfThemStopsNobody() {
        for said in ["pausa o de baixo", "pausa o outro vídeo", "pause the bottom video", "pause the other one"] { #expect(!read(said, by: .shortcut).stop, "\(said)") }
        for said in ["pausa", "para", "pausa tudo", "stop"] { #expect(read(said, by: .shortcut).stop, "\(said)") }
    }

    @Test(arguments: ["Dá um clique no vídeo", "Deixa o vídeo do Davi em tela cheia", "Make the top video full screen"])
    func itIsForTheAssistant(_ said: String) { #expect(read(said).route != .ignore, "\(said)") }
}
