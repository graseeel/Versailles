import Foundation
import Testing
#if canImport(VersaillesMac)
@testable import VersaillesMac
#elseif canImport(VersaillesLinux)
@testable import VersaillesLinux
#else
@testable import VersaillesWindows
#endif

/// The reference is noise that comes and goes, as music does; the "voice" is another one, with its own rhythm.
@Suite("Audio: a voice in the room or the loudspeaker's")
struct VoiceEvidenceTests {
    private static let block = EchoCanceller.blockSize
    private static let first: UInt64 = 5_000_000_000

    private struct Noise {
        private var state: UInt64
        init(_ seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
        mutating func next() -> Float {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Float(state >> 40) / Float(1 << 23) - 1
        }
    }

    private static func noise(_ blocks: Int, seed: UInt64) -> [Float] {
        var noise = Noise(seed)
        return (0..<(blocks * block)).map { _ in noise.next() * 0.1 }
    }

    /// When block `index` ends, and a word that starts in it.
    private static func word(_ index: Int) -> UInt64 { first + UInt64(Double(index) * 16e6) + 8_000_000 }

    private let reference = noise(200, seed: 1)
    private let voice = noise(200, seed: 2)

    /// 200 blocks out of the canceller, all sent.
    private func evidence(
        rest: [Float]? = nil, loudness: (Int) -> Float = { _ in 18 }, follows: Bool = false,
        hasReference: (Int) -> Bool = { _ in true }, isKnown: Bool = true, sent: Int = 200, gapAt: Int? = nil
    ) -> VoiceEvidence {
        let evidence = VoiceEvidence(), rest = rest ?? voice
        for index in 0..<200 {
            let range = index * Self.block..<(index + 1) * Self.block
            let played = Array(reference[range])
            evidence.add(rest: Array(rest[range]), reference: hasReference(index) ? (played, played) : nil,
                         voice: .init(loudness: loudness(index), restSwing: 90, referenceSwing: 90,
                                      commonSwing: follows ? 60 : index.isMultiple(of: 2) ? 5 : -5),
                         isKnown: isKnown)
        }
        for index in 0..<sent {
            let late = gapAt.map { index >= $0 ? 0.5e9 : 0 } ?? 0
            evidence.sent(1, endingAt: Double(Self.first) + Double(index + 1) * 16e6 + late)
        }
        return evidence
    }

    private let words = [60, 72, 90, 101, 115].map(word)

    @Test func aVoiceOfItsOwnIsInTheRoom() throws {
        let reading = evidence().reading(ofWordsAt: words)
        #expect(reading.origin == .room)
        #expect(try #require(reading.margin) > 0)
        #expect(try #require(reading.rhythm) < VoiceEvidence.rhythm)
    }

    /// The first words were heard by the microphone that waited for the name, and the last ones by the request's.
    @Test("words over the change of microphone are judged together", arguments: [false, true])
    func wordsOverTheChange(isTheLoudspeaker: Bool) {
        let whole = isTheLoudspeaker ? { () -> [Float] in
            [Float](repeating: 0, count: 752) + reference.dropLast(752)
        }() : voice
        func part(_ range: Range<Int>) -> VoiceEvidence {
            let evidence = VoiceEvidence()
            for index in range {
                let samples = index * Self.block..<(index + 1) * Self.block
                let played = Array(reference[samples])
                evidence.add(rest: Array(whole[samples]), reference: (played, played),
                             voice: .init(loudness: 18, restSwing: 90, referenceSwing: 90, commonSwing: index.isMultiple(of: 2) ? 5 : -5),
                             isKnown: true)
                evidence.sent(1, endingAt: Double(Self.first) + Double(index + 1) * 16e6)
            }
            return evidence
        }
        let before = part(0..<100), after = part(95..<200)
        #expect(after.reading(ofWordsAt: words).origin == .unknown, "alone it did not hear them all")
        #expect(after.reading(ofWordsAt: words, after: before).origin == (isTheLoudspeaker ? .loudspeaker : .room))
        #expect(part(130..<200).reading(ofWordsAt: words, after: before).origin == .unknown, "a hole in between")
        let own = [140, 152, 165].map(Self.word)
        #expect(after.reading(ofWordsAt: own, after: before) == after.reading(ofWordsAt: own))
    }

