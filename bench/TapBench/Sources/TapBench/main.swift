import AVFoundation
import Foundation

/// Opens the tap of the app for some seconds and says what came. Run by `run.sh`: opening the tap makes macOS ask for
/// the permission.

func now() -> Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }
func ms(_ seconds: Double) -> String { String(format: "%.1f ms", seconds * 1000) }
func decibels(_ value: Double) -> String { value > 0 ? String(format: "%.1f dBFS", 20 * log10(value)) : "zeros" }

struct Measures {
    var firstBlock: Double?
    var firstSound: Double?
    var blocks = 0
    var frames = 0
    var sizes: [Int: Int] = [:]
    var rates: [Double] = []
    /// Where the block before ended, by its own time.
    var end: Double?
    /// Beyond 1 ms the audio is not continuous; beyond 20 ms the app counts it as a jump (`ReferenceRing`).
    var holes = 0
    var overlaps = 0
    var jumps = 0
    var largest = 0.0
    var shake = 0.0
    var delays: [Double] = []
    // Of the second that is passing.
    var energy = 0.0
    var peak = 0.0
    var samples = 0

    mutating func take(_ audio: AVAudioPCMBuffer, at time: Double) {
        let arrived = now()
        let count = Int(audio.frameLength)
        let rate = audio.format.sampleRate
        if firstBlock == nil { firstBlock = arrived }
        if rates.last != rate { rates.append(rate) }
        blocks += 1
        frames += count
        sizes[count, default: 0] += 1
        delays.append(arrived - time)
        if let end {
            let error = time - end
            if error > 0.001 { holes += 1 }
            if error < -0.001 { overlaps += 1 }
            if abs(error) > 0.02 { jumps += 1 }
            if abs(error) > abs(largest) { largest = error }
            if abs(error) <= 0.001 { shake = max(shake, abs(error)) }
        }
        end = time + Double(count) / rate
        guard let channels = audio.floatChannelData else { return }
        for channel in 0..<2 {
            for frame in 0..<count {
                let sample = Double(channels[channel][frame])
                energy += sample * sample
                peak = max(peak, abs(sample))
            }
        }
        samples += count * 2
        if peak > 0, firstSound == nil { firstSound = arrived }
    }

    mutating func second() -> String {
        defer { energy = 0; peak = 0; samples = 0 }
        guard samples > 0 else { return "no blocks" }
        return "level \(decibels((energy / Double(samples)).squareRoot()))  peak \(decibels(peak))"
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
guard #available(macOS 14.2, *) else { print("Needs macOS 14.2."); exit(1) }
let seconds = CommandLine.arguments.dropFirst().first.flatMap(Int.init) ?? 15
guard (1...600).contains(seconds) else { print("usage: tap-bench [seconds, 1 to 600]"); exit(2) }

let measures = MacLockedState(Measures())
let system = ProcessInfo.processInfo.operatingSystemVersion
print("macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion), \(seconds) s. Output: \(SystemOutput.current().map { "\($0)" } ?? "none")")
print("Play music in another app. Change the volume and the output on the way, to see what the tap does.")

let begin = now()
let tap: SystemAudioTap
do {
    tap = try await SystemAudioTap.open(
        system: .live,
        onAudio: { audio, time in measures.withValue { $0.take(audio, at: time) } },
        onStop: { reason in print("The capture ended by itself: \(reason)") })
} catch {
    print("Did not open: \(error)")
    exit(1)
}
let opened = now()
print("Open after \(ms(opened - begin)). It may have waited for the answer to the question.")
for second in 1...seconds {
    try await Task.sleep(for: .seconds(1))
    let volume = SystemOutput.current().map { "device \($0.device) gain \($0.gain.map { String(format: "%.3f", $0) } ?? "unknown")" } ?? "no output"
    print("\(second) s  \(measures.withValue { $0.second() })  \(volume)")
}
let closing = now()
tap.close()
SystemAudioTap.queue.sync {}
let closed = now()

let result = measures.read { $0 }
print("")
print("first block    \(result.firstBlock.map { ms($0 - begin) } ?? "never") after asking to open")
print("first sound    \(result.firstSound.map { ms($0 - begin) } ?? "never: only zeros, so not allowed or nothing playing")")
print("blocks         \(result.blocks), sizes \(result.sizes.sorted { $0.value > $1.value }.prefix(6).map { "\($0.key) x\($0.value)" }.joined(separator: ", "))")
print("sample rates   \(result.rates.map { String(Int($0)) }.joined(separator: " > "))")
let audio = result.rates.count == 1 ? String(format: "%.2f s", Double(result.frames) / result.rates[0]) : "\(result.frames) frames"
print("audio          \(audio) in \(String(format: "%.2f s", closing - (result.firstBlock ?? closing)))")
print("holes          \(result.holes) (more than 1 ms missing), overlaps \(result.overlaps), largest \(ms(result.largest))")
print("time jumps     \(result.jumps) (more than 20 ms)")
print("time shake     \(ms(result.shake)) at most between blocks that are continuous")
let delays = result.delays.sorted()
if !delays.isEmpty {
    print("delay          median \(ms(delays[delays.count / 2])), 99% \(ms(delays[min(delays.count - 1, delays.count * 99 / 100)])), from the moment of the first frame to the app")
}
print("closed in      \(ms(closed - closing))")
