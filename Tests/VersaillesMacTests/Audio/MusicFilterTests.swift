#if canImport(AVFoundation)
import AVFoundation
import os
#endif
import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

@Suite("Audio: the music out of the microphone", .timeLimit(.minutes(2)))
struct MusicFilterTests {
    private let mac = FakeMusicMac()
    private let heard = HeardAudio()
    /// The microphone's buffers: 85 ms.
    private let frames = 1_360
    private var length: Double { Double(frames) / 16_000 }

    private func start(
        _ microphone: MusicFilter.Microphone = .request, cleansAtRest: Bool = false, knowsTheRoom: Bool = true
    ) -> (MusicFilter, MicrophoneLane) {
        let filter = MusicFilter(environment: mac.environment(cleansAtRest: cleansAtRest))
        if knowsTheRoom { filter.queue.sync { FakeMusicMac.learnTheRoom(filter.room) } }
        return (filter, filter.lane(for: microphone, emit: heard.emit))
    }

    /// The microphone hears the music of the last 85 ms, and the reference of those comes `late` after it.
    private func hear(_ lane: MicrophoneLane, _ filter: MusicFilter, reference: Bool = true, gain: Float = 0.5) {
        let begin = mac.time.value
        mac.advance(length, filter)
        lane.take(FakeMusicMac.heard(from: begin, frames: frames, gain: gain), level: 0.15, at: begin)
        filter.settle()
        if reference { mac.play(from: begin, seconds: length, filter) }
    }

    /// The first buffer opens the microphone and goes out as it came; then the capture starts.
    private func turnOn(_ filter: MusicFilter, _ lane: MicrophoneLane) async {
        hear(lane, filter, reference: false)
        await mac.startCapture(filter, at: mac.time.value - 0.02)
        #expect(filter.isFiltering)
        heard.chunks.value = []
    }

    // MARK: Who spoke

    /// The words are looked up by the clock of the chunks that went out, whatever was held on the way.
    @Test func whoSpokeIsAskedByTheTimeOfTheChunks() async throws {
        let (filter, lane) = start()
        await turnOn(filter, lane)
        var clock = UtteranceClock(rate: 16_000)
        for index in 0..<30 {
            // Somebody speaks near the Mac in the second half only.
            mac.canceller.voice.value.loudness = index < 15 ? 0 : 18
            hear(lane, filter)
        }
        for (chunk, _) in heard.chunks.value { clock.append(chunk.data.count / 2, endingAt: chunk.hostTimeNanos) }
        func origin(_ seconds: [Double]) -> VoiceOrigin {
            filter.voiceOrigin(ofWordsAt: clock.times(ofSamples: seconds.map { Int($0 * 16_000) }), from: .request)
        }
        #expect(origin([1.4, 1.6, 1.9, 2.1]) == .room)
        #expect(origin([0.3, 0.6, 0.9]) == .loudspeaker)
        #expect(origin([0.7, 1.1, 1.6, 1.9]) == .loudspeaker, "the whole of the words, not a part")
        #expect(filter.voiceOrigin(ofWordsAt: nil, from: .request) == .unknown)
        let lines = mac.log.value.filter { $0.hasPrefix("voice origin=") }
        #expect(lines.count == 4, "one for each utterance")
        #expect(try #require(lines.first).hasPrefix("voice origin=room margin="))
        #expect(lines.last == "voice origin=unknown margin=unknown rhythm=unknown timed=false by=sound")
        lane.close()
        #expect(origin([1.4, 1.6, 1.9, 2.1]) == .room, "the final comes after the microphone closes")
        filter.lane(for: .request, emit: heard.emit).take(FakeMusicMac.heard(from: mac.time.value, frames: frames), level: 0, at: nil)
        filter.settle()
        #expect(origin([1.4, 1.6, 1.9, 2.1]) == .unknown, "nothing of one listening is left in the next")
    }

    /// The person's voice is at `loudness`, and what is left goes up and down with the music as much as `rhythm`.
    @Test("the words tell what the sound does not", arguments: [
        ("abre as Notas", 3 as Float, 0 as Float, "o preço subiu", MeasuredVoice.room as MeasuredVoice?, "origin=room", "by=words compared=2"),
        ("abre as Notas", 3, 0, "", .room, "origin=room", "by=words compared=2"),
        ("abre as Notas", 3, 0.7, "", .room, "origin=room", "by=words compared=2"),
        ("abre as Notas", 3, 0, "abre as Notas", .loudspeaker, "origin=loudspeaker", "by=words compared=2"),
        ("abre as Notas", 3, 0, "abre a porta", .mixed, "origin=mixed", "by=words compared=2"),
        ("abre as Notas", 3, 0.7, "o preço subiu", .partly, "origin=partly", "by=words compared=2"),
        ("abre as Notas", 18, 0, "abre as Notas", .room, "origin=room", "by=sound"),
        ("abre as Notas", 3, 0, nil, nil, "origin=loudspeaker", "by=sound"),
    ] as [(String, Float, Float, String?, MeasuredVoice?, String, String)])
    func whoSaidIt(words: String, loudness: Float, rhythm: Float, played: String?, measured: MeasuredVoice?, origin: String, proof: String) async throws {
        let (filter, lane) = start()
        await turnOn(filter, lane)
        mac.canceller.voice.value = .init(loudness: loudness, restSwing: 90, referenceSwing: 90, commonSwing: rhythm * 90)
        for _ in 0..<30 { hear(lane, filter) }
        let end = try #require(heard.chunks.value.last?.chunk.hostTimeNanos), reads = Locked(0)
        let times = [1_200, 900, 600, 300].map { end - $0 * 1_000_000 }
        let player = PlayedSpeech { samples in
            reads.update { $0 += 1 }
            guard let played else { return nil }
            let count = played.split(separator: " ").count
            // Where the heard words are: as much after the start of the audio as the start is before them.
            let lead = Double(samples.count) / 16_000 - 1.2
            return .init(text: played, times: played.isEmpty ? [] : (0...count).map { lead + 0.3 * Double($0) })
        }
        #expect(await filter.whoSaid(words, at: times, from: .request, comparingWith: player) == measured)
        #expect(reads.value == (proof == "by=sound" && measured != nil ? 0 : 1), "nothing is read when the sound is enough")
        let line = try #require(mac.log.value.last { $0.hasPrefix("voice origin=") })
        #expect(line.contains(origin) && line.hasSuffix(proof))
        #expect(!line.lowercased().contains("notas"))
        lane.close()
    }

