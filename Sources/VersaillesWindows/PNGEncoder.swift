import Foundation

/// Minimal PNG encoder for 8-bit RGBA frames.
///
/// The Swift Windows toolchain has no ImageIO/CoreGraphics to encode with, so
/// frames are encoded here as stored (uncompressed) DEFLATE blocks inside a
/// zlib stream. Larger than a compressed PNG, but valid everywhere and with
/// zero dependencies; compression can replace the stored blocks later without
/// changing the callers.
enum PNGEncoder {
    static func encodeRGBA(width: Int, height: Int, rgba: [UInt8]) -> Data {
        precondition(width > 0 && height > 0 && rgba.count == width * height * 4)
        var data = Data()
        data.append(contentsOf: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        var ihdr = Data()
        appendBigEndian(UInt32(width), to: &ihdr)
        appendBigEndian(UInt32(height), to: &ihdr)
        ihdr.append(contentsOf: [8, 6, 0, 0, 0]) // 8-bit RGBA, no interlace
        appendChunk(type: "IHDR", payload: ihdr, to: &data)

        var filtered = Data()
        filtered.reserveCapacity(height * (1 + width * 4))
        for row in 0..<height {
            filtered.append(0) // filter: none
            filtered.append(contentsOf: rgba[(row * width * 4)..<((row + 1) * width * 4)])
        }
        appendChunk(type: "IDAT", payload: zlibStoredStream(filtered), to: &data)
        appendChunk(type: "IEND", payload: Data(), to: &data)
        return data
    }

    private static func zlibStoredStream(_ raw: Data) -> Data {
        var stream = Data([0x78, 0x01]) // zlib header, lowest FLEVEL, no preset dict
        let bytes = [UInt8](raw)
        var offset = 0
        if bytes.isEmpty {
            stream.append(contentsOf: [1, 0, 0, 0xFF, 0xFF])
        }
        while offset < bytes.count {
            let blockLength = min(65_535, bytes.count - offset)
            let isFinal: UInt8 = offset + blockLength == bytes.count ? 1 : 0
            stream.append(isFinal)
            stream.append(UInt8(blockLength & 0xFF))
            stream.append(UInt8((blockLength >> 8) & 0xFF))
            let complement = ~UInt16(blockLength)
            stream.append(UInt8(complement & 0xFF))
            stream.append(UInt8((complement >> 8) & 0xFF))
            stream.append(contentsOf: bytes[offset..<(offset + blockLength)])
            offset += blockLength
        }
        appendBigEndian(adler32(bytes), to: &stream)
        return stream
    }

    private static func appendChunk(type: String, payload: Data, to data: inout Data) {
        appendBigEndian(UInt32(payload.count), to: &data)
        let typeBytes = [UInt8](type.utf8)
        data.append(contentsOf: typeBytes)
        data.append(payload)
        var crcInput = Data()
        crcInput.append(contentsOf: typeBytes)
        crcInput.append(payload)
        appendBigEndian(crc32(crcInput), to: &data)
    }

    private static func appendBigEndian(_ value: UInt32, to data: inout Data) {
        data.append(contentsOf: [
            UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF),
        ])
    }

    private static let crcTable: [UInt32] = {
        (0..<256).map { index -> UInt32 in
            var crc = UInt32(index)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (0xEDB8_8320 ^ (crc >> 1)) : crc >> 1
            }
            return crc
        }
    }()

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func adler32(_ bytes: [UInt8]) -> UInt32 {
        var a: UInt32 = 1
        var b: UInt32 = 0
        for byte in bytes {
            a = (a + UInt32(byte)) % 65_521
            b = (b + a) % 65_521
        }
        return (b << 16) | a
    }
}
