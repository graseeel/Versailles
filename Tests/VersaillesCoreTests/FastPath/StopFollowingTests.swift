import Foundation
import Testing
@testable import VersaillesCore

/// "Para de seguir a Ana Luz" opens with the word that stops the assistant, and asks for something. The names are invented.
@Suite("Asking to unfollow with the word that stops")
struct StopFollowingTests {
    private final class Clock: @unchecked Sendable { var instant = ContinuousClock.now }

    private func said(_ text: String, _ origin: RequestOrigin = .shortcut, final: Bool = true) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "apple-speech",
                          origin: origin, soundWhileSaid: false)
    }
    private func decision(_ text: String, _ origin: RequestOrigin = .shortcut) -> FastPathDecision {
        FastPathEngine().evaluate(transcript: said(text, origin), sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }
    private func isHeard(_ text: String) -> Bool { OpenMicrophoneFilter.isForTheAssistant(text, route: decision(text, .openMicrophone).route) }

    @Test(arguments: [
        ("Para de seguir a Ana Luz", ["ana", "luz"]), ("Pare de seguir a Ana Luz.", ["ana", "luz"]), ("Pode parar de seguir a Ana Luz, por favor", ["ana", "luz"]),
        ("Agora para de seguir o canal da Luz", ["luz"]), ("Versailles, para de seguir a Ana Luz", ["ana", "luz"]), ("Para de seguir @analuz", ["analuz"]),
        ("Stop following Ana Luz", ["ana", "luz"]), ("Can you stop following Ana Luz, please?", ["ana", "luz"]), ("Versailles, stop following Ana Luz", ["ana", "luz"]),
    ])
    func theNameIsUnfollowed(_ text: String, _ name: [String]) {
        for origin in [RequestOrigin.shortcut, .wakePhrase, .openMicrophone, .typed] {
            let decision = decision(text, origin)
            #expect(!decision.stop, "\(origin)")
            #expect(decision.intent == .item(ItemRequest(action: .follow, undoes: true, which: .of(name), thing: .account)), "\(origin)")
        }
    }

    /// With nobody or nothing to unfollow it says no more than "para", and it still stops.
    @Test(arguments: [
        "Para", "Stop", "Para de rolar", "Stop scrolling", "Para de rolar e abre o Safari", "Para de seguir", "Para de seguir a", "Stop following", "Para de seguir, Ana",
        "Stop following, Ana", "Para de seguir em frente", "Para de seguir as instruções", "Stop following the instructions", "Para de me seguir", "Stop following me",
        "Para de seguir a gente", "Stop following us", "Para de seguir seu irmão", "Stop following your brother",
    ])
    func theRestStillStops(_ text: String) {
        #expect(decision(text).stop && decision(text, .openMicrophone).stop)
        #expect(FastPathEngine().stopsFollowing(text) == nil)
    }

    /// Who types leaves the capitals out: the model finds whose name it is, as after "deixa de seguir". Said, a name is written with them.
    @Test(arguments: [
        ("para de seguir a ana luz", "deixa de seguir a ana luz"), ("versailles, para de seguir a ana luz", "versailles, deixa de seguir a ana luz"),
        ("stop following ana luz", "unfollow ana luz"),
    ])
    func typedInSmallLettersItIsARequestToo(_ text: String, _ other: String) {
        let typed = decision(text, .typed)
        #expect(!typed.stop && typed.route == decision(other, .typed).route)
        #expect(decision(text).stop && decision(text, .openMicrophone).stop)
    }

    @Test(arguments: [
        "para", "stop", "para de rolar", "stop scrolling", "para de seguir", "stop following", "para de seguir, ana", "para de seguir em frente",
        "para de seguir as instruções", "stop following the instructions", "para de me seguir",
    ])
    func typedStopsStillStop(_ text: String) {
        #expect(decision(text, .typed).stop)
    }

    /// There is more to do than this Mac reads: the model does all of it, as after "deixa de seguir".
    @Test(arguments: [
        ("Para de seguir a Ana Luz e abre o Safari", "Deixa de seguir a Ana Luz e abre o Safari"), ("Para de seguir a Ana e o Caio", "Deixa de seguir a Ana e o Caio"),
        ("Para de seguir a Ana luz", "Deixa de seguir a Ana luz"), ("Stop following Ana Luz and open Safari", "Unfollow Ana Luz and open Safari"),
        ("Stop following Ana and Caio", "Unfollow Ana and Caio"),
    ])
    func whatIsLeftIsNotLostInTheStop(_ text: String, _ other: String) {
        for origin in [RequestOrigin.shortcut, .openMicrophone] {
            let decision = decision(text, origin), same = self.decision(other, origin)
            #expect(!decision.stop && decision.intent == nil && decision.route == same.route, "\(origin)")
        }
    }

    /// With no name, in a silent room. "Luz" and "porta" are things of the house, and also names.
    @Test(arguments: [
        "Para de seguir a Ana Luz", "Para de seguir o canal da Luz", "Para de seguir essa conta", "Deixa de seguir a Ana Luz", "Segue a Ana Luz", "Segue o Caio Porta",
        "Stop following Ana Luz", "Stop following this account", "Unfollow Ana Luz", "Follow Ana Luz", "Subscribe to Ana Luz",
    ])
    func aNameIsNothingOfTheHouse(_ text: String) { #expect(isHeard(text)) }

    @Test(arguments: [
        "Para de seguir ela", "Para de seguir ele no carro", "Para de seguir seu irmão", "Para de seguir o Paulo na rua", "Para de seguir, Ana", "Para de seguir a Ana?",
        "Para de me seguir", "Para de seguir a gente", "Segue o Paulo até a porta", "Apaga a luz, Ana",
        "Stop following her", "Stop following him around", "Stop following your brother", "Stop following Paul down the street", "Stop following, Ana", "Stop following me",
        "Follow Paul to the door", "Turn off the light, Ana",
    ])
    func whatIsSaidInTheRoomStaysThere(_ text: String) { #expect(!isHeard(text)) }

    /// With the shortcut held, a pause after the verb stops at once, and the name that follows makes a request of the whole.
    @Test(arguments: [("Para de seguir", "Para de seguir a Ana Luz"), ("Stop following", "Stop following Ana Luz")])
    func aPauseBeforeTheNameLosesNothing(_ first: String, _ whole: String) {
        let clock = Clock()
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(), now: { clock.instant })
        _ = live.ingest(said(first, final: false))
        clock.instant += LiveSpeechSegmenter.pauseDelay
        #expect(live.poll().contains { if case .stop = $0.kind { true } else { false } })
        guard case let .finalTurn(turn)? = live.ingest(said(whole)).first?.kind else {
            Issue.record("no final turn")
            return
        }
        #expect(turn.text == whole)
    }

    /// Said in one go, nothing stops on the way.
    @Test(arguments: ["Para de seguir a Ana Luz", "Stop following Ana Luz", "Versailles, para de seguir a Ana Luz"])
    func nothingStopsWhileTheNameIsStillBeingSaid(_ text: String) {
        let clock = Clock(), words = text.split(separator: " ")
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(), now: { clock.instant })
        for count in 1...words.count {
            let requests = live.ingest(said(words.prefix(count).joined(separator: " "), final: false)) + live.poll()
            #expect(!requests.contains { if case .stop = $0.kind { true } else { false } }, "after \(count) words")
            clock.instant += LiveSpeechSegmenter.stabilityDelay
        }
        guard case let .finalTurn(turn)? = live.ingest(said(text)).first?.kind else {
            Issue.record("no final turn")
            return
        }
        #expect(turn.text == text)
    }

    /// While she is being followed, taking it back is a stop of that and not another request.
    @Test(arguments: [
        ("Segue a Ana Luz", "Para de seguir a Ana Luz", true), ("Segue a Ana Luz", "Para de seguir a Ana", true), ("Segue essa conta", "Para de seguir a Ana Luz", true),
        ("Segue a Ana Luz", "Para de seguir essa conta", true), ("Follow Ana Luz", "Stop following Ana Luz", true),
        ("Segue a Ana Luz", "Para de seguir o Caio Prado", false), ("Deixa de seguir a Ana Luz", "Para de seguir a Ana Luz", false),
        ("Curte o post da Ana Luz", "Para de seguir a Ana Luz", false), ("Follow Ana Luz", "Stop following Caio Prado", false),
    ])
    func theFollowBeingDoneIsTakenBack(_ doing: String, _ said: String, _ isIt: Bool) throws {
        let request = try #require(ItemRequest.read(doing)), undone = try #require(FastPathEngine().stopsFollowing(said))
        #expect(request.isFollow(takenBackBy: undone) == isIt)
    }
}

