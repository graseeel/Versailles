import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

/// A page left open in a browser that opens the output of the Mac and plays nothing, from what the system says to who is taken
/// for the one who spoke.
@Suite("Audio: words said while an output is open and silent", .timeLimit(.minutes(2)))
struct MeasuredSilenceTests {
    private let mac = FakeMusicMac()
    private let frames = 1_360
    private var length: Double { Double(frames) / 16_000 }
    private static let asBefore = "voice origin=unknown margin=unknown rhythm=unknown timed=true by=sound"

    init() {
        mac.playing.value = false
        mac.output.update {
            $0?.isRunning = false
            $0?.isInside = true
        }
        mac.saysWhenRefused.value = true
        mac.signal.value = { _ in (0, 0) }
    }

    /// The Mac goes on for some seconds, and the microphone with it.
    private func go(_ seconds: Double, _ filter: MusicFilter, _ lane: MicrophoneLane? = nil, captures: Bool = true) {
        for _ in 0..<Int((seconds / length).rounded()) {
            let begin = mac.time.value
            mac.advance(length, filter)
            lane?.take(FakeMusicMac.heard(from: begin, frames: frames, gain: 0), level: 0, at: begin)
            filter.settle()
            if captures { mac.play(from: begin, seconds: length, filter) }
        }
    }

    /// When it opened. The capture starts about a third of a second later.
    private func pageOpens(_ filter: MusicFilter, _ lane: MicrophoneLane? = nil) async -> Double {
        let time = mac.time.value
        mac.playing.value = true
        mac.output.update { $0?.isRunning = true }
        filter.look()
        filter.settle()
        go(0.34, filter, lane, captures: false)
        if mac.allowed.value { await mac.startCapture(filter, at: mac.time.value - 0.02) }
        return time
    }

    private func pageCloses(_ filter: MusicFilter) {
        mac.playing.value = false
        mac.output.update { $0?.isRunning = false }
        filter.look()
        filter.settle()
    }

    /// Of four words.
    private func times(from first: Double, to last: Double) -> [UInt64] {
        (0...4).map { UInt64((first + (last - first) * Double($0) / 4) * 1e9) }
    }

    /// The microphone was open for 5 s with every output closed. Then a page opens one.
    private func listening(_ microphone: MusicFilter.Microphone = .request) -> (MusicFilter, MicrophoneLane) {
        let filter = MusicFilter(environment: mac.environment(cleansAtRest: true))
        let lane = filter.lane(for: microphone, emit: { _, _ in })
        go(5, filter, lane, captures: false)
        return (filter, lane)
    }

    @Test("the words are of somebody there, wherever they fall", arguments: [MusicFilter.Microphone.request, .wake], [-1.0, 0.5, 1.4, 3.6])
    func aPageThatPlaysNothing(microphone: MusicFilter.Microphone, start: Double) async throws {
        let (filter, lane) = listening(microphone)
        if microphone == .wake { filter.setWindowOpen(true) }
        let open = await pageOpens(filter, lane)
        go(4.6, filter, lane)
        pageCloses(filter)
        go(1, filter, lane)
        let words = times(from: open + start, to: open + start + 1.5)
        #expect(filter.voiceOrigin(ofWordsAt: words, from: microphone) == .silence)
        let line = try #require(mac.log.value.last)
        #expect(line.hasPrefix("voice origin=silence margin=unknown rhythm=unknown timed=true by=quiet loudest=-inf dB gap="))
        let player = PlayedSpeech { _ in Issue.record("there is nothing to compare with"); return nil }
        #expect(await filter.whoSaid("abre as Notas", at: words, from: microphone, comparingWith: player) == .silence)
        #expect(mac.log.value.last == line)
        lane.close()
    }

    /// The same page, but it plays somebody talking, too low to follow, in one channel.
    @Test func aPageThatTalksLowIsAVideo() async throws {
        let (filter, lane) = listening()
        let open = await pageOpens(filter, lane)
        let sound = Self.voice, start = open + 1
        mac.signal.value = { (0, sound[Double($0) / 16_000 - start]) }
        go(3.6, filter, lane)
        #expect(filter.voiceOrigin(ofWordsAt: times(from: start + 0.2, to: start + 1.2), from: .request) == .unknown)
        let line = try #require(mac.log.value.last)
        #expect(line.hasPrefix(Self.asBefore + " doubt=") && line.hasSuffix(" s"))
        lane.close()
    }

    private struct Voice: Sendable {
        let samples: [Float]
        subscript(time: Double) -> Float {
            let index = Int((time * 16_000).rounded())
            return samples.indices.contains(index) ? samples[index] : 0
        }
    }
    private static let voice = {
        let sound = RecordedVoice.all[0].sound(at: -60)
        return Voice(samples: (0..<24_000).map { sound(Double($0) / 16_000) })
    }()

