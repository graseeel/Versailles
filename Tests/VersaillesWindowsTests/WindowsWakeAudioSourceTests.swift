import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesWindows

@Suite("Wake: its microphone on Windows", .timeLimit(.minutes(3)))
struct WindowsWakeAudioSourceTests {
    private final class Device: @unchecked Sendable {
        let allowed = Locked(true)
        let failures = Locked(0)
        let log = Locked<[String]>([])
        let chunks = Locked<[@Sendable (AudioChunk, Float) -> Void]>([])
        let gone = Locked<[@Sendable () -> Void]>([])

        var driver: WindowsWakeAudioSource.Driver {
            .init(mayOpenMicrophone: { self.allowed.value }, open: { onChunk, onGone in
                if self.failures.update({ $0 -= 1; return $0 >= 0 }) {
                    self.log.update { $0.append("fail") }
                    throw VersaillesError.providerUnavailable("no device")
                }
                self.log.update { $0.append("open") }
                self.chunks.update { $0.append(onChunk) }
                self.gone.update { $0.append(onGone) }
                return .init(close: { self.log.update { $0.append("close") } })
            })
        }
    }

    private let device = Device()
    private func source() -> WindowsWakeAudioSource {
        WindowsWakeAudioSource(driver: device.driver, reopenDelays: [.milliseconds(1), .milliseconds(1)])
    }

    /// 80 ms of a tone at 16 kHz.
    private func sound(frames: Int = 1_280, level: Float = 0.4) -> (AudioChunk, Float) {
        var data = Data(count: frames * 2)
        data.withUnsafeMutableBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for index in 0..<frames { samples[index] = Int16(level * Float(sqrt(2.0)) * 32_767 * sin(Float(index) * 0.05)) }
        }
        let chunk = AudioChunk(format: WindowsWakeAudioSource.format, data: data, hostTimeNanos: 1)
        return (chunk, WindowsWakeAudioSource.level(of: chunk))
    }

    @Test func withoutPermissionItNeverTouchesTheMicrophone() async {
        device.allowed.value = false
        await #expect(throws: VersaillesError.self) { try await source().startWakeListening() }
        #expect(device.log.value.isEmpty, "no device: opening one could ask the person")
    }

    @Test func stoppedWhileOpeningClosesTheDeviceWhenItArrives() async throws {
        let log = Locked<[String]>([])
        let slow = WindowsWakeAudioSource.Driver(mayOpenMicrophone: { true }, open: { _, _ in
            log.update { $0.append("opening") }
            try await Task.sleep(for: .milliseconds(30))
            log.update { $0.append("open") }
            return .init(close: { log.update { $0.append("close") } })
        })
        let source = WindowsWakeAudioSource(driver: slow, reopenDelays: [])
        let started = Task { try await source.startWakeListening() }
        await waitWhile { !log.value.contains("opening") }
        await source.stopWakeListening()
        _ = try? await started.value
        #expect(log.value == ["opening", "open", "close"], "a device that arrives after the stop is closed at once, never left open")
    }

    @Test func piecesKeepTheirFormatAndLevel() async throws {
        let source = source()
        let frames = try await source.startWakeListening()
        let piece = sound()
        for _ in 0..<3 { device.chunks.value[0](piece.0, piece.1) }
        await source.stopWakeListening()
        var received: [WakeAudioFrame] = []
        for await frame in frames { received.append(frame) }
        #expect(received.count == 3)
        #expect(received.allSatisfy { $0.chunk.format == WindowsWakeAudioSource.format },
                "formats: \(received.map { $0.chunk.format })")
        #expect(received.allSatisfy { $0.level > 0.2 }, "levels: \(received.map { $0.level }), source: \(piece.1)")
        #expect(device.log.value == ["open", "close"])
        #expect(abs(WindowsWakeAudioSource.level(of: piece.0) - ChunkRMSLevel.level(of: piece.0)) < 0.0001)
    }

    @Test func givingWayDropsTheAudioAndIgnoresTheOtherMicrophonesChange() async throws {
        let source = source()
        let frames = try await source.startWakeListening()
        source.yieldWakeMicrophone()
        let piece = sound()
        device.chunks.value[0](piece.0, piece.1)
        device.gone.value[0]()
        try await Task.sleep(for: .milliseconds(20))
        #expect(device.log.value == ["open"], "the request's microphone changed the device: do not reopen now")
        await source.stopWakeListening()
        for await _ in frames { Issue.record("audio after giving way") }
        #expect(device.log.value == ["open", "close"])
    }

    @Test func anotherDeviceReopensAndTheSameStreamGoesOn() async throws {
        let source = source()
        let frames = try await source.startWakeListening()
        device.failures.value = 1
        device.gone.value[0]()
        device.gone.value[0]()
        await waitWhile { device.chunks.value.count < 2 }
        #expect(device.log.value == ["open", "close", "fail", "open"], "two notices of one change reopen once")
        let piece = sound()
        device.chunks.value[0](piece.0, piece.1)
        device.chunks.value[1](piece.0, piece.1)
        await source.stopWakeListening()
        var count = 0
        for await _ in frames { count += 1 }
        #expect(count == 1, "the old device's late piece does not count")
    }

    @Test func aDeviceThatDoesNotComeBackEndsTheStream() async throws {
        let source = source()
        let frames = try await source.startWakeListening()
        device.failures.value = 10
        device.gone.value[0]()
        for await _ in frames {}
        #expect(device.log.value == ["open", "close", "fail", "fail"])
    }

    /// A quiet room never starts the recognizer: the gate of ``WakeListener`` waits for a voice.
    @Test func aQuietMinuteNeverReachesTheRecognizer() async throws {
        let source = source()
        let recognizer = ScriptedWakeRecognizer()
        let listener = WakeListener(
            settings: WakeSettings(isEnabled: true, preferredLanguages: ["pt-BR"]), audio: source,
            recognizer: recognizer, handler: Nobody(), locale: "pt-BR")
        await listener.start()
        await listener.settle()
        let quiet = sound(level: 0.002)
        device.chunks.value[0](quiet.0, quiet.1)
        try await Task.sleep(for: .milliseconds(20))
        for index in 0..<(60 * 1_000 / 80) {
            device.chunks.value[0](quiet.0, quiet.1)
            if index.isMultiple(of: 16) { try await Task.sleep(for: .milliseconds(1)) }
        }
        #expect(recognizer.sessions.value.isEmpty, "a quiet room never reaches the recognizer")
        await listener.shutdown()
    }

    private struct Nobody: WakeActivationHandler {
        func prepareVoiceMode(_ call: WakeActivation) async {}
        func dismissPreparedVoiceMode() async {}
        func openVoiceMode(_ activation: WakeActivation) async {}
        func followUpWindowChanged(isOpen: Bool, until: ContinuousClock.Instant?) async {}
    }
}
