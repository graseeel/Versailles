import Foundation
import Testing
import VersaillesCore
@testable import VersaillesWindows

/// The loopback and the output, with devices of the test. The rented machine has no sound card: a real capture is
/// for a PC that has one (`versailles-win hear-output`).
@Suite("what this computer plays")
struct WindowsLoopbackTests {
    @Test func headphonesAndMuteAreNotSoundTheMicrophoneHears() {
        let speakers = SystemOutput(device: 1, input: 2, isHeadphones: false, gain: 0.5)
        let ears = SystemOutput(device: 1, input: 2, isHeadphones: true, gain: 0.5)
        let muted = SystemOutput(device: 1, input: 2, isHeadphones: false, gain: 0)
        #expect(CoreAudioPlaybackProbe.isAudible(true, output: speakers) == true)
        #expect(CoreAudioPlaybackProbe.isAudible(true, output: ears) == false)
        #expect(CoreAudioPlaybackProbe.isAudible(true, output: muted) == false)
        #expect(CoreAudioPlaybackProbe.isAudible(false, output: speakers) == false)
        #expect(CoreAudioPlaybackProbe.isAudible(nil, output: speakers) == nil)
    }

    @Test func aHoleInTheLoopbackIsFilledWithSilence() throws {
        let capture = WindowsLoopbackCapture(device: NativeLoopback(
            hasOutput: { true }, start: { _, _, _ in UnsafeMutableRawPointer(bitPattern: 1) }, stop: { _ in }))
        let heard = OSAllocatedUnfairLock(initialState: [(PlayedAudio, Double)]())
        _ = try capture.open(onAudio: { audio, time in heard.withLock { $0.append((audio, time)) } }, onStop: { _ in })
        let tone = [Float](repeating: 0.2, count: 160)
        tone.withUnsafeBufferPointer { left in
            capture.take(left: left.baseAddress!, right: left.baseAddress!, frames: 160, firstAt: 1)
            capture.take(left: left.baseAddress!, right: left.baseAddress!, frames: 160, firstAt: 1.05)
        }
        let pieces = heard.withLock { $0 }
        #expect(pieces.count == 3)
        #expect(pieces[1].0.hasSound == false)
        #expect(pieces[1].0.frames == 640, "50 ms at 16 kHz, minus the 10 ms already given")
        #expect(abs(pieces[1].1 - 1.01) < 0.001)
        #expect(pieces[2].0.hasSound)
    }

    @Test func withoutAnOutputTheFilterMayNotCapture() {
        let capture = WindowsLoopbackCapture(device: NativeLoopback(hasOutput: { false }, start: { _, _, _ in nil }, stop: { _ in }))
        #expect(!SystemAudioReference.Driver.windows(capture).mayCapture())
        #expect(throws: VersaillesError.self) {
            _ = try capture.open(onAudio: { _, _ in }, onStop: { _ in })
        }
    }

    /// Without a choice of the person, the sound only goes down when the filter cannot hear what plays.
    @Test func theSoundOnlyGoesDownWhenTheFilterCannotHearWhatPlays() throws {
        let suite = "Versailles.WindowsLoopbackTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let heard = WindowsLoopbackCapture(device: NativeLoopback(hasOutput: { true }, start: { _, _, _ in nil }, stop: { _ in }))
        let unheard = WindowsLoopbackCapture(device: NativeLoopback(hasOutput: { false }, start: { _, _, _ in nil }, stop: { _ in }))
        #expect(!ListeningVolume.rule(defaults: defaults,
                                      separatesVoice: { SystemAudioReference.Driver.windows(heard).mayCapture() })())
        #expect(ListeningVolume.rule(defaults: defaults,
                                     separatesVoice: { SystemAudioReference.Driver.windows(unheard).mayCapture() })())
        defaults.set(true, forKey: ListeningVolume.enabledKey)
        #expect(ListeningVolume.rule(defaults: defaults,
                                     separatesVoice: { SystemAudioReference.Driver.windows(heard).mayCapture() })(),
                "the person's choice rules")
    }

    @Test func theHearReportSaysWhatItHeard() {
        #expect(WindowsLoopbackHear.line(.init(heardSound: true, seconds: 3, loudest: 0.25, why: nil))
            == "ouvi som, por 3.0 s, com volume 0.250")
        #expect(WindowsLoopbackHear.line(.init(heardSound: false, seconds: 3, loudest: 0, why: nil))
            .hasPrefix("ouvi só silêncio"))
        #expect(WindowsLoopbackHear.line(.init(heardSound: false, seconds: 0, loudest: 0, why: "no output to listen to"))
            .contains("não ouvi"))
    }
}
