import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

private struct Catalog: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        TextNormalizer.normalize(name) == "notas" ? FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes") : nil
    }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
    func isApplicationRunning(bundleID: String) -> Bool? { true }
}

/// Requests as the recognizer wrote them on 22/12/2026, each through every rule that may touch it at once: the words
/// that only lead in, the question mark, the grammar, the verb put back by its sound, the song asked by name.
@Suite("Commands as they are heard, with every rule at once")
struct HeardCommandsTogetherTests {
    enum Way: CaseIterable, CustomTestStringConvertible {
        case shortcut, shortcutOverSound, openMicrophone, openMicrophoneOverSound
        var testDescription: String { "\(self)" }
        var isOpen: Bool { self == .openMicrophone || self == .openMicrophoneOverSound }
        var hasSound: Bool { self == .shortcutOverSound || self == .openMicrophoneOverSound }
    }

    private static let front = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 3)

    private func said(_ text: String, _ way: Way) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                          providerID: "parakeet-local", origin: way.isOpen ? .openMicrophone : .shortcut,
                          soundWhileSaid: way.hasSound)
    }

    private func evaluate(_ text: String, _ way: Way) -> FastPathDecision {
        FastPathEngine(appResolver: Catalog()).evaluate(
            transcript: said(text, way), sessionOpen: true,
            snapshot: AccessibilitySnapshot(app: Self.front, elements: [], capturedAt: Date(timeIntervalSince1970: 1_000)),
            lastActionLine: nil)
    }

    /// What reaches the screen: over sound, an open microphone obeys only what moves it.
    private func done(_ text: String, _ way: Way) -> (lines: [String], intent: ScreenIntent?) {
        let decision = evaluate(text, way)
        if way == .openMicrophoneOverSound, !decision.onlyMovesTheScreen(saying: text) { return ([], nil) }
        return (decision.actions.compactMap { try? $0.line }, decision.intent)
    }

    @Test(arguments: [Way.shortcut, .shortcutOverSound])
    func aCallIsUnderstood(_ way: Way) {
        #expect(done("Fecha o Notas?", way).lines == done("Fecha o Notas", way).lines)
        #expect(done("Fecha o Notas?", way).lines.last == "press cmd+q")
        #expect(done("Agora vai abre o Notas", way).lines == done("abre o Notas", way).lines)
        #expect(done("Agora vai abre o Notas", way).lines.count == 1)
        #expect(done("Olhe a página para baixo", way).lines == ["scroll focused 0,-400"])
        #expect(done("Uma dez segundos", way).intent == .skip(seconds: 10))
        #expect(done("Continue rolando", way).intent == .scrollContinuously(up: false))
    }

    /// Together: the lead-in goes first, then the verb is put back.
    @Test func theLeadInGoesBeforeTheVerbIsPutBack() {
        #expect(done("Beleza, uma dez segundos", .shortcut).intent == .skip(seconds: 10))
        #expect(done("Agora olhe a página para baixo", .shortcut).lines == ["scroll focused 0,-400"])
    }

    @Test func overSoundAnOpenMicrophoneOnlyMovesTheScreen() {
        let way = Way.openMicrophoneOverSound
        #expect(done("Continue rolando", way).intent == .scrollContinuously(up: false))
        for text in ["Fecha o Notas?", "Fecha o Notas", "Fecha o Zebra?", "Fecha a aba do Zebra", "Agora vai fecha o Zebra", "Agora vai abre o Notas", "Olhe a página para baixo", "Uma dez segundos",
                     "Coloca a música Phil do Last of Be"] {
            #expect(done(text, way).lines.isEmpty, "\(text)")
            #expect(done(text, way).intent == nil, "\(text)")
        }
    }

    /// The control of the test above: with no sound the same words do close, and only what has the name.
    @Test func inSilenceAPageIsClosedByItsName() {
        guard case let .close(asked)? = done("Fecha o Zebra?", .shortcut).intent else {
            Issue.record("not read as a close by name")
            return
        }
        #expect(asked.words == ["zebra"])
        #expect(done("Fecha a aba do Zebra", .shortcut).intent == .closeTab(name: "zebra"))
    }

    @Test(arguments: Way.allCases)
    func aSongWithItsNameHeardWrongIsStillSearched(_ way: Way) {
        let text = "Coloca a música Phil do Last of Be"
        #expect(PlayByName.read(said(text, way), front: Self.front)?.query == "Phil do Last of Be")
        // Never closed by the grammar as something else.
        #expect(done(text, way).lines.isEmpty)
    }

    /// Words that sound like closing, sending, paying and deleting stay what was written.
    @Test(arguments: [
        "Flecha o Notas", "Fexa o Notas", "Flecha a página para baixo", "Mecha a aba", "Invia a mensagem", "Emvia a página para baixo",
        "Vaga a conta", "Praga a conta", "Baga dez segundos", "A paga a nota", "Apara a página para baixo", "Agora vai flecha o Notas",
        "Cloze the page down", "Bend the message", "Bay the bill",
    ])
    func nothingWithAConsequenceIsBornFromASound(_ text: String) {
        for way in Way.allCases {
            let decision = evaluate(text, way)
            let lines = decision.actions.compactMap { try? $0.line }
            #expect(!lines.contains { $0.hasPrefix("press") || $0.hasPrefix("open") }, "\(text) (\(way)): \(lines)")
            switch decision.intent {
            case nil, .skip: break
            default: Issue.record("\(text) (\(way)): \(String(describing: decision.intent))")
            }
        }
    }
}
