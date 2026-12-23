import Foundation
import Testing
import VersaillesPlatform
@testable import VersaillesRuntime

/// Silence is judged by when the words were said, not by when they arrived.
@Suite("A question: the sound of this Mac during its answer")
struct QuietWatchTests {
    private final class Playback: MediaPlaybackProbing, @unchecked Sendable {
        private let lock = NSLock()
        private var playing = true
        func stop() { lock.withLock { playing = false } }
        func isAudioPlaying() async -> Bool? { lock.withLock { playing } }
        func isAnySoundPlaying() async -> Bool? { lock.withLock { playing } }
    }

    @Test("a word said over a video and delivered long after it stopped was not said in silence", arguments: [
        (Duration.seconds(7), false), (.milliseconds(5_500), true), (.seconds(1), true),
    ])
    func deliveredLate(saidAgo: Duration, isQuiet: Bool) async {
        let time = ManualTimeSource(), playback = Playback(), watch = QuietWatch(playback, now: time.source.now)
        #expect(await !watch.wasQuiet())
        playback.stop()
        time.advance(by: .seconds(6))
        #expect(await watch.wasQuiet(since: time.source.now() - saidAgo) == isQuiet)
    }

    @Test func aSoundThatJustStoppedCounts() async {
        let time = ManualTimeSource(), playback = Playback(), watch = QuietWatch(playback, now: time.source.now)
        #expect(await !watch.wasQuiet())
        playback.stop()
        time.advance(by: .seconds(4))
        #expect(await !watch.wasQuiet(since: time.source.now() - .seconds(1)))
    }
}
