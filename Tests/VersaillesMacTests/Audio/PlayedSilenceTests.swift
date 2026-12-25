#if canImport(CoreAudio)
import CoreAudio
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

/// Recorded voices (origin and license in `NOTICE`), read into memory. Nothing is played.
struct RecordedVoice: Sendable, CustomTestStringConvertible {
    static let all = ["cadu-versai", "faber-versai", "faber-versalhes", "jeff-versailhes", "joe-sem-o-nome", "joe-versigh"].map(RecordedVoice.init)
    private static let block = 256
    private static let folder = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("Tests/Fixtures/NameSound")
    }()

    let name: String
    /// 1.5 s at 16 kHz, silence around the voice included.
    let samples: [Float]
    /// Where the voice is, in seconds: from the first 16 ms to the last that are at most 40 dB under the loudest.
    let voice: ClosedRange<Double>
    private let level: Float

    init(name: String) {
        self.name = name
        samples = ((try? AgentTestWAV.load(Self.folder.appendingPathComponent(name + ".wav")))?.samples ?? []).map { Float($0) / 32_768 }
        let levels = stride(from: 0, to: samples.count - Self.block + 1, by: Self.block).map { [samples] in
            CleanSpeech.rms(Array(samples[$0..<$0 + Self.block]))
        }
        let loud = levels.indices.filter { [least = (levels.max() ?? 0) / 100] in levels[$0] > least }
        voice = Double(loud.first ?? 0) * 0.016 ... Double((loud.last ?? 0) + 1) * 0.016
        level = (loud.reduce(0) { $0 + levels[$1] * levels[$1] } / Float(max(1, loud.count))).squareRoot()
    }

    /// The recording with its voice at `decibels` of full scale, by the moment; silence outside of it.
    func sound(at decibels: Float) -> (Double) -> Float {
        let gain = pow(10, decibels / 20) / level, samples = samples.map { $0 * gain }
        return { time in
            let index = Int((time * 16_000).rounded())
            return samples.indices.contains(index) ? samples[index] : 0
        }
    }

    var testDescription: String { name }
}

/// The line of time of these tests: an app opens the output of the Mac at 0. The capture of what it plays starts a moment
/// later, and everything was closed before.
@Suite("Audio: silence that was measured", .timeLimit(.minutes(2)))
struct PlayedSilenceTests {
    typealias Signal = (Double) -> (left: Float, right: Float)
    /// The same all the way through some moments, and nothing between them.
    private static func sounding(_ times: [ClosedRange<Double>]) -> Signal {
        { time in times.contains { $0.contains(time) } ? (0.1, 0.1) : (0, 0) }
    }

    /// What is known at `now`. The output closes at `closes`, and the capture goes on for 3 s after it.
    private func silence(closes: Double = 5, now: Double, isInside: Bool = true, capture: Double = 0.3, zerosAreSilence: Bool = true,
                         _ signal: Signal = { _ in (0, 0) }) -> PlayedSilence {
        let silence = PlayedSilence()
        silence.comesOutInside(isInside)
        silence.allClosed(at: -60, isWatched: true)
        silence.opened(at: 0)
        silence.captureBegan()
        if zerosAreSilence { silence.zerosAreSilence() }
        hear(silence, from: capture, to: min(now - 0.04, closes + 3), signal)
        if now > closes { silence.allClosed(at: closes, isWatched: true) }
        return silence
    }

    /// In the pieces of 20 ms of ScreenCaptureKit.
    private func hear(_ silence: PlayedSilence, from start: Double, to end: Double, _ signal: Signal = { _ in (0, 0) }) {
        for piece in 0..<max(0, Int(((end - start) / 0.02).rounded(.down))) {
            let begin = start + Double(piece) * 0.02
            let sound = (0..<320).map { signal(begin + Double($0) / 16_000) }
            let loudest = PlayedSilence.loudest(PlayedAudio(left: sound.map(\.left), right: sound.map(\.right)))
            silence.captured(loudest, from: begin, to: begin + 0.02)
        }
    }