    /// Nothing of the video is heard, as with headphones in the jack, or the output may hold the sound back. The video said
    /// the words `ago` seconds before they were heard, and it had been playing for 6 s.
    @Test("words that come out late are still the loudspeaker's", arguments: [
        (true, false, 0.3, MeasuredVoice.loudspeaker as MeasuredVoice?), (true, false, 1.5, .room), (false, false, 0.3, .loudspeaker),
        (false, false, 1.5, .loudspeaker), (false, false, 2.9, .loudspeaker), (false, false, 3.6, .room), (true, true, 2, .loudspeaker),
    ])
    func lateSound(takesItOut: Bool, mayBeLate: Bool, ago: Double, measured: MeasuredVoice?) async throws {
        mac.output.update { $0?.mayBeLate = mayBeLate }
        mac.canceller.leavesTheMusic.value = !takesItOut
        let (filter, lane) = start()
        await turnOn(filter, lane)
        mac.canceller.voice.value.loudness = 3
        for _ in 0..<70 { hear(lane, filter, gain: takesItOut ? 0.5 : 0) }
        let end = try #require(heard.chunks.value.last?.chunk.hostTimeNanos)
        let times = [1_200, 900, 600, 300].map { end - $0 * 1_000_000 }
        let player = PlayedSpeech { samples in
            // The audio ends with the microphone, 1.2 s after the first word.
            let first = Double(samples.count) / 16_000 - 1.2 - ago
            return first < 0 ? .init(text: "", times: []) : .init(text: "abre as Notas", times: (0...3).map { first + 0.3 * Double($0) })
        }
        #expect(await filter.whoSaid("abre as Notas", at: times, from: .request, comparingWith: player) == measured)
        // Loud, near and with its own rhythm: over late sound that proves nobody, and the words are compared.
        mac.canceller.voice.value.loudness = 18
        for _ in 0..<30 { hear(lane, filter, gain: takesItOut ? 0.5 : 0) }
        let origin = lastWords(filter, from: .request)
        #expect((origin == .room) == (takesItOut && !mayBeLate))
        lane.close()
    }

    /// The real canceller, and a room that hears the video `delay` seconds after the Mac played it.
    @Test("a video heard late is no person", arguments: [0.1, 0.25, 0.8, 1.5, 2])
    func aVideoHeardLate(delay: Double) async {
        let script = "hoje vamos ver uma coisa abre o Notas depois escolhe outra cor bonita pinta parede branca nova casa grande"
            .split(separator: " ").map(String.init)
        let filter = MusicFilter(environment: mac.environment(makeCanceller: { EchoCanceller() }))
        let lane = filter.lane(for: .request, emit: heard.emit)
        func hear(reference: Bool = true) {
            let begin = mac.time.value
            mac.advance(length, filter)
            let sound = FakeMusicMac.heard(from: begin - delay, frames: frames)
            lane.take(AudioChunk(format: sound.format, data: sound.data, hostTimeNanos: UInt64(begin * 1e9)), level: 0.15, at: begin)
            filter.settle()
            if reference { mac.play(from: begin, seconds: length, filter) }
        }
        hear(reference: false)
        await mac.startCapture(filter, at: mac.time.value - 0.02)
        for _ in 0..<70 { hear() }
        // A word each 0.3 s from here on: "abre" is the sixth.
        let start = mac.time.value, said = start + 5 * 0.3
        while mac.time.value < said + 1.5 + delay { hear() }
        let times = (0...3).map { UInt64((said + delay + 0.3 * Double($0)) * 1e9) }
        // Finds where the samples are in what was played, and writes the words of that moment.
        let now = mac.time.value
        let player = PlayedSpeech { samples in
            let first = Int(((now - 12) * 16_000).rounded())
            guard let at = (first..<Int(now * 16_000)).first(where: { index in
                (0..<4).allSatisfy { abs(FakeMusicMac.music(index + $0) - samples[$0]) < 1e-5 }
            }) else { return nil }
            let from = Double(at) / 16_000, to = from + Double(samples.count) / 16_000
            let words = script.enumerated().map { ($1, start + 0.3 * Double($0)) }.filter { $0.1 >= from && $0.1 < to }
            return .init(text: words.map(\.0).joined(separator: " "), times: words.map { $0.1 - from } + [(words.last?.1 ?? from) + 0.3 - from])
        }
        #expect(await filter.whoSaid("abre o Notas", at: times, from: .request, comparingWith: player) == .loudspeaker)
        lane.close()
    }

    /// The video's words were misread on one side, but what is heard stops when the video does.
    @Test("words that rise and fall with a late video prove nobody", arguments: [true, false])
    func theRhythmOfALateVideo(stopsWithIt: Bool) async throws {
        mac.output.update { $0?.mayBeLate = true }
        mac.canceller.leavesTheMusic.value = true
        let (filter, lane) = start()
        await turnOn(filter, lane)
        for index in 0..<70 {
            mac.givesZeros.value = index % 3 == 0
            hear(lane, filter, gain: index % 3 == 0 && stopsWithIt ? 0 : 0.5)
        }
        let end = try #require(heard.chunks.value.last?.chunk.hostTimeNanos)
        let times = [1_200, 900, 600, 300].map { end - $0 * 1_000_000 }
        let player = PlayedSpeech { _ in .init(text: "o preço subiu", times: [0.1, 0.4, 0.7, 1]) }
        #expect(await filter.whoSaid("abre as Notas", at: times, from: .request, comparingWith: player) == (stopsWithIt ? .partly : .room))
        lane.close()
    }

    /// The microphone opened with a video already playing, 1.7 s before the words.
    @Test("with no way to know what played before, nobody can tell", arguments: [true, false])
    func theBeginningIsMissing(wasSilent: Bool) async throws {
        mac.playing.value = !wasSilent
        mac.canceller.leavesTheMusic.value = true
        let (filter, lane) = start()
        hear(lane, filter, reference: false)
        mac.playing.value = true
        await turnOn(filter, lane)
        for _ in 0..<20 { hear(lane, filter, gain: 0) }
        let end = try #require(heard.chunks.value.last?.chunk.hostTimeNanos)
        let times = [900, 600, 300].map { end - $0 * 1_000_000 }
        let player = PlayedSpeech { _ in .init(text: "", times: []) }
        #expect(await filter.whoSaid("abre Notas", at: times, from: .request, comparingWith: player) == (wasSilent ? .room : nil))
        lane.close()
    }

