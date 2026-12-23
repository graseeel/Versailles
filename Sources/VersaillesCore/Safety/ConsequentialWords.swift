/// For a recognizer that wrote more than it kept in the end: words that only a certain text may ask for.
public enum ConsequentialWords {
    private static let verbs = [ActionVerbs.send, ActionVerbs.forward, ActionVerbs.pay, ActionVerbs.delete, ActionVerbs.uninstall,
                                ActionVerbs.empty, ActionVerbs.destroy, ActionVerbs.clear, ActionVerbs.close, ActionVerbs.quit,
                                ActionVerbs.signOut, ActionVerbs.discard].reduce(into: Set<String>()) { $0.formUnion($1) }
    private static let harmless: Set<ConfirmationCategory> = [.copyAndPaste]

    /// Whether `longer`, which starts as `shorter` does, goes on to send, publish, delete, buy, pay, close or quit. Wherever the
    /// verb is: here a doubt costs only a repetition.
    public static func are(in longer: String, beyond shorter: String) -> Bool {
        let more = TextNormalizer.words(TextNormalizer.normalize(longer)), known = TextNormalizer.words(TextNormalizer.normalize(shorter))
        if !verbs.isDisjoint(with: more.dropFirst(known.count)) { return true }
        return !RequestIntent(longer).categories.subtracting(RequestIntent(shorter).categories).isSubset(of: harmless)
    }
}