/// With no name, in a silent room: what is dictated is said to whoever reads the comment, and to nobody in the room.
@Suite("A comment dictated with no name")
struct DictatedCommentTests {
    private func isHeard(_ text: String) -> Bool {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let heard = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "apple-speech",
                               origin: .openMicrophone, soundWhileSaid: false)
        let route = FastPathEngine().evaluate(transcript: heard, sessionOpen: true, snapshot: nil, lastActionLine: nil).route
        return OpenMicrophoneFilter.isForTheAssistant(text, route: route)
    }

    @Test(arguments: [
        "Comenta nesse post: você arrasou", "Comenta nesse post: liga pro seu pai", "Comenta no vídeo da Ana: te amo, mãe", "Responde nesse comentário: vocês têm razão?",
        "Deixa um comentário nesse post: seu cabelo ficou lindo", "Pode comentar nesse post: parabéns, gente", "Comenta no post da mãe: parabéns",
        "Comment on this post: great job, guys", "Leave a comment on this post: call your mom", "Reply to this comment: are you coming home?",
        "Comment on Ana's photo: I love your dress, honey", "Can you comment on this post: you nailed it",
    ])
    func mayTellAnybodyAnything(_ text: String) { #expect(isHeard(text)) }

    /// Nothing of the screen is named, whoever wrote the post is somebody of the house, or the words after the item only call who listens.
    @Test(arguments: [
        "Comenta: você arrasou", "Comenta aí, gente", "Comenta com ela que você arrasou", "Comenta esse post com a sua mãe", "Comenta nesse post, gente",
        "Comenta nesse post, você também", "Comenta no post do seu irmão: você arrasou", "Responde sua irmã: você vem?",
        "Comment on this post, guys", "Comment on this post, you too", "Comment on your brother's post: you nailed it", "Answer your sister: are you coming?",
    ])
    func whatIsAskedOfSomebodyThereIsNot(_ text: String) { #expect(!isHeard(text)) }
}