    @Test("a word alone is no proof with a recognizer that makes words up", arguments: [
        ("sim", 1, MeasuredVoice.room), ("sim", 2, .partly), ("não", 2, .partly), ("botar em", 2, .partly), ("abre as Notas", 2, .room),
    ])
    func aWordAlone(words: String, needed: Int, measured: MeasuredVoice) async throws {
        let (filter, lane) = start()
        await turnOn(filter, lane)
        mac.canceller.voice.value = .init(loudness: 3, restSwing: 90, referenceSwing: 90, commonSwing: 0)
        for _ in 0..<30 { hear(lane, filter) }
        let end = try #require(heard.chunks.value.last?.chunk.hostTimeNanos)
        let times = (0...words.split(separator: " ").count).reversed().map { end - UInt64(300 + 300 * $0) * 1_000_000 }
        let player = PlayedSpeech(read: { _ in .init(text: "", times: []) }, wordsForProof: needed)
        #expect(await filter.whoSaid(words, at: times, from: .request, comparingWith: player) == measured)
        lane.close()
    }

    /// "OK" and "Okay" are the same word, and only one side has it: over somebody talking, one short word tells nothing.
    @Test("a word alone counts when the Mac was saying nothing, or when it is long and like nothing it said", arguments: [
        ("OK", "Okay", 1, MeasuredVoice.partly), ("tá", "está", 1, .partly), ("yes", "yeah", 1, .partly), ("OK", "Okay", 2, .partly),
        ("confirmar", "o preço subiu", 1, .room), ("confirmar", "o preço subiu", 2, .room), ("cancel", "o canal subiu", 1, .partly),
        ("confirmar", "", 1, .room), ("confirmar", "", 2, .room), ("não", "", 1, .room), ("não", "", 2, .partly), ("abre as Notas", "o preço subiu", 1, .room),
    ])
    func aWordAloneOverSpeech(words: String, played: String, needed: Int, measured: MeasuredVoice) async throws {
        let (filter, lane) = start()
        await turnOn(filter, lane)
        mac.canceller.voice.value = .init(loudness: 3, restSwing: 90, referenceSwing: 90, commonSwing: 0)
        for _ in 0..<30 { hear(lane, filter) }
        let end = try #require(heard.chunks.value.last?.chunk.hostTimeNanos)
        let times = (0...words.split(separator: " ").count).reversed().map { end - UInt64(300 + 300 * $0) * 1_000_000 }
        let count = played.split(separator: " ").count
        let player = PlayedSpeech(read: { _ in .init(text: played, times: played.isEmpty ? [] : (0...count).map { 0.9 + 0.2 * Double($0) }) },
                                  wordsForProof: needed)
        #expect(await filter.whoSaid(words, at: times, from: .request, comparingWith: player) == measured)
        lane.close()
    }

    /// A song, or a voice too low to be read: a "confirmar" of its own would answer the question on screen.
    @Test("over sound whose words nobody could read, one long word that follows it is no person where one word is no proof", arguments: [
        ("confirmar", 2, Float(63), MeasuredVoice.partly), ("confirmar", 2, 0, .room), ("confirmar", 1, 63, .room), ("abre as Notas", 2, 63, .room),
    ])
    func aLongWordOverSoundNobodyCouldRead(words: String, needed: Int, commonSwing: Float, measured: MeasuredVoice) async throws {
        let (filter, lane) = start()
        await turnOn(filter, lane)
        mac.canceller.voice.value = .init(loudness: 3, restSwing: 90, referenceSwing: 90, commonSwing: commonSwing)
        for _ in 0..<30 { hear(lane, filter) }
        let end = try #require(heard.chunks.value.last?.chunk.hostTimeNanos)
        let times = (0...words.split(separator: " ").count).reversed().map { end - UInt64(300 + 300 * $0) * 1_000_000 }
        let player = PlayedSpeech(read: { _ in .init(text: "", times: []) }, wordsForProof: needed)
        #expect(await filter.whoSaid(words, at: times, from: .request, comparingWith: player) == measured)
        lane.close()
    }

    /// The canceller does not know the room yet, so it has no rhythm to tell. What the microphone heard has one.
    @Test("in the first second of a sound a misread video is no person", arguments: [
        ("a video", "o preço subiu", MeasuredVoice.partly), ("a person", "o preço subiu", .room), ("nobody can tell", "o preço subiu", .partly),
        ("a video", "", .room),
    ], [12, 16])
    func theFirstSecondOfASound(said: (by: String, played: String, measured: MeasuredVoice), buffers: Int) async throws {
        mac.canceller.leavesTheMusic.value = said.by != "nobody can tell"
        let (filter, lane) = start(knowsTheRoom: false)
        mac.playing.value = false
        hear(lane, filter, reference: false)
        mac.playing.value = true
        await turnOn(filter, lane)
        for index in 0..<buffers {
            mac.givesZeros.value = index % 3 == 0 && said.by != "nobody can tell"
            hear(lane, filter, gain: index % 3 == 0 && said.by == "a video" ? 0 : 0.5)
        }
        let end = try #require(heard.chunks.value.last?.chunk.hostTimeNanos)
        let times = [900, 650, 400, 150].map { end - $0 * 1_000_000 }
        let player = PlayedSpeech { _ in .init(text: said.played, times: said.played.isEmpty ? [] : [0.1, 0.4, 0.7, 1]) }
        #expect(await filter.whoSaid("abre as Notas", at: times, from: .request, comparingWith: player) == said.measured)
        lane.close()
    }

    /// What the microphone that waits for the name says of the last 0.9 s.
    private func lastWords(_ filter: MusicFilter, from microphone: MusicFilter.Microphone = .wake) -> VoiceOrigin {
        let end = heard.chunks.value.last?.chunk.hostTimeNanos ?? 0
        return filter.voiceOrigin(ofWordsAt: [900, 600, 300].map { end - $0 * 1_000_000 }, from: microphone)
    }

    @Test func theMicrophoneOfTheNameAnswersForTheOpenWindowOnly() async {
        let (filter, lane) = start(.wake, cleansAtRest: true)
        await turnOn(filter, lane)
        mac.canceller.voice.value.loudness = 18
        for _ in 0..<20 { hear(lane, filter) }
        #expect(lastWords(filter) == .unknown, "at rest")
        filter.setWindowOpen(true)
        for _ in 0..<20 { hear(lane, filter) }
        #expect(lastWords(filter) == .room)
        #expect(lastWords(filter, from: .request) == .unknown, "each microphone for itself")
        filter.setWindowOpen(false)
        filter.settle()
        lane.close()
        #expect(lastWords(filter) == .room, "the window closes before the call is judged")
    }

