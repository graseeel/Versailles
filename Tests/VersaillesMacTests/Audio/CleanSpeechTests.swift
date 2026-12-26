import Foundation
import Testing
#if canImport(VersaillesMac)
@testable import VersaillesMac
#elseif canImport(VersaillesLinux)
@testable import VersaillesLinux
#else
@testable import VersaillesWindows
#endif

/// Needs 40 blocks of music to find the room. Until then it takes nothing out and says nobody speaks, as the real one
/// does; after, it notices a voice only at its third block.
private final class LearningCanceller: EchoCancelling, @unchecked Sendable {
    static let needs = 40
    var learned = 0
    var room: Float = 0.5
    var factors: [Float] = []
    var silentInARow = 0
    var longestSilence = 0
    private var loud = 0

    func process(microphone: UnsafePointer<Float>, left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                 output: UnsafeMutablePointer<Float>) -> EchoCanceller.Report {
        let count = EchoCanceller.blockSize
        let hasMusic = (0..<count).contains { left[$0] != 0 }
        silentInARow = hasMusic ? 0 : silentInARow + 1
        longestSilence = max(longestSilence, silentInARow)
        if hasMusic { learned += 1 }
        let knows = learned > Self.needs
        for index in 0..<count { output[index] = microphone[index] - (knows ? room * left[index] : 0) }
        let isLoud = knows && (0..<count).contains { abs(output[$0]) > 0.04 }
        loud = isLoud ? loud + 1 : 0
        return .init(remaining: 0, echo: knows ? 0.1 : 0, personSpeaking: loud >= 3, voice: .init(loudness: isLoud ? 18 : 0))
    }
    var unheard = 0
    func playedUnheard(left: UnsafePointer<Float>, right: UnsafePointer<Float>) { unheard += 1 }
    func outputGainChanged(by factor: Float) {
        factors.append(factor)
        room *= factor
    }
    func reset() {
        learned = 0
        room = 0.5
        loud = 0
    }
}

@Suite("Audio: the start of what the person says over music")
struct CleanSpeechTests {
    private let canceller = LearningCanceller()

    private func music(_ block: Int) -> [Float] {
        (0..<EchoCanceller.blockSize).map { FakeMusicMac.music(block * EchoCanceller.blockSize + $0) }
    }
    /// Different at every block, so that one lost or out of order shows.
    private func voice(_ block: Int) -> Float { 0.05 + Float(block) * 0.0005 }

    private func block(_ index: Int, speaking: Bool, volume: Float = 1) -> CleanSpeech.Block {
        let music = music(index)
        let voice = speaking ? voice(index) : 0
        return .init(microphone: music.map { $0 * 0.5 * volume + voice }, reference: (music, music), volume: volume)
    }
    private func isVoice(_ ready: CleanSpeech.Ready, _ index: Int) -> Bool {
        ready.samples.allSatisfy { abs($0 - voice(index)) < 1e-4 }
    }

    /// A room that already heard two seconds of music.
    private func knownRoom() -> EchoRoom {
        let room = EchoRoom(canceller)
        let speech = CleanSpeech(room: room, rehearses: false)
        for index in 0..<125 { _ = speech.take(block(index, speaking: false)) }
        return room
    }

    @Test func inARoomNotKnownTheSpeechIsCleanFromItsFirstBlock() {
        let speech = CleanSpeech(room: EchoRoom(canceller), rehearses: true)
        var out: [CleanSpeech.Ready] = []
        for index in 0..<49 { out += speech.take(block(index, speaking: true)) }
        #expect(out.isEmpty && speech.waiting == 49)
        out += speech.take(block(49, speaking: true))
        #expect(out.count == 46, "all at once, but the ones that look ahead")
        #expect(canceller.longestSilence == 34, "the past is emptied before the second time")
        for index in 50..<200 {
            out += speech.take(block(index, speaking: true))
            #expect(speech.waiting == CleanSpeech.ahead)
        }
        out += speech.finish()
        #expect(out.count == 200 && speech.waiting == 0)
        #expect(out.enumerated().allSatisfy { isVoice($1, $0) }, "nothing lowered, nothing lost, in order")
        #expect(speech.rehearsed == 50)
    }

