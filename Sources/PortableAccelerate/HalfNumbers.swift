/// What `vImage` is used for here: numbers of 16 bits, as the trained weights are kept, back to 32.
public typealias vImagePixelCount = UInt
public typealias vImage_Flags = UInt32
public typealias vImage_Error = Int

public let kvImageNoFlags = 0
public let kvImageNoError = 0
public let kvImageRoiLargerThanInputBuffer = -21_766
public let kvImageNullPointerArgument = -21_772

public struct vImage_Buffer {
    public var data: UnsafeMutableRawPointer!
    public var height: vImagePixelCount
    public var width: vImagePixelCount
    public var rowBytes: Int

    public init(data: UnsafeMutableRawPointer!, height: vImagePixelCount, width: vImagePixelCount, rowBytes: Int) {
        self.data = data
        self.height = height
        self.width = width
        self.rowBytes = rowBytes
    }
}

public func vImageConvert_Planar16FtoPlanarF(_ source: UnsafePointer<vImage_Buffer>, _ destination: UnsafePointer<vImage_Buffer>, _ flags: vImage_Flags) -> vImage_Error {
    let from = source.pointee, to = destination.pointee
    guard from.height >= to.height, from.width >= to.width else { return kvImageRoiLargerThanInputBuffer }
    guard let input = from.data, let output = to.data else { return kvImageNullPointerArgument }
    for row in 0..<Int(to.height) {
        let halves = input + row * from.rowBytes, wholes = output + row * to.rowBytes
        var i = 0
        while i < Int(to.width) {
            let half = halves.loadUnaligned(fromByteOffset: 2 &* i, as: UInt16.self)
            wholes.storeBytes(of: whole(half), toByteOffset: 4 &* i, as: Float.self)
            i &+= 1
        }
    }
    return kvImageNoError
}

/// By hand because `Float16` does not exist on an Intel Mac. Every number of 16 bits fits in one of 32, so nothing is rounded.
private func whole(_ half: UInt16) -> Float {
    let sign = UInt32(half & 0x8000) << 16, exponent = UInt32(half >> 10) & 0x1f, fraction = UInt32(half & 0x3ff)
    switch exponent {
    case 0: return Float(bitPattern: sign | (Float(fraction) * 0x1p-24).bitPattern)
    case 0x1f: return Float(bitPattern: sign | 0x7f80_0000 | fraction << 13)
    default: return Float(bitPattern: sign | (exponent + 112) << 23 | fraction << 13)
    }
}
