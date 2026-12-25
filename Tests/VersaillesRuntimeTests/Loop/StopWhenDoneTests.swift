import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime
import VersaillesTestSupport

/// What was asked is on the screen, the right thing was pressed and it did what was asked: nothing else is to be done, and nobody asks a model
/// what is left.
@Suite("A request for one thing on the screen ends with it", .timeLimit(.minutes(5)))
struct StopWhenDoneTests {
    @Test("a video that plays with no sound is seen to play", arguments: ["toca o vídeo do Caio.", "dá pra tocar o vídeo do Caio?", "play Caio's video"])
    func seenToPlay(_ request: String) async {
        let turn = await SilentPages.run(request, on: .posts, answers: [[SilentPages.click("pe22"), .control(.done)], [SilentPages.click("pe22"), .control(.done)]])
        #expect(turn.executed == ["click"])
        #expect(turn.rounds == 0)
        #expect(turn.errors.isEmpty)
        #expect(turn.afterTheStep < .seconds(1))
    }

    @Test("the page of the video opened and it plays", arguments: ["coloca o vídeo do kamikite.", "bota o vídeo do KamiKit aí", "put on the KamiKit video"])
    func openedAndPlays(_ request: String) async {
        let turn = await SilentPages.run(request, on: .list, answers: [[SilentPages.click("e11"), .control(.done)], [SilentPages.click("e31")]])
        #expect(turn.executed == ["click"])
        #expect(turn.rounds == 0)
        #expect(turn.errors.isEmpty)
        #expect(turn.afterTheStep < .seconds(1))
    }

    @Test("what was pointed at opened: no other round", arguments: ["abre o segundo vídeo.", "Abra o segundo vídeo, por favor.", "open the second video"])
    func openedIsDone(_ request: String) async {
        let wait = SilentPages.step(.wait(milliseconds: 1_000))
        let turn = await SilentPages.run(request, on: .list, answers: [[SilentPages.click("e12")], [wait], [SilentPages.elsewhere], [wait], [wait], [wait]])
        #expect(turn.executed == ["click"])
        #expect(turn.rounds == 0)
        #expect(turn.errors.isEmpty)
    }

    @Test("who points at the screen is not taken away from it", arguments: [
        ("abre o segundo vídeo.", SilentPages.elsewhere), ("toca esse vídeo", SilentPages.elsewhere),
    ])
    func neverLeaves(_ request: String, _ step: PlannedStep) async {
        let turn = await SilentPages.run(request, on: .list, answers: [[step, .control(.done)], [step, .control(.done)]])
        #expect(turn.executed.isEmpty)
        #expect(turn.rounds == 1, "the model is told of it once")
        #expect(turn.errors == [AskedHere.notDoneMessage], "nothing was done, and the person hears it")
    }

    @Test("a step that would leave the screen is not the end: the model is told, and presses what is there", arguments: [
        SilentPages.elsewhere, SilentPages.step(.openApplication(name: "Notas")), SilentPages.step(.typeText(text: "vídeos", into: nil)),
    ])
    func secondChance(_ step: PlannedStep) async {
        let turn = await SilentPages.run("abre o segundo vídeo", on: .list, answers: [[step, .control(.done)], [SilentPages.click("e12")]])
        #expect(turn.executed == ["click"])
        #expect(turn.rounds == 1)
        #expect(turn.notes.first??.contains(AskedHere.note) == true)
        #expect(turn.errors.isEmpty)
    }

    @Test("something else was opened, and then the way out was tried twice: that is told, never left in silence")
    func neverSilent() async {
        let turn = await SilentPages.run("abre o segundo vídeo", on: .list, .init(showsControls: false), answers: [[SilentPages.click("e13")], [SilentPages.elsewhere], [SilentPages.elsewhere]])
        #expect(turn.executed == ["click"])
        #expect(turn.errors == [AskedHere.notSureMessage])
    }

    @Test("open and stopped there, it is said that it does not play")
    func stoppedAndLeaving() async {
        let turn = await SilentPages.run("toca o segundo vídeo", on: .list, .init(playsAtOnce: false), answers: [[SilentPages.click("e12")], [SilentPages.elsewhere], [SilentPages.elsewhere]])
        #expect(turn.executed == ["click"])
        #expect(turn.errors == [PlaybackRequest.notPlayingMessage(opened: true)])
    }

    @Test("open, though the page tells nothing of it: the way out ends the request at once")
    func openAndLeaving() async {
        let turn = await SilentPages.run("abre o segundo vídeo", on: .list, .init(showsControls: false, opensHere: true), answers: [[SilentPages.click("e12")], [SilentPages.elsewhere]])
        #expect(turn.executed == ["click"])
        #expect(turn.rounds == 1)
        #expect(turn.errors.isEmpty)
    }