    @Test("the reference some milliseconds later is the loudspeaker, however loud", arguments: [20, 752, 2_400, 4_700])
    func aCopyIsTheLoudspeaker(delay: Int) {
        let echo = reference.indices.map { $0 >= delay ? reference[$0 - delay] * 0.5 : 0 }
        #expect(evidence(rest: echo).reading(ofWordsAt: words).origin == .loudspeaker)
        // Half hidden under something else.
        let covered = echo.indices.map { echo[$0] + voice[$0] * 0.5 }
        #expect(evidence(rest: covered).reading(ofWordsAt: words).origin == .loudspeaker)
    }

    @Test func theRhythmOfTheReferenceIsTheLoudspeaker() {
        #expect(evidence(follows: true).reading(ofWordsAt: words).origin == .loudspeaker)
    }

    @Test("one quiet word is enough: a video goes on with what the person started", arguments: [[60, 72], [90, 101]])
    func everyWordCounts(quiet: [Int]) {
        let evidence = evidence(loudness: { block in quiet.contains { abs(block - $0) < 12 } ? 3 : 18 })
        #expect(evidence.reading(ofWordsAt: words).origin == .loudspeaker)
        let others = quiet == [60, 72] ? [90, 101, 115] : [60, 72, 84]
        #expect(evidence.reading(ofWordsAt: others.map(Self.word)).origin == .room)
    }

    @Test func aPauseBetweenWordsIsNotJudged() {
        let evidence = evidence(loudness: { (75..<115).contains($0) ? 1 : 18 })
        #expect(evidence.reading(ofWordsAt: [50, 60, 118, 130, 142].map(Self.word)).origin == .room)
    }

    /// A recognizer places the first word up to 0.4 s early, and the end of the last one in the silence after it.
    @Test func theSilenceARecognizerTakesForAWordDoesNotCount() {
        let evidence = evidence(loudness: { (60..<104).contains($0) ? 18 : 1 })
        #expect(evidence.reading(ofWordsAt: [38, 74, 90, 116].map(Self.word)).origin == .room)
        #expect(evidence.reading(ofWordsAt: [60, 74, 90, 108, 125].map(Self.word)).origin == .loudspeaker, "a word nobody near said")
    }

    /// A loud vowel over it, a thousand times stronger, hides nothing.
    @Test func aFaintCopyUnderALoudVowelIsStillACopy() {
        let rest = reference.indices.map { sample in
            (sample >= 752 ? reference[sample - 752] * 0.01 : 0) + 0.5 * sin(2 * .pi * 250 * Float(sample % 16_000) / 16_000)
        }
        #expect(evidence(rest: rest).reading(ofWordsAt: words).origin == .loudspeaker)
    }

    @Test("what the Mac played around the words is there to be read, in a room not known yet too", arguments: [true, false])
    func whatWasPlayed(isKnown: Bool) throws {
        let played = try #require(evidence(isKnown: isKnown).played(around: words, lead: 0.32, trail: 0.16))
        let start = (played.start * 1e9 - Double(Self.first)) / 16e6
        #expect(abs(start - 40) <= 1)
        #expect(abs(played.samples.count / Self.block - 86) <= 2)
        let from = Int(start.rounded()) * Self.block
        #expect(Array(played.samples.prefix(1_000)) == Array(reference[from..<from + 1_000]), "the same on both sides: their mean")
        let edge = try #require(evidence().played(around: [3, 20].map(Self.word), lead: 5, trail: 0))
        #expect(abs(edge.start * 1e9 - Double(Self.first)) < 16e6, "from the first one there is")
    }

    @Test func whatDidNotComeIsNotRead() {
        #expect(evidence().played(around: [], lead: 1, trail: 1) == nil)
        #expect(evidence(hasReference: { $0 % 5 != 0 }).played(around: words, lead: 1, trail: 1) == nil)
        #expect(evidence(hasReference: { !(70..<100).contains($0) }).played(around: words, lead: 1, trail: 1) == nil, "the output changed")
        #expect(evidence(sent: 95).played(around: words, lead: 1, trail: 1) == nil)
        #expect(evidence(gapAt: 85).played(around: words, lead: 1, trail: 1) == nil)
        #expect(evidence().played(around: [Self.first - 1_000_000_000] + words, lead: 1, trail: 1) == nil)
        let zeros = VoiceEvidence(), silence = [Float](repeating: 0, count: Self.block)
        for index in 0..<200 {
            zeros.add(rest: silence, reference: (silence, silence), voice: .init(), isKnown: true, playsNothing: false)
            zeros.sent(1, endingAt: Double(Self.first) + Double(index + 1) * 16e6)
        }
        #expect(zeros.played(around: words, lead: 1, trail: 1) == nil, "a capture nobody allowed gives zeros")
    }

