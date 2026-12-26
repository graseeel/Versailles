import Foundation
import PortableAccelerate
#if canImport(Accelerate)
import Accelerate
#endif

/// The functions under test, with one type for both makers: one of ours that asks for something else does not compile here.
struct AccelerateKit {
    typealias In = UnsafePointer<Float>
    typealias Out = UnsafeMutablePointer<Float>

    let vclr: (Out, Int, UInt) -> Void
    let vfill: (In, Out, Int, UInt) -> Void
    let vadd, vsub, vmul: (In, Int, In, Int, Out, Int, UInt) -> Void
    let vsadd, vsmul, vthres: (In, Int, In, Out, Int, UInt) -> Void
    let vsmsma: (In, Int, In, In, Int, In, Out, Int, UInt) -> Void
    let vma: (In, Int, In, Int, In, Int, Out, Int, UInt) -> Void
    let sve, meanv, svesq, measqv, rmsqv, maxv: (In, Int, Out, UInt) -> Void
    let dotpr: (In, Int, In, Int, Out, UInt) -> Void
    let maxmgvi: (In, Int, Out, UnsafeMutablePointer<UInt>, UInt) -> Void
    let mmul: (In, Int, In, Int, Out, Int, UInt, UInt, UInt) -> Void
    let conv: (In, Int, In, Int, Out, Int, UInt, UInt) -> Void
    let log: (Out, In, UnsafePointer<Int32>) -> Void
    let hann: (Out, UInt, Int32) -> Void

    let add, subtract, multiply: (ArraySlice<Float>, [Float]) -> [Float]
    let addNumber: (Float, [Float]) -> [Float]
    let square: (ArraySlice<Float>) -> [Float]
    let mean, meanSquare, rootMeanSquare, sumOfSquares: (ArraySlice<Float>) -> Float
    let dot: ([Float], [Float]) -> Float
    let indexOfMaximum: (ArraySlice<Float>) -> (UInt, Float)

    /// The ones with types of their own, over plain arrays. The step of the pairs counts single numbers.
    let split: (_ pairs: [Float], _ step: Int, _ apart: Int, _ count: Int) -> [Float]
    let join: (_ real: [Float], _ imaginary: [Float], _ apart: Int, _ step: Int, _ count: Int) -> [Float]
    let sizes: (_ real: [Float], _ imaginary: [Float], _ step: Int, _ apart: Int, _ count: Int) -> [Float]
    let complexProduct: (_ numbers: [[Float]], _ steps: [Int], _ count: Int) -> [Float]
    let realTransform: (_ setup: Int, _ size: Int, _ forward: Bool, _ step: Int, _ real: [Float], _ imaginary: [Float]) -> [Float]
    let transform: (_ forward: Bool, _ real: [Float], _ imaginary: [Float]) -> [Float]
    let halves: ([UInt16]) -> [Float]
}

/// One thing to ask of both makers, and how close the two answers have to be.
struct AccelerateCase: Sendable {
    enum Closeness: Sendable {
        /// The same number, to the last bit.
        case same
        /// This many of the smallest steps between two numbers.
        case steps(Int32)
        /// This part of the largest number of the answer.
        case ofLargest(Float)
    }

    let name: String
    let closeness: Closeness
    /// `numbers` are 4,096, between -1 and 1.
    let ask: @Sendable (_ kit: AccelerateKit, _ numbers: [Float]) -> [Float]

    init(_ name: String, _ closeness: Closeness, _ ask: @escaping @Sendable (AccelerateKit, [Float]) -> [Float]) {
        (self.name, self.closeness, self.ask) = (name, closeness, ask)
    }

    /// The first difference that is too large, in words, or nil. Two answers that are not a number are the same one.
    func difference(_ ours: [Float], _ theirs: [Float]) -> String? {
        guard ours.count == theirs.count else { return "\(name): \(ours.count) numbers for \(theirs.count)" }
        let largest = theirs.lazy.filter(\.isFinite).map(abs).max() ?? 0
        for (place, (a, b)) in zip(ours, theirs).enumerated() where a != b && !(a.isNaN && b.isNaN) {
            let close: Bool
            switch closeness {
            case .same: close = false
            case .steps(let steps): close = a.sign == b.sign && abs(Int64(a.bitPattern) - Int64(b.bitPattern)) <= Int64(steps)
            case .ofLargest(let part): close = abs(a - b) <= part * largest
            }
            if !close { return "\(name), number \(place): \(a) for \(b)" }
        }
        return nil
    }