    @Test("the search field of the page is a part of it")
    func searchedThere() async {
        let type = SilentPages.step(.typeText(text: "telescópio", into: .element(ElementID(rawValue: "e42"))))
        let turn = await SilentPages.run("abre o vídeo do KamiKit", on: .list, answers: [[type, SilentPages.click("e11")]])
        #expect(turn.executed == ["type", "click"])
        #expect(turn.errors.isEmpty)
    }

    @Test("the address of a link that is pointed at may be opened, and then nothing else")
    func addressOfTheLink() async throws {
        let address = SilentPages.step(.openURL(try #require(URL(string: "https://garca.example.org/dobras"))))
        let turn = await SilentPages.run("abre esse link", on: .list, answers: [[address], [SilentPages.elsewhere]])
        #expect(turn.executed == ["open-url"])
        #expect(turn.errors.isEmpty)
    }

    @Test("right after an answer, what it told of may be opened", arguments: ["toca essa música", "abre isso", "toca isso aí", "play this song"])
    func afterAnAnswer(_ request: String) async {
        let answer = RecentConversation.Exchange(said: "qual é a música mais tocada da Lia Moura?", outcome: .answered("É Garça de Papel."))
        #expect(await SilentPages.run(request, on: .list, answers: [[SilentPages.elsewhere, .control(.done)]], after: answer).executed.first == "open-url")
        #expect(await SilentPages.run(request, on: .list, answers: [[SilentPages.elsewhere, .control(.done)]]).executed.isEmpty)
    }

    @Test("the pointer the application moves is no step of the request")
    func afterThePointer() async {
        let turn = await SilentPages.run("dá play no vídeo de baixo", on: .posts, .init(hidesControls: true), answers: [[SilentPages.elsewhere, .control(.done)]])
        #expect(!turn.executed.isEmpty, "it goes over the video, for its buttons to show")
        #expect(!turn.executed.contains("open-url"), "\(turn.executed)")
    }

    // MARK: - To watch

    @Test("to watch is more than to open", arguments: ["roda o segundo vídeo", "assiste o segundo vídeo", "quero ver o segundo vídeo", "watch the second video"], [0, 1])
    func watched(_ request: String, _ isDrawnAfter: Int) async {
        let answers = [[SilentPages.click("e12")], [SilentPages.click("e31")], [SilentPages.click("e31")]]
        let stopped = await SilentPages.run(request, on: .list, .init(playsAtOnce: false, isDrawnAfter: isDrawnAfter), answers: answers)
        #expect(stopped.executed == ["click", "click"])
        #expect(stopped.rounds == 1)
        #expect(stopped.errors.isEmpty)
        let plays = await SilentPages.run(request, on: .list, .init(isDrawnAfter: isDrawnAfter), answers: answers)
        #expect(plays.executed == ["click"])
        #expect(plays.rounds == 0)
    }

    @Test("to open is only to open", arguments: ["abre o segundo vídeo", "mostra o segundo vídeo", "open the second video"])
    func openedAndStopped(_ request: String) async {
        let turn = await SilentPages.run(request, on: .list, .init(playsAtOnce: false), answers: [[SilentPages.click("e12")], [SilentPages.click("e31")]])
        #expect(turn.executed == ["click"])
        #expect(turn.rounds == 0)
    }

    // MARK: - The page that opens

    @Test("a page with no player yet is waited for, and its stopped video gets its one more press", arguments: [nil, "e11"])
    func slowPage(_ shown: String?) async {
        let press = [SilentPages.click("e31"), .control(.done)]
        let turn = await SilentPages.run("coloca o vídeo do KamiKit", on: .list, .init(playsAtOnce: false, isDrawnAfter: 2),
                                         answers: shown == nil ? [[SilentPages.click("e11"), .control(.done)], press] : [press], shown: shown)
        #expect(turn.executed == ["click", "click"])
        #expect(turn.errors.isEmpty)
    }

    @Test("another video that plays beside it proves nothing", arguments: [nil, "e11"])
    func besideAnother(_ shown: String?) async {
        let press = [SilentPages.click("e31"), .control(.done)]
        let turn = await SilentPages.run("coloca o vídeo do KamiKit", on: .list, .init(playsAtOnce: false, hasAnotherBeside: true),
                                         answers: shown == nil ? [[SilentPages.click("e11"), .control(.done)], press] : [press], shown: shown)
        #expect(turn.executed == ["click", "click"])
        #expect(turn.errors.isEmpty)
    }

    @Test("it opened, and nothing tells whether it plays: that is no failure", arguments: ["coloca o vídeo do KamiKit", "toca o primeiro vídeo"])
    func noProofIsNoFailure(_ request: String) async {
        let turn = await SilentPages.run(request, on: .list, .init(showsControls: false), answers: [[SilentPages.click("e11"), .control(.done)], [.control(.done)]])
        #expect(turn.errors.isEmpty)
        #expect(turn.questions == 0)
    }

    @Test("no question comes out of a round that only looks")
    func neverAsksToLook() async {
        let there = SilentPages.step(.click(target: .point(Point(x: 500, y: 300)), button: .left, count: 1))
        let turn = await SilentPages.run("coloca o vídeo do KamiKit", on: .list, .init(playsAtOnce: false), answers: [[SilentPages.click("e11"), .control(.done)], [there]],
                                         asks: { if case .click(.point, _, _) = $0.action { true } else { false } })
        #expect(turn.questions == 0)
        #expect(turn.executed == ["click"])
    }

    // MARK: - What each sign is worth

    @Test("any sign of it is enough", arguments: [
        SilentPages.Player(showsControls: false, tellsTheTime: true), SilentPages.Player(writesTheTime: true), SilentPages.Player(opensHere: true),
    ])
    func anySign(_ player: SilentPages.Player) async {
        let turn = await SilentPages.run("coloca o vídeo do KamiKit", on: .list, player, answers: [[SilentPages.click("e11"), .control(.done)], [SilentPages.click("e31")]])
        #expect(turn.executed == ["click"])
        #expect(turn.rounds == 0)
        #expect(turn.errors.isEmpty)
    }

    @Test("found by its name and pressed with no model, it ends the same way", arguments: [true, false])
    func withNoModel(_ showsControls: Bool) async {
        let turn = await SilentPages.run("coloca o vídeo do KamiKit", on: .list, .init(showsControls: showsControls), answers: [[SilentPages.click("e31"), .control(.done)]],
                                         shown: "e11")
        #expect(turn.executed == ["click"])
        #expect(turn.rounds == 0)
        #expect(turn.errors.isEmpty)
    }

    @Test("an advertisement before the video is not pressed again")
    func advertisement() async {
        let turn = await SilentPages.run("coloca o vídeo do KamiKit", on: .list, .init(hasAnAdvertisement: true),
                                         answers: [[SilentPages.click("e11"), .control(.done)], [SilentPages.click("e37"), .control(.done)]])
        #expect(turn.executed == ["click"])
        #expect(turn.rounds == 0)
        #expect(turn.errors.isEmpty)
    }

    @Test("pressed with no model and stopped there, it gets its one more press from the model")
    func oneMorePressAfterTheLocalOne() async {
        let turn = await SilentPages.run("coloca o vídeo do KamiKit", on: .list, .init(playsAtOnce: false), answers: [[SilentPages.click("e31"), .control(.done)]], shown: "e11")
        #expect(turn.executed == ["click", "click"])
        #expect(turn.errors.isEmpty)
    }

    @Test("pressed with no model, a question does not come out of the look at it either")
    func neverAsksAfterTheLocalOne() async {
        let there = SilentPages.step(.click(target: .point(Point(x: 500, y: 300)), button: .left, count: 1))
        let turn = await SilentPages.run("coloca o vídeo do KamiKit", on: .list, .init(playsAtOnce: false), answers: [[there]], shown: "e11",
                                         asks: { if case .click(.point, _, _) = $0.action { true } else { false } })
        #expect(turn.questions == 0)
        #expect(turn.executed == ["click"])
    }

    @Test("pressed with no model for who did not point at the screen, and nothing tells whether it plays: no failure")
    func noProofAfterTheLocalOne() async {
        let turn = await SilentPages.run("toca Queen no YouTube", on: .list, .init(showsControls: false), answers: [[.control(.done)]], shown: "e11")
        #expect(turn.executed == ["click"])
        #expect(turn.errors.isEmpty)
    }

    @Test("a video that waits for one more press gets it", arguments: ["coloca o vídeo do KamiKit", "play the KamiKit video", "toca esse primeiro vídeo aí"])
    func oneMorePress(_ request: String) async {
        let turn = await SilentPages.run(request, on: .list, .init(playsAtOnce: false), answers: [[SilentPages.click("e11"), .control(.done)], [SilentPages.click("e31"), .control(.done)]])
        #expect(turn.executed == ["click", "click"])
        #expect(turn.rounds == 1)
        #expect(turn.errors.isEmpty)
    }

    @Test("it opened: the model is not asked what is left, though it said nothing of the end")
    func notAskedAgain() async {
        let turn = await SilentPages.run("coloca o vídeo do KamiKit", on: .list, .init(showsControls: false), answers: [[SilentPages.click("e11")], [SilentPages.click("e12")]])
        #expect(turn.executed == ["click"])
        #expect(turn.rounds == 0)
        #expect(turn.errors.isEmpty)
    }

    @Test("what was asked for opened, and the model only waits: the request ends in silence, and not when it was something else", arguments: [("e12", true), ("e13", false)])
    func onlyWaits(_ pressed: String, _ isIt: Bool) async {
        let wait = SilentPages.step(.wait(milliseconds: 1_000))
        let turn = await SilentPages.run("abre o segundo vídeo", on: .list, .init(showsControls: false, opensHere: true), answers: [[SilentPages.click(pressed)], [wait], [wait], [wait], [wait]])
        #expect(turn.executed.filter { $0 == "click" }.count == 1)
        #expect(turn.errors == (isIt ? [] : [AskedHere.notSureMessage]))
    }

    @Test("what was asked for opened, and a click too many finds nothing: that is no failure to tell")
    func aClickTooMany() async {
        let turn = await SilentPages.run("abre o segundo vídeo", on: .list, .init(showsControls: false, opensHere: true),
                                         answers: [[SilentPages.click("e12")], [SilentPages.click("e99")], [SilentPages.click("e99")]])
        #expect(turn.executed.first == "click")
        #expect(turn.errors.isEmpty)
    }

    @Test("a video that never starts gets one new round, and the person hears it")
    func neverStarts() async {
        let turn = await SilentPages.run("coloca o vídeo do KamiKit", on: .list, .init(playsAtOnce: false), answers: [[SilentPages.click("e11"), .control(.done)], [.control(.done)]])
        #expect(turn.rounds == 1)
        #expect(turn.errors == [PlaybackRequest.notPlayingMessage(opened: true)])
    }

    @Test("found by a search and opened, a video that nothing tells of is no failure either")
    func searchedAndOpened() async {
        let turn = await SilentPages.run("toca Queen no YouTube", on: .tab, .init(showsControls: false),
                                         answers: [[SilentPages.elsewhere, .control(.done)], [SilentPages.click("e11"), .control(.done)], [.control(.done)]])
        #expect(turn.executed == ["open-url", "click"])
        #expect(turn.errors.isEmpty)
    }

    // MARK: - Nothing happened

    @Test("a press that does nothing is tried once more, and then told", arguments: ["abre o segundo vídeo", "toca o segundo vídeo", "click this video"])
    func deadPress(_ request: String) async {
        let turn = await SilentPages.run(request, on: .list, .init(isDead: true), answers: [[SilentPages.click("e12")]])
        #expect(turn.executed.count <= 2)
        #expect(turn.rounds == 1)
        #expect(turn.errors.count == 1)
    }

    // MARK: - What stays as it was

    @Test("who did not point at the screen is taken where it is")
    func fromNothing() async {
        let turn = await SilentPages.run("toca Queen no YouTube", on: .tab, answers: [[SilentPages.elsewhere, .control(.done)], [SilentPages.click("e11"), .control(.done)]])
        #expect(turn.executed.first == "open-url")
        #expect(turn.rounds >= 1)
    }

    @Test("a new tab was asked for", arguments: ["abre o segundo vídeo numa aba nova", "open the second video in a new tab"])
    func inANewTab(_ request: String) async throws {
        let tab = SilentPages.step(.press(try KeyCombo(key: "t", modifiers: [.command])))
        let turn = await SilentPages.run(request, on: .list, answers: [[tab, .control(.done)]])
        #expect(turn.executed == ["press"])
        #expect(turn.errors.isEmpty)
    }

    @Test("play it and open something else: both", arguments: ["toca o vídeo do KamiKit e abre o Notas", "play the KamiKit video and then open Notes"])
    func bothThings(_ request: String) async {
        let notes = SilentPages.step(.openApplication(name: "Notas"))
        let turn = await SilentPages.run(request, on: .list, answers: [[SilentPages.click("e11"), notes, .control(.done)], [SilentPages.click("e12")]])
        #expect(turn.executed == ["click", "open"])
        #expect(turn.rounds == 0)
        #expect(turn.errors.isEmpty)
    }

    @Test("with something sounding before, a page with no sign of it is no proof")
    func overSound() async {
        let turn = await SilentPages.run("coloca o vídeo do KamiKit", on: .list, .init(showsControls: false), answers: [[SilentPages.click("e11"), .control(.done)], [.control(.done)]],
                                         sound: true)
        #expect(turn.rounds == PlaybackRequest.extraRounds)
        #expect(turn.errors == [PlaybackRequest.notPlayingMessage(opened: true)])
    }
}
