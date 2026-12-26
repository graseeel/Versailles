import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// Every request microphone must support an explicit end. A silent default would lose the release.
protocol WindowsRequestVoice: VoiceIO {
    func setManualEndpointing(_ manual: Bool) async
    func finishUtterance() async
    func expectVoice(like level: Float?) async
    /// How many replies gave way to the person.
    var timesSpokenOver: UInt64 { get async }
}

extension WindowsRequestVoice {
    func expectVoice(like level: Float?) async {}
    var timesSpokenOver: UInt64 { get async { 0 } }
}

extension VoicePipeline: WindowsRequestVoice {}

/// Hold the shortcut to talk, tap it to type: the keys (``WindowsUIHost/onShortcut``), the rule the Mac has (``ShortcutHold``) and the
/// microphone, together.
///
/// The microphone opens as the shortcut goes down, before anything is on the screen, and what is heard counts from then until the
/// shortcut comes up: the first word is whole, and so is the last one. What shows, listens and ends is for who hears `act`.
public final class WindowsHoldToTalk: @unchecked Sendable {
    /// What there is as the shortcut goes down: what `ShortcutHold.press` asks.
    public struct Situation: Equatable, Sendable {
        /// Speech can be heard, and nothing is under way.
        public var canHold: Bool
        /// The bar is there to type, with nothing written: a hold listens in its place, and a tap closes it.
        public var tapCloses: Bool
        /// A question on the screen that may be answered by voice.
        public var canAnswer: Bool
        /// What was said in the hold before is still becoming words: a request, or an answer.
        public var requestWaits: Bool, answerWaits: Bool
        /// The voice test took this press: neither it nor its release does anything.
        public var isTaken: Bool

        public init(canHold: Bool, tapCloses: Bool = false, canAnswer: Bool = false, requestWaits: Bool = false, answerWaits: Bool = false,
                    isTaken: Bool = false) {
            (self.canHold, self.tapCloses, self.canAnswer) = (canHold, tapCloses, canAnswer)
            (self.requestWaits, self.answerWaits, self.isTaken) = (requestWaits, answerWaits, isTaken)
        }
    }

    private let microphone: SharedMicrophone
    private let tail: MicrophoneTail
    private let configuration: @Sendable () -> AudioInputConfiguration
    private let prepare: @Sendable () async -> Void
    private let situation: @Sendable () -> Situation
    private let act: @Sendable (ShortcutHold.Action) -> Void
    private let pressedWhileWaiting: @Sendable () -> Void
    private let lock = NSLock()
    private var hold = ShortcutHold()
    /// A tap can be followed immediately by another press. Close the unused capture before the next one opens.
    private var opening: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    private var lastKey: UInt64 = 0
    /// The rule counts in this clock, and the keys come in the one of the microphone.
    private let origin = (instant: ContinuousClock.now, moment: WindowsAudioInput.hostTimeNanos())

    /// `tail`: the one of `microphone`. `situation` is asked, and `act` told, on the thread of the keys: neither may wait.
    public init(microphone: SharedMicrophone, tail: MicrophoneTail,
                configuration: @escaping @Sendable () -> AudioInputConfiguration = { WindowsHoldToTalk.inputOfARequest },
                prepare: @escaping @Sendable () async -> Void = {},
                situation: @escaping @Sendable () -> Situation, act: @escaping @Sendable (ShortcutHold.Action) -> Void,
                pressedWhileWaiting: @escaping @Sendable () -> Void = {}) {
        (self.microphone, self.tail, self.configuration, self.prepare) = (microphone, tail, configuration, prepare)
        (self.situation, self.act, self.pressedWhileWaiting) = (situation, act, pressedWhileWaiting)
    }

