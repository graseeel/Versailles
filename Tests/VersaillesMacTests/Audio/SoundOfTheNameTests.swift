import Foundation
import Testing
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif
@testable import VersaillesRuntime

@Suite("The sound of the name: the arithmetic")
struct SoundOfTheNameTests {
    private static let root = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        return url
    }()
    private static let weights = root.appendingPathComponent("Resources/NameSound/versailles.f16")

    /// One sound of a made voice: between two moments, how loud, and either a hiss or three resonances.
    private struct Part { let from, to, level: Double, hiss: Bool, tones: [Double] }
    private static func part(_ from: Double, _ to: Double, _ level: Double, _ tones: [Double] = []) -> Part {
        Part(from: from, to: to, level: level, hiss: tones.isEmpty, tones: tones)
    }

    /// A voice of 120 Hz with nothing recorded in it, so the sound is the same wherever it is made.
    private static func voice(_ parts: [Part]) -> [Float] {
        var seed: UInt64 = 1, last = 0.0
        return (0..<NameWindow.length).map { index in
            seed = (seed * 1_103_515_245 + 12_345) & 0x7fff_ffff
            let noise = Double(seed) / Double(0x4000_0000) - 1, time = Double(index) / 16_000
            var value = 0.001 * noise
            for part in parts where part.from <= time && time < part.to {
                let level = part.level * min(1, (time - part.from) / 0.02, (part.to - time) / 0.02)
                if part.hiss { value += level * (noise - last) * 0.5 } else {
                    for harmonic in 1...32 {
                        let tone = Double(harmonic) * 120
                        let weight = part.tones.reduce(0) { $0 + 1 / (1 + pow((tone - $1) / 90, 2)) }
                        value += level * 0.2 * weight * sin(2 * .pi * tone * time)
                    }
                }
            }
            last = noise
            return Float(value)
        }
    }
    private static let start = [
        part(0.15, 0.21, 0.05, [250, 1_100, 2_300]), part(0.21, 0.32, 0.5, [560, 1_750, 2_500]), part(0.32, 0.37, 0.3, [450, 1_300, 1_700]),
        part(0.37, 0.50, 0.25), part(0.50, 0.66, 0.7, [760, 1_300, 2_600]), part(0.66, 0.82, 0.5, [320, 2_200, 3_000]),
    ]
    private static let whole = [
        part(0.15, 0.21, 0.05, [250, 1_100, 2_300]), part(0.21, 0.30, 0.5, [560, 1_750, 2_500]), part(0.30, 0.35, 0.3, [450, 1_300, 1_700]),
        part(0.35, 0.46, 0.25), part(0.46, 0.64, 0.7, [760, 1_300, 2_600]), part(0.64, 0.70, 0.4, [300, 2_100, 2_900]),
        part(0.70, 0.80, 0.5, [420, 1_950, 2_600]), part(0.80, 0.92, 0.2),
    ]

    /// The scores come from a separate implementation, written straight from the trained network, before its normalizations were
    /// folded into the weights and those cut to 16 bits.
    @Test("made voices score as in the trained network", arguments: [0, 1, 2])
    func madeVoices(which: Int) throws {
        let (parts, score): ([Part], Float) = [
            (Self.start, 0.70786), (Self.whole, 0.69669), ([Self.part(0.15, 0.70, 0.7, [760, 1_300, 2_600])], 0.02382),
        ][which]
        let sound = SoundOfTheName(file: Self.weights)
        #expect(sound.load())
        let heard = try #require(sound.score(Self.voice(parts)))
        #expect(abs(heard - score) <= 0.01, "\(heard) and not \(score)")
    }

    private struct Recording: Decodable, Sendable { let arquivo: String; let nota: Float }
    private static let recordings = root.appendingPathComponent("Tests/Fixtures/NameSound")

    /// Six recordings (origin and license in `NOTICE`), with the scores PyTorch gives them.
    @Test("recorded voices score as in PyTorch")
    func recordedVoices() throws {
        let list = try JSONDecoder().decode([Recording].self, from: Data(contentsOf: Self.recordings.appendingPathComponent("notas.json")))
        #expect(list.count == 6)
        let sound = SoundOfTheName(file: Self.weights)
        #expect(sound.load())
        for recording in list {
            // After a plain header of 44 bytes: 1.5 s at 16 kHz, 16 bits.
            let data = try Data(contentsOf: Self.recordings.appendingPathComponent(recording.arquivo)).dropFirst(44)
            #expect(data.count == NameWindow.length * 2, "\(recording.arquivo)")
            let samples = [UInt8](data).withUnsafeBytes { bytes in bytes.bindMemory(to: Int16.self).map { Float($0) / 32_768 } }
            let heard = try #require(sound.score(samples))
            #expect(abs(heard - recording.nota) <= 0.01, "\(recording.arquivo): \(heard) and not \(recording.nota)")
        }
    }

    #if canImport(Darwin)
    /// Counted in the time of the processor, which other tests running at the same moment do not make longer.
    @Test func howLongADecisionTakes() throws {
        let sound = SoundOfTheName(file: Self.weights), voice = Self.voice(Self.start)
        #expect(sound.load())
        let times = try (0..<40).map { _ in
            let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            _ = try #require(sound.score(voice))
            return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6
        }.sorted()
        print("name in the sound: \(times[20]) ms for one window, \(times[39]) ms at worst")
        // Of a build without optimization. The app's takes well under a millisecond.
        #expect(times[20] < 100)
    }
    #endif

    @Test func nothingWithoutTheWeights() {
        let missing = SoundOfTheName(file: Self.root.appendingPathComponent("Resources/NameSound/none.f16"))
        #expect(!missing.load() && missing.score([Float](repeating: 0, count: NameWindow.length)) == nil)
        #expect(!SoundOfTheName(file: Self.root.appendingPathComponent("NOTICE")).load(), "a file that is not of this network")
        #expect(SoundOfTheName.inTheApp(Bundle(for: Here.self)) == nil, "built from the source, only the words count")
    }
    private final class Here {}

    @Test func inTheAppWithTheWeightsBesideIt() throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("José's app \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: app) }
        try FileManager.default.copyItem(at: Self.weights, to: app.appendingPathComponent("versailles.f16"))
        let bundle = try #require(Bundle(url: app))
        let sound = try #require(SoundOfTheName.inTheApp(bundle))
        #expect(sound.load())
    }

    /// Nothing else would tell that they are missing: the app would go on, by the words only.
    @Test("each package brings the weights", arguments: ["package-app.sh", "package-windows.ps1"])
    func inThePackage(script: String) throws {
        let name = SoundOfTheName.resource.name + "." + SoundOfTheName.resource.type
        let text = try String(contentsOf: Self.root.appendingPathComponent("scripts/\(script)"), encoding: .utf8)
        let copies = text.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") && $0.components(separatedBy: name).count == 3 }
        #expect(copies.count == 1, "one line that copies \(name) under the same name")
    }

    /// Every weight the same: the arithmetic takes them, and hears the name in anything.
    @Test func otherWeightsOfTheSameSizeAreNotUsed() throws {
        let size = try Data(contentsOf: Self.weights).count
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).f16")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data((0..<size).map { $0 % 2 == 0 ? 0x00 : 0x3C }).write(to: file)
        let sound = SoundOfTheName(file: file)
        #expect(!sound.load() && sound.score(Self.voice(Self.start)) == nil)
    }

    @Test func inMemoryOnlyBetweenLoadingAndUnloading() {
        let sound = SoundOfTheName(file: Self.weights), silence = [Float](repeating: 0, count: NameWindow.length)
        #expect(sound.score(silence) == nil)
        #expect(sound.load() && sound.load())
        #expect(sound.score(silence).map { (0...1).contains($0) } == true)
        #expect(sound.score([0, 0]) == nil, "not a whole window")
        sound.unload()
        #expect(sound.score(silence) == nil)
    }
}
