import AVFoundation
import Foundation
import os
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime
@testable import VersaillesMac

/// What sounds while the app waits for its name.
enum State: String, CaseIterable {
    /// Only the bench: its thread hands the microphone's sound to nobody. To take from ``silence`` and ``talk``.
    case nothing
    /// The same with what the Mac plays too. To take from ``zeros`` and ``music``.
    case nothingPlayed
    /// Calling by voice is on, the room is quiet and no app has an output open.
    case silence
    /// The same, with another app that played music and keeps its output open after the pause: only zeros come.
    case zeros
    /// Another app plays music, and the microphone hears it.
    case music
    /// Somebody talks near the Mac without calling, and nothing plays.
    case talk
}

private struct Nobody: WakeActivationHandler {
    func prepareVoiceMode(_ call: WakeActivation) async {}
    func dismissPreparedVoiceMode() async {}
    func openVoiceMode(_ activation: WakeActivation) async {}
    func followUpWindowChanged(isOpen: Bool, until: ContinuousClock.Instant?) async {}
}

/// Hears nothing in what it is given: the real one works in another process of the system.
private final class Deaf: WakeRecognizer, @unchecked Sendable {
    private final class Session: SpeechToTextSession, @unchecked Sendable {
        let transcripts: AsyncThrowingStream<Transcript, Error>
        private let end: AsyncThrowingStream<Transcript, Error>.Continuation
        init() { (transcripts, end) = AsyncThrowingStream<Transcript, Error>.makeStream() }
        func append(_ chunk: AudioChunk) async throws {}
        func finishInput() async throws { end.finish() }
        func cancel() async { end.finish() }
    }
    let isOnDevice = true
    let started = OSAllocatedUnfairLock(initialState: 0)
    func makeWakeSession(locale: String, format: AudioFormat, contextualPhrases: [String]) async throws -> any SpeechToTextSession {
        started.withLock { $0 += 1 }
        return Session()
    }
}

/// The whole way of the sound, from the microphone's buffers to the listener, with the app's own pieces. Core Audio is really
/// asked, as in the app; only its answer is the one of the state.
private func listen(in state: State, nameSound: SoundOfTheName) async -> (listener: WakeListener, filter: MusicFilter, recognizer: Deaf) {
    let room = Sounds.room(), music = Sounds.music()
    let plays = state == .zeros || state == .music
    let heard = switch state {
    case .music: Sounds.echo(of: music, over: room)
    case .talk: Sounds.talk(over: room)
    default: room
    }
    let zeros = [Float](repeating: 0, count: room.count), song = [music.left, music.right]
    // Paused after some seconds: the room is known by then.
    let isPaused = state == .zeros
    let output = SystemOutput(device: 1, input: 2, isHeadphones: false, gain: 0.5, isRunning: plays, isInside: true)
    let live = MusicFilter.Environment.live
    let filter = MusicFilter(environment: .init(
        now: live.now,
        soundPlaying: { _ = live.soundPlaying(); return plays },
        output: { _ = live.output(); return output },
        watchOutput: live.watchOutput,
        reference: .init(mayCapture: { true }, prepare: {}, open: { onAudio, _ in
            let take = SystemAudioReference.resampling(onAudio)
            // What ScreenCaptureKit gives: 20 ms at a time.
            let player = Player(isPaused ? [zeros, zeros] : song, after: isPaused ? song : nil, frames: 960, named: "bench.played") { take($0, AVAudioTime.seconds(forHostTime: $1.hostTime)) }
            return .init(close: { player.stop() })
        }),
        makeCanceller: live.makeCanceller, after: live.after, interval: live.interval, cleansAtRest: true,
        wordsAhead: live.wordsAhead, unheard: live.unheard, log: { line, _ in print("  \(line)") }))
    let tail = MicrophoneTail(now: { EngineAudioInput.hostTimeNanos() })
    let microphone = WakeEngineAudioSource(driver: .init(mayOpenMicrophone: { true }, open: { onBuffer, _ in
        let player = Player([heard], after: isPaused ? [Sounds.echo(of: music, over: room)] : nil, frames: Int(WakeEngineAudioSource.tapFrames), named: "bench.microphone") { onBuffer($0, $1) }
        return .init(close: { player.stop() })
    }), musicFilter: filter, tail: tail)
    let recognizer = Deaf(), told = MacLockedState(false)
    let listener = WakeListener(
        settings: WakeSettings(isEnabled: true, phrases: ["Versailles"]), audio: microphone, recognizer: recognizer, handler: Nobody(),
        soundPlaying: {
            _ = live.soundPlaying()
            return CoreAudioPlaybackProbe.isAudible(plays, inTheEars: {
                _ = SystemOutput.isInTheEars()
                return false
            }, silence: {
                _ = SystemOutput.isSilent()
                return filter.hearsNothing.map { "quiet \($0)" }
            }, told: told, log: { print("  \($0)") })
        },
        tail: tail, nameSound: nameSound)
    tail.keep(true)
    await listener.start()
    return (listener, filter, recognizer)
}

