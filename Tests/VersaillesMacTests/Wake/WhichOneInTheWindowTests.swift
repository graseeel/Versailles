import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

/// "O do Caio" is talk, but for the seconds after "Which one: …?".
@Suite("Answering which one in the open window")
struct WhichOneInTheWindowTests {
    private func question() throws -> ItemQuestion {
        let app = AppRef(bundleID: "dev.test.browser", name: "Browser", pid: 3)
        let items = ["Débora Lima", "Davi Rocha", "Caio Prado"].enumerated().map { index, name in
            let frame = Rect(x: 0, y: Double(index) * 200, width: 500, height: 180)
            let button = ScreenElement(id: ElementID(rawValue: "like.\(index)"), role: .button, rawRole: "AXButton", label: "Curtir", frame: frame, app: app)
            return ItemButtonFinder.Item(button: button, isDone: false, name: name, isPerson: true,
                                         opening: ItemButtonWords.words(name), words: ItemButtonWords.words(name), frame: frame)
        }
        let screen = AccessibilitySnapshot(app: app, windowTitle: "Início", elements: [], capturedAt: Date(timeIntervalSince1970: 1_000))
        return try #require(ItemQuestion(ItemRequest(action: .repost), said: "dá RT nesse post", by: .person, items: items, on: screen))
    }

    private func passes(_ text: String, playing: Bool?, _ question: ItemQuestion?) -> Bool {
        HeardVoice.isForTheAssistant(text, fastPath: FastPathEngine(), locale: "pt-BR", soundPlaying: playing, question: question)
    }

    @Test(arguments: ["o do Caio", "Caio's", "o segundo", "the second one", "o de baixo", "nenhum", "o do David", "Kaio's"])
    func anAnswerPassesOnlyWhileTheQuestionWaits(_ text: String) throws {
        let question = try question()
        #expect(passes(text, playing: false, question), "\(text)")
        #expect(!passes(text, playing: false, nil), "\(text)")
        // Over sound, only what is measured as said in the room is asked about as in silence.
        #expect(!passes(text, playing: true, question) && !passes(text, playing: nil, question), "\(text)")
    }

    @Test(arguments: ["o do vizinho", "o Caio chegou", "o segundo tempo começou", "a mãe do Caio", "na segunda", "the neighbor's"])
    func talkDoesNotPass(_ text: String) throws { #expect(!passes(text, playing: false, try question()), "\(text)") }
}
