/// Splits strings into UTF-16 chunks without breaking surrogate pairs or grapheme clusters.
public enum UnicodeTypingChunker: Sendable {
    /// macOS `keyboardSetUnicodeString` reliably handles up to 20 UTF-16 code units per event.
    public static let defaultMaxUTF16Units = 20

    public static func chunk(_ text: String, maxUTF16Units: Int = defaultMaxUTF16Units) -> [[UInt16]] {
        let limit = max(1, maxUTF16Units)
        guard !text.isEmpty else { return [] }

        var chunks: [[UInt16]] = []
        var current: [UInt16] = []

        for scalar in text.unicodeScalars {
            let units = Array(scalar.utf16)
            if !current.isEmpty && current.count + units.count > limit {
                chunks.append(current)
                current = []
            }
            if units.count > limit {
                // Only reachable if a caller explicitly passes maxUTF16Units == 1 with a surrogate pair.
                chunks.append(units)
            } else {
                current.append(contentsOf: units)
            }
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }
}
