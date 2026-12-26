import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// How a submitted request ended, as far as the panel is concerned.
public enum InvocationTurnEnding: Hashable, Sendable {
    /// Done, failed, refused or stopped: the panel closes, as always.
    case finished
    /// The assistant asked the person something (the planner's `ask`): the question waits for the answer.
    case asked
    /// The session took the words for nobody's request: nothing ran.
    case ignored
}

/// How a clause said while the shortcut was held ended, as far as the panel is concerned.
public enum InvocationClauseEnding: Hashable, Sendable {
    /// It ran (done, failed, refused or stopped: the session says which on its own).
    case handled
    /// The router took it for words not addressed to the assistant: nothing ran, and nothing says so but the panel.
    case ignored
}

/// A router that lends its grammar, so that what is still being said is read as the finished request will be.
public protocol InvocationFastPathProviding {
    var invocationFastPath: FastPathEngine { get }
}

extension InvokedRouter: InvocationFastPathProviding {
    public var invocationFastPath: FastPathEngine { engine.fastPath }
}

public protocol InvocationTurnCoordinating: Sendable {
    func runTurn(transcript: Transcript) async
    /// Runs a clause said while the shortcut was held, as a turn of its own, and says whether the session ignored it.
    /// By default it runs `runTurn` and the clause counts as handled.
    func runClauseTurn(transcript: Transcript) async -> InvocationClauseEnding
    /// Runs a request typed or spoken in the panel and says how it ended. By default it runs `runTurn` and the turn
    /// counts as finished.
    func runSubmittedTurn(transcript: Transcript) async -> InvocationTurnEnding
    /// The final turn after live speech: `createdItemApplication` is the app in which a new note, window or
    /// tab was already created while the person spoke (nil when none was).
    func runTurn(transcript: Transcript, createdItemApplication: AppRef?) async
    func interrupt() async
    /// Stops the running request, saying what stopped it: the shortcut pressed again, or Escape.
    func interrupt(source: InterruptSource) async
    /// Stops the running request while the person still holds the shortcut and talks ("para" said in the middle):
    /// the microphone the panel listens with stays open. By default the same as `interrupt(source:)`.
    func interruptKeepingMicrophone(source: InterruptSource) async
    /// A partial of the speech still being held, for speculation only; never executes anything.
    func speculate(partial: Transcript) async
    /// The pill opened and the person may talk: the screen is read and the connections warmed, beside the microphone.
    /// Returns at once. `handsOverPartials`: the partials come through `speculate(partial:)` (held).
    func beginSpeech(handsOverPartials: Bool) async
    /// The speech was given up before it became a request: everything started for it ends now, model call included.
    func cancelSpeech() async
    /// A question waits on the screen: what is said now may be its answer. False by default.
    var isAsking: Bool { get async }
    /// "Para" in a conversation with nothing running: "Which one: …?" does not wait any more.
    func dropWhichOne() async
    /// A stop in a conversation that asked for nothing: what was asked elsewhere, as a typed request, stops. False when nothing was.
    func stopWhatWasAskedElsewhere() async -> Bool
}

extension InvocationTurnCoordinating {
    public var isAsking: Bool { get async { false } }
    public func dropWhichOne() async {}
    public func stopWhatWasAskedElsewhere() async -> Bool { false }
    public func speculate(partial: Transcript) async {}
    public func beginSpeech(handsOverPartials: Bool) async {}
    public func cancelSpeech() async {}

    public func runSubmittedTurn(transcript: Transcript) async -> InvocationTurnEnding {
        await runTurn(transcript: transcript)
        return .finished
    }

    public func runTurn(transcript: Transcript, createdItemApplication: AppRef?) async {
        await runTurn(transcript: transcript)
    }

    public func interrupt(source: InterruptSource) async {
        await interrupt()
    }

    public func runClauseTurn(transcript: Transcript) async -> InvocationClauseEnding {
        await runTurn(transcript: transcript)
        return .handled
    }

    public func interruptKeepingMicrophone(source: InterruptSource) async {
        await interrupt(source: source)
    }
}

/// The time the stability of a partial is measured by, and the sleep that waits for it: always the same clock.
public struct SpeechTime: Sendable {
    let now: @Sendable () -> ContinuousClock.Instant
    let sleep: @Sendable (Duration) async throws -> Void

    public init(
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.now = now
        self.sleep = sleep
    }
}

public struct InvocationCoordinatorAdapter: InvocationTurnCoordinating {
    let session: SessionCoordinator