    /// Of words said between two moments, asked a moment after them.
    private func isSilence(_ words: ClosedRange<Double>, after wait: Double = 0.8, closes: Double = 5, isInside: Bool = true,
                           _ signal: Signal = { _ in (0, 0) }) -> Bool {
        let now = words.upperBound + wait
        return isSilence(words, now: now, in: silence(closes: closes, now: now, isInside: isInside, signal))
    }

    private func isSilence(_ words: ClosedRange<Double>, now: Double, in silence: PlayedSilence) -> Bool {
        isSilence(wordsAt: Self.marks(words), now: now, in: silence)
    }

    private func isSilence(wordsAt marks: [Double], now: Double, in silence: PlayedSilence) -> Bool {
        if case .silence = silence.reading(ofWordsAt: marks, now: now)?.verdict { true } else { false }
    }

    /// One word after the other with no pause, about a third of a second each.
    private static func marks(_ words: ClosedRange<Double>) -> [Double] {
        let length = words.upperBound - words.lowerBound, count = max(1, Int((length / 0.35).rounded()))
        return (0...count).map { words.lowerBound + length * Double($0) / Double(count) }
    }

    // MARK: Nothing plays

    /// A page that opens the output for 5 s and plays nothing.
    @Test("an open output that plays nothing is silence wherever the words fall", arguments: [
        -1.5...0, -0.5...1.5, -0.4...0.6, -0.3...0.6, 0...2, 1...1.4, 1...3, 2...2.5, 4.2...6, 5.5...7,
    ])
    func aPageThatPlaysNothing(words: ClosedRange<Double>) {
        #expect(isSilence(words))
    }

    /// Between the output that opens and the first audio of the capture anything may have played.
    @Test func theStartOfTheCaptureIsADoubt() throws {
        #expect(!isSilence(-0.1...0.4), "as long as the words")
        #expect(!isSilence(-0.2...0.4), "more than half of them")
        #expect(!isSilence(-0.4...0.6, Self.sounding([0...0.36])), "a sound that was heard is no doubt")
        let gap = try #require(silence(now: 3).reading(ofWordsAt: Self.marks(1...2.4), now: 3)).verdict
        guard case .silence(let loudest, let seconds) = gap else { Issue.record("\(gap)"); return }
        #expect(loudest == 0 && abs(seconds - 0.4) < 0.001)
        #expect(!isSilence(2...4, now: 4.6, in: silence(now: 4.6, capture: 1.2)), "a slow start may hide a phrase")
        #expect(!isSilence(-0.5...1.5, now: 2.3, in: silence(now: 2.3, capture: 0.7)), "or two words of one")
        #expect(silence(now: 0.3).reading(ofWordsAt: Self.marks(-1...0), now: 0.3) == nil, "not started yet")
    }

    /// The microphone opened over an output that was open already.
    @Test func whatPlayedBeforeAnybodyLookedIsADoubt() {
        let silence = PlayedSilence()
        silence.opened(at: 0)
        silence.captureBegan()
        silence.zerosAreSilence()
        hear(silence, from: 0.3, to: 6)
        #expect(!isSilence(1...2, now: 2.6, in: silence))
        #expect(isSilence(3.4...4.4, now: 6, in: silence))
    }

