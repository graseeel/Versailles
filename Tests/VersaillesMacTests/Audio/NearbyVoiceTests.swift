import Testing
#if canImport(VersaillesMac)
@testable import VersaillesMac
#elseif canImport(VersaillesLinux)
@testable import VersaillesLinux
#else
@testable import VersaillesWindows
#endif

@Suite("Audio: somebody near the Mac, or what was left of a song")
struct NearbyVoiceTests {
    /// Blocks heard until somebody is near, out of 60, and how many times the copy was asked for.
    private func heard(loudness: (Int) -> Float = { _ in 18 }, copy: (Int) -> Float) -> (after: Int?, asked: Int) {
        var nearby = NearbyVoice(), asked = 0, after: Int?
        for block in 0..<60 {
            nearby.hear(loudness: loudness(block)) { defer { asked += 1 }; return copy(asked) }
            if nearby.isNear, after == nil { after = block + 1 }
        }
        return (after, asked)
    }

    @Test func aVoiceIsNoticedAtOnce() {
        let voice = heard { _ in 13 }
        #expect((voice.after ?? .max) <= 4 && voice.asked == 1, "once known, the copy is not asked for again")
    }

    @Test func aCopyIsNeverSomebody() {
        #expect(heard { _ in 22 }.after == nil)
        #expect(heard { $0 % 2 == 0 ? 25 : 16 }.after != nil, "not twice in a row is a doubt")
    }

    @Test("in doubt it is somebody, less than two tenths of a second later")
    func doubt() {
        #expect((heard { _ in 16.5 }.after ?? .max) <= 9)
        #expect((heard { $0 == 0 ? 20 : 16.5 }.after ?? .max) <= 9)
    }

    @Test func aPersonWhoSpeaksOverWhatWasLeftIsHeard() {
        #expect((heard { $0 < 5 ? 24 : 13 }.after ?? .max) <= 30)
    }

    @Test func faintOrShortIsNobody() {
        let faint = heard(loudness: { _ in 9.9 }) { _ in 0 }
        #expect(faint.after == nil && faint.asked == 0, "and it costs nothing")
        #expect(heard(loudness: { $0 % 20 < 2 ? 18 : 2 }) { _ in 0 }.after == nil, "clicks")
    }

    @Test func aWordHasGapsAndASentenceEnds() {
        var nearby = NearbyVoice()
        for _ in 0..<5 { nearby.hear(loudness: 18) { 13 } }
        for _ in 0..<11 { nearby.hear(loudness: 1) { 0 } }
        #expect(nearby.isNear)
        nearby.hear(loudness: 1) { 0 }
        #expect(!nearby.isNear)
    }
}