    @Test("without what it takes to tell, it does not tell")
    func unknown() {
        #expect(evidence().reading(ofWordsAt: []) == .unknown)
        #expect(evidence(isKnown: false).reading(ofWordsAt: words) == .unknown, "a room not known yet")
        #expect(evidence(hasReference: { $0 % 5 != 0 }).reading(ofWordsAt: words) == .unknown)
        #expect(evidence(hasReference: { $0 != 80 }).reading(ofWordsAt: words).origin == .room, "one block is no loss")
        #expect(evidence(sent: 95).reading(ofWordsAt: words) == .unknown, "the last word did not go out yet")
        #expect(evidence(gapAt: 85).reading(ofWordsAt: words) == .unknown, "audio is missing in the middle")
        #expect(evidence().reading(ofWordsAt: [Self.first - 1_000_000_000] + words) == .unknown, "from before it listened")
        #expect(evidence().reading(ofWordsAt: words + [400, 412].map(Self.word)) == .unknown)
        let cleared = evidence()
        cleared.clear()
        #expect(cleared.reading(ofWordsAt: words) == .unknown)
    }

    // MARK: An output that plays nothing

    private func quiet(from: Int = 0, to: Int = 200, gapAt: Int? = nil) -> VoiceEvidence {
        let evidence = VoiceEvidence(), nothing = [Float](repeating: 0, count: Self.block)
        for index in 0..<200 {
            let range = index * Self.block..<(index + 1) * Self.block
            evidence.add(rest: Array(voice[range]), reference: (nothing, nothing), voice: .init(), isKnown: false,
                         playsNothing: (from..<to).contains(index))
            let late = gapAt.map { index >= $0 ? 0.5e9 : 0 } ?? 0
            evidence.sent(1, endingAt: Double(Self.first) + Double(index + 1) * 16e6 + late)
        }
        return evidence
    }

    @Test("nothing played from a little before the words to their end: silence, even in a room nobody knows")
    func silence() {
        #expect(quiet().reading(ofWordsAt: words) == .init(origin: .silence))
        #expect(quiet(from: 35, to: 135).reading(ofWordsAt: words).origin == .silence)
        #expect(quiet(from: 40).reading(ofWordsAt: words) == .unknown, "the echo of what was playing may be in them")
        #expect(quiet(to: 125).reading(ofWordsAt: words) == .unknown, "it began again, and a word may be marked early")
        #expect(quiet(gapAt: 80).reading(ofWordsAt: words) == .unknown)
        #expect(quiet().reading(ofWordsAt: [10, 22, 34].map(Self.word)) == .unknown, "nobody knows what was before")
        #expect(evidence().reading(ofWordsAt: words).origin == .room, "music is not silence")
    }

    // MARK: What is kept at rest

    @Test func atRestOnlyTheLastMomentIsKept() {
        let evidence = VoiceEvidence(keepsAudio: false)
        func hear(_ blocks: Range<Int>) {
            for index in blocks {
                let range = index * Self.block..<(index + 1) * Self.block, played = Array(reference[range])
                evidence.add(rest: Array(voice[range]), reference: (played, played), voice: .init(loudness: 18, restSwing: 90, referenceSwing: 90,
                             commonSwing: index.isMultiple(of: 2) ? 5 : -5), isKnown: true)
                evidence.sent(1, endingAt: Double(Self.first) + Double(index + 1) * 16e6)
            }
        }
        hear(0..<130)
        #expect(evidence.reading(ofWordsAt: words) == .unknown)
        evidence.clear()
        evidence.keepsAudio(true)
        hear(0..<150)
        #expect(evidence.reading(ofWordsAt: words).origin == .room, "the window is open")
        evidence.keepsAudio(false)
        #expect(evidence.reading(ofWordsAt: words).origin == .room, "the last words are asked for after it closes")
        for _ in 0..<4 { hear(150..<200) }
        #expect(evidence.reading(ofWordsAt: words) == .unknown, "and then it is gone")
    }

