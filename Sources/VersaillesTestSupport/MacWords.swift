/// What only a Mac has, by name: its system, its programs, its keys. No sentence shown or said on Windows has any of it.
public enum MacWords {
    /// Whole words, as they are written when they mean a thing of the Mac.
    private static let words: Set<String> = [
        "Mac", "Macs", "MacBook", "macOS", "Apple", "Finder", "Safari", "Spotlight", "iCloud", "Keychain", "Chaves",
        "Ajustes", "Lixo", "Trash", "Return", "Cmd", "Command",
    ]
    /// What has more than one word, and the signs on the keys of a Mac.
    private static let parts = ["System Settings", "Neural Engine", "⌘", "⌥", "⌃", "⇧"]

    public static func found(in text: String) -> [String] {
        let used = Set(text.split { !$0.isLetter }.map(String.init))
        return words.intersection(used).sorted() + parts.filter(text.contains)
    }
}
