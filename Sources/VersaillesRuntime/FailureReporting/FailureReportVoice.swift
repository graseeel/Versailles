import Foundation

/// What a report says of the listening, to tell why a voice was not heard. No device name, and no word that was said.
public struct FailureReportVoice: Hashable, Codable, Sendable {
    public enum AppleModel: String, Codable, Sendable {
        /// On this Mac and reserved for the app; on this Mac only; to be downloaded; not offered.
        case reserved, ready, missing, unsupported
    }

    public enum Microphone: String, Codable, Sendable {
        case builtIn, bluetooth, usb, other
    }

    /// Nil on Windows, which has no Apple speech model.
    public let appleModel: AppleModel?
    /// Failures in a row of the recognizer that waits for the name.
    public let recognizerFailures: Int
    /// Levels of the voice gate, 0...1. Nil with the listening off.
    public let noise: Double?
    public let minimum: Double?
    public let loudestVoice: Double?
    public let microphone: Microphone?
    public let sampleRate: Int?
    public let channels: Int?

    public init(appleModel: AppleModel? = nil, recognizerFailures: Int, noise: Float? = nil, minimum: Float? = nil,
                loudestVoice: Float? = nil, microphone: Microphone? = nil, sampleRate: Double? = nil, channels: Int? = nil) {
        self.appleModel = appleModel
        self.recognizerFailures = min(9_999, max(0, recognizerFailures))
        self.noise = Self.level(noise)
        self.minimum = Self.level(minimum)
        self.loudestVoice = Self.level(loudestVoice)
        self.microphone = microphone
        self.sampleRate = sampleRate.flatMap { $0.isFinite ? Int(min(1_000_000, max(0, $0))) : nil }
        self.channels = channels.map { min(999, max(0, $0)) }
    }

    private static func level(_ level: Float?) -> Double? {
        guard let level, level.isFinite else { return nil }
        return (Double(min(1, max(0, level))) * 10_000).rounded() / 10_000
    }
}
