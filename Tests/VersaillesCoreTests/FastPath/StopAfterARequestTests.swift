import Foundation
import Testing
@testable import VersaillesCore

/// "Pode cancelar" and "chega de rolar" are a request when nothing was asked before (`CancelSomethingTests`). With something
/// handed over they are about it, wherever they come in the speech: a stop that waited for the release let it all be done.
@Suite("What asks to give up a request stops it")
struct StopAfterARequestTests {
    private final class Clock: @unchecked Sendable { var instant = ContinuousClock.now }

    /// The words of one press of the shortcut, or of one sentence of a conversation.
    private struct Speech {
        private let clock: Clock
        var live: LiveSpeechCoordinator

        init(hasRequestRunning: Bool = false, apps: (any FastPathApplicationResolving)? = nil) {
            let clock = Clock()
            self.clock = clock
            live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: apps), applicationNames: { ["Notas"] }, now: { clock.instant })
            live.hasRequestRunning = hasRequestRunning
        }

        /// The words said so far, and a pause after them.
        mutating func pause(after text: String) -> [String] {
            var requests = live.ingest(Self.transcript(text, final: false))
            for pause in [LiveSpeechSegmenter.stabilityDelay, LiveSpeechSegmenter.pauseDelay] {
                clock.instant += pause
                requests += live.poll()
            }
            return requests.map(Self.told)
        }

        mutating func end(with text: String, sound: Bool = false) -> [String] { live.ingest(Self.transcript(text, final: true, sound: sound)).map(Self.told) }

        private static func transcript(_ text: String, final: Bool, sound: Bool = false) -> Transcript {
            let now = Date(timeIntervalSince1970: 1_700_000_000)
            return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "apple-speech",
                              origin: sound ? .openMicrophone : .shortcut, endsSegment: !final, soundWhileSaid: sound)
        }

        private static func told(_ request: LiveSpeechRequest) -> String {
            switch request.kind {
            case let .immediate(said), let .clauseTurn(said): "now: \(said.text)"
            case let .stop(said): "stop: \(said.text)"
            case let .finalTurn(said): "final: \(said.text)"
            case .finalHandled: "nothing left"
            case let .deferred(text): "waits: \(text)"
            case .corrected: "corrected"
            }
        }
    }

    private static let asked = [
        ("Rola pra baixo", "pode cancelar"), ("Rola pra baixo", "pode cancelar isso"), ("Rola pra baixo", "chega de rolar"),
        ("Rola pra baixo", "já chega disso"), ("Rola pra baixo", "você pode cancelar"), ("Scroll down", "can you cancel it"),
        ("Scroll down", "could you cancel that"), ("Scroll down", "enough scrolling"), ("Scroll down", "that's enough of that"),
    ]

    @Test(arguments: asked)
    func atThePause(request: String, stop: String) {
        var speech = Speech()
        #expect(speech.pause(after: request) == ["now: \(request)"])
        #expect(speech.pause(after: "\(request), \(stop)") == ["stop: \(stop)"])
        // It was done at the pause: the end of the speech repeats nothing.
        #expect(speech.end(with: "\(request), \(stop).") == ["nothing left"])
    }

    /// Released with no pause before: the words come only with the end of the speech, and go ahead of the queue all the same.
    @Test(arguments: asked)
    func atTheRelease(request: String, stop: String) {
        var speech = Speech()
        _ = speech.pause(after: request)
        #expect(speech.end(with: "\(request), \(stop).") == ["stop: \(stop)", "nothing left"])
    }

    /// Recognizers seldom write the comma. What needs no more words runs at the pause; the name of an app waits for the release.
    @Test(arguments: [
        ("Rola pra baixo", ", pode cancelar", ", aumenta o volume"), ("Rola pra baixo", ", pode cancelar", " aumenta o volume"),
        ("Rola pra baixo", ", chega de rolar", ", abre o Safari"), ("Rola pra baixo", ", chega", " e abre o Safari"),
        ("Rola pra baixo", ", você pode cancelar isso", " abre o Safari"), ("Scroll down", ", can you cancel", ", turn up the volume"),
        ("Scroll down", ", can you cancel it", " open Safari"), ("Scroll down", ", could you cancel that", ", open Safari"),
        ("Scroll down", ", enough", ", open Safari"),
        // "That turn" would be a thing to cancel: the pause says it is not.
        ("Scroll down", ", could you cancel that", ", turn up the volume"), ("Rola pra baixo", ", pode cancelar esse", ", aumenta o volume"),
        ("Rola pra baixo", ", Versailles, pode cancelar", ", aumenta o volume"),
    ])
    func inTheMiddleWhatComesAfterIsStillDone(request: String, stop: String, next: String) {
        func isBoth(_ told: [String]) -> Bool {
            let told = told.filter { $0 != "nothing left" }
            guard told.count == 2, told[0].hasPrefix("stop: ") else { return false }
            return !told[1].hasPrefix("stop: ") && told[1].hasSuffix(next.trimmingCharacters(in: CharacterSet(charactersIn: ", ")))
        }
        let whole = request + stop + next
        var speech = Speech()
        _ = speech.pause(after: request)
        let atThePause = speech.pause(after: whole)
        #expect(atThePause.first?.hasPrefix("stop: ") == true, "\(atThePause)")
        let told = atThePause + speech.end(with: whole)
        #expect(isBoth(told), "\(told)")

        var released = Speech()
        _ = released.pause(after: request)
        let atTheEnd = released.end(with: whole)
        #expect(isBoth(atTheEnd), "\(atTheEnd)")
    }

    /// In a conversation each sentence is read by itself: what runs was said in another one.
    @Test(arguments: ["Pode cancelar", "Chega de rolar", "Can you cancel it?", "Enough scrolling"])
    func aboutASentenceBeforeThisOne(stop: String) {
        var speech = Speech(hasRequestRunning: true)
        #expect(speech.pause(after: stop).map { $0.hasPrefix("stop: ") } == [true])
        #expect(speech.end(with: stop) == ["nothing left"])
        var released = Speech(hasRequestRunning: true)
        #expect(released.end(with: stop).last == "nothing left")
        // With nothing running it waits for the end, and goes whole.
        var alone = Speech()
        #expect(!alone.pause(after: stop).contains { $0.hasPrefix("stop: ") })
        #expect(alone.end(with: stop) == ["final: \(stop)"])
    }

    /// The name only calls, before the stop or after it.
    @Test(arguments: [
        ("Versailles, pode cancelar", "pode cancelar"), ("Ei, Versailles, chega de rolar", "chega de rolar"), ("Versailles, cancela", "cancela"),
        ("Versailles, can you cancel that", "can you cancel that"), ("Pode cancelar, Versailles", "Pode cancelar, Versailles"),
    ])
    func calledByName(words: String, stop: String) {
        var speech = Speech(hasRequestRunning: true)
        #expect(speech.pause(after: words).contains { $0.hasPrefix("stop: ") })
        var released = Speech(hasRequestRunning: true)
        #expect(released.end(with: words) == ["stop: \(stop)", "nothing left"])
        var alone = Speech()
        #expect(alone.end(with: words) == ["final: \(words)"])
        var ofAThing = Speech(hasRequestRunning: true)
        #expect(ofAThing.end(with: "Versailles, pode cancelar a consulta de sexta") == ["final: Versailles, pode cancelar a consulta de sexta"])
    }

    /// "Cancela isso" stops what runs, and what comes after it is still done. A video says it too.
    @Test(arguments: ["Cancela isso", "cancela tudo", "interrompe isso", "espera um pouco", "para o que você está fazendo", "cancel that", "hold on a second"])
    func inMoreWords(_ stop: String) {
        var speech = Speech(hasRequestRunning: true)
        #expect(speech.end(with: stop) == ["stop: \(stop)", "nothing left"])
        var another = Speech(hasRequestRunning: true)
        #expect(another.end(with: "\(stop), rola para baixo") == ["stop: \(stop)", "final: rola para baixo"])
        var video = Speech(hasRequestRunning: true)
        #expect(video.end(with: "\(stop), rola para baixo", sound: true).allSatisfy { !$0.hasPrefix("stop") })
    }

    /// With no comma written, the stop ends where the next order begins.
    @Test(arguments: [("Cancela o pedido", "e rola para baixo"), ("cancela o que você está fazendo", "e rola para baixo"), ("para tudo", "e rola para baixo"), ("cancel the request", "and scroll down")])
    func andThenAnother(_ stop: String, _ order: String) {
        var speech = Speech(hasRequestRunning: true)
        #expect(speech.end(with: "\(stop) \(order)") == ["stop: \(stop)", "final: \(order)"])
    }

    @Test(arguments: ["Cancela a reunião de amanhã", "cancela o alarme", "cancela o pedido 12", "pode cancelar o pedido 12", "cancel my order", "cancel the alarm", "espera que eu vou te mostrar", "para baixo", "para trás"])
    func whatOnlyLooksLikeOne(_ words: String) {
        var speech = Speech(hasRequestRunning: true)
        #expect(speech.end(with: words) == ["final: \(words)"])
    }

    /// One word is enough at the release too. "Pausa" names a player, which only the session can tell.
    @Test(arguments: [("Rola pra baixo", "para"), ("Rola pra baixo", "cancela"), ("Scroll down", "stop")])
    func oneWordAtTheRelease(request: String, stop: String) {
        var speech = Speech()
        _ = speech.pause(after: request)
        #expect(speech.end(with: "\(request), \(stop)") == ["stop: \(stop)", "nothing left"])
        var player = Speech()
        _ = player.pause(after: request)
        #expect(player.end(with: "\(request), pausa") == ["final: pausa"])
    }

    private struct Notes: FastPathApplicationResolving {
        func resolveApplication(named name: String) -> FastPathApplication? {
            TextNormalizer.normalize(name) == "notas" ? FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes") : nil
        }
        func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
    }

    /// "Abre as notas para" goes on to say what for. After a pause, "para" is the stop.
    @Test func anOpeningThatGoesOnIsNotStopped() {
        for (end, told) in [("Abre as notas para", ["final: Abre as notas para"]), ("Abre as notas, para", ["stop: para", "nothing left"])] {
            var speech = Speech(apps: Notes())
            #expect(speech.pause(after: "Abre as notas") == ["now: Abre as notas"])
            #expect(speech.end(with: end) == told)
        }
    }

    /// One more stop is never taken for the rest of the one before.
    @Test func aSecondStopStopsToo() {
        var speech = Speech()
        _ = speech.pause(after: "Rola pra baixo")
        #expect(speech.pause(after: "Rola pra baixo, chega") == ["stop: chega"])
        #expect(speech.pause(after: "Rola pra baixo, chega, para") == ["stop: para"])
        #expect(speech.end(with: "Rola pra baixo, chega, para") == ["nothing left"])
    }

    /// "Chega" stops at the pause, and what follows only says why. "Never mind" is a stop of its own, which stops once more.
    @Test(arguments: [("Chega", "já entendi"), ("Chega", "não quero mais"), ("Já chega", "deixa pra lá"), ("Enough", "I got it"), ("Enough", "never mind")])
    func whatOnlySaysWhyAsksForNothing(stop: String, why: String) {
        for before in ["", "Rola pra baixo, "] {
            var speech = Speech()
            if !before.isEmpty { _ = speech.pause(after: "Rola pra baixo") }
            #expect(speech.pause(after: before + stop).map { $0.hasPrefix("stop: ") } == [true], "\(before)")
            #expect(speech.pause(after: "\(before)\(stop), \(why)").allSatisfy { $0 == "stop: never mind" }, "\(before)")
            #expect(speech.end(with: "\(before)\(stop), \(why)") == ["nothing left"], "\(before)")
        }
    }

    /// What is cancelled is a thing: a request, however it is cut by a pause.
    @Test(arguments: [
        ("Abre as notas", "e cancela a reunião"), ("Rola pra baixo", "e pode cancelar a consulta de sexta"), ("Open the notes", "and cancel the meeting"),
        ("Scroll down", "and can you cancel my appointment"),
    ])
    func cancellingAThingIsStillARequest(request: String, next: String) {
        var speech = Speech()
        _ = speech.pause(after: request)
        #expect(!speech.pause(after: "\(request) \(next)").contains { $0.hasPrefix("stop: ") })
        let end = speech.end(with: "\(request) \(next)")
        #expect(end.count == 1 && end[0].hasPrefix("final: ") && end[0].hasSuffix(String(next.split(separator: " ").last!)), "\(end)")
        var running = Speech(hasRequestRunning: true)
        #expect(!running.end(with: next).contains { $0.hasPrefix("stop: ") })
    }

    /// The pause makes a stop of the first word; the words that name a thing make a request of the whole.
    @Test func cancellingAThingAfterAPauseLosesNothing() {
        var speech = Speech()
        _ = speech.pause(after: "Rola pra baixo")
        #expect(speech.pause(after: "Rola pra baixo, cancela") == ["stop: cancela"])
        #expect(speech.end(with: "Rola pra baixo, cancela a reunião das três") == ["final: cancela a reunião das três"])
    }
}