private func option(_ name: String) -> Double? {
    CommandLine.arguments.firstIndex(of: name).flatMap { index in
        CommandLine.arguments.indices.contains(index + 1) ? Double(CommandLine.arguments[index + 1]) : nil
    }
}

private func usage() -> Never {
    print("""
    weight-bench <\(State.allCases.map(\.rawValue).joined(separator: "|"))> [--seconds 60] [--warmup 15] [--weights <versailles.f16>]
    weight-bench pid <number> [--seconds 60]    another process of yours, as it is
    """)
    exit(2)
}

setvbuf(stdout, nil, _IOLBF, 0)
// Music comes before the pause of `zeros`: what is measured begins well after it.
let seconds = option("--seconds") ?? 60, warmup = max(option("--warmup") ?? 15, Player.lead + 4)
guard CommandLine.arguments.count > 1 else { usage() }

if CommandLine.arguments[1] == "pid" {
    guard CommandLine.arguments.count > 2, let pid = pid_t(CommandLine.arguments[2]), let start = Usage(of: pid) else { usage() }
    try await Task.sleep(for: .seconds(seconds))
    guard let end = Usage(of: pid) else { print("the process ended"); exit(1) }
    print("pid=\(pid) \(end.line(since: start))")
    exit(0)
}

guard let state = State(rawValue: CommandLine.arguments[1]) else { usage() }
let weights = CommandLine.arguments.firstIndex(of: "--weights").map { URL(fileURLWithPath: CommandLine.arguments[$0 + 1]) }
    ?? URL(fileURLWithPath: "Resources/NameSound/versailles.f16")
var kept: Any?
switch state {
case .nothing, .nothingPlayed:
    let music = Sounds.music()
    let microphone = Player([Sounds.room()], frames: Int(WakeEngineAudioSource.tapFrames), named: "bench.microphone") { _, _ in }
    kept = (microphone, state == .nothing ? nil : Player([music.left, music.right], frames: 960, named: "bench.played") { _, _ in })
default:
    let nameSound = SoundOfTheName(file: weights)
    guard nameSound.load() else { print("no weights of the name's sound in \(weights.path): run it from the root of the repository"); exit(1) }
    kept = await listen(in: state, nameSound: nameSound)
}
try await Task.sleep(for: .seconds(warmup))
let start = Usage(of: getpid())!
try await Task.sleep(for: .seconds(seconds))
let end = Usage(of: getpid())!
let counted = min(seconds, 20)
Allocations.start()
try await Task.sleep(for: .seconds(counted))
let allocations = Allocations.stop(after: counted)
print("state=\(state.rawValue) \(end.line(since: start)) \(allocations)")
if let (_, filter, recognizer) = kept as? (WakeListener, MusicFilter, Deaf) {
    // Since it started, the warm-up too.
    print("  filtering=\(filter.isFiltering) recognizers=\(recognizer.started.withLock { $0 }) \(filter.queue.sync { filter.tally.summary })")
}
exit(0)
