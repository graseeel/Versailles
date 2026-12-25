import Foundation

public typealias FFTSetup = OpaquePointer
public typealias FFTRadix = Int32
public typealias FFTDirection = Int32
public typealias vDSP_DFT_Setup = OpaquePointer

public let kFFTRadix2 = 0
public let kFFTDirection_Forward = 1
public let kFFTDirection_Inverse = -1
public let FFT_FORWARD = 1
public let FFT_INVERSE = -1

public enum vDSP_DFT_Direction: Int32, Sendable {
    case FORWARD = 1
    case INVERSE = -1
}

public let vDSP_HANN_DENORM = 0
public let vDSP_HALF_WINDOW = 1
public let vDSP_HANN_NORM = 2

// MARK: - Setups

/// The table of turns of a transform. Nothing in it changes after it is made, so two threads may use the same one.
private final class Turns: Sendable {
    /// The size of the table, as a power of two.
    let size: Int
    let inverse: Bool
    private let cosines: [Float]
    private let sines: [Float]

    init(size: Int, inverse: Bool = false) {
        self.size = size
        self.inverse = inverse
        let count = 1 << size
        // Each one straight from its angle, in 64 bits: turning step by step would pile up the errors.
        cosines = (0..<count).map { Float(cos(2 * Double.pi * Double($0) / Double(count))) }
        sines = (0..<count).map { Float(-sin(2 * Double.pi * Double($0) / Double(count))) }
    }

    func use(_ body: (_ cosines: UnsafePointer<Float>, _ sines: UnsafePointer<Float>) -> Void) {
        cosines.withUnsafeBufferPointer { cosines in
            sines.withUnsafeBufferPointer { sines in
                guard let cosines = cosines.baseAddress, let sines = sines.baseAddress else { return }
                body(cosines, sines)
            }
        }
    }

    func kept() -> OpaquePointer { OpaquePointer(Unmanaged.passRetained(self).toOpaque()) }
    static func of(_ setup: OpaquePointer) -> Unmanaged<Turns> { .fromOpaque(UnsafeRawPointer(setup)) }
}

/// For real numbers, 2^`log2n` of them or fewer.
public func vDSP_create_fftsetup(_ log2n: vDSP_Length, _ radix: FFTRadix) -> FFTSetup? {
    guard radix == FFTRadix(kFFTRadix2), log2n < 31 else { return nil }
    return Turns(size: Int(log2n)).kept()
}

public func vDSP_destroy_fftsetup(_ setup: FFTSetup?) {
    if let setup { Turns.of(setup).release() }
}

/// Nil when the size is not a power of two: the original also takes some multiples of three and of five. An earlier setup is
/// there to share its table with this one, which is only a way to spare memory, so it is left alone.
public func vDSP_DFT_zop_CreateSetup(_ previous: vDSP_DFT_Setup?, _ length: vDSP_Length, _ direction: vDSP_DFT_Direction) -> vDSP_DFT_Setup? {
    guard length > 0, length < 1 << 31, length & (length - 1) == 0 else { return nil }
    return Turns(size: length.trailingZeroBitCount, inverse: direction == .INVERSE).kept()
}

public func vDSP_DFT_DestroySetup(_ setup: vDSP_DFT_Setup?) {
    if let setup { Turns.of(setup).release() }
}

// MARK: - The transforms

/// A complex transform of 2^`size` points, in place. Its turns are one in each `spacing` of the table's.
///
/// Each pass takes from one pair of arrays and leaves in the other, already in order (Stockham), four points at a time.
private func transform(
    _ real: UnsafeMutablePointer<Float>, _ imaginary: UnsafeMutablePointer<Float>, size: Int,
    _ cosines: UnsafePointer<Float>, _ sines: UnsafePointer<Float>, spacing: Int
) {
    let count = 1 << size
    withUnsafeTemporaryAllocation(of: Float.self, capacity: 2 * count) { spare in
        guard let base = spare.baseAddress else { return }
        var (x, y, u, v) = (real, imaginary, base, base + count)
        var left = count, together = 1
        while left >= 4 {
            let quarter = left / 4, jump = together &* quarter
            var group = 0
            while group < quarter {
                let turn = group &* together &* spacing
                let c1 = cosines[turn], s1 = sines[turn], c2 = cosines[2 &* turn], s2 = sines[2 &* turn]
                let c3 = cosines[3 &* turn], s3 = sines[3 &* turn]
                var i = group &* together, o = 4 &* i
                let end = i &+ together
                while i < end {
                    let ar = x[i], ai = y[i], br = x[i &+ jump], bi = y[i &+ jump]
                    let cr = x[i &+ 2 &* jump], ci = y[i &+ 2 &* jump], dr = x[i &+ 3 &* jump], di = y[i &+ 3 &* jump]
                    let evenR = ar + cr, evenI = ai + ci, oddR = ar - cr, oddI = ai - ci
                    let sumR = br + dr, sumI = bi + di, turnedR = bi - di, turnedI = dr - br
                    u[o] = evenR + sumR
                    v[o] = evenI + sumI
                    let r1 = oddR + turnedR, i1 = oddI + turnedI, r2 = evenR - sumR, i2 = evenI - sumI
                    let r3 = oddR - turnedR, i3 = oddI - turnedI
                    u[o &+ together] = r1 * c1 - i1 * s1
                    v[o &+ together] = r1 * s1 + i1 * c1
                    u[o &+ 2 &* together] = r2 * c2 - i2 * s2
                    v[o &+ 2 &* together] = r2 * s2 + i2 * c2
                    u[o &+ 3 &* together] = r3 * c3 - i3 * s3
                    v[o &+ 3 &* together] = r3 * s3 + i3 * c3
                    i &+= 1
                    o &+= 1
                }
                group &+= 1
            }
            (x, y, u, v) = (u, v, x, y)
            left = quarter
            together &*= 4
        }
        if left == 2 {
            var i = 0
            while i < together {
                let ar = x[i], ai = y[i], br = x[i &+ together], bi = y[i &+ together]
                u[i] = ar + br
                v[i] = ai + bi
                u[i &+ together] = ar - br
                v[i &+ together] = ai - bi
                i &+= 1
            }
            (x, y) = (u, v)
        }
        if x != real {
            real.update(from: x, count: count)
            imaginary.update(from: y, count: count)
        }
    }
}

