/// The music of the tests of the Mac's sound files that are compiled here too: one invented sample for each number.
enum FakeMusicMac {
    static func music(_ sample: Int) -> Float {
        var value = UInt64(bitPattern: Int64(sample)) &* 0x9E37_79B9_7F4A_7C15
        value ^= value >> 29
        value = value &* 0xBF58_476D_1CE4_E5B9
        value ^= value >> 32
        return Float(value & 0xFFFF) / 65_535 * 0.6 - 0.3
    }
}