    // MARK: - The numbers

    /// Always the same for a seed. Loud and quiet ones together, as in sound: some are 128 times below the others.
    static func numbers(seed: UInt64) -> [Float] {
        var state = seed &* 0x9e37_79b9_7f4a_7c15 | 1
        func next() -> UInt64 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state
        }
        return (0..<4_096).map { _ in
            let value = Float(Int32(truncatingIfNeeded: next() >> 20) >> 7) / Float(1 << 24)
            return value / Float(1 << (next() >> 40 & 7))
        }
    }

    /// Five pieces of 800, none over another.
    private static func piece(_ index: Int, _ numbers: [Float]) -> [Float] { Array(numbers[index * 800..<(index + 1) * 800]) }

    /// More of them than there are, for the longest transforms. A single product gives the same number on every machine.
    private static func long(_ count: Int, _ from: Int, _ numbers: [Float]) -> [Float] {
        (0..<count).map { numbers[($0 + from) & 4_095] * numbers[($0 >> 5 + from) & 4_095] }
    }

    private static func some(_ values: [Float]) -> [Float] {
        values.count <= 600 ? values : Array(values.prefix(16)) + stride(from: 16, to: values.count, by: values.count / 100).map { values[$0] } + Array(values.suffix(16))
    }

    /// Runs over short and long, close together and with gaps, always in a room already full: what may not be touched shows.
    private static func filled(_ ask: (_ room: UnsafeMutablePointer<Float>, _ count: UInt, _ steps: (Int, Int, Int)) -> Void) -> [Float] {
        [0, 1, 2, 3, 7, 8, 17, 64, 257].flatMap { count in
            [(1, 1, 1), (3, 4, 2)].prefix(count <= 17 ? 2 : 1).flatMap { steps in
                var room = [Float](repeating: 9, count: count * steps.2 + 1)
                ask(&room, UInt(count), steps)
                return room
            }
        }
    }

    /// Number by number, from two or three pieces.
    private static func each(
        _ name: String, _ closeness: Closeness,
        _ ask: @escaping @Sendable (AccelerateKit, _ pieces: [[Float]], _ room: UnsafeMutablePointer<Float>, UInt, (Int, Int, Int)) -> Void
    ) -> AccelerateCase {
        AccelerateCase(name, closeness) { kit, numbers in
            let pieces = (0..<5).map { piece($0, numbers) }
            return filled { ask(kit, pieces, $0, $1, $2) }
        }
    }

    /// One number out of many, for each count and step. With gaps, the original adds one by one and strays in a long sum.
    private static func one(
        _ name: String, _ closeness: Closeness, _ function: @escaping @Sendable (AccelerateKit) -> (AccelerateKit.In, Int, AccelerateKit.Out, UInt) -> Void
    ) -> AccelerateCase {
        AccelerateCase(name, closeness) { kit, numbers in
            [0, 1, 2, 3, 7, 8, 17, 64, 257, 2_048].flatMap { count in
                [1, 2].prefix(count > 257 ? 1 : 2).map { step in
                    var answer: Float = 9
                    function(kit)(numbers, step, &answer, UInt(count))
                    return answer
                }
            }
        }
    }

    // MARK: - The cases

    static let all: [AccelerateCase] = vectors + reductions + transforms + arrays

    private static let vectors: [AccelerateCase] = [
        each("vclr", .same) { kit, _, room, count, steps in kit.vclr(room, steps.2, count) },
        each("vfill", .same) { kit, from, room, count, steps in kit.vfill(from[0], room, steps.2, count) },
        each("vadd", .same) { kit, from, room, count, steps in kit.vadd(from[0], steps.0, from[1], steps.1, room, steps.2, count) },
        each("vsub", .same) { kit, from, room, count, steps in kit.vsub(from[0], steps.0, from[1], steps.1, room, steps.2, count) },
        each("vmul", .same) { kit, from, room, count, steps in kit.vmul(from[0], steps.0, from[1], steps.1, room, steps.2, count) },
        each("vsadd", .same) { kit, from, room, count, steps in kit.vsadd(from[0], steps.0, from[1], room, steps.2, count) },
        each("vsmul", .same) { kit, from, room, count, steps in kit.vsmul(from[0], steps.0, from[1], room, steps.2, count) },
        each("vthres", .same) { kit, from, room, count, steps in kit.vthres(from[0], steps.0, from[1], room, steps.2, count) },
        each("vsmsma", .ofLargest(3e-8)) { kit, from, room, count, steps in
            kit.vsmsma(from[0], steps.0, from[1], from[2], steps.1, from[3], room, steps.2, count)
        },
        each("vma", .ofLargest(3e-8)) { kit, from, room, count, steps in
            kit.vma(from[0], steps.0, from[1], steps.1, from[2], 1, room, steps.2, count)
        },
        AccelerateCase("vthres, not finite", .same) { kit, _ in
            var values: [Float] = [.nan, .infinity, -.infinity, 0.5, -0.0, 0.499_999_97, 1, 0], zero: Float = 0, half: Float = 0.5
            var room = [Float](repeating: 9, count: 8)
            kit.vthres(values, 1, &half, &room, 1, 8)
            values.withUnsafeMutableBufferPointer { kit.vthres($0.baseAddress!, 1, &zero, $0.baseAddress!, 1, 8) }
            return room + values
        },
        // The answer goes over one of the inputs, as the filter does to spare memory.
        AccelerateCase("over an input", .ofLargest(1e-7)) { kit, numbers in
            let other = piece(1, numbers), third = piece(2, numbers)
            let calls: [(UnsafeMutablePointer<Float>) -> Void] = [
                { kit.vadd($0, 1, other, 1, $0, 1, 65) }, { kit.vadd(other, 1, $0, 1, $0, 1, 65) },
                { kit.vsub($0, 1, other, 1, $0, 1, 65) }, { kit.vsub(other, 1, $0, 1, $0, 1, 65) },
                { kit.vmul($0, 1, other, 1, $0, 1, 65) }, { kit.vsmul($0, 1, other, $0, 1, 65) }, { kit.vsadd($0, 1, other, $0, 1, 65) },
                { kit.vsmsma($0, 1, other, third, 1, third, $0, 1, 65) }, { kit.vma(other, 1, third, 1, $0, 1, $0, 1, 65) },
            ]
            return calls.flatMap { call in
                var room = piece(0, numbers)
                call(&room)
                return room[..<65]
            }
        },
        AccelerateCase("vvlogf", .steps(2)) { kit, numbers in
            let values = numbers[..<300].map { abs($0) * 1_000 + 1e-9 } + [1, 0, .infinity, -1, .nan, .leastNonzeroMagnitude, .leastNormalMagnitude, .greatestFiniteMagnitude]
            var room = [Float](repeating: 9, count: values.count), count = Int32(values.count)
            kit.log(&room, values, &count)
            return room
        },
        AccelerateCase("ctoz", .same) { kit, numbers in kit.split(piece(0, numbers), 2, 1, 65) + kit.split(piece(0, numbers), 6, 2, 33) },
        AccelerateCase("ztoc", .same) { kit, numbers in
            kit.join(piece(0, numbers), piece(1, numbers), 1, 2, 65) + kit.join(piece(0, numbers), piece(1, numbers), 2, 6, 33)
        },
        AccelerateCase("zvmags", .ofLargest(6e-8)) { kit, numbers in
            kit.sizes(piece(0, numbers), piece(1, numbers), 1, 1, 257) + kit.sizes(piece(0, numbers), piece(1, numbers), 3, 2, 17)
        },
        AccelerateCase("zvma", .ofLargest(6e-8)) { kit, numbers in
            let from = (0..<6).map { Array(numbers[$0 * 600..<($0 + 1) * 600]) }
            return kit.complexProduct(from, [1, 1, 1, 1], 257) + kit.complexProduct(from, [2, 3, 1, 4], 17)
        },
        AccelerateCase("mmul", .ofLargest(1e-7)) { kit, numbers in
            [(1, 1, 1), (3, 5, 4), (13, 40, 29), (1, 9, 70)].flatMap { (m, n, p) in
                [(1, 1, 1), (2, 3, 2)].prefix(m * n * p < 100 ? 2 : 1).flatMap { steps in
                    var room = [Float](repeating: 9, count: m * n * steps.2 + 1)
                    kit.mmul(numbers, steps.0, Array(numbers[600...]), steps.1, &room, steps.2, UInt(m), UInt(n), UInt(p))
                    return room
                }
            }
        },
        AccelerateCase("conv", .ofLargest(2e-7)) { kit, numbers in
            let filter = piece(1, numbers)
            var answers: [Float] = []
            for (count, length) in [(1, 1), (1, 9), (9, 3), (100, 1), (100, 5), (70, 40)] {
                var room = [Float](repeating: 9, count: count + 1)
                kit.conv(numbers, 1, filter, 1, &room, 1, UInt(count), UInt(length))
                answers += room
                room = [Float](repeating: 9, count: count * 2 + 1)
                // Backwards over the filter, which is what makes it a convolution.
                filter.withUnsafeBufferPointer { kit.conv(numbers, 3, $0.baseAddress! + 2 * length, -2, &room, 2, UInt(count), UInt(length)) }
                answers += room
            }
            return answers
        },
    ]

    private static let reductions: [AccelerateCase] = [
        one("sve", .ofLargest(4e-6)) { $0.sve },
        one("meanv", .ofLargest(1e-6)) { $0.meanv },
        one("svesq", .steps(8)) { $0.svesq },
        one("measqv", .steps(8)) { $0.measqv },
        one("rmsqv", .steps(8)) { $0.rmsqv },
        one("maxv", .same) { $0.maxv },
        AccelerateCase("dotpr", .ofLargest(4e-6)) { kit, numbers in
            [0, 1, 2, 3, 7, 8, 17, 64, 257, 1_000].flatMap { count in
                [(1, 1), (3, 2)].prefix(count > 257 ? 1 : 2).map { steps in
                    var answer: Float = 9
                    kit.dotpr(numbers, steps.0, Array(numbers[1_000...]), steps.1, &answer, UInt(count))
                    return answer
                }
            }
        },
        AccelerateCase("maxmgvi", .same) { kit, numbers in
            func ask(_ values: [Float], _ step: Int, _ count: Int) -> [Float] {
                var answer: Float = 9, place: UInt = 9
                kit.maxmgvi(values, step, &answer, &place, UInt(count))
                return [answer, Float(place)]
            }
            let ties = [1, 5, 6, 13, 33, 50].flatMap { place -> [Float] in
                var values = [Float](repeating: 1, count: 100)
                for place in [place, 60, 99] { values[place] = place % 2 == 0 ? 5 : -5 }
                return ask(values, 1, 100)
            }
            return ties + [0, 1, 2, 3, 7, 8, 17, 64, 257, 1_024].flatMap { ask(numbers, 1, $0) + ask(numbers, 3, $0) }
        },
        // A block with one number spoiled has to show in its energy: that is how the filter knows not to learn from it.
        AccelerateCase("not finite", .same) { kit, _ in
            [Float.nan, .infinity].flatMap { spoiled in
                [0, 5, 15, 16].flatMap { place in
                    var values = [Float](repeating: 0.5, count: 17), answer: Float = 9
                    values[place] = spoiled
                    var answers = [kit.sve, kit.meanv, kit.svesq, kit.measqv, kit.rmsqv].map { function -> Float in
                        function(values, 1, &answer, 17)
                        return answer
                    }
                    kit.dotpr(values, 1, values, 1, &answer, 17)
                    answers.append(answer)
                    return answers
                }
            }
        },
    ]

    private static let transforms: [AccelerateCase] = [
        AccelerateCase("zrip, going", .ofLargest(5e-7)) { kit, numbers in
            (1...9).flatMap { size in kit.realTransform(9, size, true, 1, numbers, Array(numbers[1_000...])) }
        },
        AccelerateCase("zrip, coming back", .ofLargest(5e-7)) { kit, numbers in
            (1...9).flatMap { size in kit.realTransform(9, size, false, 1, numbers, Array(numbers[1_000...])) }
        },
        AccelerateCase("zrip, with gaps and long", .ofLargest(5e-7)) { kit, numbers in
            [true, false].flatMap { forward in
                kit.realTransform(5, 5, forward, 3, numbers, Array(numbers[1_000...]))
                    + some(kit.realTransform(12, 12, forward, 1, numbers, Array(numbers[2_048...])))
            }
        },
        AccelerateCase("DFT", .ofLargest(5e-7)) { kit, numbers in
            [8, 16, 32, 256].flatMap { count in
                [true, false].flatMap { kit.transform($0, Array(numbers[..<count]), Array(numbers[1_000..<1_000 + count])) }
            }
        },
        AccelerateCase("DFT of 16,384", .ofLargest(1e-6)) { kit, numbers in
            [true, false].flatMap { some(kit.transform($0, long(16_384, 0, numbers), long(16_384, 1_111, numbers))) }
        },
        AccelerateCase("DFT of 131,072", .ofLargest(1e-6)) { kit, numbers in
            [true, false].flatMap { some(kit.transform($0, long(131_072, 0, numbers), long(131_072, 1_111, numbers))) }
        },
        AccelerateCase("hann", .ofLargest(3e-8)) { kit, _ in
            [0, 2, 1].flatMap { flag in
                [0, 1, 2, 3, 8, 100, 400].flatMap { count in
                    var room = [Float](repeating: 9, count: count + 1)
                    kit.hann(&room, UInt(count), Int32(flag))
                    return room
                }
            }
        },
        AccelerateCase("numbers of 16 bits", .same) { kit, _ in
            kit.halves(stride(from: 0, to: 65_536, by: 97).map { UInt16($0) } + [0, 1, 0x3ff, 0x400, 0x7bff, 0x7c00, 0x7e00, 0x8000, 0x8001, 0xfbff, 0xfc00])
        },
    ]

    private static let arrays: [AccelerateCase] = [
        AccelerateCase("arrays, number by number", .same) { kit, numbers in
            let slice = numbers[100..<133], other = Array(numbers[200..<233])
            return kit.add(slice, other) + kit.subtract(slice, other) + kit.multiply(slice, other) + kit.addNumber(numbers[0], other) + kit.square(slice)
        },
        AccelerateCase("arrays, one number", .ofLargest(1e-6)) { kit, numbers in
            [numbers[100..<101], numbers[100..<133], numbers[7..<1_500], numbers[...]].flatMap { slice in
                [kit.mean(slice), kit.meanSquare(slice), kit.rootMeanSquare(slice), kit.sumOfSquares(slice), kit.dot(Array(slice), Array(slice.reversed()))]
            }
        },
        AccelerateCase("arrays, the largest and the empty", .same) { kit, numbers in
            func largest(_ values: ArraySlice<Float>) -> [Float] {
                let found = kit.indexOfMaximum(values)
                return [Float(found.0), found.1]
            }
            return largest([1, 3, 2, 3]) + largest([-3, -1, -2]) + largest([Float(9), 9, 1, 2, 7, 1][2...]) + largest(numbers[...]) + largest([])
                + [kit.mean([]), kit.meanSquare([]), kit.rootMeanSquare([]), kit.sumOfSquares([]), kit.dot([], [])]
                + kit.add([], []) + kit.square([])
        },
    ]
}