    @Test func theLastBlocksAreACopyOrNot() {
        let echo = reference.indices.map { $0 >= 752 ? reference[$0 - 752] * 0.5 : 0 }
        #expect(evidence(rest: echo).copy(inLast: NearbyVoice.looked) >= NearbyVoice.clearCopy)
        #expect(evidence().copy(inLast: NearbyVoice.looked) < NearbyVoice.clearCopy)
        #expect(VoiceEvidence().copy(inLast: NearbyVoice.looked) == 0)
    }

    @Test func itKeepsNoMoreThanItNeeds() {
        let evidence = VoiceEvidence(), sound = [Float](repeating: 0.01, count: Self.block)
        for index in 0..<4_000 {
            evidence.add(rest: sound, reference: (sound, sound), voice: .init(loudness: 18), isKnown: true)
            evidence.sent(1, endingAt: Double(Self.first) + Double(index + 1) * 16e6)
        }
        #expect(evidence.reading(ofWordsAt: [100, 112].map(Self.word)) == .unknown, "a minute ago")
        #expect(evidence.reading(ofWordsAt: [3_900, 3_912].map(Self.word)) != .unknown)
    }

    // MARK: With the canceller

    /// Somebody speaks from 4 s to 5 s, in the room or out of the loudspeaker; the room may change just before it.
    private func heard(inTheRoom: Bool, roomChanges: Bool) -> VoiceEvidence.Reading {
        let blocks = 375, count = blocks * Self.block
        var noise = Noise(7)
        let spoken: (Int) -> Float = { sample in
            let t = Float(sample) / 16_000
            guard t >= 4, t < 5 else { return 0 }
            let syllable = 0.2 + max(0, sin(2 * .pi * 3.3 * t))
            return (1...24).reduce(0) { $0 + 0.012 * syllable * sin(2 * .pi * (150 + 20 * sin(3 * t)) * Float($1) * t + Float($1 * $1)) }
        }
        var played = [Float](repeating: 0, count: count), smooth: Float = 0
        for sample in 0..<count {
            smooth = 0.6 * smooth + 0.4 * noise.next()
            played[sample] = smooth * 0.2 * (1 + 0.7 * sin(Float(sample) / 5_300)) * (sample < 64_000 ? 1 : 0.3)
            if !inTheRoom { played[sample] += spoken(sample) }
        }
        var paths = [(at: 752, size: Float(0.5))], others = [(at: 790, size: Float(-0.9))]
        for step in 1..<50 {
            paths.append((752 + step * 29, 0.2 * exp(-Float(step) / 14) * noise.next()))
            others.append((790 + step * 31, 0.4 * exp(-Float(step) / 14) * noise.next()))
        }
        var microphone = [Float](repeating: 0, count: count)
        for sample in 0..<count {
            for path in roomChanges && sample > 66_000 ? others : paths where sample >= path.at {
                microphone[sample] += path.size * played[sample - path.at]
            }
            microphone[sample] += 0.0005 * noise.next() + (inTheRoom ? spoken(sample) : 0)
        }
        let evidence = VoiceEvidence()
        let speech = CleanSpeech(room: EchoRoom(EchoCanceller()), rehearses: false, evidence: evidence)
        var sent = 0
        for index in 0..<blocks {
            let range = index * Self.block..<(index + 1) * Self.block, reference = Array(played[range])
            sent += speech.take(.init(microphone: Array(microphone[range]), reference: (reference, reference), volume: 1)).count
        }
        evidence.sent(sent, endingAt: Double(Self.first) + Double(sent) * 16e6)
        // The echo comes 47 ms after what was played.
        return evidence.reading(ofWordsAt: [4.1, 4.3, 4.5, 4.7, 4.95].map { Self.first + UInt64($0 * 1e9) })
    }

    @Test func somebodySpeaksOverTheMusic() {
        #expect(heard(inTheRoom: true, roomChanges: false).origin == .room)
    }

    @Test("the loudspeaker speaks, in a room the canceller knows and in one that just changed", arguments: [false, true])
    func theLoudspeakerSpeaks(roomChanges: Bool) {
        #expect(heard(inTheRoom: false, roomChanges: roomChanges).origin == .loudspeaker)
    }

