import Foundation
import Testing
import VersaillesRuntime
#if os(Windows)
@testable import VersaillesWindows
#else
@testable import VersaillesLinux
#endif

@Suite("The sound of the name: the arithmetic")
struct SoundOfTheNameTests {
    private static let root = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { url.deleteLastPathComponent() }
        return url
    }()
    private static let weights = root.appendingPathComponent("Resources/NameSound/versailles.f16")
    private struct Recording: Decodable, Sendable { let arquivo: String; let nota: Float }

    /// The recordings of the Mac's test (origin and license in `NOTICE`), with the scores PyTorch gives them.
    @Test func recordedVoicesScoreAsOnTheMac() throws {
        let folder = Self.root.appendingPathComponent("Tests/Fixtures/NameSound")
        let list = try JSONDecoder().decode([Recording].self, from: Data(contentsOf: folder.appendingPathComponent("notas.json")))
        #expect(list.count == 6)
        let sound = SoundOfTheName(file: Self.weights)
        #expect(sound.load())
        for recording in list {
            // After a plain header of 44 bytes: 1.5 s at 16 kHz, 16 bits.
            let data = try Data(contentsOf: folder.appendingPathComponent(recording.arquivo)).dropFirst(44)
            let samples = [UInt8](data).withUnsafeBytes { bytes in bytes.bindMemory(to: Int16.self).map { Float($0) / 32_768 } }
            let heard = try #require(sound.score(samples))
            #expect(abs(heard - recording.nota) <= 0.01, "\(recording.arquivo): \(heard) and not \(recording.nota)")
        }
        sound.unload()
        #expect(sound.score([Float](repeating: 0, count: 24_000)) == nil)
    }

    /// Every weight the same: the arithmetic takes them, and hears the name in anything.
    @Test func onlyTheWeightsItWasMeasuredWith() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).f16")
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(!SoundOfTheName(file: file).load())
        try Data(repeating: 0x3C, count: Data(contentsOf: Self.weights).count).write(to: file)
        #expect(!SoundOfTheName(file: file).load())
    }
}
