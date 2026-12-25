import Foundation
import Testing
@testable import VersaillesCore

/// "Para baixo" is a scroll with its verb left out. The first word is spelled as the one that stops, and here it is none.
@Suite("Which way to go, with no verb")
struct WayAloneTests {
    static let down = ["para baixo", "Para baixo.", "pra baixo", "pro baixo", "para baixo, por favor", "pra baixo, por gentileza", "mais pra baixo", "para baixo mais um pouco", "um pouco para baixo", "down", "further down", "down a bit", "down, please"]
    static let up = ["para cima", "pra cima", "Para cima!", "pra cima, se puder", "mais para cima", "um pouquinho pra cima", "up", "a bit further up", "up, please"]
    /// They name where to in something, or go another way.
    static let others = [
        "para trás", "para frente", "para a direita", "para o lado", "para dentro", "para baixo do título", "para cima da mesa", "para baixo e para cima", "baixo", "cima", "mais", "para", "para o topo da lista",
        "what's up", "down the road", "cheer up", "up to you", "the one down there",
    ]

    private func decided(_ text: String, _ origin: RequestOrigin = .shortcut, isFinal: Bool = true, sound: Bool? = nil, measured: MeasuredVoice? = nil) -> FastPathDecision {
        FastPathEngine().evaluate(transcript: said(text, origin, isFinal: isFinal, sound: sound, measured: measured), sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }
    private func said(_ text: String, _ origin: RequestOrigin, isFinal: Bool = true, sound: Bool? = nil, measured: MeasuredVoice? = nil) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_000)
        var said = Transcript(id: UUID(), text: text, isFinal: isFinal, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test", origin: origin, soundWhileSaid: sound)
        said.measured = measured
        return said
    }

    @Test("the page goes that way, called for or said in silence", arguments: [(down, -400.0), (up, 400.0)])
    func scrolls(_ ways: [String], _ dy: Double) {
        for text in ways {
            #expect(decided(text).actions == [.scroll(target: .focused, dx: 0, dy: dy)], "\(text)")
            #expect(decided(text, .openMicrophone, sound: false).actions == [.scroll(target: .focused, dx: 0, dy: dy)], "\(text)")
            #expect(!decided(text).stop, "\(text)")
        }
    }

    @Test("anything else is no scroll, and no stop", arguments: others.filter { $0 != "para" })
    func goesNowhere(_ text: String) {
        #expect(decided(text).actions.allSatisfy { if case .scroll = $0 { false } else { true } })
        #expect(!decided(text).stop)
        #expect(FastPathEngine().wayAlone(in: said(text, .shortcut)) == nil)
    }

    @Test("with no verb, over the sound of this Mac nothing moves, nor before it was all said", arguments: down + up)
    func overSound(_ text: String) {
        #expect(decided(text, .openMicrophone, sound: true).actions.isEmpty)
        #expect(decided(text, .openMicrophone).actions.isEmpty, "nobody knows whether it was silent")
        #expect(decided(text, .shortcut, sound: true, measured: .loudspeaker).actions.isEmpty)
        #expect(decided(text, isFinal: false).actions.isEmpty)
    }

    @Test("a stop that names no way stops as before", arguments: ["para", "para aí", "para de descer", "para tudo", "para com isso", "para já", "stop"])
    func stops(_ text: String) { #expect(decided(text).stop) }
}
