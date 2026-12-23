import Foundation

/// The test of Ajustes › Voz: whether the microphone hears the person, what was written, and whether that called.
public struct WakeVoiceTest: Equatable, Sendable {
    public enum Name: Hashable, Sendable {
        case waiting
        case recognized
        /// Words, and none of them the name. `form`: how the name was written, when it may count as the name too.
        case missed(form: String?)
    }

    /// Asked to speak, this long without passing the minimum is a voice that arrives too low.
    public static let patience: Duration = .seconds(5)
    /// Nothing is obeyed during the test, so it does not stay open forgotten.
    public static let limit: Duration = .seconds(60)

    /// 0...1 as it is drawn (``OpenWindowHearing/shown(_:)``), with the minimum on the same scale.
    public private(set) var level = 0.0
    public private(set) var minimum: Double?
    /// The voice passed the minimum at some moment.
    public private(set) var isHeard = false
    public private(set) var words = ""
    public private(set) var name = Name.waiting
    /// The form of the name written in two tries: a surname said once is somebody's name.
    public private(set) var formToAccept: String?
    /// The shortcut was pressed, and nothing was said since.
    public private(set) var saysNoShortcut = false
    private var isPatienceOver = false
    /// Something was heard, under the minimum.
    private var isFaint = false
    /// The try being heard was judged already.
    private var isTryOver = false
    private var forms: Set<String> = []

    public init() {}

    public var isTooLow: Bool { isPatienceOver && !isHeard && isFaint }
    /// Nobody spoke yet.
    public var isStillWaiting: Bool { isPatienceOver && !isHeard && !isFaint }
    public mutating func patienceEnded() { isPatienceOver = true }
    public mutating func shortcutPressed() { saysNoShortcut = true }

    public mutating func hear(_ hearing: WakeHearing, minimum: Float?, settings: WakeSettings,
                              isCommonWord: (String) -> Bool) {
        if let minimum { self.minimum = OpenWindowHearing.shown(minimum) }
        switch hearing {
        case .quiet:
            level = 0
            // Nothing else comes: what was written is all there is.
            if name == .waiting, !words.isEmpty { endTry(settings: settings, isCommonWord: isCommonWord) }
        case .voice(let heard):
            level = OpenWindowHearing.shown(heard)
            isTryOver = false
            if let minimum, heard >= minimum { isHeard = true } else { isFaint = true }
        case .words(let text):
            isHeard = true
            words = text
            name = .waiting
            isTryOver = false
            saysNoShortcut = false
            judge(isFinal: false, settings: settings, isCommonWord: isCommonWord)
        case .setAside(let text, _):
            level = 0
            isHeard = true
            guard !text.isEmpty else { return }
            words = text
            endTry(settings: settings, isCommonWord: isCommonWord)
        }
    }

    private mutating func endTry(settings: WakeSettings, isCommonWord: (String) -> Bool) {
        judge(isFinal: true, settings: settings, isCommonWord: isCommonWord)
        // The same try may be told twice.
        guard !isTryOver else { return }
        isTryOver = true
        formToAccept = nil
        guard case .missed(let form?) = name else { return }
        if !forms.insert(WakeText.tokens(in: form).map(\.normalized).joined()).inserted { formToAccept = form }
    }

    /// The accepted phrases changed: the same words may call now.
    public mutating func settingsChanged(_ settings: WakeSettings, isCommonWord: (String) -> Bool) {
        if !words.isEmpty { judge(isFinal: true, settings: settings, isCommonWord: isCommonWord) }
    }

    private mutating func judge(isFinal: Bool, settings: WakeSettings, isCommonWord: (String) -> Bool) {
        if case .match = WakePhraseDetector(settings: settings).evaluate(words, isFinal: isFinal) {
            name = .recognized
            formToAccept = nil
        } else if isFinal {
            name = .missed(form: WakeNameForm.form(in: words, settings: settings, isCommonWord: isCommonWord))
        }
    }
}

/// How the recognizer wrote the name when it did not write the name ("Versales"), to be accepted as one more phrase.
public enum WakeNameForm {
    /// The first word of `text` after a greeting, when it sounds like the name, is no word of the language and may join
    /// the phrases. An ordinary word would call in the middle of any talk.
    public static func form(in text: String, settings: WakeSettings, isCommonWord: (String) -> Bool) -> String? {
        guard settings.phrases.count < WakeSettings.maximumPhrases else { return nil }
        let lexicon = WakeLexicon.standard
        let first = WakeText.tokens(in: text).prefix(lexicon.maximumLeadIns + 1)
            .first { !lexicon.leadIns.contains($0.normalized) }
        guard let first else { return nil }
        let word = String(text[first.range])
        guard word.allSatisfy(\.isLetter), WakeSettings.problem(with: word, in: settings.phrases) == nil,
              soundsLikeAName(first.normalized, in: settings.phrases), !isCommonWord(word) else { return nil }
        return word
    }

    private static func soundsLikeAName(_ word: String, in phrases: [String]) -> Bool {
        let key = WakeText.soundKey(word)
        return phrases.flatMap { WakeText.tokens(in: $0).map(\.normalized) }.contains { name in
            guard name.count >= WakeSettings.minimumNameLetters,
                  WakeText.initialSoundClass(word) == WakeText.initialSoundClass(name) else { return false }
            let nameKey = WakeText.soundKey(name)
            return key.count >= 2 && WakeText.editDistance(key, nameKey) <= max(1, nameKey.count / 2)
        }
    }
}
