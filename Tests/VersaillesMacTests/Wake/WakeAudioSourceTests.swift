import AVFoundation
import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesMac

@Suite("Wake: its microphone", .timeLimit(.minutes(3)))
struct WakeAudioSourceTests {
    /// The hardware's side: what was opened and closed, and a way to send sound and changes.
    private final class Device: @unchecked Sendable {
        let allowed = Locked(true)
        let failures = Locked(0)
        let log = Locked<[String]>([])
        let taps = Locked<[@Sendable (AVAudioPCMBuffer) -> Void]>([])
        let changes = Locked<[@Sendable () -> Void]>([])

        var driver: WakeEngineAudioSource.Driver {
            .init(mayOpenMicrophone: { self.allowed.value }, open: { onBuffer, onChange in
                if self.failures.update({ $0 -= 1; return $0 >= 0 }) {
                    self.log.update { $0.append("fail") }
                    throw VersaillesError.providerUnavailable("no device")
                }
                self.log.update { $0.append("open") }
                self.taps.update { $0.append({ onBuffer($0, nil) }) }
                self.changes.update { $0.append(onChange) }
                return .init(close: { self.log.update { $0.append("close") } })
            })
        }
    }

    private let device = Device()
    private func source() -> WakeEngineAudioSource {
        WakeEngineAudioSource(driver: device.driver, reopenDelays: [.milliseconds(1), .milliseconds(1)])
    }

