import Foundation

/// The words this person uses and the recognizer gets wrong: names of apps, sites, people.
///
/// Kept only on this Mac, in `UserDefaults`, and read when a listening starts. They say who the person knows and what
/// they use, so they never go to a log: printing the list says only how many there are.
public struct PersonalWords: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public static let maximumCount = 100
    /// Longer than this is a sentence, not a name.
    public static let maximumLength = 60
    public static let defaultsKey = "Versailles.personalWords"

    /// As the person wrote them, in their order.
    public let words: [String]
    public var isEmpty: Bool { words.isEmpty }

    /// Without spare spaces, empty entries or repetitions (capitals and accents do not make another word).
    public init(_ entries: [String] = []) {
        var seen: Set<String> = [], kept: [String] = []
        for entry in entries where kept.count < Self.maximumCount {
            let word = entry.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard word.contains(where: { $0.isLetter || $0.isNumber }), word.count <= Self.maximumLength else { continue }
            let same = word.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            if seen.insert(same).inserted { kept.append(word) }
        }
        words = kept
    }

    public static func load(from defaults: UserDefaults = .standard) -> PersonalWords {
        PersonalWords(defaults.stringArray(forKey: defaultsKey) ?? [])
    }

    public func save(in defaults: UserDefaults = .standard) {
        if isEmpty { defaults.removeObject(forKey: Self.defaultsKey) } else { defaults.set(words, forKey: Self.defaultsKey) }
    }

    public var description: String { "\(words.count) personal words" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["count": words.count]) }
}
