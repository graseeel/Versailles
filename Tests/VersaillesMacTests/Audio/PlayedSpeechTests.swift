import CoreAudio
import Foundation
import Testing
import VersaillesCore
@testable import VersaillesMac

@Suite("Audio: what this Mac was playing, written down")
struct PlayedSpeechTests {
    @Test func theWordsAreOnTheClockOfTheMicrophone() async throws {
        let player = PlayedSpeech { _ in .init(text: "abre a porta", times: [0.5, 1, 1.5, 2]) }
        #expect(await player.words(in: [0], startingAt: 100)?.map(\.at.lowerBound) == [100.5, 101, 101.5])
        #expect(await PlayedSpeech { _ in .init(text: "", times: []) }.words(in: [0], startingAt: 0)?.isEmpty == true, "music with no words")
    }

    @Test func nobodyWaitsForAReadingThatFailsOrTakesTooLong() async {
        #expect(await PlayedSpeech { _ in nil }.words(in: [0], startingAt: 0) == nil)
        let player = PlayedSpeech(read: { _ in
            // As a model does, it does not stop when told to.
            await Task { try? await Task.sleep(for: .seconds(60)) }.value
            return .init(text: "abre", times: [0, 1])
        }, limit: .milliseconds(20))
        #expect(await player.words(in: [0], startingAt: 0) == nil)
    }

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
}
