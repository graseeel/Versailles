import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

@Suite("Where the person pauses, by the level of the microphone")
struct SpeechPauseDetectorTests {
    private static let rate = 4_000

    /// Audio as loud as each of `levels`, 20 ms each, in chunks of `step` ms.
    private static func chunks(_ levels: [Float], step: Int = 100) -> [(at: Int, chunk: AudioChunk)] {
        let samples = levels.flatMap { level in (0..<rate / 50).map { $0.isMultiple(of: 2) ? level : -level } }
        let size = rate * step / 1_000
        return stride(from: 0, to: samples.count - size + 1, by: size).map { first in
            let data = samples[first..<first + size].withUnsafeBytes { Data($0) }, at = (first + size) * 1_000 / rate
            return (at, AudioChunk(format: AudioFormat(sampleRate: Double(rate), channelCount: 1, encoding: .pcmFloat32), data: data,
                                   hostTimeNanos: UInt64(at) * 1_000_000))
        }
    }

    private static func levels(_ recording: SpeechLevels) -> [Float] {
        recording.levels.unicodeScalars.map { pow(10, -Float($0.value - 33) / 20) }
    }

    private static func ms(_ level: Float, _ duration: Int) -> [Float] { Array(repeating: level, count: duration / 20) }

    private func changes(_ levels: [Float], step: Int = 100) -> [(at: Int, change: SpeechPauseDetector.Change)] {
        var detector = SpeechPauseDetector()
        return Self.chunks(levels, step: step).flatMap { at, chunk in detector.hear(chunk).map { (at, $0) } }
    }

    // MARK: People

    @Test("the end of what somebody said is a pause, soon and for good", arguments: SpeechLevels.clear, [10, 100])
    func theEnd(recording: SpeechLevels, step: Int) throws {
        let last = try #require(changes(Self.levels(recording), step: step).last)
        #expect(last.change == .paused)
        #expect((-100...400).contains(last.at - recording.lastWord), "\(last.at - recording.lastWord) ms after the last word")
    }

    @Test("the size of the chunks changes nothing: a microphone hands over from 10 to 400 ms", arguments: SpeechLevels.clear)
    func anyChunk(recording: SpeechLevels) {
        let levels = Self.levels(recording), whole = levels.count / 20 * 20, small = changes(Array(levels[..<whole]), step: 10)
        #expect(changes(Array(levels[..<whole]), step: 400).map(\.change) == small.map(\.change))
        #expect(!small.isEmpty)
    }

    /// Not with the fan nor the music: in these last 0.8 s they are too close to the voice.
    @Test("whoever is speaking as the microphone opens is heard too", arguments: SpeechLevels.clear.prefix(5))
    func alreadySpeaking(recording: SpeechLevels) throws {
        let last = try #require(changes(Array(Self.levels(recording)[(recording.lastWord / 20 - 40)...])).last)
        #expect(last.change == .paused)
    }

    @Test("a stop in the middle of a sentence is a pause, and going on ends it", arguments: SpeechLevels.clear)
    func theMiddle(recording: SpeechLevels) {
        let changes = changes(Self.levels(recording))
        #expect(changes.first.map { $0.at > recording.pauses[0].lowerBound } == true, "none as the voice begins")
        for pause in recording.pauses {
            let paused = changes.first { $0.change == .paused && $0.at > pause.lowerBound }
            #expect(paused.map { $0.at <= pause.upperBound + 100 } == true, "\(pause)")
            let resumed = changes.first { $0.change == .resumed && $0.at > pause.lowerBound + 200 }
            #expect(resumed.map { (pause.upperBound...pause.upperBound + 350).contains($0.at) } == true, "\(pause)")
        }
    }

    @Test("with a fan almost as loud as the voice it does not guess")
    func aLoudFan() {
        #expect(changes(Self.levels(.loudFan)).isEmpty)
    }

    /// The fan and the music are left out: they fill the dips, and the end takes up to a second to be told.
    @Test("after a long dictation with no stop, longer than what it remembers, the end is still a pause", arguments: SpeechLevels.clear.prefix(5))
    func aLongDictation(recording: SpeechLevels) throws {
        let levels = Self.levels(recording), end = recording.lastWord / 20
        // From its last stop to its end, again and again: nobody holds one level, and the dips inside the words stay close to the room.
        let sentence = levels[(recording.pauses.map { $0.upperBound / 20 }.max() ?? 0)..<end]
        let dictation = Array(levels[..<30]) + Array(repeating: sentence, count: 1_000 / sentence.count + 1).joined()
        let last = try #require(changes(dictation + Array(levels[end...])).last)
        #expect(last.change == .paused)
        #expect((-300...500).contains(last.at - dictation.count * 20), "\(last.at - dictation.count * 20) ms after the end")
    }

    // MARK: Sounds

    private static let room: Float = 0.001, voice: Float = 0.05
    private static let said = ms(room, 600) + ms(voice, 600)

    @Test("the silence before a t or in an s is inside the word", arguments: [60, 100, 160])
    func insideAWord(gap: Int) {
        #expect(changes(Self.said + Self.ms(Self.room, gap) + Self.ms(Self.voice, 400), step: 20).isEmpty)
    }

