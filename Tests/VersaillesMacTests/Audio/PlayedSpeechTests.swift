#if canImport(CoreAudio)
import CoreAudio
#endif
import Foundation
import Testing
import VersaillesCore
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

@Suite("Audio: what this Mac was playing, written down", .timeLimit(.minutes(2)))
struct PlayedSpeechTests {
    @Test func theWordsAreOnTheClockOfTheMicrophone() async throws {
        // Not about the limit: a busy machine may take longer than the 600 ms to run the reading.
        let player = PlayedSpeech(read: { _ in .init(text: "abre a porta", times: [0.5, 1, 1.5, 2]) }, limit: .seconds(60))
        #expect(await player.words(in: [0], startingAt: 100)?.map(\.at.lowerBound) == [100.5, 101, 101.5])
        let music = PlayedSpeech(read: { _ in .init(text: "", times: []) }, limit: .seconds(60))
        #expect(await music.words(in: [0], startingAt: 0)?.isEmpty == true, "music with no words")
    }

    @Test func nobodyWaitsForAReadingThatFailsOrTakesTooLong() async {
        #expect(await PlayedSpeech { _ in nil }.words(in: [0], startingAt: 0) == nil)
        // Answers only when the test lets it, after the check: it can never win against the limit, however late.
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let player = PlayedSpeech(read: { _ in
            // As a model does, it does not stop when told to.
            await Task { for await _ in gate {} }.value
            return .init(text: "abre", times: [0, 1])
        }, limit: .milliseconds(20))
        #expect(await player.words(in: [0], startingAt: 0) == nil)
        open.finish()
    }

    #if canImport(CoreAudio)
    @Test func theWindowIsComparedByAppleWhateverThePersonChose() async throws {
        #expect(PlayedSpeech { _ in nil }.limit == .milliseconds(600))
        guard #available(macOS 26, *) else { return }
        // From the first launch on, before any request.
        #expect(VoiceInTheRoom.player(for: .wake)?.wordsForProof == 2)
        VoiceInTheRoom.compareWords(with: AppleSpeechProvider())
        #expect(VoiceInTheRoom.player(for: .request) != nil)
    }

    @Test("sound in the person's ears is silence for the microphone", arguments: [
        (true as Bool?, true, false as Bool?), (nil, true, false), (true, false, true), (nil, false, nil), (false, true, false),
    ])
    func headphones(playing: Bool?, inTheEars: Bool, heard: Bool?) {
        #expect(CoreAudioPlaybackProbe.isHeardInTheRoom(playing, inTheEars: { inTheEars }) == heard)
    }

    @Test func aBluetoothOutputThatSaysNothingMayBeALoudspeaker() {
        #expect(!SystemOutput.isHeadphones(terminal: nil, source: nil, transport: nil))
        #expect(SystemOutput.isHeadphones(terminal: 0x0302, source: nil, transport: nil))
        #expect(!SystemOutput.isHeadphones(terminal: nil, source: nil, transport: kAudioDeviceTransportTypeBluetooth, evenIfNotSaid: false))
        #expect(SystemOutput.isHeadphones(terminal: kAudioStreamTerminalTypeHeadphones, source: nil,
                                          transport: kAudioDeviceTransportTypeBluetooth, evenIfNotSaid: false))
    }

    /// macOS says the same whatever is plugged in.
    @Test("loudspeakers in the headphone jack are heard in the room", arguments: [
        (kAudioStreamTerminalTypeLine as UInt32?, 0x6864_706E as UInt32?, nil as UInt32?), (kAudioStreamTerminalTypeHeadphones, nil, kAudioDeviceTransportTypeBuiltIn),
        (nil, 0x6864_706E, kAudioDeviceTransportTypeBuiltIn),
    ])
    func theJack(terminal: UInt32?, source: UInt32?, transport: UInt32?) {
        for playing in [true, nil] as [Bool?] {
            #expect(CoreAudioPlaybackProbe.isHeardInTheRoom(playing, inTheEars: {
                SystemOutput.isHeadphones(terminal: terminal, source: source, transport: transport, evenIfNotSaid: false)
            }) == playing)
        }
        #expect(!SystemOutput.isHeadphones(terminal: terminal, source: source, transport: transport), "and it is measured")
    }
    #endif
}
