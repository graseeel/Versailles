/// What the functions below take: numbers one after the other in memory.
public protocol AccelerateBuffer<Element> {
    associatedtype Element
    var count: Int { get }
    func withUnsafeBufferPointer<R>(_ body: (UnsafeBufferPointer<Element>) throws -> R) rethrows -> R
}

extension Array: AccelerateBuffer {}
extension ArraySlice: AccelerateBuffer {}

/// The same functions as in the original's Swift layer, over arrays. Two of different sizes stop at the end of the shorter one,
/// where the original stops the app.
public enum vDSP {
    public static func add(_ a: some AccelerateBuffer<Float>, _ b: some AccelerateBuffer<Float>) -> [Float] {
        result(a, b) { vDSP_vadd($0, 1, $1, 1, $2, 1, $3) }
    }

    public static func add(_ scalar: Float, _ vector: some AccelerateBuffer<Float>) -> [Float] {
        withUnsafePointer(to: scalar) { scalar in result(vector, vector) { a, _, c, n in vDSP_vsadd(a, 1, scalar, c, 1, n) } }
    }

    /// The first minus the second, unlike `vDSP_vsub`.
    public static func subtract(_ a: some AccelerateBuffer<Float>, _ b: some AccelerateBuffer<Float>) -> [Float] {
        result(a, b) { vDSP_vsub($1, 1, $0, 1, $2, 1, $3) }
    }

    public static func multiply(_ a: some AccelerateBuffer<Float>, _ b: some AccelerateBuffer<Float>) -> [Float] {
        result(a, b) { vDSP_vmul($0, 1, $1, 1, $2, 1, $3) }
    }

    public static func square(_ vector: some AccelerateBuffer<Float>) -> [Float] {
        multiply(vector, vector)
    }

    public static func mean(_ vector: some AccelerateBuffer<Float>) -> Float { number(vector, .nan, vDSP_meanv) }
    public static func meanSquare(_ vector: some AccelerateBuffer<Float>) -> Float { number(vector, .nan, vDSP_measqv) }
    public static func rootMeanSquare(_ vector: some AccelerateBuffer<Float>) -> Float { number(vector, .nan, vDSP_rmsqv) }
    public static func sumOfSquares(_ vector: some AccelerateBuffer<Float>) -> Float { number(vector, 0, vDSP_svesq) }

    public static func dot(_ a: some AccelerateBuffer<Float>, _ b: some AccelerateBuffer<Float>) -> Float {
        a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                guard let first = a.baseAddress, let second = b.baseAddress else { return 0 }
                var answer: Float = 0
                vDSP_dotpr(first, 1, second, 1, &answer, vDSP_Length(min(a.count, b.count)))
                return answer
            }
        }
    }

    /// The first place of the largest one, counted from the start of the piece, not of the array it was cut from.
    public static func indexOfMaximum(_ vector: some AccelerateBuffer<Float>) -> (UInt, Float) {
        vector.withUnsafeBufferPointer { vector in
            guard let base = vector.baseAddress else { return (0, -.infinity) }
            let found = largest(base, 1, vDSP_Length(vector.count))
            return (UInt(found.place), found.value)
        }
    }

    private static func number(
        _ vector: some AccelerateBuffer<Float>, _ ofNothing: Float,
        _ function: (UnsafePointer<Float>, vDSP_Stride, UnsafeMutablePointer<Float>, vDSP_Length) -> Void
    ) -> Float {
        vector.withUnsafeBufferPointer { vector in
            guard let base = vector.baseAddress else { return ofNothing }
            var answer: Float = 0
            function(base, 1, &answer, vDSP_Length(vector.count))
            return answer
        }
    }

    private static func result(
        _ a: some AccelerateBuffer<Float>, _ b: some AccelerateBuffer<Float>,
        _ function: (UnsafePointer<Float>, UnsafePointer<Float>, UnsafeMutablePointer<Float>, vDSP_Length) -> Void
    ) -> [Float] {
        let count = min(a.count, b.count)
        return a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                [Float](unsafeUninitializedCapacity: count) { room, made in
                    guard let a = a.baseAddress, let b = b.baseAddress, let room = room.baseAddress else { return }
                    function(a, b, room, vDSP_Length(count))
                    made = count
                }
            }
        }
    }
}
