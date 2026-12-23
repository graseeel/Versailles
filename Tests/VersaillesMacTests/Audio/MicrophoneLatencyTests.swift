import CoreAudio
import Testing
@testable import VersaillesMac

@Suite("Latency of the microphone")
struct MicrophoneLatencyTests {
    @Test(arguments: [(1_553, 48_000.0, 32), (3_200, 16_000, 200), (0, 48_000, 0), (4_000_000, 48_000, 500), (1_553, 0, 0)])
    func framesAreReadAtTheRateOfTheDevice(frames: UInt32, rate: Double, milliseconds: Int) {
        let latency = SystemOutput.latency(frames: frames, rate: rate)
        #expect(Int((latency / .milliseconds(1)).rounded()) == milliseconds)
    }

    @Test("a Bluetooth headset is late, whatever it says", arguments: [
        (kAudioDeviceTransportTypeBluetooth, 1_553, 48_000.0, 200), (kAudioDeviceTransportTypeBluetoothLE, 0, 16_000, 200),
        (kAudioDeviceTransportTypeBluetooth, 0, 0, 200), (kAudioDeviceTransportTypeBluetooth, 4_800, 16_000, 300),
        (kAudioDeviceTransportTypeBuiltIn, 1_553, 48_000, 32), (kAudioDeviceTransportTypeUSB, 0, 48_000, 0),
    ])
    func bluetooth(transport: UInt32, frames: UInt32, rate: Double, milliseconds: Int) {
        let latency = SystemOutput.latency(frames: frames, rate: rate, transport: transport)
        #expect(Int((latency / .milliseconds(1)).rounded()) == milliseconds)
    }

    @Test func aDeviceThatSaysNoRateIsNotLate() { #expect(SystemOutput.latency(frames: 1_553, rate: nil) == .zero) }
}
