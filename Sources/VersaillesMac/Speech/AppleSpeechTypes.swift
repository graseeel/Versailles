import AVFoundation
import Foundation
import Speech
import VersaillesCore

/// How the bundled speech modules present themselves.
///
/// `VersaillesMac` depends on `VersaillesProviders` (Package.swift), so the
/// concrete Apple types (`AppleSpeechProvider`, `AppleSpeechSession`,
/// `AppleTextToSpeechProvider`) conform directly to the frozen
/// `SpeechToTextProvider` / `TextToSpeechProvider` protocols. The former
/// portable adapters in `Sources/VersaillesProviders/Speech/` were absorbed
/// in Phase 2 and removed; a compile-time test in
/// `AppleConformanceRegressionTests` pins the conformances.
public enum AppleSpeechLocales {
    /// Locales shipped by the default Apple providers (BCP-47).
    public static let supported: [String] = ["pt-BR", "en-US"]

    /// Converts a BCP-47 locale (`pt-BR`) to a Speech locale identifier (`pt_BR`).
    public static func speechIdentifier(forBCP47 locale: String) -> String {
        locale.replacingOccurrences(of: "-", with: "_")
    }

    /// Converts a Speech locale identifier (`pt_BR`) back to BCP-47 (`pt-BR`).
    public static func bcp47Identifier(forSpeech identifier: String) -> String {
        identifier.replacingOccurrences(of: "_", with: "-")
    }

    /// Normalizes a BCP-47 locale for comparison (`PT_br` -> `pt-BR`).
    public static func normalized(_ locale: String) -> String {
        let parts = locale.split(whereSeparator: { $0 == "-" || $0 == "_" })
        guard parts.count == 2 else { return locale }
        let language = parts[0].lowercased()
        let region = parts[1].uppercased()
        return "\(language)-\(region)"
    }
}

/// Asset availability for a SpeechTranscriber locale.
public enum AppleSpeechAssetStatus: Equatable, Sendable {
    case installed
    case needsDownload
    case unsupported
    case unknown

    /// Maps an `AssetInventory` status onto this portable value.
    @available(macOS 26, *)
    public static func map(_ status: AssetInventory.Status) -> AppleSpeechAssetStatus {
        switch status {
        case .installed:
            return .installed
        case .supported, .downloading:
            return .needsDownload
        case .unsupported:
            return .unsupported
        @unknown default:
            return .unknown
        }
    }
}

/// Decodes contract PCM bytes into an `AVAudioPCMBuffer`, converting to the
/// target format when the Speech analyzer requires a different one.
///
/// `AnalyzerInput(buffer:)` traps (SIGTRAP) on `pcmFormatFloat32` buffers in
/// the current SDK regardless of interleaving, while the format recommended by
/// `SpeechAnalyzer.bestAvailableAudioFormat` is `pcmFormatInt16` 16 kHz mono
/// interleaved. Decoding therefore always normalizes to an interleaved
/// `pcmFormatInt16` buffer at the target sample rate/channel count before
/// conversion, so any contract chunk (PCM16 or PCM32) is safe to feed.
public enum PCMBufferDecoder {
    /// Decodes `data` described by `format` and converts it to `targetFormat` if needed.
    public static func decode(data: Data, format: AudioFormat, targetFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        let safeTarget = safeAnalyzerFormat(for: targetFormat)
        return decodeInternal(data: data, format: format, targetFormat: safeTarget)
    }

    /// Returns an interleaved `pcmFormatInt16` variant of `format` (same rate/channels).
    ///
    /// Every non-Int16 common format (Float32/Float64/Int32/…) traps in
    /// `AnalyzerInput`, so the default branch normalizes too — never pass a
    /// format through untouched unless it is already interleaved Int16.
    public static func safeAnalyzerFormat(for format: AVAudioFormat) -> AVAudioFormat {
        if format.commonFormat == .pcmFormatInt16 && format.isInterleaved {
            return format
        }
        return AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: format.sampleRate, channels: format.channelCount, interleaved: true) ?? format
    }

    private static func decodeInternal(data: Data, format: AudioFormat, targetFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let sourceFormat = PCMDataEncoder.avFormat(for: format),
              let decoded = decode(data: data, format: format, sourceFormat: sourceFormat)
        else { return nil }
        if decoded.format == targetFormat { return decoded }
        guard let converter = AVAudioConverter(from: decoded.format, to: targetFormat) else { return nil }
        let ratio = targetFormat.sampleRate / decoded.format.sampleRate
        let capacity = max(1, AVAudioFrameCount(Double(decoded.frameLength) * ratio * Double(targetFormat.channelCount) / Double(max(1, decoded.format.channelCount))) + 64)
        guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return nil }
        var conversionError: NSError?
        let inputBox = ConverterInputBox(decoded)
        converter.convert(to: converted, error: &conversionError) { _, outStatus in
            guard let input = inputBox.take() else {
                outStatus.pointee = .endOfStream
                return nil
            }
            outStatus.pointee = .haveData
            return input
        }
        return converted.frameLength > 0 ? converted : nil
    }

    /// Decodes contract bytes into a buffer in `sourceFormat`.
    static func decode(data: Data, format: AudioFormat, sourceFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        let bytesPerSample = format.encoding == .pcmInt16 ? 2 : 4
        let frameCount = data.count / max(1, bytesPerSample * format.channelCount)
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: AVAudioFrameCount(frameCount))
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(frameCount)
        let bytes = [UInt8](data)

        switch format.encoding {
        case .pcmInt16:
            guard let channelData = buffer.int16ChannelData else { return nil }
            let interleaved = buffer.format.isInterleaved
            let channels = max(1, format.channelCount)
            for i in 0..<frameCount {
                for ch in 0..<channels {
                    let offset = (i * channels + ch) * 2
                    guard offset + 1 < bytes.count else { break }
                    let bits = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
                    PCMBufferAccess.setInt16(Int16(bitPattern: bits), channelData: channelData, interleaved: interleaved, frame: i, channel: ch, channelCount: channels)
                }
            }
        case .pcmFloat32:
            guard let channelData = buffer.floatChannelData else { return nil }
            let interleaved = buffer.format.isInterleaved
            let channels = max(1, format.channelCount)
            for i in 0..<frameCount {
                for ch in 0..<channels {
                    let offset = (i * channels + ch) * 4
                    guard offset + 3 < bytes.count else { break }
                    let bits = UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8) |
                        (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 3]) << 24)
                    PCMBufferAccess.setFloat(Float(bitPattern: bits), channelData: channelData, interleaved: interleaved, frame: i, channel: ch, channelCount: channels)
                }
            }
        }
        return buffer
    }
}

/// Builds an `AnalyzerInput` from contract ``AudioChunk`` bytes.
///
/// Held here so the file-feeding path used by tests (no microphone) shares
/// exactly the code the live path uses.
public enum AnalyzerInputBuilder {
    /// Decodes contract PCM bytes into an `AnalyzerInput`.
    @available(macOS 26, *)
    public static func input(from chunk: AudioChunk, format: AVAudioFormat) -> AnalyzerInput? {
        guard let buffer = PCMBufferDecoder.decode(data: chunk.data, format: chunk.format, targetFormat: format) else {
            return nil
        }
        return AnalyzerInput(buffer: buffer)
    }
}
