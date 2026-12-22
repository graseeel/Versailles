/// Whether what the canceller left may be somebody near the Mac, block by block, for the gate of the name.
///
/// Being loud is not enough: when the room changes, what is left of a song is as loud as a person for some seconds. It is
/// also a copy of the song, and a voice is not. In doubt it is somebody: a reading for nothing costs less than a name
/// nobody heard.
struct NearbyVoice {
    /// Decibels over what the room usually leaves (`EchoCanceller.VoiceTrace`) from which it may be somebody, and under
    /// which it is over. A voice at the Mac is at 18 to 20, one four times softer at 10.
    static let loud: Float = 10
    static let quiet: Float = 7
    /// Of a copy, in decibels (`VoiceEvidence.copy(inLast:)`): a clear one, twice in a row, is the song until something
    /// that is hardly one comes. Over a song in a room that is known, half of what a voice gives is under 14.
    static let clearCopy: Float = 18
    static let hardlyCopy: Float = 15
    /// Blocks looked at for the copy, 0.2 s, and between one look and the next.
    static let looked = 12
    private static let between = 4
    /// Loud blocks before anything is said, and before it is somebody without a clear copy.
    private static let atLeast = 3
    private static let enough = 9
    /// Quiet blocks that end it, 0.2 s: a word has gaps.
    private static let pause = 12

    private(set) var isNear = false
    private var loudBlocks = 0
    private var quietBlocks = 0
    private var sinceLook = 0
    private var clearInARow = 0
    private var isCopy = false

    /// One more block. `copy` is asked now and then, while it is loud and nobody is known to be near: it is the cost.
    mutating func hear(loudness: Float, copy: () -> Float) {
        quietBlocks = loudness < Self.quiet ? quietBlocks + 1 : 0
        if quietBlocks >= Self.pause { self = .init() }
        if loudness >= Self.loud { loudBlocks += 1 }
        guard loudBlocks > 0, !isNear else { return }
        sinceLook += 1
        if loudness >= Self.quiet, loudBlocks >= Self.atLeast, sinceLook >= Self.between {
            sinceLook = 0
            let copy = copy()
            clearInARow = copy >= Self.clearCopy ? clearInARow + 1 : 0
            if clearInARow >= 2 { isCopy = true }
            if copy < Self.hardlyCopy, loudness >= Self.loud { isNear = true }
        }
        if loudBlocks >= Self.enough, !isCopy, loudness >= Self.loud { isNear = true }
    }
}