    /// Left and right opposite: the middle of the two is silence.
    @Test func aVoiceInOppositeChannelsIsStillRead() throws {
        let evidence = VoiceEvidence(), block = EchoCanceller.blockSize
        for index in 0..<200 {
            let left = (0..<block).map { FakeMusicMac.music(index * block + $0) }
            evidence.add(rest: left, reference: (left, left.map { -$0 }), voice: .init(), isKnown: true)
            evidence.sent(1, endingAt: 1e12 + Double(index + 1) * 16e6)
        }
        let times = [80, 100, 120].map { UInt64(1e12 + Double($0) * 16e6) }
        let played = try #require(evidence.played(around: times, lead: 0.3, trail: 0.3))
        #expect(played.samples.contains { abs($0) > 0.2 })
    }

    /// The video stopped 1 s ago: AirPlay is still playing it.
    @Test("silence is only known once the late sound is over", arguments: [(true, 1.0, VoiceOrigin.silence), (false, 1, .unknown), (false, 3.2, .silence)])
    func silenceAfterLateSound(knowsTheDelay: Bool, silence: Double, origin: VoiceOrigin) {
        let evidence = VoiceEvidence(), block = EchoCanceller.blockSize, played = (0..<block).map { FakeMusicMac.music($0) }
        let nothing = [Float](repeating: 0, count: block), quiet = Int(silence / 0.016), words = 60
        for index in 0..<(100 + quiet + words) {
            let plays = index < 100
            evidence.add(rest: played, reference: plays ? (played, played) : (nothing, nothing), voice: .init(), isKnown: false,
                         playsNothing: !plays, knowsTheDelay: knowsTheDelay)
            evidence.sent(1, endingAt: 1e12 + Double(index + 1) * 16e6)
        }
        let times = [0, 20, 40].map { UInt64(1e12 + Double(100 + quiet + $0) * 16e6) }
        #expect(evidence.reading(ofWordsAt: times).origin == origin)
    }

    /// The echo of what was played, under a voice of somebody near.
    @Test("how late the sound comes out is found in the words themselves", arguments: [0.4, 0.8, 1.5, 2, 3], [true, false])
    func theDelay(seconds: Double, knowsTheRoom: Bool) throws {
        let block = EchoCanceller.blockSize, late = Int(seconds * 16_000)
        func evidence(echo: Float) -> VoiceEvidence {
            let evidence = VoiceEvidence()
            for index in 0..<300 {
                let samples = index * block..<(index + 1) * block, played = samples.map { FakeMusicMac.music($0) }
                let rest = samples.map { echo * FakeMusicMac.music($0 - late) + 0.5 * FakeMusicMac.music($0 + 9_000_000) }
                evidence.add(rest: rest, reference: (played, played), voice: .init(), isKnown: knowsTheRoom, knowsTheDelay: false)
                evidence.sent(1, endingAt: 1e12 + Double(index + 1) * 16e6)
            }
            return evidence
        }
        let times = [220, 240, 260].map { UInt64(1e12 + Double($0) * 16e6) }
        let found = try #require(evidence(echo: 0.3).delay(ofWordsAt: times))
        #expect(abs(try #require(found.seconds) - seconds) < 0.001)
        #expect(abs(found.rhythm) < 0.4, "noise of the same level all along has no rhythm")
        let notHeard = try #require(evidence(echo: 0).delay(ofWordsAt: times))
        #expect(notHeard.seconds == nil && notHeard.rhythm == 0)
        #expect(VoiceEvidence().delay(ofWordsAt: times) == nil, "there is nothing to look in")
    }

    @Test("words nobody played are of somebody only when they do not follow what played, one word less than a sentence", arguments: [
        (0.3 as Float?, true, 3, true), (0.5, true, 3, false), (0.5, false, 3, true), (0.8, false, 3, false),
        (0.3, false, 1, true), (0.5, false, 1, false), (0.5, true, 1, false), (nil, true, 3, false), (nil, false, 1, false),
    ])
    func whoFollowsWhatPlayed(rhythm: Float?, knowsTheDelay: Bool, words: Int, isSomebody: Bool) {
        #expect(VoiceEvidence.isSomebody(rhythm: rhythm, knowsTheDelay: knowsTheDelay, words: words) == isSomebody)
    }
}