    public init(session: SessionCoordinator) { self.session = session }

    public var isAsking: Bool { get async { await session.isAsking } }
    public func dropWhichOne() async { await session.dropWhichOne() }

    public func stopWhatWasAskedElsewhere() async -> Bool {
        switch await session.state {
        case .thinking, .acting, .awaitingConfirmation:
            await session.interrupt(source: .voice, keepsMicrophone: true)
            return true
        case .idle, .listening, .interrupted, .error: return false
        }
    }

    public func runTurn(transcript: Transcript) async {
        await session.runTurn(transcript: transcript)
    }

    /// The session marks the end of a turn that asked with `turnFinished` "ask", buffered before `runTurn` returns.
    public func runSubmittedTurn(transcript: Transcript) async -> InvocationTurnEnding {
        let completion = await TurnCompletion(session: session)
        await session.runTurn(transcript: transcript)
        return await completion.submittedEnding()
    }

    public func runTurn(transcript: Transcript, createdItemApplication: AppRef?) async {
        await session.runTurn(transcript: transcript, createdItemApplication: createdItemApplication)
    }

    public func interrupt() async {
        await session.interrupt(source: .escapeKey)
    }

    public func interrupt(source: InterruptSource) async {
        await session.interrupt(source: source)
    }

    /// The session marks a turn it ignored with `turnFinished` "ignored", buffered before `runTurn` returns.
    public func runClauseTurn(transcript: Transcript) async -> InvocationClauseEnding {
        let completion = await TurnCompletion(session: session)
        await session.runClauseTurn(transcript: transcript)
        return await completion.endedIgnored() ? .ignored : .handled
    }

    public func interruptKeepingMicrophone(source: InterruptSource) async {
        await session.interrupt(source: source, keepsMicrophone: true)
    }

    public func speculate(partial: Transcript) async {
        await session.speculate(partial: partial)
    }

    public func beginSpeech(handsOverPartials: Bool) async {
        await session.beginPanelSpeech(handsOverPartials: handsOverPartials)
    }

    public func cancelSpeech() async {
        await session.cancelPanelSpeech()
    }
}

/// The session's pill while the shortcut is held: the listening pill stays the only one, and the session's states
/// reach it through `InvocationPanelController.absorbSessionState` (field feedback, 20/12/2026: "o correto seria manter até eu
/// soltar o dedo"). What the panel does not take goes on to the session's own pill, as before; a confirmation, a
/// highlight, the pointer and hiding always do.
public struct HeldSpeechOverlay: Overlay {
    private let base: any Overlay
    private let absorb: @MainActor @Sendable (AgentState, String?) -> Bool
    private let answerTakesThePlace: @MainActor @Sendable () -> Bool

    public init(base: any Overlay, answerTakesThePlace: @escaping @MainActor @Sendable () -> Bool = { false },
                absorb: @escaping @MainActor @Sendable (AgentState, String?) -> Bool) {
        self.base = base
        self.answerTakesThePlace = answerTakesThePlace
        self.absorb = absorb
    }

    public func show(state: AgentState, detail: String?) async {
        if await absorb(state, detail) { return }
        await base.show(state: state, detail: detail)
    }

    public func highlight(_ rect: Rect, style: HighlightStyle) async {
        await base.highlight(rect, style: style)
    }

    public func showPointerIntent(at point: Point) async {
        await base.showPointerIntent(at: point)
    }

    public func requestConfirmation(_ request: ConfirmationRequest) async -> Bool {
        await base.requestConfirmation(request)
    }

    public func showConfirmationHint(_ text: String) async {
        await base.showConfirmationHint(text)
    }

    public func inviteSpokenAnswer(_ text: String?, to question: UUID) async {
        await base.inviteSpokenAnswer(text, to: question)
    }

    /// Held, the listening pill stays the only one: it shows the answer whole, as any other words of the session.
    public func showAnswer(_ text: String, isComplete: Bool) async {
        if await !answerTakesThePlace(), await absorb(.thinking, nil) {
            if isComplete { _ = await absorb(.interrupted, text) }
            return
        }
        await base.showAnswer(text, isComplete: isComplete)
    }

    public func showCourtesy(_ text: String) async {
        if await !answerTakesThePlace(), await absorb(.thinking, nil) {
            _ = await absorb(.interrupted, text)
            return
        }
        await base.showCourtesy(text)
    }

    public func hide() async {
        await base.hide()
    }
}
