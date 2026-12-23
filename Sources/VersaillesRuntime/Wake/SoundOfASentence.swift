import VersaillesCore

/// The sound given to the recognizer that listens for the name, kept in memory while the sentence lasts so that another one can
/// read the same. Past ``limit`` it is let go, all of it: half a request is another request.
struct SoundOfASentence: Sendable {
    static let limit = 15.0

    private var chunks: [AudioChunk] = []
    private var seconds = 0.0
    private(set) var isTooLong = false

    /// Nobody reads it again.
    static let notKept = { var none = SoundOfASentence(); none.isTooLong = true; return none }()

    init(_ chunks: [AudioChunk] = []) { chunks.forEach { append($0) } }

    /// All of it, or nil when there is none, or was too much.
    var whole: [AudioChunk]? { chunks.isEmpty ? nil : chunks }

    mutating func append(_ chunk: AudioChunk) {
        guard !isTooLong else { return }
        seconds += WakePreRollBuffer.seconds(of: chunk)
        // Two formats are two microphones: the start is not in the same sound any more.
        if seconds > Self.limit || chunks.last.map({ $0.format != chunk.format }) == true {
            isTooLong = true
            chunks = []
        } else {
            chunks.append(chunk)
        }
    }
}
