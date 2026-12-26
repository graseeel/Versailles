import Foundation

/// A request said before a pause that is too short to end a sentence.
///
/// People pause inside a sentence, so who calls by name waits for half a second of silence. A request that is whole, harmless and
/// leaves nothing open can run sooner: when the person goes on after all, ``rest(of:in:)`` says what is still to be done of
/// the sentence, as `LiveSpeechCoordinator` does for the shortcut held.
public struct RequestAtAPause: Sendable {
    public enum Rest: Hashable, Sendable {
        case nothing
        /// `continues`: as `Transcript.continuesLastAction`.
        case request(String, continues: Bool)
    }

    private let fastPath: FastPathEngine
    private let applicationNames: @Sendable () -> [String]
    private let locale: String

    public init(fastPath: FastPathEngine, applicationNames: @escaping @Sendable () -> [String], locale: String) {
        self.fastPath = fastPath
        self.applicationNames = applicationNames
        self.locale = locale
    }

    /// Whether `request` may run at the pause: one clause that no other name or number goes on from, which only moves the screen, pauses
    /// what plays, or brings an app that is open already. An app opened for somebody who then says "não, o Safari" would stay there.
    public func mayRun(_ request: String) -> Bool {
        var live = coordinator()
        let requests = live.atThePause(transcript(request))
        guard requests.count == 1, live.hasReadEverything, case .immediate = requests[0].kind,
              !SpokenSentence.stopsInTheMiddle(request) else { return false }
        switch requests[0].clause {
        case .scroll, .screen, .navigation: return true
        case .open:
            guard let app = requests[0].application else { return false }
            return fastPath.appResolver?.isApplicationRunning(bundleID: app.bundleID) == true
        case .newNote, .newWindow, .newTab, .newItem, .search, .other: return false
        }
    }

    /// What is left of `sentence`, read again from its first word, once `done` ran at a pause of it. `opened`: the app it asked for
    /// did come to the front.
    public func rest(of done: String, in sentence: String, opened: Bool = true) -> Rest {
        // The recognizer ends with a full stop whatever it hears before a pause.
        let done = done.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;:!?…")))
        let known = LiveSpeechTokens(done).words, said = LiveSpeechTokens(sentence).words
        // "… por favor": bringing the app again would do no harm, and nothing either.
        if said.starts(with: known), said.dropFirst(known.count).allSatisfy(LiveSpeechCoordinator.softWords.contains) { return .nothing }
        // A cough, and less of it was written this time.
        if known.starts(with: said) { return .nothing }
        var live = coordinator()
        let ran = live.atThePause(transcript(done))
        // What was to be written in that app must not land in another.
        if !opened, ran.first?.clause == .open { return .request(sentence, continues: false) }
        return switch live.ingest(transcript(sentence, isFinal: true)).last?.kind {
        case let .finalTurn(rest)?: .request(rest.text, continues: rest.continuesLastAction)
        // Read as something else now: it is asked whole, as if nothing had run.
        case .corrected?: .request(sentence, continues: false)
        // A stop comes with the turn of what was said after it, and has nothing left to stop.
        case .immediate?, .clauseTurn?, .deferred?, .finalHandled?, .stop?, nil: .nothing
        }
    }

    private func coordinator() -> LiveSpeechCoordinator {
        LiveSpeechCoordinator(fastPath: fastPath, applicationNames: applicationNames, createsAfterPause: false)
    }

    private func transcript(_ text: String, isFinal: Bool = false) -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: isFinal, locale: locale, startedAt: now, updatedAt: now,
                          providerID: LiveSpeechCoordinator.clauseProviderID, origin: .wakePhrase)
    }
}
