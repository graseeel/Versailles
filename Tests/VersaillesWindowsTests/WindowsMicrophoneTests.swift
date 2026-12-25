import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesWindows

/// The real code of the microphone over a device of the test: nothing here opens the one of the computer.
@Suite("the microphone, down to the device", .timeLimit(.minutes(1)))
struct WindowsMicrophoneTests {
    private static let configuration = AudioInputConfiguration(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
                                                               voiceProcessing: false)
    private static let second: UInt64 = 1_000_000_000

    /// 10 ms at 16 kHz, all of the same value.
    private static func packet(_ value: Int16, flags: UInt32 = 0, began: UInt64 = 0) -> FakeWindowsMicrophone.Packet {
        .init(samples: Array(repeating: value, count: 160), flags: flags, began: began)
    }

    private static func samples(_ chunk: AudioChunk) -> [Int16] {
        chunk.data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    }

    /// It used to look every 5 ms, with a person speaking or not.
    @Test func itSleepsUntilTheDeviceHasSound() async throws {
        let device = FakeWindowsMicrophone(), input = WindowsAudioInput(device: device.opened)
        let heard = try await input.start(Self.configuration)
        await device.isListenedTo()
        #expect(device.asked.flags & 0x0004_0000 != 0, "AUDCLNT_STREAMFLAGS_EVENTCALLBACK")
        #expect(device.asked.hadAnEventAtTheStart)
        device.hear([Self.packet(1), Self.packet(2)])
        var all = heard.makeAsyncIterator()
        #expect(try await all.next().map(Self.samples) == Array(repeating: 1, count: 160))
        #expect(try await all.next().map(Self.samples) == Array(repeating: 2, count: 160))
        await input.stop()
        #expect(device.asked.stops == 1 && device.references == 0, "closed, and nothing of it is kept")
    }

    /// The moment was the one it came out of Windows, by the time of day: late, and jumping when Windows sets the clock right.
    @Test func whatIsHeardHasTheMomentTheDeviceHeardIt() async throws {
        let device = FakeWindowsMicrophone(), input = WindowsAudioInput(device: device.opened)
        let heard = try await input.start(Self.configuration)
        await device.isListenedTo()
        // Whole units of the clock of Windows, 100 ns each.
        let began = (WindowsAudioInput.hostTimeNanos() - Self.second / 4) / 100 * 100
        device.hear([Self.packet(1, began: began), Self.packet(2, began: began + 10_000_000)])
        var all = heard.makeAsyncIterator()
        #expect(try await all.next()?.hostTimeNanos == began + 10_000_000)
        #expect(try await all.next()?.hostTimeNanos == began + 20_000_000)
        await input.stop()
    }

    /// Some devices tell nothing, or a moment to come, or one of another day.
    @Test func aMomentThatCannotBeIsTheOneTheSoundCame() async throws {
        let device = FakeWindowsMicrophone(), input = WindowsAudioInput(device: device.opened)
        let heard = try await input.start(Self.configuration)
        await device.isListenedTo()
        var all = heard.makeAsyncIterator()
        for (flags, ahead) in [(4, -0.25), (0, nil), (0, 60), (0, -60)] as [(UInt32, Double?)] {
            let before = WindowsAudioInput.hostTimeNanos()
            let began = ahead.map { UInt64(max(0, Double(before) + $0 * 1e9)) } ?? 0
            device.hear([Self.packet(1, flags: flags, began: began)])
            let moment = try #require(try await all.next()?.hostTimeNanos)
            #expect((before...WindowsAudioInput.hostTimeNanos()).contains(moment), "flags \(flags), \(String(describing: ahead)) s ahead")
        }
        await input.stop()
    }

    /// The person let go with the last syllable: what the device already has goes with the rest.
    @Test func whatWasSaidUntilTheStopStillComes() async throws {
        let device = FakeWindowsMicrophone(), input = WindowsAudioInput(device: device.opened)
        let heard = try await input.start(Self.configuration)
        await device.isListenedTo()
        device.hear([Self.packet(7), Self.packet(8)], tells: false)
        await input.stop()
        var values: [Int16?] = []
        for try await chunk in heard { values.append(Self.samples(chunk).first) }
        #expect(values == [7, 8])
    }