    @Test("silence, a key and a click before anybody speaks are no pause")
    func beforeTheVoice() {
        #expect(changes(Self.ms(Self.room, 3_000)).isEmpty)
        #expect(changes(Self.ms(Self.room, 600) + Self.ms(Self.voice, 60) + Self.ms(Self.room, 2_000)).isEmpty)
    }

    @Test("a chair or a breath before the first word is no pause once the voice comes")
    func soundsBeforeTheVoice() {
        for noise in [100, 200, 400] {
            let before = Self.ms(Self.room, 600) + Self.ms(0.005, noise) + Self.ms(Self.room, 2_000)
            #expect(changes(before + Self.ms(Self.voice, 600) + Self.ms(Self.room, 600), step: 20).map(\.change) == [.paused])
        }
    }

    @Test("a key or a breath in a pause is not the person going on")
    func soundsInAPause() {
        for sound in [Self.ms(Self.voice, 60), Self.ms(0.003, 500)] {
            #expect(changes(Self.said + Self.ms(Self.room, 400) + sound + Self.ms(Self.room, 600)).map(\.change) == [.paused])
        }
    }

    @Test("a microphone that opens in digital silence says nothing of the room")
    func aMicrophoneStillOpening() {
        let changes = changes(Self.ms(0, 600) + Self.ms(0.005, 600) + Self.ms(Self.voice, 600) + Self.ms(0.005, 600))
        #expect(changes.map(\.change) == [.paused])
    }

    @Test("a filter that closes the microphone between words is a quiet room")
    func aFilterThatCloses() {
        let changes = changes(Self.ms(Self.voice, 600) + Self.ms(0, 600) + Self.ms(Self.voice, 600) + Self.ms(0, 600))
        #expect(changes.map(\.change) == [.paused, .resumed, .paused])
    }

    @Test("a loud click is not how loud the person is")
    func aLoudClick() {
        let word = Self.ms(0.03, 600), room = Self.ms(0.003, 600)
        #expect(changes(room + Self.ms(1, 20) + room + word + room + word + room).map(\.change) == [.paused, .resumed, .paused])
    }

    @Test("a bang is forgotten with the sound around it: it is not how loud the person is from then on")
    func aBang() {
        let word = Self.ms(0.02, 600), room = Self.ms(0.003, 600)
        let changes = changes(Self.ms(1, 60) + Self.ms(0.003, 10_000) + word + room + word + room)
        #expect(changes.map(\.change) == [.paused, .resumed, .paused])
        // Nor with somebody speaking all along.
        let speaking = self.changes(Self.ms(1, 60) + Array(repeating: room + word, count: 12).flatMap { $0 } + room)
        #expect(speaking.suffix(3).map(\.change) == [.paused, .resumed, .paused])
        // Nor what a small noise is measured by, with nobody speaking.
        #expect(self.changes(Self.ms(0.2, 60) + Self.ms(Self.room, 11_000) + Self.ms(0.005, 600) + Self.ms(Self.room, 600)).isEmpty)
    }

    @Test("a silence longer than what it remembers is still one pause, and a small noise in it is not the person")
    func aLongSilence() {
        let silence = Self.ms(Self.room, 12_000)
        #expect(changes(Self.said + silence + Self.ms(0.003, 400) + silence).map(\.change) == [.paused])
        // Something louder is, and the silence after it is a pause again.
        #expect(changes(Self.said + silence + Self.ms(0.005, 400) + silence).map(\.change) == [.paused, .resumed, .paused])
    }

    @Test("the room of a while ago is forgotten: a fan switched on is the room now")
    func aFanSwitchedOn() {
        let word = Self.ms(0.2, 600), fan = Self.ms(0.01, 600)
        let changes = changes(Self.ms(Self.room, 5_000) + Array(repeating: word + fan, count: 20).flatMap { $0 })
        #expect(changes.suffix(10).map(\.change) == Array(repeating: [.resumed, .paused], count: 5).flatMap { $0 })
    }

    @Test("sound that covers the voice ends the pause it cannot see any more")
    func theRoomGetsLoud() {
        let changes = changes(Self.said + Self.ms(Self.room, 400) + Self.ms(0.04, 20_000))
        #expect(changes.map(\.change) == [.paused, .resumed])
    }

    @Test("a room that slowly covers the voice, with no sound above the line, ends the pause too")
    func theLineIsLost() {
        let changes = changes(Self.ms(0.004, 600) + Self.ms(0.05, 600) + Self.ms(0.004, 400) + Self.ms(0.0095, 20_000))
        #expect(changes.map(\.change) == [.paused, .resumed])
    }

    @Test("audio that cannot be read changes nothing", arguments: [0, 1, .nan, .infinity, .greatestFiniteMagnitude, -16_000])
    func unreadable(sampleRate: Double) {
        var detector = SpeechPauseDetector()
        for (_, chunk) in Self.chunks(Self.said + Self.ms(Self.room, 400)) { _ = detector.hear(chunk) }
        for channels in [-1, 0, 1, .max] {
            let format = AudioFormat(sampleRate: sampleRate, channelCount: channels, encoding: .pcmInt16)
            #expect(detector.hear(AudioChunk(format: format, data: Data(repeating: 1, count: 6_401), hostTimeNanos: 1)).isEmpty)
        }
        #expect(detector.hear(AudioChunk(format: Self.chunks(Self.said)[0].chunk.format, data: Data(), hostTimeNanos: 1)).isEmpty)
        #expect(detector.isPaused)
    }
}
