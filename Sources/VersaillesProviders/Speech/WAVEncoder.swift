import Foundation
import VersaillesCore

/// Encodes contract PCM chunks into a WAV byte stream for file-upload STT.
public enum WAVEncoder {
    /// Validated WAV header fields derived from a contract format.
    /// `nil` when the format cannot be represented safely (NaN, infinite,
    /// non-positive, or out of `UInt16`/`UInt32` range) — callers must
    /// never trap on malformed input (Dangeau achado 8 / Q4).
    static func validatedHeader(sampleRate: Double, channelCount: Int, encoding: AudioFormat.Encoding) -> (sampleRate: UInt32, channels: UInt16, encoding: AudioFormat.Encoding)? {
        guard sampleRate.isFinite, sampleRate > 0, sampleRate <= Double(UInt32.max) else { return nil }
        guard channelCount > 0, channelCount <= Int(UInt16.max) else { return nil }
        // byteRate and blockAlign must also fit their WAV fields: the
        // products are checked in UInt64 so malformed formats return nil
        // instead of trapping on UInt32/UInt16 overflow (Dangeau residual
        // A3, probe M2).
        guard checkedBlockAlign(channelCount: channelCount, encoding: encoding) != nil else { return nil }
        guard checkedByteRate(sampleRate: UInt32(sampleRate), channelCount: channelCount, encoding: encoding) != nil else { return nil }
        return (UInt32(sampleRate), UInt16(channelCount), encoding)
    }

    /// `channelCount * bytesPerSample` when it fits the 16-bit WAV blockAlign field.
    static func checkedBlockAlign(channelCount: Int, encoding: AudioFormat.Encoding) -> UInt16? {
        guard channelCount > 0 else { return nil }
        let bytesPerSample = UInt64(encoding == .pcmInt16 ? 2 : 4)
        let blockAlign = UInt64(channelCount) * bytesPerSample
        guard blockAlign <= UInt64(UInt16.max) else { return nil }
        return UInt16(blockAlign)
    }

    /// `sampleRate * blockAlign` when it fits the 32-bit WAV byteRate field.
    static func checkedByteRate(sampleRate: UInt32, channelCount: Int, encoding: AudioFormat.Encoding) -> UInt32? {
        guard let blockAlign = checkedBlockAlign(channelCount: channelCount, encoding: encoding) else { return nil }
        let byteRate = UInt64(sampleRate) * UInt64(blockAlign)
        guard byteRate <= UInt64(UInt32.max) else { return nil }
        return UInt32(byteRate)
    }

    /// RIFF chunk size (`36 + pcmByteCount`) when it fits the 32-bit field.
    static func checkedRIFFChunkSize(pcmByteCount: Int) -> UInt32? {
        guard pcmByteCount >= 0 else { return nil }
        let size = UInt64(pcmByteCount) + 36
        guard size <= UInt64(UInt32.max) else { return nil }
        return UInt32(size)
    }

    /// Returns a complete WAV file (44-byte header + PCM data) for the given samples.
    /// Returns empty `Data` when the format is invalid.
    public static func wav(sampleRate: Int, channelCount: Int, encoding: AudioFormat.Encoding, pcmData: Data) -> Data {
        guard let header = validatedHeader(sampleRate: Double(sampleRate), channelCount: channelCount, encoding: encoding) else {
            return Data()
        }
        let bitsPerSample: UInt16 = header.encoding == .pcmInt16 ? 16 : 32
        let formatCode: UInt16 = header.encoding == .pcmInt16 ? 1 : 3
        // All sizes are re-derived through the checked helpers: an input
        // that does not fit its WAV field yields empty Data, never a trap.
        guard let blockAlign = checkedBlockAlign(channelCount: Int(header.channels), encoding: header.encoding),
              let byteRate = checkedByteRate(sampleRate: header.sampleRate, channelCount: Int(header.channels), encoding: header.encoding),
              let riffChunkSize = checkedRIFFChunkSize(pcmByteCount: pcmData.count)
        else {
            return Data()
        }

        var data = Data()
        data.reserveCapacity(44 + pcmData.count)
        data.append(contentsOf: [UInt8]("RIFF".utf8))
        appendUInt32(riffChunkSize, to: &data)
        data.append(contentsOf: [UInt8]("WAVE".utf8))
        data.append(contentsOf: [UInt8]("fmt ".utf8))
        appendUInt32(16, to: &data)
        appendUInt16(formatCode, to: &data)
        appendUInt16(header.channels, to: &data)
        appendUInt32(header.sampleRate, to: &data)
        appendUInt32(byteRate, to: &data)
        appendUInt16(blockAlign, to: &data)
        appendUInt16(bitsPerSample, to: &data)
        data.append(contentsOf: [UInt8]("data".utf8))
        appendUInt32(UInt32(pcmData.count), to: &data)
        data.append(pcmData)
        return data
    }

    /// Concatenates chunk payloads and encodes them as one WAV.
    /// Returns `nil` when the list is empty, any chunk's format differs
    /// from the first chunk's (never silently drop audio — achado 7), or
    /// the common format is invalid (achado 8).
    public static func wav(from chunks: [AudioChunk]) -> Data? {
        guard let first = chunks.first else { return nil }
        let format = first.format
        var pcm = Data()
        for chunk in chunks {
            guard chunk.format == format else { return nil }
            pcm.append(chunk.data)
        }
        guard let header = validatedHeader(sampleRate: format.sampleRate, channelCount: format.channelCount, encoding: format.encoding) else {
            return nil
        }
        let encoded = wav(sampleRate: Int(header.sampleRate), channelCount: Int(header.channels), encoding: header.encoding, pcmData: pcm)
        // wav(...) signals an unrepresentable size with empty Data; this
        // entry point's contract signals it with nil.
        return encoded.isEmpty ? nil : encoded
    }

    private static func appendUInt16(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }
}

/// Builds `multipart/form-data` bodies for the OpenAI-compatible audio endpoints.
public enum MultipartFormData {
    /// One form part: a named field with optional filename and content type.
    public struct Part: Sendable {
        public var name: String
        public var value: Data
        public var filename: String?
        public var contentType: String?

        public init(name: String, value: Data, filename: String? = nil, contentType: String? = nil) {
            self.name = name
            self.value = value
            self.filename = filename
            self.contentType = contentType
        }
    }

    /// Returns a fresh boundary string (portable, no platform UUID dependency beyond Foundation).
    public static func makeBoundary() -> String {
        "VersaillesBoundary" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }

    /// Serializes parts into one multipart body terminated by the closing boundary.
    public static func body(parts: [Part], boundary: String) -> Data {
        var data = Data()
        for part in parts {
            data.append(contentsOf: [UInt8]("--\(boundary)\r\n".utf8))
            var disposition = "Content-Disposition: form-data; name=\"\(part.name)\""
            if let filename = part.filename {
                disposition += "; filename=\"\(filename)\""
            }
            disposition += "\r\n"
            data.append(contentsOf: [UInt8](disposition.utf8))
            if let contentType = part.contentType {
                data.append(contentsOf: [UInt8]("Content-Type: \(contentType)\r\n".utf8))
            }
            data.append(contentsOf: [UInt8]("\r\n".utf8))
            data.append(part.value)
            data.append(contentsOf: [UInt8]("\r\n".utf8))
        }
        data.append(contentsOf: [UInt8]("--\(boundary)--\r\n".utf8))
        return data
    }
}
