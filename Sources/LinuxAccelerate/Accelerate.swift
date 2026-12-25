// The part of Apple's Accelerate that the sound files of the Mac layer use, under its own name: they are compiled here as they
// are. Names, order of arguments and scales are Accelerate's.
@_exported import CLinuxAccelerate

extension vDSP_DFT_Direction {
    public static var FORWARD: Self { vDSP_DFT_FORWARD }
    public static var INVERSE: Self { vDSP_DFT_INVERSE }
}

public enum vDSP {
    @inlinable static func each(_ a: some Collection<Float>, _ b: some Collection<Float>, _ made: (Float, Float) -> Float) -> [Float] {
        zip(a, b).map(made)
    }

    @inlinable public static func add(_ a: some Collection<Float>, _ b: some Collection<Float>) -> [Float] { each(a, b, +) }
    @inlinable public static func add(_ a: Float, _ b: some Collection<Float>) -> [Float] { b.map { a + $0 } }
    @inlinable public static func subtract(_ a: some Collection<Float>, _ b: some Collection<Float>) -> [Float] { each(a, b, -) }
    @inlinable public static func multiply(_ a: some Collection<Float>, _ b: some Collection<Float>) -> [Float] { each(a, b, *) }
    @inlinable public static func square(_ a: some Collection<Float>) -> [Float] { a.map { $0 * $0 } }
    @inlinable public static func dot(_ a: some Collection<Float>, _ b: some Collection<Float>) -> Float { each(a, b, *).reduce(0, +) }
    @inlinable public static func sumOfSquares(_ a: some Collection<Float>) -> Float { a.reduce(0) { $0 + $1 * $1 } }
    @inlinable public static func mean(_ a: some Collection<Float>) -> Float { a.reduce(0, +) / Float(a.count) }
    @inlinable public static func meanSquare(_ a: some Collection<Float>) -> Float { sumOfSquares(a) / Float(a.count) }
    @inlinable public static func rootMeanSquare(_ a: some Collection<Float>) -> Float { meanSquare(a).squareRoot() }

    @inlinable public static func indexOfMaximum(_ a: some Collection<Float>) -> (UInt, Float) {
        var best = (UInt(0), -Float.infinity)
        for (index, value) in a.enumerated() where value > best.1 { best = (UInt(index), value) }
        return best
    }
}
