/// How close words come, by ear, to a name that was said.
public enum SoundOfAName {
    /// As far as "Ver se", "Mensais" and "Their sails" are from "Versailles".
    static let near = 0.35
    /// The name of the assistant as it is said in Portuguese, in French and in English.
    private static let saidAs = ["versailles", "versalhes", "versai", "versales"]

    /// `words` and `name` normalized. Several words are one sound.
    public static func isNear(_ words: [String], to name: String) -> Bool {
        let heard = Sound.key(words.joined())
        return (name == SpokenName.written ? saidAs : [name]).contains { Sound.distance(heard, Sound.key($0)) <= near }
    }
}