/// The transform of 2^`log2n` real numbers, in place, the even ones in one part and the odd ones in the other.
///
/// Forward, the answer is twice the transform, and only its first half; the last frequency, a real number like the first,
/// goes in the empty place of the first one's imaginary part. Inverse, it takes that back, and does not divide by the size,
/// whatever the original's documentation says. Going and coming back multiplies by 2 * 2^`log2n`: who calls takes that off.
public func vDSP_fft_zrip(
    _ setup: FFTSetup, _ c: UnsafePointer<DSPSplitComplex>, _ ic: vDSP_Stride, _ log2n: vDSP_Length, _ direction: FFTDirection
) {
    let turns = Turns.of(setup).takeUnretainedValue(), size = max(1, Int(log2n)), half = 1 << (size - 1)
    // More than the setup was made for is a mistake of who calls. Nothing is touched, where the original reads past its table.
    guard size <= max(1, turns.size) else { return }
    guard ic == 1 else { return withoutGaps(c.pointee, ic, half) { vDSP_fft_zrip(setup, $0, 1, log2n, direction) } }
    let real = c.pointee.realp, imaginary = c.pointee.imagp, forward = direction >= 0
    let spacing = 1 << max(0, turns.size - size)
    turns.use { cosines, sines in
        if forward { transform(real, imaginary, size: size - 1, cosines, sines, spacing: 2 * spacing) }
        // The even and the odd halves: put together going, taken apart coming back.
        let first = real[0], last = imaginary[0]
        real[0] = forward ? 2 * (first + last) : first + last
        imaginary[0] = forward ? 2 * (first - last) : first - last
        var k = 1
        while 2 &* k <= half {
            let mirror = half &- k, turn = k &* spacing
            let turnR = sines[turn], turnI = forward ? -cosines[turn] : cosines[turn]
            let sumR = real[k] + real[mirror], sumI = imaginary[k] - imaginary[mirror]
            let restR = real[k] - real[mirror], restI = imaginary[k] + imaginary[mirror]
            let turnedR = restR * turnR - restI * turnI, turnedI = restR * turnI + restI * turnR
            real[k] = sumR + turnedR
            imaginary[k] = sumI + turnedI
            real[mirror] = sumR - turnedR
            imaginary[mirror] = turnedI - sumI
            k &+= 1
        }
        // With the two parts swapped, going is coming back.
        if !forward { transform(imaginary, real, size: size - 1, cosines, sines, spacing: 2 * spacing) }
    }
}

/// Runs on a copy with nothing in between, and puts the answer back in its places.
private func withoutGaps(_ split: DSPSplitComplex, _ stride: Int, _ count: Int, _ body: (UnsafePointer<DSPSplitComplex>) -> Void) {
    withUnsafeTemporaryAllocation(of: Float.self, capacity: 2 * count) { spare in
        guard let base = spare.baseAddress else { return }
        var close = DSPSplitComplex(realp: base, imagp: base + count)
        for i in 0..<count { (close.realp[i], close.imagp[i]) = (split.realp[i * stride], split.imagp[i * stride]) }
        body(&close)
        for i in 0..<count { (split.realp[i * stride], split.imagp[i * stride]) = (close.realp[i], close.imagp[i]) }
    }
}

/// The complex transform of the setup's size and direction. Neither direction divides by the size.
public func vDSP_DFT_Execute(
    _ setup: OpaquePointer, _ inReal: UnsafePointer<Float>, _ inImaginary: UnsafePointer<Float>,
    _ outReal: UnsafeMutablePointer<Float>, _ outImaginary: UnsafeMutablePointer<Float>
) {
    let turns = Turns.of(setup).takeUnretainedValue(), count = 1 << turns.size
    outReal.update(from: inReal, count: count)
    outImaginary.update(from: inImaginary, count: count)
    turns.use { cosines, sines in
        // With the two parts swapped, going is coming back.
        let (real, imaginary) = turns.inverse ? (outImaginary, outReal) : (outReal, outImaginary)
        transform(real, imaginary, size: turns.size, cosines, sines, spacing: 1)
    }
}

/// The bell that opens and closes a piece of sound. It does not end in zero: the next piece starts there.
public func vDSP_hann_window(_ c: UnsafeMutablePointer<Float>, _ n: vDSP_Length, _ flag: Int32) {
    let scale = Int(flag) & vDSP_HANN_NORM != 0 ? 0.816496580927726 : 0.5
    let length = Int(flag) & vDSP_HALF_WINDOW != 0 ? (Int(n) + 1) / 2 : Int(n)
    var i = 0
    while i < length { c[i] = Float(scale * (1 - cos(2 * Double.pi * Double(i) / Double(n)))); i &+= 1 }
}