// MARK: - The two makers

/// Room for a complex answer, both parts in one array.
private func parts(_ count: Int, _ body: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) -> Void) -> [Float] {
    var room = [Float](repeating: 9, count: 2 * count)
    room.withUnsafeMutableBufferPointer { body($0.baseAddress!, $0.baseAddress! + count) }
    return room
}

extension AccelerateKit {
    static var ours: AccelerateKit {
        AccelerateKit(
            vclr: PortableAccelerate.vDSP_vclr, vfill: PortableAccelerate.vDSP_vfill,
            vadd: PortableAccelerate.vDSP_vadd, vsub: PortableAccelerate.vDSP_vsub, vmul: PortableAccelerate.vDSP_vmul,
            vsadd: PortableAccelerate.vDSP_vsadd, vsmul: PortableAccelerate.vDSP_vsmul, vthres: PortableAccelerate.vDSP_vthres,
            vsmsma: PortableAccelerate.vDSP_vsmsma, vma: PortableAccelerate.vDSP_vma,
            sve: PortableAccelerate.vDSP_sve, meanv: PortableAccelerate.vDSP_meanv, svesq: PortableAccelerate.vDSP_svesq,
            measqv: PortableAccelerate.vDSP_measqv, rmsqv: PortableAccelerate.vDSP_rmsqv, maxv: PortableAccelerate.vDSP_maxv,
            dotpr: PortableAccelerate.vDSP_dotpr, maxmgvi: PortableAccelerate.vDSP_maxmgvi,
            mmul: PortableAccelerate.vDSP_mmul, conv: PortableAccelerate.vDSP_conv,
            log: PortableAccelerate.vvlogf, hann: PortableAccelerate.vDSP_hann_window,
            add: { PortableAccelerate.vDSP.add($0, $1) }, subtract: { PortableAccelerate.vDSP.subtract($0, $1) },
            multiply: { PortableAccelerate.vDSP.multiply($0, $1) }, addNumber: { PortableAccelerate.vDSP.add($0, $1) },
            square: { PortableAccelerate.vDSP.square($0) },
            mean: { PortableAccelerate.vDSP.mean($0) }, meanSquare: { PortableAccelerate.vDSP.meanSquare($0) },
            rootMeanSquare: { PortableAccelerate.vDSP.rootMeanSquare($0) }, sumOfSquares: { PortableAccelerate.vDSP.sumOfSquares($0) },
            dot: { PortableAccelerate.vDSP.dot($0, $1) }, indexOfMaximum: { PortableAccelerate.vDSP.indexOfMaximum($0) },
            split: { pairs, step, apart, count in
                parts(count * apart) { real, imaginary in
                    var split = PortableAccelerate.DSPSplitComplex(realp: real, imagp: imaginary)
                    pairs.withUnsafeBytes {
                        PortableAccelerate.vDSP_ctoz($0.bindMemory(to: PortableAccelerate.DSPComplex.self).baseAddress!, step, &split, apart, UInt(count))
                    }
                }
            },
            join: { real, imaginary, apart, step, count in
                var (real, imaginary, room) = (real, imaginary, [Float](repeating: 9, count: count * step))
                real.withUnsafeMutableBufferPointer { real in imaginary.withUnsafeMutableBufferPointer { imaginary in
                    var split = PortableAccelerate.DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                    room.withUnsafeMutableBytes {
                        PortableAccelerate.vDSP_ztoc(&split, apart, $0.bindMemory(to: PortableAccelerate.DSPComplex.self).baseAddress!, step, UInt(count))
                    }
                } }
                return room
            },
            sizes: { real, imaginary, step, apart, count in
                var (real, imaginary, room) = (real, imaginary, [Float](repeating: 9, count: count * apart))
                real.withUnsafeMutableBufferPointer { real in imaginary.withUnsafeMutableBufferPointer { imaginary in
                    var split = PortableAccelerate.DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                    PortableAccelerate.vDSP_zvmags(&split, step, &room, apart, UInt(count))
                } }
                return room
            },
            complexProduct: { numbers, steps, count in
                var numbers = numbers.flatMap(\.self)
                let length = numbers.count / 6
                return parts(count * steps[3]) { real, imaginary in
                    numbers.withUnsafeMutableBufferPointer { all in
                        var from = (0..<3).map { PortableAccelerate.DSPSplitComplex(realp: all.baseAddress! + 2 * $0 * length, imagp: all.baseAddress! + (2 * $0 + 1) * length) }
                        var to = PortableAccelerate.DSPSplitComplex(realp: real, imagp: imaginary)
                        from.withUnsafeMutableBufferPointer {
                            let base = $0.baseAddress!
                            PortableAccelerate.vDSP_zvma(base, steps[0], base + 1, steps[1], base + 2, steps[2], &to, steps[3], UInt(count))
                        }
                    }
                }
            },
            realTransform: { setup, size, forward, step, real, imaginary in
                let half = 1 << (size - 1), table = PortableAccelerate.vDSP_create_fftsetup(UInt(setup), FFTRadix(PortableAccelerate.kFFTRadix2))!
                defer { PortableAccelerate.vDSP_destroy_fftsetup(table) }
                return parts(half * step) { x, y in
                    for i in 0..<half * step { (x[i], y[i]) = (real[i], imaginary[i]) }
                    var split = PortableAccelerate.DSPSplitComplex(realp: x, imagp: y)
                    let direction = forward ? PortableAccelerate.kFFTDirection_Forward : PortableAccelerate.kFFTDirection_Inverse
                    PortableAccelerate.vDSP_fft_zrip(table, &split, step, UInt(size), FFTDirection(direction))
                }
            },
            transform: { forward, real, imaginary in
                let table = PortableAccelerate.vDSP_DFT_zop_CreateSetup(nil, UInt(real.count), forward ? .FORWARD : .INVERSE)!
                defer { PortableAccelerate.vDSP_DFT_DestroySetup(table) }
                return parts(real.count) { PortableAccelerate.vDSP_DFT_Execute(table, real, imaginary, $0, $1) }
            },
            halves: { halves in
                var halves = halves, room = [Float](repeating: 9, count: halves.count)
                let width = UInt(halves.count)
                halves.withUnsafeMutableBytes { halves in room.withUnsafeMutableBytes { room in
                    var from = PortableAccelerate.vImage_Buffer(data: halves.baseAddress, height: 1, width: width, rowBytes: halves.count)
                    var to = PortableAccelerate.vImage_Buffer(data: room.baseAddress, height: 1, width: width, rowBytes: room.count)
                    _ = PortableAccelerate.vImageConvert_Planar16FtoPlanarF(&from, &to, PortableAccelerate.vImage_Flags(PortableAccelerate.kvImageNoFlags))
                } }
                return room
            }
        )
    }

