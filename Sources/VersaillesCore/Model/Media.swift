import Foundation

/// Encoded image bytes plus enough metadata to interpret them.
///
/// The bytes can be supplied eagerly or produced on first read by a deferred encoder. A deferred
/// payload encodes at most once, on whichever thread first reads `data`, and then caches the
/// result; frames nobody reads never pay for encoding.
public struct ImagePayload: Hashable, Codable, Sendable {
    /// Produces the encoded bytes of a deferred payload.
    public typealias DeferredEncoder = @Sendable () -> Data

    private enum Storage: @unchecked Sendable {
        case eager(Data)
        case deferred(DeferredImageData)
    }

    private var storage: Storage
    public var mimeType: String
    public var pixelWidth: Int
    public var pixelHeight: Int

    /// The encoded bytes. Reading a deferred payload encodes it on first use.
    public var data: Data {
        get {
            switch storage {
            case .eager(let data): return data
            case .deferred(let deferred): return deferred.value()
            }
        }
        set { storage = .eager(newValue) }
    }

    /// `false` while a deferred payload has not been encoded yet. Reading this never encodes.
    public var isEncoded: Bool {
        switch storage {
        case .eager: return true
        case .deferred(let deferred): return deferred.isEncoded
        }
    }

    public init(data: Data, mimeType: String, pixelWidth: Int, pixelHeight: Int) {
        self.storage = .eager(data)
        self.mimeType = mimeType
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    /// Creates a payload whose bytes come from `encoder` the first time `data` is read.
    public init(mimeType: String, pixelWidth: Int, pixelHeight: Int, deferredEncoder encoder: @escaping DeferredEncoder) {
        self.storage = .deferred(DeferredImageData(encoder))
        self.mimeType = mimeType
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    private enum CodingKeys: String, CodingKey {
        case data, mimeType, pixelWidth, pixelHeight
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.storage = .eager(try container.decode(Data.self, forKey: .data))
        self.mimeType = try container.decode(String.self, forKey: .mimeType)
        self.pixelWidth = try container.decode(Int.self, forKey: .pixelWidth)
        self.pixelHeight = try container.decode(Int.self, forKey: .pixelHeight)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(data, forKey: .data)
        try container.encode(mimeType, forKey: .mimeType)
        try container.encode(pixelWidth, forKey: .pixelWidth)
        try container.encode(pixelHeight, forKey: .pixelHeight)
    }

    public static func == (lhs: ImagePayload, rhs: ImagePayload) -> Bool {
        guard lhs.mimeType == rhs.mimeType,
              lhs.pixelWidth == rhs.pixelWidth,
              lhs.pixelHeight == rhs.pixelHeight else { return false }
        if case .deferred(let left) = lhs.storage, case .deferred(let right) = rhs.storage, left === right {
            return true
        }
        return lhs.data == rhs.data
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(mimeType)
        hasher.combine(pixelWidth)
        hasher.combine(pixelHeight)
        // Deliberately excludes the bytes: hashing must not force a deferred encode, and equal
        // payloads still hash equally.
    }
}

/// Encodes once, on first read, and caches the bytes. Releases the encoder (and whatever pixels
/// it captured) as soon as the bytes exist.
private final class DeferredImageData: @unchecked Sendable {
    private let lock = NSLock()
    private var encoder: ImagePayload.DeferredEncoder?
    private var cached: Data?

    init(_ encoder: @escaping ImagePayload.DeferredEncoder) {
        self.encoder = encoder
    }

    var isEncoded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cached != nil
    }

    func value() -> Data {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let data = encoder?() ?? Data()
        cached = data
        encoder = nil
        return data
    }
}

/// The PCM format used for live audio chunks.
public struct AudioFormat: Hashable, Codable, Sendable {
    /// A supported PCM encoding.
    public enum Encoding: String, Hashable, Codable, Sendable {
        case pcmFloat32
        case pcmInt16
    }

    public var sampleRate: Double
    public var channelCount: Int
    public var encoding: Encoding

    public init(sampleRate: Double, channelCount: Int, encoding: Encoding) {
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.encoding = encoding
    }
}

/// One chunk of live audio, timestamped in host time.
public struct AudioChunk: Hashable, Codable, Sendable {
    public var format: AudioFormat
    public var data: Data
    public var hostTimeNanos: UInt64

    public init(format: AudioFormat, data: Data, hostTimeNanos: UInt64) {
        self.format = format
        self.data = data
        self.hostTimeNanos = hostTimeNanos
    }
}

/// A complete encoded audio payload used as evidence.
public struct AudioPayload: Hashable, Codable, Sendable {
    public var data: Data
    public var mimeType: String

    public init(data: Data, mimeType: String) {
        self.data = data
        self.mimeType = mimeType
    }
}

/// One captured screen frame, with geometry in points and pixels in the image payload.
public struct ScreenFrame: Hashable, Codable, Sendable {
    public var id: UInt64
    public var display: DisplayID
    public var capturedAt: Date
    public var frameInPoints: Rect
    public var scale: Double
    public var image: ImagePayload
    public var changeRatio: Double?

    public init(
        id: UInt64,
        display: DisplayID,
        capturedAt: Date,
        frameInPoints: Rect,
        scale: Double,
        image: ImagePayload,
        changeRatio: Double? = nil
    ) {
        self.id = id
        self.display = display
        self.capturedAt = capturedAt
        self.frameInPoints = frameInPoints
        self.scale = scale
        self.image = image
        self.changeRatio = changeRatio
    }
}
