import Foundation
import VersaillesCore
import VersaillesPlatform

/// What became of words said with the shortcut held over a question.
public enum HeldAnswerEnding: Hashable, Sendable {
    /// They answered it, or the question said how to answer.
    case taken
    /// They are no answer: a new request.
    case request
    /// They answer a question whose time was over: nothing is done.
    case expired
    /// The question was answered or cancelled meanwhile: they are nobody's.
    case closed
}

/// Whose spoken yes answers a question on the screen: only one known to be the person's. A refusal needs none of this.
///
/// The shortcut (or the keyboard) is the person. The name can be said by a video, a call or a voice message, so it counts
/// only with this Mac silent for the whole answer, and only for a request that was not itself made over sound; it never
/// approves a deletion for good. A conversation the person opened follows the same rule without the name, when the words
/// say what they approve. Any other microphone left open approves nothing. What does not count leaves the question open.
enum SpokenApproval {
    /// `inSilence`: for the open microphone, that a conversation the person opened heard no sound of this Mac.
    /// `terms`: what the question is about (`terms(for:evaluation:given:)`).
    static func counts(
        _ origin: RequestOrigin, inSilence: Bool, requestedBy speaker: RequestSpeaker, evaluation: SafetyEvaluation?,
        words: String = "", terms: [String] = []
    ) -> Bool {
        switch origin {
        case .typed, .shortcut: true
        case .wakePhrase: inSilence && speaker != .loudspeaker && !erasesForGood(evaluation)
        case .openMicrophone:
            inSilence && speaker != .loudspeaker && !erasesForGood(evaluation) && saysEnough(words, terms: terms, evaluation: evaluation)
        }
    }

    /// The acts the question is about, in the words an answer may name them with. The gate's own come first; a loss that
    /// can be undone has none there, and is a deletion or a closing by what the question says. At high risk nothing is
    /// added: with no terms, no voice approves it.
    static func terms(for request: ConfirmationRequest, evaluation: SafetyEvaluation?, given: [String]) -> [String] {
        guard given.isEmpty, let evaluation, evaluation.risk != .high, evaluation.reasons.contains(.possibleDataLoss) else { return given }
        if case let .press(combo) = request.step.action {
            if combo.key == "delete" || combo.key == "forward-delete" { return ["apagar"] }
            if combo.modifiers == [.command], combo.key == "w" || combo.key == "q" { return ["fechar"] }
        }
        let letters = String(request.summary.map { $0.isLetter ? $0 : " " })
        let acts = ConfirmationResponseEvaluator.sayingTheTerms(letters, ["apagar", "fechar"]).split(separator: " ")
        return ["apagar", "fechar"].first { acts.contains(Substring($0)) }.map { [$0] } ?? []
    }

    /// What approves the question with the shortcut held ("pode mandar"); nil when no words do.
    static func example(evaluation: SafetyEvaluation?, voiceAllowed: Bool, terms: [String], portuguese: Bool) -> String? {
        let verbs = terms.map { term in
            switch term {
            case "enviar": portuguese ? "mandar" : "send"
            case "pagar": portuguese ? "pagar" : "pay"
            case "apagar": portuguese ? "apagar" : "delete"
            case "fechar": portuguese ? "fechar" : "close"
            default: term
            }
        }
        let words = (portuguese ? "pode " : verbs.isEmpty ? "yes" : "yes, ") + verbs.joined(separator: " ")
        return ConfirmationMatcher.classify(words, evaluation: evaluation, voiceAllowed: voiceAllowed, expectedTerms: terms) == .approve
            ? words.trimmingCharacters(in: .whitespaces) : nil
    }

    /// A yes alone is enough only for what neither sends, pays, deletes nor gives something away; the rest says its act.
    private static func saysEnough(_ words: String, terms: [String], evaluation: SafetyEvaluation?) -> Bool {
        guard let evaluation else { return false }
        if terms.isEmpty || terms == ["fechar"] {
            return Set(evaluation.reasons).subtracting(terms.isEmpty ? [] : [.possibleDataLoss]).isDisjoint(with: saidByName)
        }
        let said = ConfirmationResponseEvaluator.sayingTheTerms(words, terms).split(separator: " ")
        return terms.allSatisfy { said.contains(Substring($0)) }
    }

    private static let saidByName: Set<SafetyReason> = [
        .send, .submit, .payment, .purchase, .sensitiveFlow, .sharing, .upload, .permanentDelete, .massDelete,
        .catastrophicDestruction, .possibleDataLoss, .grantOrApprove, .authenticationApproval,
    ]

    private static func erasesForGood(_ evaluation: SafetyEvaluation?) -> Bool {
        evaluation.map { !Set($0.reasons).isDisjoint(with: [.permanentDelete, .catastrophicDestruction]) } ?? false
    }
}

/// Listens for sound of this Mac while a question waits, so an answer is known to have been said in silence from its first
/// word. Whatever cannot be read counts as sound.
actor QuietWatch {
    static let interval: Duration = .milliseconds(150)
    /// Longer than "Versailles, pode mandar" takes to say and to be recognized.
    static let answerLength: Duration = .seconds(5)

    private let playback: any MediaPlaybackProbing
    private var lastSound: ContinuousClock.Instant?
    private var watching: Task<Void, Never>?

    init(_ playback: any MediaPlaybackProbing) { self.playback = playback }

    deinit { watching?.cancel() }

    func start() {
        guard watching == nil else { return }
        watching = Task { [weak self] in
            while !Task.isCancelled, await self?.read() != nil { try? await Task.sleep(for: Self.interval) }
        }
    }

    /// Whether nothing played during an answer that ends now.
    func wasQuiet() async -> Bool {
        await read()
        return lastSound.map { ContinuousClock.now - $0 > Self.answerLength } ?? true
    }

    private func read() async {
        if await playback.isAnySoundPlaying() != false { lastSound = .now }
    }
}
