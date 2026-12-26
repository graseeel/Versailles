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
/// The shortcut (or the keyboard) is the person. Anything else may be a video, a call or a voice message, so it counts
/// only when it cannot have been this Mac: with the Mac silent for the whole answer, for a request that was not itself
/// made over sound, or over sound when the microphone shows that somebody in the room said the words. The gate says what each
/// question takes (`VoiceApproval`): to pay, the name; to delete, the shortcut. Without the name, the words also have to be the
/// button's or say what they approve (`ConfirmationMatcher.isAnswerAlone`). What does not count leaves the question open.
enum SpokenApproval {
    /// `inSilence`: this Mac played nothing during the answer. `inTheRoom`: it did, and the words were still said by
    /// somebody near it. False when nobody can tell.
    static func counts(
        _ origin: RequestOrigin, inSilence: Bool, inTheRoom: Bool = false, requestedBy speaker: RequestSpeaker,
        evaluation: SafetyEvaluation?, words: String = "", act: ItemAct? = nil
    ) -> Bool {
        let isNotThisMac = inTheRoom || inSilence && speaker != .loudspeaker
        return switch origin {
        case .typed, .shortcut: true
        case .wakePhrase: isNotThisMac && evaluation.map { $0.voiceApproval >= .byName } != false
        case .openMicrophone: isNotThisMac && evaluation?.voiceApproval == .alone && ConfirmationMatcher.isAnswerAlone(words, to: act)
        }
    }

    /// Whether the word on the button approves this without saying what it approves. A deletion for good is named even
    /// with the shortcut held.
    static func takesTheButtonsWord(_ evaluation: SafetyEvaluation) -> Bool {
        evaluation.voiceConfirmationAllowed && !evaluation.requiresPhysicalConfirmation && !erasesForGood(evaluation)
    }

    /// What a yes to the question needs.
    static func needed(_ evaluation: SafetyEvaluation?, voiceAllowed: Bool) -> VoiceApproval {
        guard let evaluation, voiceAllowed, evaluation.voiceConfirmationAllowed, !evaluation.requiresPhysicalConfirmation else { return .byHand }
        return evaluation.voiceApproval
    }

    /// The acts the question is about, in the words an answer may name them with. The gate's own come first; a loss that
    /// can be undone has none there, and is a deletion or a closing by what the question says. At high risk nothing is
    /// added: with no terms, no voice approves it.
    static func terms(for request: ConfirmationRequest, evaluation: SafetyEvaluation?, given: [String]) -> [String] {
        if erasesForGood(evaluation) { return ["apagar"] }
        guard given.isEmpty, let evaluation, evaluation.risk != .high, evaluation.reasons.contains(.possibleDataLoss) else { return given }
        if case let .press(combo) = request.step.action {
            if combo.key == "delete" || combo.key == "forward-delete" { return ["apagar"] }
            if combo.modifiers == [.command], combo.key == "w" || combo.key == "q" { return ["fechar"] }
            // Ctrl+D on Windows, by the end of the question, which is after the name of the item.
            if ["para a Lixeira?", "to the Recycle Bin?"].contains(where: request.summary.hasSuffix) { return ["apagar"] }
        }
        let letters = String(request.summary.map { $0.isLetter ? $0 : " " })
        let acts = ConfirmationResponseEvaluator.sayingTheTerms(letters, ["apagar", "fechar"]).split(separator: " ")
        return ["apagar", "fechar"].first { acts.contains(Substring($0)) }.map { [$0] } ?? []
    }

    /// What approves the question with the shortcut held: the act ("pode mandar"), or the button's word when it has not one
    /// act with a name; nil when no words do.
    static func example(evaluation: SafetyEvaluation?, voiceAllowed: Bool, terms: [String], portuguese: Bool) -> String? {
        let acts = ["enviar": ("mandar", "send"), "pagar": ("pagar", "pay"), "apagar": ("apagar", "delete"), "fechar": ("fechar", "close")]
        let act = terms.count == 1 ? acts[terms[0]] : nil
        let words = portuguese ? act.map { "pode \($0.0)" } ?? "confirmar" : act.map { "yes, \($0.1)" } ?? "confirm"
        return ConfirmationMatcher.classify(words, evaluation: evaluation, voiceAllowed: voiceAllowed, expectedTerms: terms) == .approve
            ? words : nil
    }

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
    private let now: @Sendable () -> ContinuousClock.Instant
    private var lastSound: ContinuousClock.Instant?
    private var watching: Task<Void, Never>?

    init(_ playback: any MediaPlaybackProbing, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.playback = playback
        self.now = now
    }

    deinit { watching?.cancel() }

    func start() {
        guard watching == nil else { return }
        watching = Task { [weak self] in
            while !Task.isCancelled, await self?.read() != nil { try? await Task.sleep(for: Self.interval) }
        }
    }

    /// Whether nothing played during an answer that ends now. `began`: when its first word was said, which may be longer ago
    /// than an answer takes, when the words waited for whoever hears them.
    func wasQuiet(since began: ContinuousClock.Instant? = nil) async -> Bool {
        await read()
        guard let lastSound else { return true }
        return now() - lastSound > Self.answerLength && began.map { $0 > lastSound } != false
    }

    private func read() async {
        if await playback.isAnySoundPlaying() != false { lastSound = now() }
    }
}
