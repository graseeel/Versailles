/// Why "clica no primeiro vídeo" was not settled by the screen alone (`OrdinalTargeting`): a closed code and counts, for the
/// log. Never a word of the page or of the request.
public struct OrdinalGiveUp: Hashable, Sendable {
    public enum Cause: String, Hashable, Sendable {
        case noList, oneItem, tooFew, grid, competingLists
        /// Every item is an ad, one is at or above the asked place, or one went out of sight.
        case onlyAds, adAbove, adOutOfSight
        /// Something may be over the asked item or one before it.
        case covered
        case nothingInSight, pastWhatIsInSight
        /// The end of the page was left out, or the reading was cut before what settles the item.
        case restNotRead, cut
        case noStructure, unevenSpacing, blockAbove, noDuration
    }

    public var cause: Cause
    /// 1-based; -1 is the last one.
    public var position: Int
    public var noun: OrdinalReference.Noun
    public var items: Int
    /// Titles read out with their length, whichever list was used.
    public var timed: Int
    public var columns: Int
    public var ads: Int
    public var hidden: Int
    public var unclear: Int
    public var isCut: Bool
    public var leftOut: Bool

    public var logLine: String {
        "ordinal gaveUp=\(cause.rawValue) noun=\(noun.rawValue) position=\(position) items=\(items) timed=\(timed)"
            + " columns=\(columns) ads=\(ads) hidden=\(hidden) unclear=\(unclear)"
            + " cut=\(isCut ? "yes" : "no") offscreen=\(leftOut ? "leftOut" : "read")"
    }
}
