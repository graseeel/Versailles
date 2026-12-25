import Foundation
import VersaillesCore

extension MusicFilter.Environment {
    // PORT: the sound that this computer plays, by WASAPI. Without it the filter is never on: every microphone goes on as it is.
    static let live = Self(
        now: { ProcessInfo.processInfo.systemUptime },
        soundPlaying: { nil },
        output: { nil },
        watchOutput: { _, _ in {} },
        reference: .init(mayCapture: { false }, whyNot: { "what plays is not captured" }, prepare: {},
                         open: { _, _ in throw VersaillesError.unsupported("what plays is not captured") }),
        makeCanceller: { EchoCanceller() },
        after: { queue, seconds, work in queue.asyncAfter(deadline: .now() + seconds, execute: work) },
        interval: 0.2,
        cleansAtRest: MusicFilter.cleansAtRestByDefault,
        log: { ShortcutTrace.log($0, level: $1, category: "music") })
}