    #if canImport(Accelerate)
    static var system: AccelerateKit {
        AccelerateKit(
            vclr: Accelerate.vDSP_vclr, vfill: Accelerate.vDSP_vfill,
            vadd: Accelerate.vDSP_vadd, vsub: Accelerate.vDSP_vsub, vmul: Accelerate.vDSP_vmul,
            vsadd: Accelerate.vDSP_vsadd, vsmul: Accelerate.vDSP_vsmul, vthres: Accelerate.vDSP_vthres,
            vsmsma: Accelerate.vDSP_vsmsma, vma: Accelerate.vDSP_vma,
            sve: Accelerate.vDSP_sve, meanv: Accelerate.vDSP_meanv, svesq: Accelerate.vDSP_svesq,
            measqv: Accelerate.vDSP_measqv, rmsqv: Accelerate.vDSP_rmsqv, maxv: Accelerate.vDSP_maxv,
            dotpr: Accelerate.vDSP_dotpr, maxmgvi: Accelerate.vDSP_maxmgvi,
            mmul: Accelerate.vDSP_mmul, conv: Accelerate.vDSP_conv,
            log: Accelerate.vvlogf, hann: Accelerate.vDSP_hann_window,
            add: { Accelerate.vDSP.add($0, $1) }, subtract: { Accelerate.vDSP.subtract($0, $1) },
            multiply: { Accelerate.vDSP.multiply($0, $1) }, addNumber: { Accelerate.vDSP.add($0, $1) },
            square: { Accelerate.vDSP.square($0) },
            mean: { Accelerate.vDSP.mean($0) }, meanSquare: { Accelerate.vDSP.meanSquare($0) },
            rootMeanSquare: { Accelerate.vDSP.rootMeanSquare($0) }, sumOfSquares: { Accelerate.vDSP.sumOfSquares($0) },
            dot: { Accelerate.vDSP.dot($0, $1) }, indexOfMaximum: { Accelerate.vDSP.indexOfMaximum($0) },
            split: { pairs, step, apart, count in
                parts(count * apart) { real, imaginary in
                    var split = Accelerate.DSPSplitComplex(realp: real, imagp: imaginary)
                    pairs.withUnsafeBytes {
                        Accelerate.vDSP_ctoz($0.bindMemory(to: Accelerate.DSPComplex.self).baseAddress!, step, &split, apart, UInt(count))
                    }
                }
            },
            join: { real, imaginary, apart, step, count in
                var (real, imaginary, room) = (real, imaginary, [Float](repeating: 9, count: count * step))
                real.withUnsafeMutableBufferPointer { real in imaginary.withUnsafeMutableBufferPointer { imaginary in
                    var split = Accelerate.DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                    room.withUnsafeMutableBytes {
                        Accelerate.vDSP_ztoc(&split, apart, $0.bindMemory(to: Accelerate.DSPComplex.self).baseAddress!, step, UInt(count))
                    }
                } }
                return room
            },
            sizes: { real, imaginary, step, apart, count in
                var (real, imaginary, room) = (real, imaginary, [Float](repeating: 9, count: count * apart))
                real.withUnsafeMutableBufferPointer { real in imaginary.withUnsafeMutableBufferPointer { imaginary in
                    var split = Accelerate.DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                    Accelerate.vDSP_zvmags(&split, step, &room, apart, UInt(count))
                } }
                return room
            },
            complexProduct: { numbers, steps, count in
                var numbers = numbers.flatMap(\.self)
                let length = numbers.count / 6
                return parts(count * steps[3]) { real, imaginary in
                    numbers.withUnsafeMutableBufferPointer { all in
                        var from = (0..<3).map { Accelerate.DSPSplitComplex(realp: all.baseAddress! + 2 * $0 * length, imagp: all.baseAddress! + (2 * $0 + 1) * length) }
                        var to = Accelerate.DSPSplitComplex(realp: real, imagp: imaginary)
                        from.withUnsafeMutableBufferPointer {
                            let base = $0.baseAddress!
                            Accelerate.vDSP_zvma(base, steps[0], base + 1, steps[1], base + 2, steps[2], &to, steps[3], UInt(count))
                        }
                    }
                }
            },
            realTransform: { setup, size, forward, step, real, imaginary in
                let half = 1 << (size - 1), table = Accelerate.vDSP_create_fftsetup(UInt(setup), FFTRadix(Accelerate.kFFTRadix2))!
                defer { Accelerate.vDSP_destroy_fftsetup(table) }
                return parts(half * step) { x, y in
                    for i in 0..<half * step { (x[i], y[i]) = (real[i], imaginary[i]) }
                    var split = Accelerate.DSPSplitComplex(realp: x, imagp: y)
                    let direction = forward ? Accelerate.kFFTDirection_Forward : Accelerate.kFFTDirection_Inverse
                    Accelerate.vDSP_fft_zrip(table, &split, step, UInt(size), FFTDirection(direction))
                }
            },
            transform: { forward, real, imaginary in
                let table = Accelerate.vDSP_DFT_zop_CreateSetup(nil, UInt(real.count), forward ? .FORWARD : .INVERSE)!
                defer { Accelerate.vDSP_DFT_DestroySetup(table) }
                return parts(real.count) { Accelerate.vDSP_DFT_Execute(table, real, imaginary, $0, $1) }
            },
            halves: { halves in
                var halves = halves, room = [Float](repeating: 9, count: halves.count)
                let width = UInt(halves.count)
                halves.withUnsafeMutableBytes { halves in room.withUnsafeMutableBytes { room in
                    var from = Accelerate.vImage_Buffer(data: halves.baseAddress, height: 1, width: width, rowBytes: halves.count)
                    var to = Accelerate.vImage_Buffer(data: room.baseAddress, height: 1, width: width, rowBytes: room.count)
                    _ = Accelerate.vImageConvert_Planar16FtoPlanarF(&from, &to, Accelerate.vImage_Flags(Accelerate.kvImageNoFlags))
                } }
                return room
            }
        )
    }
    #endif
}
