import Foundation
import VersaillesCore

extension MusicFilter.Environment {
    /// The sound that this computer plays, by WASAPI loopback, on the same clock as the microphone.
    static let live = Self(
        now: { Double(WindowsAudioInput.hostTimeNanos()) / 1e9 },
        soundPlaying: { CoreAudioPlaybackProbe.anotherProcessIsPlaying() },
        output: { WindowsSystemOutput.current() },
        watchOutput: { queue, changed in WindowsSystemOutput.watch(queue: queue, changed: changed) },
        reference: .live,
        makeCanceller: { EchoCanceller() },
        after: { queue, seconds, work in queue.asyncAfter(deadline: .now() + seconds, execute: work) },
        interval: 0.2,
        cleansAtRest: UserDefaults.standard.object(forKey: MusicFilter.cleansAtRestKey) as? Bool
            ?? MusicFilter.cleansAtRestByDefault,
        compares: { VoiceInTheRoom.player(for: $0)?.keepReady($1) },
        wordsAhead: { 0 },
        log: { ShortcutTrace.log($0, level: $1, category: "music") })
}
