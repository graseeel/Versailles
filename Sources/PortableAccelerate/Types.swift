/// The part of Apple's Accelerate that the listening code uses, in plain Swift, for the systems without it.
///
/// Same names, same types and same results (to the last bits), so one copy of a file serves everywhere: it imports Accelerate
/// where there is one, and this module elsewhere. A Mac never uses it to listen; there it is only compared with the original,
/// which is why no other module of the Mac may import it. A function missing here is one no shared file calls yet.
public typealias vDSP_Length = UInt
public typealias vDSP_Stride = Int

/// Two numbers side by side: a complex one, or an even sample and the odd one after it.
public struct DSPComplex: Sendable {
    public var real: Float
    public var imag: Float

    public init(real: Float = 0, imag: Float = 0) {
        self.real = real
        self.imag = imag
    }
}

/// Complex numbers with the two parts in separate places.
public struct DSPSplitComplex {
    public var realp: UnsafeMutablePointer<Float>
    public var imagp: UnsafeMutablePointer<Float>

    public init(realp: UnsafeMutablePointer<Float>, imagp: UnsafeMutablePointer<Float>) {
        self.realp = realp
        self.imagp = imagp
    }
}