    /// What `VoicePipeline` opens the microphone with: opened with something else, it would close and open again.
    public static var inputOfARequest: AudioInputConfiguration {
        VoiceInputSettings.load().inputConfiguration(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))
    }

    /// For ``WindowsUIHost/onShortcut``.
    public func shortcut(_ phase: ShortcutPhase, at moment: UInt64) {
        let now = origin.instant + .nanoseconds(Int64(bitPattern: moment &- origin.moment))
        lock.withLock { lastKey = moment }
        switch phase {
        case .pressed:
            let there = situation()
            let action = lock.withLock { () -> ShortcutHold.Action in
                if there.isTaken, !hold.isHolding {
                    hold.pressedForNothing()
                    return .none
                }
                let action = hold.press(at: now, canHold: there.canHold, tapCloses: there.tapCloses, canAnswer: there.canAnswer,
                                        requestWaits: there.requestWaits, answerWaits: there.answerWaits)
                if action == .open {
                    tail.beginAtThePress(at: moment)
                    let prepare = self.prepare
                    Task { await prepare() }
                    opening = Task { [microphone, configuration, closing] in
                        await closing?.value
                        await microphone.openAhead(configuration())
                    }
                    closing = nil
                }
                return action
            }
            apply(action)
            // The request said before is not dropped by this press: the person is told to wait for it.
            if action == .none, there.requestWaits, !there.isTaken { pressedWhileWaiting() }
        case .released:
            let (action, wasHeld) = lock.withLock { () -> (ShortcutHold.Action, Bool) in
                let wasHeld = hold.heldFor(at: now) != nil
                return (hold.release(at: now), wasHeld)
            }
            switch action {
            // Of an answer: `HeldAnswer` knows whether it listens yet, or the one before it still does.
            case .endAnswer, .dropAnswer, .passThrough: break
            // Now, even with the bar still getting ready: what is said from here on is not for it.
            default: if wasHeld { tail.endAtTheRelease(at: moment) }
            }
            apply(action)
        case .cancelled:
            let action = lock.withLock { () -> ShortcutHold.Action in
                let action = hold.cancel()
                // The bar may never open. Stop reserving the microphone as soon as the other key arrives.
                if hold.isCalledOff { letGoOfTheMicrophone() }
                return action
            }
            apply(action)
        }
    }

    /// The bar listens: what the keys did meanwhile is done now.
    public func opened() { apply(lock.withLock { hold.opened() }) }

    /// The bar closed, or could not open. May be told more than once.
    public func closed() {
        lock.withLock {
            if hold.isHolding { letGoOfTheMicrophone() }
            hold.closed()
        }
    }

    /// When the shortcut last went down or came up, on the clock of the microphone. The keys may be told late.
    var moment: UInt64 { lock.withLock { lastKey } }
    /// The shortcut is held, or was let go while the bar opens.
    public var isHolding: Bool { lock.withLock { hold.isHolding } }
    /// Another key joined while the bar was opening: there is nothing to open any more.
    public var isCalledOff: Bool { lock.withLock { hold.isCalledOff } }

    private func apply(_ action: ShortcutHold.Action) {
        switch action {
        case .none: return
        // It will not become speech.
        case .end(.tap), .cancel: lock.withLock { letGoOfTheMicrophone() }
        case .open, .end(.talk), .answer, .endAnswer, .dropAnswer, .passThrough: break
        }
        act(action)
    }

    /// Only one that nobody listens to: whoever listens closes it.
    private func letGoOfTheMicrophone() {
        guard let opening else { return }
        self.opening = nil
        closing = Task { [microphone] in
            await opening.value
            await microphone.closeIfUnused()
        }
    }
}

extension WindowsUIHost {
    /// Route the registered shortcut to this assembly's microphone. Menu actions still arrive through onAction.
    /// On .open, listenForTheBar(held: true), then opened() once ready or closed() on failure.
    /// On .end(.talk), finishHeldUtterance(). On a tap or cancellation, endListening() and keep or close the field.
    @discardableResult
    public func followShortcut(for assembly: WindowsSessionAssembly,
                               situation: @escaping @Sendable () -> WindowsHoldToTalk.Situation,
                               act: @escaping @Sendable (ShortcutHold.Action) -> Void,
                               defaults: UserDefaults = .standard) -> WindowsHoldToTalk {
        nonisolated(unsafe) let talk = defaults
        let hold = WindowsHoldToTalk(microphone: assembly.listening, tail: assembly.tail,
                                     prepare: { await assembly.prepareVoiceForListening() }, situation: {
            var there = situation()
            there.requestWaits = there.requestWaits || assembly.isWaitingForWords
            return there
        }, act: { [weak self] action in
            // Talked with the shortcut: the line that teaches it did its work (`TalkHint`).
            if action == .end(.talk) {
                TalkHint.learned(defaults: talk)
                self?.invocationSetTalkHint(nil)
            }
            if action == .end(.tap) || action == .cancel {
                Task { @MainActor in assembly.wakeRequestMicrophoneNotNeeded() }
            }
            act(action)
        }, pressedWhileWaiting: { assembly.uiOverlay?.showTranscribing() })
        onShortcut = { hold.shortcut($0, at: $1) }
        return hold
    }
}