    /// A recognizer waits for the words of the window only then: not at rest, not in silence.
    @Test func theWordsAreComparedWhileTheWindowIsOpenOverSound() async {
        let compared = Locked<[String]>([])
        var environment = mac.environment(cleansAtRest: true)
        environment.compares = { microphone, may in compared.update { $0.append("\(microphone) \(may)") } }
        let filter = MusicFilter(environment: environment), lane = filter.lane(for: .wake, emit: heard.emit)
        filter.setWindowOpen(true)
        filter.settle()
        #expect(compared.value.isEmpty, "nothing plays yet")
        filter.setWindowOpen(false)
        await turnOn(filter, lane)
        #expect(compared.value.isEmpty, "at rest")
        filter.setWindowOpen(true)
        filter.settle()
        #expect(compared.value == ["wake true"])
        filter.setWindowOpen(false)
        filter.settle()
        #expect(compared.value == ["wake true", "wake false"])
        filter.setWindowOpen(true)
        filter.settle()
        mac.playing.value = false
        mac.advance(MusicFilter.silenceLimit + 0.1, filter)
        filter.look()
        filter.settle()
        #expect(!filter.isFiltering)
        #expect(compared.value.suffix(2) == ["wake true", "wake false"], "the music ended")
        lane.close()
    }

    /// The video is paused and its output stays open.
    @Test func anOpenOutputThatPlaysNothingIsSilence() async {
        let (filter, lane) = start()
        await turnOn(filter, lane)
        for _ in 0..<5 { hear(lane, filter) }
        mac.givesZeros.value = true
        for _ in 0..<5 { hear(lane, filter, gain: 0) }
        #expect(lastWords(filter, from: .request) != .silence, "the music was still in the room")
        for _ in 0..<12 { hear(lane, filter, gain: 0) }
        #expect(filter.isFiltering && lastWords(filter, from: .request) == .silence)
        mac.givesZeros.value = false
        for _ in 0..<2 { hear(lane, filter) }
        #expect(lastWords(filter, from: .request) != .silence)
        lane.close()
    }

    /// What a tap gives without its permission. With Screen Recording the system says whether it is allowed, and they are silence.
    @Test("zeros of a capture that never heard anything prove silence only when it may hear", arguments: [false, true])
    func zerosFromTheStart(isScreen: Bool) async {
        mac.givesZeros.value = true
        mac.saysWhenRefused.value = isScreen
        let (filter, lane) = start()
        await turnOn(filter, lane)
        for _ in 0..<20 { hear(lane, filter, gain: 0) }
        #expect(filter.isFiltering && lastWords(filter, from: .request) != .silence, "nobody knows what played before")
        for _ in 0..<30 { hear(lane, filter, gain: 0) }
        #expect((lastWords(filter, from: .request) == .silence) == isScreen)
        lane.close()
    }

    // MARK: What starts a reading

    private func levels(_ buffers: Int, _ lane: MicrophoneLane, _ filter: MusicFilter) -> [Float] {
        heard.chunks.value = []
        for _ in 0..<buffers { hear(lane, filter) }
        return heard.chunks.value.map(\.level)
    }

    @Test func whatIsLeftOfTheMusicStartsNoReadingAndIsStillThere() async {
        let (filter, lane) = start(.wake, cleansAtRest: true)
        await turnOn(filter, lane)
        mac.canceller.leavesTheMusic.value = true
        for loudness in [Float(5), 18] {
            mac.canceller.voice.value.loudness = loudness
            #expect(levels(20, lane, filter).dropFirst(2).allSatisfy { $0 <= CleanSpeech.quietLevel }, "faint, or loud and a copy of the song")
            #expect(heard.loudest > 0.05, "the audio goes on as it is, for the start of what somebody says")
        }
        mac.canceller.leavesTheMusic.value = false
        lane.close()
    }

    /// The microphone closes and opens again after each reading. What played meanwhile is still to be heard as echo.
    @Test func theCancellerIsToldWhatPlayedWhileTheMicrophoneWasClosed() async {
        let (filter, first) = start(.wake, cleansAtRest: true)
        await turnOn(filter, first)
        for _ in 0..<3 { hear(first, filter) }
        mac.canceller.unheard.value = []
        hear(first, filter)
        #expect(mac.canceller.unheard.value.isEmpty, "nothing is missing while it listens")
        first.close()
        let begin = mac.time.value
        mac.advance(0.4, filter)
        mac.play(from: begin, seconds: 0.4, filter)
        let second = filter.lane(for: .wake, emit: heard.emit)
        let opened = mac.time.value
        hear(second, filter)
        hear(second, filter)
        let unheard = mac.canceller.unheard.value
        #expect(unheard.count == EchoCanceller.pastBlocks)
        let last = Int((opened * 16_000).rounded()) - EchoCanceller.blockSize
        #expect(unheard.last == (0..<EchoCanceller.blockSize).map { FakeMusicMac.music(last + $0) }, "right up to where it opens")
        second.close()
    }

    // MARK: Alignment

    @Test func theReferenceIsOfTheSameMomentToTheSample() async {
        let (filter, lane) = start()
        await turnOn(filter, lane)
        for _ in 0..<20 { hear(lane, filter) }
        #expect(heard.chunks.value.count == 20)
        #expect(heard.loudest < 0.001, "one sample off leaves more than was there")
        lane.close()
        #expect(heard.samples == 20 * frames, "no audio is lost, not even the last piece of a block")
    }

    @Test func aTimestampThatShakesDoesNotBreakTheAudio() async {
        let (filter, lane) = start()
        await turnOn(filter, lane)
        hear(lane, filter)
        for shake in [0.0004, -0.0003, 0.0005, -0.0005, 0.0002, -0.0004] {
            let begin = mac.time.value
            mac.advance(length, filter)
            lane.take(FakeMusicMac.heard(from: begin, frames: frames), level: 0.15, at: begin + shake)
            filter.settle()
            mac.play(from: begin, seconds: length, filter)
        }
        #expect(heard.chunks.value.count == 7)
        #expect(heard.loudest < 0.001)
    }