    /// The noise of 16-bit audio, about -96 dBFS.
    @Test func theNoiseOfADigitalSilenceIsSilence() {
        var seed: UInt64 = 7
        #expect(isSilence(1...3) { _ in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Float(seed >> 62) / 32_768 - 1.5 / 32_768, 0)
        })
    }

    // MARK: A video

    /// Far lower than anybody plays a video. In one channel too: the mean of both hides nothing.
    @Test("a voice that plays low is never silence", arguments: RecordedVoice.all, [-20, -50, -60] as [Float])
    func aLowVoice(voice: RecordedVoice, decibels: Float) {
        #expect(voice.samples.count == 24_000)
        // Long after the output opened, so that nothing else is in doubt.
        let words = 5 + voice.voice.lowerBound ... 5 + voice.voice.upperBound, sound = voice.sound(at: decibels)
        for channels in [(1, 1), (1, 0), (0, 1), (1, -1)] as [(Float, Float)] {
            #expect(!isSilence(words, closes: 60) { time in
                let sample = sound(time - 5)
                return (sample * channels.0, sample * channels.1)
            }, "\(channels)")
        }
        #expect(isSilence(words, closes: 60), "without it")
    }

    /// One sentence each 2.5 s. In the pauses too: whoever speaks there speaks over a video.
    @Test("a video with pauses is a video wherever the words fall", arguments: RecordedVoice.all, [-50, -60] as [Float])
    func aVideoWithPauses(voice: RecordedVoice, decibels: Float) {
        let end = 16.0, sound = voice.sound(at: decibels)
        let silence = silence(closes: 60, now: end) { time in
            let sample = sound(time.truncatingRemainder(dividingBy: 2.5))
            return (sample, sample)
        }
        for tenth in 40..<140 {
            for length in [0.4, 1, 2.2] where Double(tenth) / 10 + length < end - 0.6 {
                let first = Double(tenth) / 10
                #expect(!isSilence(first...first + length, now: end, in: silence), "\(length) s of words at \(first)")
            }
        }
    }

    /// The end of a word may be marked early: a little after it still counts.
    @Test("a video that starts in the middle of the words and goes on is one", arguments: [6.2, 6.6, 7, 7.5, 7.9, 8.1])
    func aVideoThatStarts(at start: Double) {
        #expect(!isSilence(6...8, closes: 60, Self.sounding([start...60])))
        #expect(isSilence(6...8, closes: 60), "without it")
    }

    // MARK: A short sound

    @Test("an alert does not make the words the loudspeaker's", arguments: [
        ([5.5...6], 7...8, true), ([5.5...6], 5.2...7.2, true), ([6.2...6.7], 5...6, true),
        // Too much of the words, a word by itself, or more than one alert.
        ([5.5...6], 5.4...6.4, false), ([6.1...6.4], 6...6.5, false), ([5...5.3, 6.4...6.7], 7...9, false),
        // As long as a sentence, though it ended before them.
        ([5...6.2], 6.6...9, false),
    ] as [([ClosedRange<Double>], ClosedRange<Double>, Bool)])
    func anAlert(sounds: [ClosedRange<Double>], words: ClosedRange<Double>, isSilent: Bool) {
        #expect(isSilence(words, after: 1.2, closes: 60, Self.sounding(sounds)) == isSilent)
    }

    /// The time of a word may have the pause before it, and with a mark after the word the silence after it.
    @Test("a page that says one word is not taken for silence because of the pause around it", arguments: [
        ([10...10.4], [8, 10.4], false), ([10...10.4], [8, 11], false), ([10...10.8], [7, 10.4, 10.8], false),
        // It is over in the pause before somebody's sentence.
        ([10...10.4], [8, 11.4, 11.8, 12.2, 12.6], true),
        // Said while the capture was starting.
        ([0...0.25], [-2, 0.25], false), ([0...0.25], [-2, 0.8], false), ([], [-2, 0.7, 1.1, 1.5], true),
    ] as [([ClosedRange<Double>], [Double], Bool)])
    func aWordByItself(sounds: [ClosedRange<Double>], marks: [Double], isSilent: Bool) {
        let now = marks[marks.count - 1] + 1
        #expect(isSilence(wordsAt: marks, now: now, in: silence(closes: 60, now: now, Self.sounding(sounds))) == isSilent)
    }

    /// It opens the output itself, and most of it is over before the capture starts.
    @Test func anAlertThatOpensTheOutput() {
        #expect(isSilence(1...2.5, Self.sounding([0...0.5])))
        #expect(!isSilence(0...1, Self.sounding([0...0.5])))
    }

    @Test func itHasToBeOver() {
        #expect(!isSilence(5...7, after: 0.3, closes: 60, Self.sounding([6.6...7.1])), "nobody knows whether it goes on")
        #expect(isSilence(5...7, after: 0.7, closes: 60, Self.sounding([6.6...7.1])))
    }

    /// An alert that ended more than half a second before "sim". Through AirPlay it is heard with the word.
    @Test func whatComesOutLateMayBeInTheWords() {
        let alert = Self.sounding([5...5.4])
        #expect(isSilence(6...6.4, closes: 60, isInside: true, alert))
        #expect(!isSilence(6...6.4, closes: 60, isInside: false, alert))
        #expect(isSilence(6...8, closes: 60, isInside: false, alert), "one word of many")
    }

    // MARK: What counts as proof

    @Test func theZerosOfARefusalAreNotSilence() {
        let refused = silence(now: 4, zerosAreSilence: false)
        #expect(refused.reading(ofWordsAt: Self.marks(1...3), now: 4) == nil)
        // Sound: it was allowed all along.
        hear(refused, from: 3.96, to: 4, Self.sounding([3...5]))
        #expect(isSilence(1...3, now: 4, in: refused))
        // And the next capture may be refused again.
        refused.captureBegan()
        hear(refused, from: 5, to: 12)
        #expect(!isSilence(9...11, now: 12, in: refused))
    }

    /// An app that plays on another device than the one of the system: that one stays closed.
    @Test func whatTheCaptureHearsCountsMoreThanAClosedOutput() {
        let silence = PlayedSilence()
        silence.allClosed(at: -60, isWatched: true)
        silence.captureBegan()
        silence.zerosAreSilence()
        hear(silence, from: 0, to: 6) { $0 > 1 && $0 < 5 ? (0.1, 0.1) : (0, 0) }
        #expect(!isSilence(2...4, now: 6, in: silence))
        #expect(PlayedSilence().reading(ofWordsAt: Self.marks(2...4), now: 6) == nil)
        let closed = PlayedSilence()
        closed.allClosed(at: -60, isWatched: true)
        #expect(closed.reading(ofWordsAt: Self.marks(2...4), now: 6) == nil, "and by itself it says nothing")
    }

    @Test func theCaptureHasToReachTheEndOfTheWords() {
        #expect(!isSilence(1...3, now: 3.2, in: silence(now: 2.9)))
    }

    /// The microphone opens, everything is closed, and the words come at once. Of what played before nothing is left, but
    /// where the sound may be held back.
    @Test("the words come right after the first look", arguments: [
        (0.2...2, true, true), (0.2...2, false, false), (-0.4...1.4, true, false),
    ])
    func theFirstLook(words: ClosedRange<Double>, isInside: Bool, isSilent: Bool) {
        let silence = PlayedSilence()
        silence.comesOutInside(isInside)
        silence.allClosed(at: -0.5, isWatched: true)
        silence.opened(at: 0)
        silence.captureBegan()
        silence.zerosAreSilence()
        hear(silence, from: 0.3, to: 5)
        #expect(isSilence(words, now: 5, in: silence) == isSilent)
    }

    /// A microphone hands over to the next one, and nobody looks at the output meanwhile. The sound may be held back.
    @Test("a moment with nobody looking", arguments: [(0.6, true), (2.5, false)])
    func nobodyLooks(seconds: Double, isSilent: Bool) {
        let silence = PlayedSilence()
        silence.allClosed(at: -60, isWatched: true)
        silence.leftUnwatched(at: -0.4 - seconds)
        silence.allClosed(at: -0.4, isWatched: true)
        silence.opened(at: 0)
        silence.captureBegan()
        silence.zerosAreSilence()
        hear(silence, from: 0.3, to: 5)
        #expect(isSilence(1...2.5, now: 5, in: silence) == isSilent)
    }

    @Test func itSaysHowLongTheOutputWasOpenAndWhatWasHeardLately() throws {
        let page = try #require(silence(now: 4).reading(ofWordsAt: Self.marks(2...3), now: 4))
        #expect(abs(page.openFor - 3.1) < 0.001 && !page.heardLately)
        #expect(try #require(silence(now: 7).reading(ofWordsAt: Self.marks(5.5...6.5), now: 7)).openFor == 0, "closed by then")
        let long = silence(closes: 60, now: 20, Self.sounding([5...5.4]))
        #expect(try #require(long.reading(ofWordsAt: Self.marks(13...14), now: 20)).heardLately)
        #expect(try #require(long.reading(ofWordsAt: Self.marks(17...18), now: 20)).heardLately == false)
        let before = PlayedSilence()
        before.captureBegan()
        before.zerosAreSilence()
        hear(before, from: 0, to: 5)
        #expect(try #require(before.reading(ofWordsAt: Self.marks(3.5...4), now: 5)).openFor == .infinity, "open before anybody looked")
    }

    /// A capture that hears nothing from an app that has its output open for long may be deaf to it.
    @Test func itSaysWhetherAnythingWasHeardSinceTheOutputOpened() throws {
        func heardSince(_ silence: PlayedSilence, words: ClosedRange<Double>, now: Double) throws -> Bool {
            try #require(silence.reading(ofWordsAt: Self.marks(words), now: now)).heardSince
        }
        // The song was paused half a minute ago, and the output stayed open.
        let paused = silence(closes: 90, now: 60, Self.sounding([1...20]))
        #expect(try heardSince(paused, words: 55...57, now: 60))
        #expect(try !heardSince(silence(closes: 90, now: 60), words: 55...57, now: 60))
        // Another app opened it again, and that one gave nothing.
        paused.allClosed(at: 60, isWatched: true)
        paused.opened(at: 62)
        hear(paused, from: 62.3, to: 80)
        #expect(try !heardSince(paused, words: 75...77, now: 80))
        // Nor is it known what closed and opened while nobody looked.
        let left = silence(closes: 90, now: 10, Self.sounding([1...9]))
        left.leftUnwatched(at: 10)
        hear(left, from: 12, to: 40)
        #expect(try !heardSince(left, words: 35...37, now: 40))
    }
}

