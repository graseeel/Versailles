import Foundation
import PortableAccelerate
import Testing

/// What listening computes has to be the same number on every system. On a Mac both makers answer side by side; everywhere, ours
/// answers against what Accelerate said on a Mac, kept in a file together with the numbers it was asked about.
@Suite("The arithmetic of listening, without Accelerate")
struct PortableAccelerateTests {
    /// Numbers of 32 bits one after the other, the lowest byte first, as text.
    struct Recorded: Codable {
        var numbers: Data
        var answers: [String: Data]

        static func pack(_ values: [Float]) -> Data { values.withUnsafeBytes { Data($0) } }
        static func unpack(_ data: Data) -> [Float] {
            data.withUnsafeBytes { bytes in (0..<bytes.count / 4).map { bytes.loadUnaligned(fromByteOffset: 4 * $0, as: Float.self) } }
        }
    }

    private static let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/accelerate.json")
    private static let recorded = Result { try JSONDecoder().decode(Recorded.self, from: Data(contentsOf: file)) }
    private static let names = AccelerateCase.all.map(\.name)

    private func find(_ name: String) throws -> AccelerateCase { try #require(AccelerateCase.all.first { $0.name == name }) }

    @Test("answers as Accelerate did on a Mac", arguments: names)
    func asRecorded(_ name: String) throws {
        let one = try find(name), recorded = try Self.recorded.get()
        let answer = try #require(recorded.answers[name], "not in the file: record it again on a Mac")
        let difference = one.difference(one.ask(.ours, Recorded.unpack(recorded.numbers)), Recorded.unpack(answer))
        #expect(difference == nil)
    }

    @Test func theFileHasEveryCaseAndNoOther() throws {
        #expect(try Set(Self.recorded.get().answers.keys) == Set(Self.names))
        #expect(Set(Self.names).count == Self.names.count)
    }

    #if canImport(Accelerate)
    @Test("answers as Accelerate does here, with other numbers", arguments: names)
    func asTheSystem(_ name: String) throws {
        let one = try find(name)
        for seed in 1...5 as ClosedRange<UInt64> {
            let numbers = AccelerateCase.numbers(seed: seed)
            let difference = one.difference(one.ask(.ours, numbers), one.ask(.system, numbers))
            #expect(difference == nil, "with the numbers of seed \(seed)")
        }
    }

    /// So that the file is never one written by hand to agree with ours.
    @Test("the file still says what Accelerate says", arguments: names)
    func theFileIsTheSystem(_ name: String) throws {
        let one = try find(name), recorded = try Self.recorded.get()
        let answer = try #require(recorded.answers[name])
        let difference = one.difference(one.ask(.system, Recorded.unpack(recorded.numbers)), Recorded.unpack(answer))
        #expect(difference == nil)
    }

    /// Run by hand, after a case changes: `VERSAILLES_RECORD_ACCELERATE=1 swift test --filter writesTheFile`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_RECORD_ACCELERATE"] == "1"))
    func writesTheFile() throws {
        let numbers = AccelerateCase.numbers(seed: 0)
        let answers = AccelerateCase.all.map { ($0.name, Recorded.pack($0.ask(.system, numbers))) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let written = Recorded(numbers: Recorded.pack(numbers), answers: Dictionary(uniqueKeysWithValues: answers))
        try (encoder.encode(written) + Data("\n".utf8)).write(to: Self.file)
    }
    #endif

    // MARK: - By hand, with numbers whose answer is known

    /// The two halves of the transform of 512 real numbers, or of what comes back from them.
    private func transform(_ values: [Float], forward: Bool = true) throws -> (real: [Float], imaginary: [Float]) {
        var real = stride(from: 0, to: values.count, by: 2).map { values[$0] }, imaginary = stride(from: 1, to: values.count, by: 2).map { values[$0] }
        let setup = try #require(vDSP_create_fftsetup(9, FFTRadix(kFFTRadix2)))
        defer { vDSP_destroy_fftsetup(setup) }
        real.withUnsafeMutableBufferPointer { real in
            imaginary.withUnsafeMutableBufferPointer { imaginary in
                var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                vDSP_fft_zrip(setup, &split, 1, 9, FFTDirection(forward ? kFFTDirection_Forward : kFFTDirection_Inverse))
            }
        }
        return (real, imaginary)
    }

    /// A steady sound is all in the first frequency, one that flips at every sample is all in the last, and the original gives
    /// twice what the transform is.
    @Test func theAnswerIsDoubledAndTheLastFrequencySitsWithTheFirst() throws {
        let steady = try transform([Float](repeating: 1, count: 512))
        #expect(steady.real == [1_024] + [Float](repeating: 0, count: 255))
        #expect(steady.imaginary == [Float](repeating: 0, count: 256))

        let flipping = try transform((0..<512).map { $0 % 2 == 0 ? 1 : -1 })
        #expect(flipping.real == [Float](repeating: 0, count: 256))
        #expect(flipping.imaginary == [1_024] + [Float](repeating: 0, count: 255))

        let tone = try transform((0..<512).map { Float(sin(2 * Double.pi * 5 * Double($0) / 512)) })
        #expect(abs(tone.imaginary[5] + 512) < 1e-3)
        #expect(zip(tone.real, tone.imaginary).enumerated().allSatisfy { $0.offset == 5 || abs($0.element.0) + abs($0.element.1) < 1e-3 })
    }

    @Test func comingBackMultipliesByTwiceTheSize() throws {
        let sound = Array(AccelerateCase.numbers(seed: 3)[..<512]), there = try transform(sound)
        let interleaved = zip(there.real, there.imaginary).flatMap { [$0, $1] }, back = try transform(interleaved, forward: false)
        let farthest = zip(back.real, back.imaginary).flatMap { [$0 / 1_024, $1 / 1_024] }.enumerated().map { abs($0.element - sound[$0.offset]) }.max()
        #expect(try #require(farthest) < 5e-7)
    }

    /// One table serves every thread that listens.
    @Test func twoThreadsMayShareASetup() throws {
        let setup = try #require(vDSP_DFT_zop_CreateSetup(nil, 1_024, .FORWARD))
        defer { vDSP_DFT_DestroySetup(setup) }
        let real = Array(AccelerateCase.numbers(seed: 4)[..<1_024]), imaginary = [Float](repeating: 0, count: 1_024)
        nonisolated(unsafe) let shared = setup
        @Sendable func once() -> [Float] {
            var x = real, y = imaginary
            for _ in 0..<20 { vDSP_DFT_Execute(shared, real, imaginary, &x, &y) }
            return x + y
        }
        let alone = once(), right = Counter()
        DispatchQueue.concurrentPerform(iterations: 8) { _ in if once() == alone { right.add() } }
        #expect(right.count == 8)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func add() { lock.withLock { value += 1 } }
    }

    /// All of them, against what the 16 bits mean.
    @Test func everyNumberOf16Bits() {
        let answers = AccelerateKit.ours.halves(Array(0...UInt16.max))
        let wrong = answers.enumerated().filter { place, answer in
            let exponent = place >> 10 & 0x1f, fraction = Double(place & 0x3ff) / 1_024
            guard exponent < 31 else { return fraction == 0 ? abs(answer) != .infinity : !answer.isNaN }
            let size = exponent == 0 ? fraction * 0x1p-14 : (1 + fraction) * pow(2, Double(exponent - 15))
            return Double(abs(answer)) != size || (answer.sign == .minus) != (place >= 0x8000)
        }
        #expect(wrong.isEmpty)
    }

    @Test func whatItCannotDoItSays() {
        for length in [0, 3, 24, 100] as [vDSP_Length] { #expect(vDSP_DFT_zop_CreateSetup(nil, length, .FORWARD) == nil) }
        #expect(vDSP_create_fftsetup(9, 1) == nil)
        var room: Float = 0, half: UInt16 = 0
        let error = withUnsafeMutableBytes(of: &half) { half in
            withUnsafeMutableBytes(of: &room) { room in
                var from = vImage_Buffer(data: half.baseAddress, height: 1, width: 1, rowBytes: 2)
                var to = vImage_Buffer(data: room.baseAddress, height: 1, width: 2, rowBytes: 8)
                return vImageConvert_Planar16FtoPlanarF(&from, &to, vImage_Flags(kvImageNoFlags))
            }
        }
        #expect(error == kvImageRoiLargerThanInputBuffer)
    }
}