    @Test func oneThatIsUnpluggedEndsTheListeningAfterWhatItHeard() async throws {
        let device = FakeWindowsMicrophone(), input = WindowsAudioInput(device: device.opened)
        let heard = try await input.start(Self.configuration)
        await device.isListenedTo()
        device.hear([Self.packet(3)], tells: false)
        device.goAway()
        var values: [Int16?] = []
        await #expect(throws: VersaillesError.system(operation: "audio.input", code: 8)) {
            for try await chunk in heard { values.append(Self.samples(chunk).first) }
        }
        #expect(values == [3])
    }

    @Test func silenceIsSilenceWhateverIsInTheBuffer() async throws {
        let device = FakeWindowsMicrophone(), input = WindowsAudioInput(device: device.opened)
        let heard = try await input.start(Self.configuration)
        await device.isListenedTo()
        device.hear([Self.packet(9, flags: 2)])
        var all = heard.makeAsyncIterator()
        #expect(try await all.next().map(Self.samples) == Array(repeating: 0, count: 160))
        await input.stop()
    }

    /// The one that waits for the name all day: Swift hears of 80 ms at a time, and what a glitch cut stays apart.
    @Test func aMicrophoneThatStaysOpenHandsItsSoundTogether() async throws {
        let device = FakeWindowsMicrophone(), input = WindowsAudioInput(device: device.opened, piece: .milliseconds(80))
        let heard = try await input.start(Self.configuration)
        await device.isListenedTo()
        let began = (WindowsAudioInput.hostTimeNanos() - Self.second / 4) / 100 * 100
        let packets = (0..<8).map { Self.packet(Int16($0), flags: $0 == 5 ? 1 : 0, began: began + UInt64($0) * 10_000_000) }
        device.hear(packets)
        await input.stop()
        var pieces: [AudioChunk] = []
        for try await chunk in heard { pieces.append(chunk) }
        #expect(pieces.map { Self.samples($0).count } == [800, 480])
        #expect(pieces.map(\.hostTimeNanos) == [began + 50_000_000, began + 80_000_000])
        #expect(pieces.flatMap(Self.samples) == packets.flatMap(\.samples))
    }

    /// With 22 ms of room it would lose most of what it waited 80 for.
    @Test func aDeviceThatInsistsOnItsBufferIsEmptiedAsItHears() async throws {
        let device = FakeWindowsMicrophone(ownBuffer: 22), input = WindowsAudioInput(device: device.opened, piece: .milliseconds(80))
        let heard = try await input.start(Self.configuration)
        await device.isListenedTo()
        #expect(device.asked.buffers == [500, 0], "what the documentation asks for, once the other was refused")
        device.hear([Self.packet(1), Self.packet(2)])
        await input.stop()
        var pieces: [Int] = []
        for try await chunk in heard { pieces.append(Self.samples(chunk).count) }
        #expect(pieces == [160, 160])
        #expect(device.references == 0)
    }

    /// Whoever let go of the shortcut asks as the microphone closes.
    @Test func itsDelayIsKnownWhileItIsOpenAndAfter() async throws {
        let device = FakeWindowsMicrophone(latency: .milliseconds(120)), input = WindowsAudioInput(device: device.opened)
        #expect(input.latency == .zero)
        // Discarding the stream cancels the capture, possibly before the driver has opened.
        let heard = try await input.start(Self.configuration)
        await device.isListenedTo()
        #expect(device.asked.stops == 0)
        #expect(input.latency == .milliseconds(120))
        await input.stop()
        var chunks = heard.makeAsyncIterator()
        #expect(try await chunks.next() == nil)
        #expect(device.asked.stops == 1)
        #expect(input.latency == .milliseconds(120))
    }

    @Test func droppingTheInputStopsTheThreadBeforeItsContextGoesAway() async throws {
        let device = FakeWindowsMicrophone()
        var input: WindowsAudioInput? = WindowsAudioInput(device: device.opened)
        let heard = try await input?.start(Self.configuration)
        await device.isListenedTo()
        input = nil
        #expect(device.asked.stops == 1)
        #expect(device.references == 0)
        withExtendedLifetime(heard) {}
    }

    /// The key, the sound and what joins one microphone to the next: it was the time of day, which Windows sets right now and then.
    @Test func theAppHasOneClock() throws {
        let assembly = WindowsSessionAssembly()
        let before = WindowsAudioInput.hostTimeNanos()
        assembly.tail.endAtTheRelease()
        #expect(try (before...WindowsAudioInput.hostTimeNanos()).contains(#require(assembly.tail.releasedAt)))
    }
}