    /// The tap gives zeros when it was refused, and without a capture there is only the output that is open.
    @Test("without a capture that surely hears, it is as if nobody had measured", arguments: [true, false])
    func withoutTheCapture(isATap: Bool) async {
        mac.saysWhenRefused.value = !isATap
        mac.allowed.value = isATap
        let (filter, lane) = listening()
        let open = await pageOpens(filter, lane)
        go(3.4, filter, lane)
        #expect(filter.voiceOrigin(ofWordsAt: times(from: open + 1, to: open + 2.5), from: .request) == .unknown)
        #expect(mac.log.value.last == Self.asBefore)
        #expect(filter.hearsNothing == nil)
        lane.close()
    }

    @Test func whatTheCaptureMayMissIsStillADoubt() async {
        let (filter, lane) = listening()
        let open = await pageOpens(filter, lane)
        go(3.4, filter, lane)
        mac.unheard.value = "call"
        #expect(filter.voiceOrigin(ofWordsAt: times(from: open + 1, to: open + 2.5), from: .request) == .unknown)
        #expect(mac.log.value.last == Self.asBefore + " doubt=call")
        #expect(filter.hearsNothing == nil)
        lane.close()
    }

    /// Whoever only asks whether something sounds now.
    @Test func theOpenOutputStopsCountingAsSoundOnceItIsKnownToBeSilent() async {
        let (filter, lane) = listening()
        #expect(filter.hearsNothing == nil, "nothing is captured")
        _ = await pageOpens(filter, lane)
        go(0.2, filter, lane)
        #expect(filter.hearsNothing == nil, "too soon to tell")
        go(0.9, filter, lane)
        #expect(filter.hearsNothing?.hasPrefix("loudest=-inf dB gap=0.4") == true)
        mac.signal.value = { _ in (0.001, 0) }
        go(0.1, filter, lane)
        #expect(filter.hearsNothing == nil, "it starts to play, at -60 dBFS")
        lane.close()
    }

    /// Between two microphones nobody asks the system. In a moment only something short can have played, and where the sound may
    /// be held back it would still come out.
    @Test("the next microphone knows what was closed a moment before", arguments: [(0.4, VoiceOrigin.silence), (2.5, .unknown)])
    func theNextMicrophone(comes seconds: Double, origin: VoiceOrigin) async {
        mac.output.update { $0?.isInside = false }
        let (filter, first) = listening(.wake)
        first.close()
        #expect(!mac.isWatched)
        go(seconds, filter, captures: false)
        let second = filter.lane(for: .wake, emit: { _, _ in })
        go(0.3, filter, second, captures: false)
        let open = await pageOpens(filter, second)
        go(3.4, filter, second)
        #expect(filter.voiceOrigin(ofWordsAt: times(from: open + 0.6, to: open + 2.1), from: .wake) == origin)
        second.close()
    }

    /// An output that nobody can read is not a closed one.
    @Test("what the system could not say before the words is a doubt", arguments: [(false, VoiceOrigin.silence), (nil, .unknown)] as [(Bool?, VoiceOrigin)])
    func theSystemDidNotSay(playing: Bool?, origin: VoiceOrigin) async {
        mac.playing.value = playing
        mac.output.update { $0?.isRunning = true }
        let filter = MusicFilter(environment: mac.environment()), lane = filter.lane(for: .request, emit: { _, _ in })
        for _ in 0..<5 {
            // As often as the filter looks.
            go(1, filter, lane, captures: false)
            filter.look()
            filter.settle()
        }
        let open = await pageOpens(filter, lane)
        go(3.4, filter, lane)
        #expect(filter.voiceOrigin(ofWordsAt: times(from: open + 0.6, to: open + 2.1), from: .request) == origin)
        lane.close()
    }

    /// The agent test mode: the words come from a file, and no microphone opens. They may come soon after it starts.
    @Test("the words of a recording are measured too", arguments: [5, 0.6])
    func aRecording(before: Double) async {
        let filter = MusicFilter(environment: mac.environment())
        filter.hearsARecording(true)
        filter.settle()
        go(before, filter, captures: false)
        #expect(mac.isWatched && mac.opened.value == 0 && mac.soundReadings.value == 0, "in silence nothing starts")
        let open = await pageOpens(filter)
        go(3.4, filter)
        #expect(filter.voiceOrigin(ofWordsAt: times(from: open + 0.6, to: open + 2.1), from: .wake) == .silence)
        filter.hearsARecording(false)
        filter.settle()
        mac.advance(2.1, filter)
        filter.look()
        filter.settle()
        #expect(!mac.isWatched && !filter.isFiltering && mac.closed.value == 1)
    }

    /// The clock of the words goes on while the Mac sleeps, and the one of the capture does not.
    @Test func theTwoClocksAreJoined() async {
        var environment = mac.environment(cleansAtRest: true)
        environment.wordsAhead = { 5_000 }
        let filter = MusicFilter(environment: environment), lane = filter.lane(for: .request, emit: { _, _ in })
        go(5, filter, lane, captures: false)
        let open = await pageOpens(filter, lane)
        go(3.4, filter, lane)
        #expect(filter.voiceOrigin(ofWordsAt: times(from: 5_000 + open + 1, to: 5_000 + open + 2.5), from: .request) == .silence)
        #expect(filter.voiceOrigin(ofWordsAt: times(from: open + 1, to: open + 2.5), from: .request) == .unknown)
        lane.close()
    }
}
