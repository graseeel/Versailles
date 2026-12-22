import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
@testable import VersaillesMac

/// An open conversation while another process of this Mac plays: the microphone hears the loudspeaker too.
@Suite("AppShell open conversation over sound", .timeLimit(.minutes(1)))
@MainActor
struct ConversationOverSoundTests {
    private actor Voice: InvocationVoiceControlling {
        nonisolated let events: AsyncStream<VoiceEvent>
        private let continuation: AsyncStream<VoiceEvent>.Continuation
        nonisolated let errors = AsyncStream<VersaillesError> { _ in }
        nonisolated let level = AsyncStream<Float> { _ in }
        private(set) var starts = 0
        init() { (events, continuation) = AsyncStream.makeStream(of: VoiceEvent.self) }
        var isListeningNow: Bool { true }
        func startListening(locale: String, format: AudioFormat) async throws { starts += 1 }
        func stopListening() async {}
        nonisolated func emit(_ event: VoiceEvent) { continuation.yield(event) }
    }

    private actor Coordinator: InvocationTurnCoordinating {
        private(set) var turns: [Transcript] = []
        private(set) var drafts: [String] = []
        func runTurn(transcript: Transcript) async { turns.append(transcript) }
        func speculate(partial: Transcript) async { drafts.append(partial.text) }
        func interrupt() async {}
    }

    @MainActor private final class Mac { var plays: Bool?; init(_ plays: Bool?) { self.plays = plays } }

    private struct Fixture {
        let voice = Voice(), coordinator = Coordinator()
        let controller: InvocationPanelController
        let mac: Mac

        @MainActor init(plays: Bool?) {
            let mac = Mac(plays)
            self.mac = mac
            controller = InvocationPanelController(
                model: InvocationPanelModel(), voice: CalledVoice(voice, origin: .shortcut), coordinator: coordinator,
                idleTimeout: UnexercisedClocks.idleTimeout, audioLimit: .seconds(7_000),
                watchdogSleep: UnexercisedClocks.watchdogSleep,
                present: {}, dismiss: {}, announce: { _ in }, frontmostApplication: { "com.apple.Safari" })
            let fast = RoutingServices(registry: ProviderRegistry(), applications: InstalledAppsCatalog(initialApps: [
                InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app")
            ])).fastPath
            let names = WakePhraseDetector(phrases: ["Versailles"])
            controller.configureLiveSpeech(fastPath: fast, applicationNames: { ["Notas"] })
            controller.configureConversation(window: .seconds(60), soundPlaying: { mac.plays }) {
                HeardVoice.isForTheConversation($0, fastPath: fast, locale: "pt-BR", soundPlaying: $1, names: names)
            }
        }

        func hear(_ text: String, final: Bool = true, pause: Bool = false) {
            let now = Date()
            voice.emit(.transcript(Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now,
                                              updatedAt: now, providerID: "test", endsSegment: pause)))
            if final { voice.emit(.endpointReached) }
        }

        func say(_ text: String) {
            voice.emit(.userSpeechStarted)
            hear(text)
        }

        /// The turns of everything heard so far: a scroll always passes, so its turn comes after theirs.
        func turns() async -> [Transcript] {
            let scroll = "rola pra baixo"
            func scrolls() async -> Int { await coordinator.turns.count { $0.text == scroll } }
            let before = await scrolls()
            say(scroll)
            await pollWhile { await scrolls() == before }
            return await coordinator.turns.filter { $0.text != scroll }
        }
    }

    @Test("the first words, too, are nobody's request while something plays", arguments: [
        "clica no botão de inscrever", "manda esse vídeo para um amigo", "abre o link na descrição", "abre as Notas",
        "rola pra baixo e manda para a Ana",
    ], [true, nil] as [Bool?])
    func whatTheLoudspeakerSaysIsNoRequest(words: String, plays: Bool?) async {
        let f = Fixture(plays: plays)
        f.controller.open()
        f.say(words)
        #expect(await f.turns().isEmpty)
        f.say(words)
        #expect(await f.turns().isEmpty, "nor after a request")
        await f.controller.shutdown()
    }

    @Test func aPartialOverSoundRunsNothingAndReachesNoModel() async {
        for plays in [true, false] {
            let f = Fixture(plays: plays)
            f.controller.open()
            f.voice.emit(.userSpeechStarted)
            f.hear("manda esse", final: false)
            await pollWhile { await f.voice.starts == 0 }
            f.hear("abre as Notas", final: false, pause: true)
            f.hear("abre as Notas")
            let turns = await f.turns().map { $0.text.lowercased() }
            #expect(turns == (plays ? [] : ["abre as notas"]))
            if plays { #expect(await f.coordinator.drafts.isEmpty) }
            await f.controller.shutdown()
        }
    }

    @Test("a video that stops right after its sentence was still heard")
    func soundThatStopsBeforeTheFinalCounts() async {
        let f = Fixture(plays: true)
        f.controller.open()
        f.voice.emit(.userSpeechStarted)
        f.hear("manda esse vídeo", final: false)
        await pollWhile { await f.voice.starts == 0 }
        try? await Task.sleep(for: .milliseconds(80))
        f.mac.plays = false
        f.hear("manda esse vídeo para um amigo")
        #expect(await f.turns().isEmpty)
        // The next utterance is judged by its own silence.
        f.say("manda esse vídeo para um amigo")
        #expect(await f.turns().map(\.text) == ["manda esse vídeo para um amigo"])
        await f.controller.shutdown()
    }

    @Test("a noise over sound says nothing about the words that come later, in silence")
    func aNoiseIsNoUtterance() async {
        let f = Fixture(plays: true)
        f.controller.open()
        f.voice.emit(.userSpeechStarted)
        try? await Task.sleep(for: .milliseconds(80))
        f.mac.plays = false
        f.say("manda esse vídeo para um amigo")
        #expect(await f.turns().map(\.text) == ["manda esse vídeo para um amigo"])
        await f.controller.shutdown()
    }

    @Test("the gate hears of an open microphone, and whether something played")
    func howTheWordsAreMarked() async throws {
        for plays in [true, false] {
            let f = Fixture(plays: plays)
            f.controller.open()
            f.say("Versailles, manda esse vídeo para um amigo")
            let turn = try #require(await f.turns().first, "called by name, it passes over sound")
            #expect(turn.origin == .openMicrophone)
            #expect(turn.conversation == (plays ? .playing : .silence))
            #expect(turn.speaker == (plays ? .anyone : .person))
            #expect(turn.isDeliberate == !plays, "in silence it is read as it always was")
            await f.controller.shutdown()
        }
    }

    @Test("a held shortcut is the person, whatever plays")
    func theHeldShortcutDoesNotChange() async throws {
        let f = Fixture(plays: true)
        f.controller.open(hold: true)
        await pollWhile { await f.voice.starts == 0 }
        f.controller.endHold(.talk)
        f.say("manda esse vídeo para um amigo")
        await pollWhile { await f.coordinator.turns.isEmpty }
        let turn = try #require(await f.coordinator.turns.first)
        #expect(turn.origin == .shortcut)
        #expect(turn.conversation == nil)
        #expect(turn.speaker == .person)
        await f.controller.shutdown()
    }
}