    @Test(arguments: [1, 12, 45]) func closedBeforeTheRehearsalIsFullItGivesEverythingBack(count: Int) {
        let speech = CleanSpeech(room: EchoRoom(canceller), rehearses: true)
        var out: [CleanSpeech.Ready] = []
        for index in 0..<count { out += speech.take(block(index, speaking: true)) }
        #expect(out.isEmpty)
        out = speech.finish()
        #expect(out.count == count && speech.waiting == 0)
        // Too short to learn, it goes out with the music and at its full level.
        for (index, ready) in out.enumerated() {
            let expected = count > LearningCanceller.needs ? [Float](repeating: voice(index), count: 256)
                : block(index, speaking: true).microphone
            #expect(zip(ready.samples, expected).allSatisfy { abs($0 - $1) < 1e-4 })
        }
    }

    @Test func inAKnownRoomItOnlyLooksAheadAndTheFirstBlocksOfAVoiceAreWhole() {
        let speech = CleanSpeech(room: knownRoom(), rehearses: true)
        canceller.room = 0.4 // Something is always left.
        var out: [CleanSpeech.Ready] = []
        for index in 0..<40 {
            out += speech.take(block(index, speaking: index >= 20))
            #expect(out.count == max(0, index + 1 - CleanSpeech.ahead), "64 ms and no more")
        }
        out += speech.finish()
        #expect(speech.rehearsed == 0 && out.count == 40)
        #expect(out[2..<18].allSatisfy { $0.isMusicAlone && CleanSpeech.rms($0.samples) < 0.0075 })
        for index in 20..<40 { #expect(!out[index].isMusicAlone && CleanSpeech.rms(out[index].samples) == out[index].after) }
    }

    @Test func nothingIsLoweredUntilTheRoomIsKnownAndAgainAfterForgetting() {
        let room = EchoRoom(canceller)
        for _ in 0..<2 {
            let speech = CleanSpeech(room: room, rehearses: false)
            var out: [CleanSpeech.Ready] = []
            for index in 0..<130 { out += speech.take(block(index, speaking: false)) }
            out += speech.finish()
            #expect(out.firstIndex { $0.isMusicAlone } == EchoRoom.knownAfter)
            #expect(room.isKnown)
            room.forget()
            #expect(!room.isKnown)
        }
    }

    @Test func silenceFromTheMacTeachesNothing() {
        let room = EchoRoom(canceller)
        let speech = CleanSpeech(room: room, rehearses: false)
        let nothing = [Float](repeating: 0, count: 256)
        for _ in 0..<200 { _ = speech.take(.init(microphone: nothing, reference: (nothing, nothing), volume: 1)) }
        #expect(!room.isKnown)
    }

    // MARK: Somebody near

    /// Whether each block may be somebody, in a room that is known.
    private func near(_ blocks: Int, _ block: (Int) -> CleanSpeech.Block) -> [Bool] {
        let speech = CleanSpeech(room: knownRoom(), rehearses: false, evidence: VoiceEvidence(), tellsWhoIsNear: true)
        return ((0..<blocks).flatMap { speech.take(block($0)) } + speech.finish()).map(\.mayBeSomebodyNear)
    }

    @Test func aVoiceOverMusicIsSomebodyAndMusicIsNot() {
        #expect(near(100) { block($0, speaking: false) }.allSatisfy { !$0 })
        let voice = near(100) { block($0, speaking: $0 >= 40) }
        #expect(voice[..<36].allSatisfy { !$0 } && voice[50...].allSatisfy { $0 })
    }

    /// The canceller lost the room, and what is left is as loud as a person.
    @Test func whatIsLeftOfTheMusicIsNotSomebodyHoweverLoud() {
        let speech = CleanSpeech(room: knownRoom(), rehearses: false, evidence: VoiceEvidence(), tellsWhoIsNear: true)
        for index in 0..<30 { _ = speech.take(block(index, speaking: false)) }
        canceller.room = 0.1
        let ready = (30..<150).flatMap { speech.take(block($0, speaking: false)) }
        #expect(ready.contains { $0.after > 0.05 } && ready.allSatisfy { !$0.mayBeSomebodyNear })
    }

    @Test func withNothingToTellByItMayBeSomebody() {
        #expect(near(30) { var block = block($0, speaking: false); block.reference = nil; return block }.allSatisfy { $0 })
        #expect(near(30) { quietBlock($0) }.allSatisfy { $0 }, "nothing plays")
        let unknown = CleanSpeech(room: EchoRoom(canceller), rehearses: false, evidence: VoiceEvidence(), tellsWhoIsNear: true)
        canceller.reset()
        #expect((0..<30).flatMap { unknown.take(block($0, speaking: false)) }.allSatisfy { $0.mayBeSomebodyNear })
    }

    @Test func whatPlayedBetweenTwoListeningsReachesTheCanceller() {
        let speech = CleanSpeech(room: knownRoom(), rehearses: false)
        var first = block(0, speaking: false)
        first.playedBefore = [(first.microphone, first.microphone), (first.microphone, first.microphone)]
        _ = speech.take(first)
        #expect(canceller.unheard == 2)
    }

    // MARK: An output that is open and plays nothing

    private func quietBlock(_ index: Int) -> CleanSpeech.Block {
        let nothing = [Float](repeating: 0, count: 256)
        return .init(microphone: .init(repeating: voice(index), count: 256), reference: (nothing, nothing), volume: 1)
    }

    @Test func aSilentReferenceHoldsTheStartForAMomentOnly() {
        let speech = CleanSpeech(room: EchoRoom(canceller), rehearses: true)
        var out: [CleanSpeech.Ready] = []
        for index in 0..<9 { out += speech.take(quietBlock(index)) }
        #expect(out.isEmpty)
        for index in 9..<30 {
            out += speech.take(quietBlock(index))
            #expect(out.count == index + 1 - CleanSpeech.ahead)
        }
        // Music that starts now is not worth another wait.
        for index in 30..<100 {
            out += speech.take(block(index, speaking: true))
            #expect(speech.waiting == CleanSpeech.ahead)
        }
        out += speech.finish()
        #expect(out.count == 100 && speech.rehearsed == 0)
        #expect(canceller.longestSilence == 30, "each block once, and no emptying of the past")
        #expect(out[..<30].enumerated().allSatisfy { isVoice($1, $0) })
        #expect((30 + LearningCanceller.needs..<100).allSatisfy { isVoice(out[$0], $0) })
    }

    @Test func musicThatStartsWithinThatMomentIsLearnedFrom() {
        let speech = CleanSpeech(room: EchoRoom(canceller), rehearses: true)
        var out: [CleanSpeech.Ready] = []
        for index in 0..<49 { out += speech.take(index < 5 ? quietBlock(index) : block(index, speaking: true)) }
        #expect(out.isEmpty)
        for index in 49..<70 { out += speech.take(block(index, speaking: true)) }
        out += speech.finish()
        #expect(speech.rehearsed == 50 && out.count == 70)
        #expect(out.enumerated().allSatisfy { isVoice($1, $0) })
    }

    @Test func withNoReferenceAtAllItWaitsForTheWholeRehearsalAndNoMore() {
        let speech = CleanSpeech(room: EchoRoom(canceller), rehearses: true)
        var out: [CleanSpeech.Ready] = []
        func alone(_ index: Int) -> CleanSpeech.Block {
            var block = quietBlock(index)
            block.reference = nil
            return block
        }
        for index in 0..<49 { out += speech.take(alone(index)) }
        #expect(out.isEmpty)
        out += speech.take(alone(49))
        #expect(out.count == 46)
        out += speech.take(alone(50))
        out += speech.finish()
        #expect(out.count == 51 && speech.rehearsed == 0)
        #expect(out.enumerated().allSatisfy { isVoice($1, $0) })
    }

    /// The app lowers the music 0.3 s after the shortcut goes down, inside the rehearsal.
    @Test func theVolumeThatChangesWhileItWaitsIsFollowedBothTimes() {
        let speech = CleanSpeech(room: EchoRoom(canceller), rehearses: true)
        func volume(_ index: Int) -> Float { index < 20 ? 1 : index < 22 ? 0.5 : 0.25 }
        var out: [CleanSpeech.Ready] = []
        for index in 0..<60 { out += speech.take(block(index, speaking: true, volume: volume(index))) }
        out += speech.finish()
        #expect(canceller.factors == [0.5, 0.5, 4, 0.5, 0.5], "down, back to the start, and down again")
        #expect(out.count == 60 && out.enumerated().allSatisfy { isVoice($1, $0) })
    }

    @Test func aBlockWithoutReferenceGoesOutAsItIsInItsPlace() {
        let speech = CleanSpeech(room: knownRoom(), rehearses: true)
        var out: [CleanSpeech.Ready] = []
        for index in 0..<20 {
            var block = block(index, speaking: true)
            if index == 10 { block.reference = nil }
            out += speech.take(block)
        }
        out += speech.finish()
        #expect(out.count == 20 && out[10].samples == block(10, speaking: true).microphone)
        #expect(isVoice(out[9], 9) && isVoice(out[11], 11))
    }
}