    #if canImport(AVFoundation)
    /// The resampler holds back some samples of the first buffer. Taken by the buffer's own time, what comes out of the
    /// second one is five samples late, and a canceller that knows the room has to learn it again at every listening.
    @Test func theTimeOfTheResampledAudioIsTheTimeItWasHeard() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let encoder = WakeFrameEncoder()
        var end: Double?
        for index in 0..<20 {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096))
            buffer.frameLength = 4_096
            let heard = 100 + Double(index * 4_096) / 48_000
            let frame = try #require(encoder.frame(from: buffer))
            let begin = try #require(encoder.timeOfLastFrame(heardAt: heard, from: buffer))
            if let end { #expect(abs(begin - end) < 1e-6, "each piece starts where the one before ended") }
            end = begin + Double(frame.chunk.data.count / 2) / 16_000
        }
    }
    #endif

    @Test func aHoleInTheMicrophoneIsFoundByTheClock() async {
        let (filter, lane) = start()
        await turnOn(filter, lane)
        for _ in 0..<3 { hear(lane, filter) }
        let begin = mac.time.value
        mac.advance(0.3, filter)
        mac.play(from: begin, seconds: 0.3, filter)
        heard.chunks.value = []
        for _ in 0..<3 { hear(lane, filter) }
        // The rest of a block from before the hole is the only thing out of place.
        #expect(ChunkRMSLevel.level(of: heard.chunks.value[2].chunk) < 0.001)
    }

    // MARK: A reference that does not come

    @Test func theMicrophoneWaitsForALateReference() async {
        let (filter, lane) = start()
        await turnOn(filter, lane)
        hear(lane, filter)
        let begin = mac.time.value
        hear(lane, filter, reference: false)
        #expect(heard.chunks.value.count == 1, "it waits")
        mac.advance(0.08, filter)
        mac.play(from: begin, seconds: length, filter)
        #expect(heard.chunks.value.count == 2)
        #expect(heard.loudest < 0.001)
    }

    @Test func afterTheWaitTheAudioGoesOnWithoutIt() async {
        let (filter, lane) = start()
        await turnOn(filter, lane)
        hear(lane, filter)
        hear(lane, filter, reference: false)
        mac.advance(0.119, filter)
        #expect(heard.chunks.value.count == 1)
        mac.advance(0.002, filter)
        #expect(heard.chunks.value.count == 2)
        hear(lane, filter, reference: false)
        #expect(heard.chunks.value.count == 3, "a reference that stopped is not waited for again")
        #expect(heard.loudest > 0.05, "as it was heard")
        lane.close()
        #expect(heard.samples == 3 * frames)
    }

    @Test func aCaptureTheSystemStopsLeavesTheMicrophoneGoing() async {
        let (filter, lane) = start()
        await turnOn(filter, lane)
        hear(lane, filter)
        hear(lane, filter, reference: false)
        mac.captureStops(filter)
        #expect(!filter.isFiltering)
        #expect(heard.samples == 2 * frames, "what waited went out at once")
        hear(lane, filter, reference: false)
        #expect(heard.samples == 3 * frames)
        #expect(mac.log.value.contains { $0.contains("off reason=stopped by the system -3805") })
        mac.advance(5.1, filter)
        await mac.startCapture(filter, at: mac.time.value)
        #expect(filter.isFiltering, "and it tries again")
    }

    @Test func aCaptureThatNeverOpensIsTriedThreeTimes() async {
        mac.opensFail.value = true
        let (filter, lane) = start()
        hear(lane, filter, reference: false)
        for attempt in 1...6 {
            filter.look()
            filter.settle()
            await waitWhile { mac.log.value.count < min(attempt, 3) }
            filter.settle()
            mac.advance(5.1, filter)
        }
        #expect(mac.opened.value == 3)
        #expect(heard.samples == frames)
    }

    @Test func aCaptureThatTakesTooLongIsGivenUpAndClosedWhenItComes() async {
        mac.opensSlowly.value = true
        let (filter, lane) = start()
        hear(lane, filter, reference: false)
        await waitWhile { mac.opened.value == 0 }
        hear(lane, filter, reference: false)
        #expect(heard.samples == 2 * frames, "nothing waits while it starts")
        mac.advance(3.1, filter)
        filter.look()
        filter.settle()
        #expect(mac.log.value.contains { $0.contains("off reason=took too long") })
        mac.opensSlowly.value = false
        await waitWhile { mac.closed.value == 0 }
        #expect(!filter.isFiltering)
    }

    // MARK: When

    @Test func withoutThePermissionNothingIsAskedOrOpened() async {
        mac.allowed.value = false
        let (filter, lane) = start()
        for _ in 0..<3 {
            hear(lane, filter, reference: false)
            filter.look()
            filter.settle()
        }
        #expect(mac.opened.value == 0 && mac.prepared.value == 0)
        #expect(mac.log.value == ["music filter unavailable reason=screen recording not allowed"])
        #expect(heard.samples == 3 * frames)
    }

    @Test func withTheRestLeftOutWaitingForTheNameCostsNothing() async {
        let (filter, lane) = start(.wake)
        for _ in 0..<5 { hear(lane, filter, reference: false) }
        #expect(!mac.isWatched && mac.soundReadings.value == 0 && mac.opened.value == 0 && mac.prepared.value == 0)
        #expect(heard.chunks.value.count == 5)
    }

    @Test func theAppCleansTheNameToo() {
        #expect(MusicFilter.cleansAtRestByDefault)
    }

    @Test func atRestItCleansTheNameOnlyWhileAnotherAppSounds() async {
        mac.playing.value = false
        mac.output.update { $0?.isRunning = false }
        let (filter, lane) = start(.wake, cleansAtRest: true)
        for _ in 0..<3 { hear(lane, filter, reference: false) }
        #expect(mac.isWatched && !filter.looksAgain, "in silence it waits for the system to say, with no timer")
        #expect(mac.soundReadings.value == 0 && mac.opened.value == 0)

        mac.playing.value = true
        mac.change(FakeMusicMac.loudspeaker, filter)
        await mac.startCapture(filter, at: mac.time.value - 0.02)
        #expect(filter.isFiltering && filter.looksAgain)
        heard.chunks.value = []
        mac.canceller.personSpeaking.value = false
        for _ in 0..<4 { hear(lane, filter) }
        var gate = WakeVoiceGate()
        let now = ContinuousClock.now
        for (index, frame) in heard.chunks.value.enumerated() {
            #expect(gate.process(level: frame.level, at: now + .milliseconds(85 * index)) == nil,
                    "music does not start the recognizer")
        }

        mac.playing.value = false
        mac.output.update { $0?.isRunning = false }
        filter.look()
        filter.settle()
        mac.advance(3.1, filter)
        filter.look()
        filter.settle()
        #expect(!filter.isFiltering && mac.closed.value == 1 && !filter.looksAgain)
        #expect(mac.isWatched, "and the next song turns it on again")
    }

    @Test(arguments: [
        SystemOutput(device: 1, input: 9, isHeadphones: true, gain: 0.5),
        SystemOutput(device: 1, input: 9, isHeadphones: false, gain: 0),
    ])
    func atRestHeadphonesAndMuteKeepNoTimer(_ output: SystemOutput) async {
        mac.output.value = output
        let (filter, lane) = start(.wake, cleansAtRest: true)
        hear(lane, filter, reference: false)
        #expect(!filter.looksAgain && mac.opened.value == 0)
    }

    @Test func atRestWithoutThePermissionItSaysSoOnceAndStopsLooking() async {
        mac.allowed.value = false
        let (filter, lane) = start(.wake, cleansAtRest: true)
        hear(lane, filter, reference: false)
        #expect(!filter.looksAgain && mac.log.value.count == 1 && mac.opened.value == 0)
    }

    @Test func theOpenWindowTurnsItOnAndItsEndTurnsItOff() async {
        let (filter, lane) = start(.wake)
        hear(lane, filter, reference: false)
        filter.setWindowOpen(true)
        filter.settle()
        await mac.startCapture(filter, at: mac.time.value - 0.02)
        heard.chunks.value = []
        hear(lane, filter)
        #expect(heard.loudest < 0.001)
        filter.setWindowOpen(false)
        filter.settle()
        mac.advance(2.1, filter)
        filter.look()
        filter.settle()
        #expect(!filter.isFiltering && !mac.isWatched && mac.closed.value == 1)
    }

    @Test func theWindowHandsTheCaptureOverToTheRequest() async {
        let (filter, wake) = start(.wake)
        hear(wake, filter, reference: false)
        filter.setWindowOpen(true)
        filter.settle()
        await mac.startCapture(filter, at: mac.time.value - 0.02)
        filter.setWindowOpen(false)
        wake.close()
        mac.advance(0.5, filter)
        filter.look()
        filter.settle()
        let request = filter.lane(for: .request, emit: heard.emit)
        mac.play(from: mac.time.value - 0.5, seconds: 0.5, filter)
        hear(request, filter)
        heard.chunks.value = []
        hear(request, filter)
        #expect(heard.loudest < 0.001)
        #expect(mac.opened.value == 1 && mac.closed.value == 0)
    }

    @Test func theMicrophoneThatStaysTakesOverFromTheOneThatCloses() async {
        let (filter, wake) = start(.wake, cleansAtRest: true)
        await turnOn(filter, wake)
        let request = filter.lane(for: .request, emit: { _, _ in })
        hear(request, filter)
        request.close()
        for _ in 0..<2 { hear(wake, filter) }
        #expect(heard.chunks.value.count == 2 && ChunkRMSLevel.level(of: heard.chunks.value[1].chunk) < 0.001)
    }

    /// With the real timer: nobody has to look for it to start and to end.
    @Test func theTimerFindsTheMusicByItself() async {
        mac.playing.value = false
        var environment = mac.environment()
        environment.interval = 0.002
        let filter = MusicFilter(environment: environment)
        let lane = filter.lane(for: .request, emit: heard.emit)
        hear(lane, filter, reference: false)
        #expect(mac.opened.value == 0)
        mac.playing.value = true
        await waitWhile { mac.opened.value == 0 }
        await mac.startCapture(filter, at: mac.time.value - 0.02)
        #expect(filter.isFiltering)
        mac.playing.value = false
        mac.advance(3.1, filter)
        await waitWhile { filter.isFiltering }
        lane.close()
        mac.advance(3, filter)
        await waitWhile { filter.queue.sync { filter.looksAgain } }
        #expect(!mac.isWatched)
    }

    @Test func itStartsWithTheMusicAndEndsThreeSecondsAfterIt() async {
        mac.playing.value = false
        let (filter, lane) = start()
        hear(lane, filter, reference: false)
        #expect(mac.opened.value == 0, "silence captures nothing")
        mac.playing.value = true
        await mac.startCapture(filter, at: mac.time.value)
        #expect(filter.isFiltering)
        mac.playing.value = false
        for _ in 0..<2 {
            mac.advance(1.4, filter)
            filter.look()
            filter.settle()
        }
        #expect(filter.isFiltering, "a pause between two songs")
        mac.advance(0.3, filter)
        filter.look()
        filter.settle()
        #expect(!filter.isFiltering && mac.closed.value == 1)
        #expect(mac.log.value.last?.contains("off reason=silence") == true)
    }

    @Test func headphonesNeedNoFilter() async {
        mac.output.update { $0?.isHeadphones = true }
        let (filter, lane) = start()
        hear(lane, filter, reference: false)
        #expect(mac.opened.value == 0)
        mac.change(FakeMusicMac.loudspeaker, filter)
        await mac.startCapture(filter, at: mac.time.value)
        #expect(filter.isFiltering)
        mac.change(.init(device: 2, input: 9, isHeadphones: true, gain: 0.5), filter)
        #expect(!filter.isFiltering && mac.closed.value == 1)
    }

    // MARK: Volume and device

    @Test func theCancellerLearnsOfTheVolumeAtItsMoment() async {
        let (filter, lane) = start()
        await turnOn(filter, lane)
        hear(lane, filter)
        // The volume falls to a fifth exactly between two buffers; the one before is still waiting.
        let begin = mac.time.value
        mac.advance(length, filter)
        lane.take(FakeMusicMac.heard(from: begin, frames: frames), level: 0.15, at: begin)
        mac.change(.init(device: 1, input: 9, isHeadphones: false, gain: 0.1), filter)
        #expect(mac.canceller.factors.value.isEmpty)
        mac.play(from: begin, seconds: length, filter)
        for _ in 0..<3 { hear(lane, filter, gain: 0.1) }
        #expect(mac.canceller.factors.value.count == 1)
        #expect(abs(mac.canceller.factors.value[0] - 0.2) < 0.001)
        #expect(ChunkRMSLevel.level(of: heard.chunks.value[1].chunk) < 0.001, "the buffer before the change")
        #expect(ChunkRMSLevel.level(of: heard.chunks.value[4].chunk) < 0.001)
    }

    /// What `ListeningVolume` does: down to a fifth of the slider in five steps of 16 ms, each heard by the canceller as
    /// the decibels it moved.
    @Test func theCancellerFollowsEveryStepOfTheVolumeThatGoesDown() async {
        func gain(_ slider: Float) -> Float { pow(10, 63.5 * (slider.squareRoot() - 1) / 20) }
        let loudspeaker = { SystemOutput(device: 1, input: 9, isHeadphones: false, gain: gain($0)) }
        mac.output.value = loudspeaker(0.5625)
        let (filter, lane) = start()
        await turnOn(filter, lane)
        hear(lane, filter)
        for step in 1...5 {
            let begin = mac.time.value
            mac.advance(0.008, filter)
            mac.change(loudspeaker(0.5625 - 0.09 * Float(step)), filter)
            mac.advance(0.008, filter)
            lane.take(FakeMusicMac.heard(from: begin, frames: 256), level: 0.15, at: begin)
            filter.settle()
            mac.play(from: begin, seconds: 0.016, filter)
        }
        // The canceller of the tests starts out with half of the music: 26 dB below it is what is left.
        for _ in 0..<4 { hear(lane, filter, gain: 0.5 * 0.0484) }
        let factors = mac.canceller.factors.value
        #expect(factors.count == 5 && factors.allSatisfy { $0 < 1 })
        #expect(abs(factors.reduce(1, *) - 0.0484) < 0.001)
        #expect(ChunkRMSLevel.level(of: heard.chunks.value.last!.chunk) < 0.001)
    }

    /// A loudspeaker that does not say its volume in decibels: the canceller learns again by itself.
    @Test func withNoDecibelsThereIsNoFactor() async {
        mac.output.value = .init(device: 1, input: 9, isHeadphones: false, gain: nil)
        let (filter, lane) = start()
        await turnOn(filter, lane)
        hear(lane, filter)
        mac.change(.init(device: 1, input: 9, isHeadphones: false, gain: nil), filter)
        for _ in 0..<2 { hear(lane, filter) }
        #expect(filter.isFiltering && mac.canceller.factors.value.isEmpty && mac.canceller.resets.value == 0)
        #expect(heard.loudest < 0.001)
    }

    @Test func mutedThereIsNothingToTakeOut() async {
        let (filter, lane) = start()
        await turnOn(filter, lane)
        hear(lane, filter)
        mac.change(.init(device: 1, input: 9, isHeadphones: false, gain: 0), filter)
        for _ in 0..<2 { hear(lane, filter, gain: 0) }
        #expect(ChunkRMSLevel.level(of: heard.chunks.value[2].chunk) == 0, "no music put in by the canceller")
        mac.change(FakeMusicMac.loudspeaker, filter)
        for _ in 0..<2 { hear(lane, filter) }
        #expect(mac.canceller.factors.value.isEmpty, "the same volume as before")
        #expect(ChunkRMSLevel.level(of: heard.chunks.value[4].chunk) < 0.001)
    }

    @Test func whatWasLearnedStaysForTheNextListeningAndGoesWithTheDevice() async {
        let (filter, first) = start()
        await turnOn(filter, first)
        hear(first, filter)
        first.close()
        mac.advance(3, filter)
        filter.look()
        filter.settle()
        #expect(!filter.isFiltering && !mac.isWatched)

        mac.output.update { $0?.gain = 0.25 }
        let second = filter.lane(for: .request, emit: heard.emit)
        await turnOn(filter, second)
        hear(second, filter, gain: 0.25)
        #expect(mac.cancellersMade.value == 1 && mac.canceller.resets.value == 0)
        #expect(mac.canceller.factors.value == [0.5], "the volume changed while nobody listened")
        #expect(heard.loudest < 0.001)

        mac.change(.init(device: 3, input: 9, isHeadphones: false, gain: 0.25), filter)
        hear(second, filter)
        #expect(mac.canceller.resets.value == 1)
        #expect(filter.isFiltering && mac.opened.value == 2, "the capture is of the Mac's sound, not of a device")
    }

    // MARK: The start, in a room not known yet

    /// Everything after the first buffer, joined.
    private var audio: [Int16] {
        heard.chunks.value.flatMap { piece in piece.chunk.data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) } }
    }

    @Test func theRequestsMicrophoneHoldsItsStartAndGivesItAllAtOnce() async {
        let (filter, lane) = start(knowsTheRoom: false)
        await turnOn(filter, lane)
        for _ in 0..<9 { hear(lane, filter) }
        #expect(heard.chunks.value.isEmpty, "0.77 s")
        hear(lane, filter)
        #expect(heard.samples == 49 * 256 && heard.chunks.value.count == 9, "in pieces like the microphone's")
        let times = heard.chunks.value.map(\.chunk.hostTimeNanos)
        #expect(times == times.sorted() && Set(times).count == times.count)
        for _ in 0..<3 { hear(lane, filter) }
        lane.close()
        #expect(heard.samples == 13 * frames)
        #expect(heard.loudest < 0.02, "at most the rest of a block has music")
        #expect(mac.canceller.blocks.value == 50 + 34 + 13 * frames / 256)
    }

    @Test func releasedEarlyTheRequestsMicrophoneGivesAllItHasBeforeItCloses() async {
        let (filter, lane) = start(knowsTheRoom: false)
        await turnOn(filter, lane)
        for _ in 0..<4 { hear(lane, filter) }
        #expect(heard.chunks.value.isEmpty)
        lane.close()
        #expect(heard.samples == 4 * frames)
    }

    @Test func theMicrophoneOfTheNameHoldsNothing() async {
        let (filter, lane) = start(.wake, cleansAtRest: true, knowsTheRoom: false)
        await turnOn(filter, lane)
        hear(lane, filter)
        #expect(heard.samples == 256, "one block, with four after it")
    }

    @Test func aCaptureThatStopsWhileTheStartIsHeldGivesItBackInOrder() async {
        let (filter, lane) = start(knowsTheRoom: false)
        mac.canceller.leavesTheMusic.value = true
        await turnOn(filter, lane)
        let begin = mac.time.value
        for _ in 0..<5 { hear(lane, filter) }
        mac.captureStops(filter)
        hear(lane, filter, reference: false)
        let expected = FakeMusicMac.heard(from: begin, frames: 6 * frames).data
            .withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        #expect(audio.count == expected.count)
        #expect(zip(audio, expected).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
    }

    @Test func anotherDeviceIsAnotherRoomAndNothingIsLostOnTheWay() async {
        let (filter, lane) = start()
        mac.canceller.leavesTheMusic.value = true
        await turnOn(filter, lane)
        let begin = mac.time.value
        for _ in 0..<3 { hear(lane, filter) }
        mac.change(.init(device: 3, input: 9, isHeadphones: false, gain: 0.5), filter)
        hear(lane, filter)
        #expect(mac.canceller.resets.value == 1 && filter.queue.sync { !filter.room.isKnown })
        let before = heard.samples
        for _ in 0..<5 { hear(lane, filter) }
        #expect(heard.samples == before, "it holds the start again")
        lane.close()
        let expected = FakeMusicMac.heard(from: begin, frames: 9 * frames).data
            .withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        #expect(audio.count == expected.count && zip(audio, expected).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
    }

    // MARK: Music alone is silence

    @Test func withNobodySpeakingTheLevelIsSilence() async {
        let (filter, lane) = start()
        await turnOn(filter, lane)
        mac.canceller.leavesTheMusic.value = true
        mac.canceller.personSpeaking.value = false
        for _ in 0..<12 { hear(lane, filter) }
        let quiet = heard.chunks.value.dropFirst()
        var gate = WakeVoiceGate()
        #expect(quiet.allSatisfy { $0.level < gate.holdLevel })
        // The end of a request is judged on the samples themselves.
        #expect(quiet.allSatisfy { ChunkRMSLevel.level(of: $0.chunk) < VoiceEndpointingConfiguration.default.noiseFloorThreshold })
        let now = ContinuousClock.now
        for (index, frame) in quiet.enumerated() {
            #expect(gate.process(level: frame.level, at: now + .milliseconds(85 * index)) == nil)
        }
        mac.canceller.personSpeaking.value = true
        for _ in 0..<2 { hear(lane, filter) }
        #expect((heard.chunks.value.last?.level ?? 0) > 0.05, "and the person is heard as they are")
    }

    // MARK: The ring

    @Test func theRingKeepsTheClockAndFillsShortHoles() {
        let ring = ReferenceRing()
        let ones = [Float](repeating: 1, count: 320)
        func write(_ time: Double) { ring.write(left: ones, right: ones, frames: 320, at: time) }
        #expect(ring.position(at: 5) == nil)
        write(10)
        write(10.02)
        write(10.08)
        var left = [Float](repeating: 9, count: 640), right = left
        #expect(ring.written == 1_600)
        #expect(ring.read(ring.position(at: 10.03)!, frames: 640, left: &left, right: &right))
        #expect(left[159] == 1 && left[160] == 0 && left[639] == 0)
        #expect(ring.coverage(of: ring.position(at: 10.09)!, frames: 320) == .late)
        #expect(ring.coverage(of: ring.position(at: 9.9)!, frames: 320) == .gone)
        let before = ring.position(at: 10.05)!
        write(30)
        #expect(ring.coverage(of: before, frames: 320) == .gone, "a jump of the clock starts again")
        #expect(ring.coverage(of: ring.position(at: 30)!, frames: 320) == .ready)
    }

    #if canImport(AVFoundation)
    @Test func whatCountsAsHeadphones() {
        func isHeadphones(_ terminal: UInt32?, _ source: UInt32? = nil, _ transport: UInt32? = nil) -> Bool {
            SystemOutput.isHeadphones(terminal: terminal, source: source, transport: transport)
        }
        #expect(isHeadphones(kAudioStreamTerminalTypeHeadphones))
        #expect(isHeadphones(0x0402), "a USB headset")
        #expect(!isHeadphones(nil, 0x6864_706E, kAudioDeviceTransportTypeBuiltIn), "loudspeakers may be in the jack")
        #expect(isHeadphones(kAudioStreamTerminalTypeUnknown, nil, kAudioDeviceTransportTypeBluetooth))
        #expect(!isHeadphones(kAudioStreamTerminalTypeSpeaker, nil, kAudioDeviceTransportTypeBluetooth))
        #expect(!isHeadphones(kAudioStreamTerminalTypeSpeaker, 0x6973_706B, kAudioDeviceTransportTypeBuiltIn))
        #expect(!isHeadphones(nil, nil, kAudioDeviceTransportTypeHDMI))
    }

    // MARK: Both microphones of the app

    private func tapBuffer(from start: Double) -> (AVAudioPCMBuffer, AVAudioTime) {
        let chunk = FakeMusicMac.heard(from: start, frames: frames)
        let buffer = AVAudioPCMBuffer(pcmFormat: PCMDataEncoder.avFormat(for: chunk.format)!,
                                      frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        _ = chunk.data.withUnsafeBytes { memcpy(buffer.int16ChannelData![0], $0.baseAddress!, $0.count) }
        return (buffer, AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: start)))
    }

    @Test func theRequestsMicrophoneGoesThroughItAndStopsWithoutLosingTheEnd() async throws {
        let tap = OSAllocatedUnfairLock<AVAudioNodeTapBlock?>(uncheckedState: nil)
        let format = PCMDataEncoder.avFormat(for: WakeEngineAudioSource.format)!
        let filter = MusicFilter(environment: mac.environment())
        filter.queue.sync { FakeMusicMac.learnTheRoom(filter.room) }
        let input = EngineAudioInput(
            permissionProbe: .init(authorizationStatus: { .authorized }, requestAccess: { $0(true) }), sharesReplies: false,
            driver: .init(enableVoiceProcessing: { _ in }, inputFormat: { _ in format },
                          installTap: { _, _, block in tap.withLockUnchecked { $0 = block } }, removeTap: { _ in },
                          start: { _, _ in }),
            musicFilter: filter)
        let levels = input.level
        let stream = try await input.start(.init(format: WakeEngineAudioSource.format, voiceProcessing: false))
        func hear(reference: Bool) {
            let begin = mac.time.value
            mac.advance(length, filter)
            let (buffer, time) = tapBuffer(from: begin)
            tap.withLockUnchecked { $0 }?(buffer, time)
            filter.settle()
            if reference { mac.play(from: begin, seconds: length, filter) }
        }
        hear(reference: false)
        await mac.startCapture(filter, at: mac.time.value - 0.02)
        for _ in 0..<3 { hear(reference: true) }
        hear(reference: false)
        await input.stop()
        var chunks: [AudioChunk] = []
        for try await chunk in stream { chunks.append(chunk) }
        #expect(chunks.reduce(0) { $0 + $1.data.count / 2 } == 5 * frames)
        #expect(chunks[1...3].allSatisfy { ChunkRMSLevel.level(of: $0) < 0.001 })
        var heardLevels: [Float] = []
        for await level in levels {
            heardLevels.append(level)
            if heardLevels.count == 4 { break }
        }
        #expect(heardLevels[0] > 0.05 && heardLevels[1...3].allSatisfy { $0 < 0.001 }, "the level is of the clean sound")
    }

    @Test func theMicrophoneOfTheNameGoesThroughItInTheOpenWindow() async throws {
        let tap = Locked<(@Sendable (AVAudioPCMBuffer, AVAudioTime?) -> Void)?>(nil)
        let filter = MusicFilter(environment: mac.environment())
        let source = WakeEngineAudioSource(
            driver: .init(mayOpenMicrophone: { true }, open: { onBuffer, _ in
                tap.value = onBuffer
                return .init(close: {})
            }), musicFilter: filter)
        let stream = try await source.startWakeListening()
        filter.setWindowOpen(true)
        func hear(reference: Bool) {
            let begin = mac.time.value
            mac.advance(length, filter)
            let (buffer, time) = tapBuffer(from: begin)
            tap.value?(buffer, time)
            filter.settle()
            if reference { mac.play(from: begin, seconds: length, filter) }
        }
        hear(reference: false)
        await mac.startCapture(filter, at: mac.time.value - 0.02)
        for _ in 0..<3 { hear(reference: true) }
        await source.stopWakeListening()
        var levels: [Float] = []
        for await frame in stream { levels.append(frame.level) }
        #expect(levels.count == 4)
        #expect(levels[0] > 0.05 && levels[1...].allSatisfy { $0 < 0.001 })
    }
    #endif
}