#if canImport(CoreAudio)
@Suite("Audio: an output that is open and nobody hears")
struct OpenOutputTests {
    /// `silence` is why nobody hears what plays.
    @Test("sound that nobody hears is no sound", arguments: [
        (true, "muted", false), (nil, "muted", false), (true, "quiet loudest=-inf dB gap=0.40 s", false),
        (true, nil, true), (nil, nil, nil), (false, "muted", false), (false, nil, false),
    ] as [(Bool?, String?, Bool?)])
    func whatNobodyHears(playing: Bool?, silence: String?, heard: Bool?) {
        var lines: [String] = []
        #expect(CoreAudioPlaybackProbe.isAudible(playing, inTheEars: { false }, silence: { silence }, told: MacLockedState(false),
                                                 log: { lines.append($0) }) == heard)
        #expect(lines == (playing != false && silence != nil ? ["sound taken for silence reason=\(silence!)"] : []))
    }

    @Test func eachTimeIsToldOnce() {
        let told = MacLockedState(false)
        var lines: [String] = []
        func look(_ playing: Bool, _ silence: String?, inTheEars: Bool = false) {
            _ = CoreAudioPlaybackProbe.isAudible(playing, inTheEars: { inTheEars }, silence: { silence }, told: told, log: { lines.append($0) })
        }
        for _ in 0..<3 { look(true, "muted") }
        #expect(lines.count == 1)
        look(false, nil)
        look(true, "muted")
        #expect(lines.count == 2, "it closed and opened again")
        look(true, nil)
        look(true, "quiet")
        #expect(lines.last == "sound taken for silence reason=quiet" && lines.count == 3)
        look(true, "quiet", inTheEars: true)
        #expect(lines.count == 3)
    }

    @Test("an output has no volume only by its own word", arguments: [
        (true, 1, 0, true), (true, nil, nil, true), (false, 0, -63.5, true), (false, 0, nil, true),
        // It says nothing, as some HDMI and AirPlay ones, or that its lowest step still plays.
        (false, nil, nil, false), (false, nil, -40, false), (false, 0, -28, false), (false, 0.1, -50, false),
    ] as [(Bool, Float?, Float?, Bool)])
    func muted(isMuted: Bool, slider: Float?, decibels: Float?, isSilent: Bool) {
        #expect(SystemOutput.isSilent(isMuted: isMuted, slider: slider, decibels: decibels) == isSilent)
    }

    /// An app may play on another output than the one of the system. Here only the number 1 is muted.
    @Test("muted is every output that something plays on", arguments: [
        ([[1]], true), ([[1], [1]], true), ([], true), ([[1], [2]], false), ([[1, 2]], false), ([[1], []], false), ([nil], false), (nil, false),
    ] as [([[AudioObjectID]?]?, Bool)])
    func whereItPlays(devices: [[AudioObjectID]?]?, isMuted: Bool) {
        #expect(CoreAudioPlaybackProbe.isMuted(devices, isSilent: { $0 == 1 }) == isMuted)
    }

    @Test func onlyTheLoudspeakerOfTheMacIsSurelyInTime() {
        #expect(SystemOutput.isInside(source: 0x6973_706B, transport: kAudioDeviceTransportTypeBuiltIn))
        #expect(!SystemOutput.isInside(source: 0x6864_706E, transport: kAudioDeviceTransportTypeBuiltIn), "the jack")
        #expect(!SystemOutput.isInside(source: nil, transport: kAudioDeviceTransportTypeHDMI))
        #expect(!SystemOutput.isInside(source: nil, transport: nil))
    }

    private static let page = "/Applications/Navegador.app/Contents/Frameworks/Ajudante.app/Contents/MacOS/Ajudante"
    private static let webProcess = "/System/Library/Frameworks/Web.framework/XPCServices/Som.xpc/Contents/MacOS/Som"
    private static let service = "/usr/libexec/servicod"

    /// "Dá play no filme" opens the window as the film begins. One with copy protection may come as zeros, and what is said in it before
    /// `longestAlert` would count as said in a silent room. The screen kept on tells it from an alert, and from a page that is paused.
    @Test("a film that has just begun may be one that the capture does not hear", arguments: [1.0, 4, 9.9])
    func aFilmThatHasJustBegun(openFor: Double) {
        let reading = PlayedSilence.Reading(verdict: .silence(loudest: 0, gap: 0), openFor: openFor, heardLately: false, heardSince: false)
        #expect(CoreAudioPlaybackProbe.mayBeUnheard([(usesMicrophone: false, path: Self.page)], reading, displayStaysOn: { true }) != nil)
    }

    @Test("a capture may be deaf to some of what plays", arguments: [
        ([(false, OpenOutputTests.page)], 4, nil, true, "film"), ([(false, OpenOutputTests.webProcess)], 4, nil, true, "film"), ([], 4, nil, false, nil),
        // Without the screen kept on, an output that a page opened and forgot; heard since then, an alert or a pause.
        ([(false, OpenOutputTests.page)], 4, nil, false, nil), ([(false, OpenOutputTests.page)], 4, 2, true, nil),
        ([(false, OpenOutputTests.page), (true, OpenOutputTests.page)], 4, 2, false, "call"),
        // What another device sends to this Mac is played by a service of the system.
        ([(false, OpenOutputTests.page), (false, OpenOutputTests.service)], 4, nil, false, "service"), ([(false, nil)], 4, nil, false, "service"),
        ([(false, OpenOutputTests.service)], 60, 30, false, "service"), ([(false, OpenOutputTests.service)], 60, 4, false, nil),
        // Open for long and never heard: a song or a film that is protected gives this too.
        ([(false, OpenOutputTests.page)], 10, nil, false, "unheard"), ([(false, OpenOutputTests.page)], 9.9, nil, false, nil),
        // Paused, or a silent moment of a film: the screen is kept on until the pause.
        ([(false, OpenOutputTests.page)], 60, 30, false, nil), ([(false, OpenOutputTests.page)], .infinity, 4, true, "film"),
    ] as [([(Bool, String?)], Double, Double?, Bool, String?)])
    func whatACaptureMayMiss(playing: [(Bool, String?)], openFor: Double, heardBefore: Double?, displayStaysOn: Bool, why: String?) {
        let reading = PlayedSilence.Reading(verdict: .silence(loudest: 0, gap: 0), openFor: openFor,
                                            heardLately: heardBefore.map { $0 < PlayedSilence.lately } == true, heardSince: heardBefore != nil)
        #expect(CoreAudioPlaybackProbe.mayBeUnheard(playing.map { (usesMicrophone: $0.0, path: $0.1) }, reading,
                                                    displayStaysOn: { displayStaysOn }) == why)
    }
}
#endif