    private func sound(frames: AVAudioFrameCount = 4096) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1,
                                                interleaved: false))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try #require(buffer.floatChannelData)[0]
        for index in 0..<Int(frames) { samples[index] = 0.5 * sin(Float(index) * 0.05) }
        return buffer
    }

    @Test func withoutPermissionItNeverTouchesTheMicrophone() async {
        device.allowed.value = false
        await #expect(throws: VersaillesError.self) { try await source().startWakeListening() }
        #expect(device.log.value.isEmpty, "no engine: creating one could ask the person")
    }

    @Test func buffersBecome16kMonoWithTheirLevel() async throws {
        let source = source()
        let frames = try await source.startWakeListening()
        let tap = try #require(device.taps.value.first)
        for _ in 0..<3 { tap(try sound()) }
        await source.stopWakeListening()
        var received: [WakeAudioFrame] = []
        for await frame in frames { received.append(frame) }
        #expect(received.count == 3)
        #expect(received.allSatisfy { $0.chunk.format == WakeEngineAudioSource.format && $0.level > 0.2 })
        let samples = received.reduce(0) { $0 + $1.chunk.data.count / 2 }
        #expect(abs(samples - 4096) < 128, "three buffers of 48 kHz are one third of the samples at 16 kHz")
        #expect(device.log.value == ["open", "close"])
        let buffer = try sound()
        #expect(abs(WakeFrameEncoder.level(of: buffer) - RMSLevel.level(of: buffer)) < 0.0001)
    }

    @Test func givingWayDropsTheAudioAndIgnoresTheOtherMicrophonesChange() async throws {
        let source = source()
        let frames = try await source.startWakeListening()
        source.yieldWakeMicrophone()
        let tap = try #require(device.taps.value.first)
        tap(try sound())
        let change = try #require(device.changes.value.first)
        change()
        try await Task.sleep(for: .milliseconds(20))
        #expect(device.log.value == ["open"], "the request's engine changed the configuration: do not reopen now")
        await source.stopWakeListening()
        for await _ in frames { Issue.record("audio after giving way") }
        #expect(device.log.value == ["open", "close"])
    }

    /// Said while the request's microphone opened: the next one who listens has it, and this microphone is still the same.
    @Test func givingWayKeepsTheAudioForTheNextAndTheSameMicrophoneComesBack() async throws {
        let time = Locked<UInt64>(5_000_000_000)
        let tail = MicrophoneTail(now: { time.value })
        tail.keep(true)
        let source = WakeEngineAudioSource(driver: device.driver, tail: tail, hostTime: { time.value })
        let first = try await source.startWakeListening()
        func hear() throws {
            time.update { $0 += 85_333_333 }
            let tap = try #require(device.taps.value.first)
            tap(try sound())
        }
        try hear()
        source.yieldWakeMicrophone()
        try hear()
        try hear()
        let again = try await source.startWakeListening()
        var heard: [WakeAudioFrame] = []
        for await frame in first { heard.append(frame) }
        #expect(heard.count == 1, "whoever listened before heard nothing after giving way")
        try hear()
        #expect(device.log.value == ["open"])
        await source.stopWakeListening()
        heard = []
        for await frame in again { heard.append(frame) }
        #expect(heard.count == 4)
        #expect(heard.map { Int($0.age / .milliseconds(1)) } == [255, 170, 85, 0])
        #expect(device.log.value == ["open", "close"])
    }

    /// The request's microphone brings 21 ms at a time: all it kept comes in one go, before anybody reads the first piece.
    @Test func allThatWasKeptReachesWhoListens() async throws {
        let time = Locked<UInt64>(5_000_000_000)
        let tail = MicrophoneTail(now: { time.value })
        tail.keep(true)
        let pieces = Int(MicrophoneTail.seconds * 1000 / 21)
        func request() {
            time.update { $0 += 21_000_000 }
            let chunk = AudioChunk(format: WakeEngineAudioSource.format, data: Data(count: 21 * 32), hostTimeNanos: time.value)
            _ = tail.take(chunk, level: 0.1, from: .request, keeps: true)
        }
        for _ in 0..<pieces { request() }
        let source = WakeEngineAudioSource(driver: device.driver, tail: tail, hostTime: { time.value })
        let frames = try await source.startWakeListening()
        request()
        time.update { $0 += 64_000_000 }
        let tap = try #require(device.taps.value.first)
        tap(try sound())
        await source.stopWakeListening()
        var heard: [WakeAudioFrame] = []
        for await frame in frames { heard.append(frame) }
        #expect(try #require(heard.first).age > .seconds(MicrophoneTail.seconds - 0.1), "the start of the sentence is the first to go")
        #expect(heard.count >= pieces)
    }

    @Test func aMicrophoneWhoseDeviceChangedMeanwhileOpensAnew() async throws {
        let tail = MicrophoneTail(now: { 0 })
        tail.keep(true)
        let source = WakeEngineAudioSource(driver: device.driver, tail: tail)
        _ = try await source.startWakeListening()
        source.yieldWakeMicrophone()
        let change = try #require(device.changes.value.first)
        change()
        try await Task.sleep(for: .milliseconds(20))
        #expect(device.log.value == ["open"])
        _ = try await source.startWakeListening()
        #expect(device.log.value == ["open", "close", "open"])
        await source.stopWakeListening()
    }

    @Test func anotherDeviceReopensAndTheSameStreamGoesOn() async throws {
        let source = source()
        let frames = try await source.startWakeListening()
        device.failures.value = 1
        let change = try #require(device.changes.value.first)
        change()
        change()
        await waitWhile { device.taps.value.count < 2 }
        #expect(device.log.value == ["open", "close", "fail", "open"], "two notices of one change reopen once")
        let oldTap = try #require(device.taps.value.first)
        let newTap = try #require(device.taps.value.dropFirst().first, "The new device did not install a tap")
        oldTap(try sound())
        newTap(try sound())
        await source.stopWakeListening()
        var count = 0
        for await _ in frames { count += 1 }
        #expect(count == 1, "the old engine's late buffer does not count")
    }

    @Test func aDeviceThatDoesNotComeBackEndsTheStream() async throws {
        let source = source()
        let frames = try await source.startWakeListening()
        device.failures.value = 10
        let change = try #require(device.changes.value.first)
        change()
        for await _ in frames {}
        #expect(device.log.value == ["open", "close", "fail", "fail"])
    }

    /// The app's own work at rest (level, conversion, detector) for one minute of a quiet room. The
    /// printed cost leaves out the system's part of an open microphone, and counts the tests running beside this one.
    @Test func aQuietMinuteNeverReachesTheRecognizer() async throws {
        let source = source()
        let recognizer = ScriptedWakeRecognizer()
        let listener = WakeListener(
            settings: WakeSettings(isEnabled: true, preferredLanguages: ["pt-BR"]), audio: source,
            recognizer: recognizer, handler: Nobody(), locale: "pt-BR")
        await listener.start()
        await listener.settle()
        let buffer = try sound()
        let samples = try #require(buffer.floatChannelData)[0]
        for index in 0..<4096 { samples[index] *= 0.004 }
        let buffers = 60 * 48_000 / 4096
        func processorTime() -> Double {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
                + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
        }
        // The first buffer pays for the converter and the libraries, once.
        let tap = try #require(device.taps.value.first)
        tap(buffer)
        try await Task.sleep(for: .milliseconds(20))
        let before = processorTime()
        for index in 0..<buffers {
            tap(buffer)
            // Real time gives the listener 85 ms between buffers.
            if index.isMultiple(of: 16) { try await Task.sleep(for: .milliseconds(1)) }
        }
        let spent = processorTime() - before
        print("wake rest cost cpu=\(String(format: "%.3f", spent / 60 * 100))% of a core (process-wide)")
        #expect(recognizer.sessions.value.isEmpty, "a quiet room never reaches the recognizer")
        await listener.shutdown()
    }

    private struct Nobody: WakeActivationHandler {
        func prepareVoiceMode(_ call: WakeActivation) async {}
        func dismissPreparedVoiceMode() async {}
        func openVoiceMode(_ activation: WakeActivation) async {}
        func followUpWindowChanged(isOpen: Bool, until: ContinuousClock.Instant?) async {}
    }

    @Test func thePermissionAndTheModelAreOnlyRead() async {
        func reason(_ readiness: AppleSpeechReadiness, allowed: Bool) async -> WakeUnavailability? {
            await AppleWakeRecognizer.unavailability(locale: "pt-BR", mayOpenMicrophone: { allowed },
                                                     readiness: { _ in readiness })
        }
        #expect(await reason(.ready, allowed: true) == nil)
        #expect(await reason(.ready, allowed: false) == .microphonePermission)
        #expect(await reason(.needsDownload, allowed: true) == .speechModelNotInstalled)
        #expect(await reason(.languageUnsupported, allowed: false) == .languageNotSupported)
        #expect(await reason(.requiresNewerMacOS, allowed: false) == .requiresNewerSystem)
    }
}
