import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// Apple's recognizer behind the one the person chose, for what is said to the pill with the shortcut held, with its
/// microphone open, or after a call that was only the name. Parakeet hears well and writes in any language; Apple's is held
/// to the person's, and gets right the short orders the other writes in a language nobody spoke (`SecondHearing.rescues`).
@MainActor
public final class HeldSecondHearing {
    /// The pill that listens, once there is one. Without it, the chosen recognizer's words stand.
    public weak var panel: InvocationPanelController?
    private var sound: SoundWatch?

    /// How the microphone came to open.
    public enum Opening: Hashable, Sendable {
        case shortcut, call
        /// The spoken test shows what the chosen voice hears.
        case practice
    }

    public init() {}

    public static func helps(_ engine: SpeechEngineOption?, in opening: Opening) -> Bool {
        engine == .parakeetLocal && opening != .practice
    }

    /// `voice`: the one that reads what these recognizers write. After a call by name no key says who speaks: over sound, that
    /// is told by comparing with what the chosen recognizer makes of it, so its words stand alone. Only its watch of the sound
    /// is kept, since the voice keeps the recognizers.
    public func follow(_ voice: CalledVoice) { sound = voice.sound }

    /// `line`: what the request before left to go on with (`RecentRequest`). `call`: the microphone starts with a call whose
    /// request nobody wrote yet; the rule is asked of the words without the name.
    public func behind(
        _ speech: any SpeechToTextProvider, second: @escaping BackedSpeechToText.OpenSecond = HeldSecondHearing.apple,
        fastPath: FastPathEngine, line: @escaping @Sendable () -> String?, call: UnwrittenCall? = nil,
        clock: any WakeClock = ContinuousWakeClock(),
        decided: @escaping @Sendable (BackedSpeechToText.Outcome) -> Void = { _ in }
    ) -> any SpeechToTextProvider {
        let grammar: @Sendable (Transcript) -> SecondHearing.Grammar = { .init(fastPath, locale: $0.locale, line: line()) }
        return BackedSpeechToText(speech, second: second, rules: .init(
            // Held by the recognizer for as long as it listens; the panel is not.
            standsAlone: { [self] first in
                // The grammar first: a clear request does not even wait for its turn on the main thread.
                if SecondHearing.standsAlone(call?.words(of: first) ?? first.text, grammar: grammar(first)) { return true }
                return await !takesAnotherHearing()
            },
            rescues: { [self] second, first in
                let asked = call?.words(of: second), known = call?.words(of: first)
                // The voice waits for the name: words without it would take the request away.
                guard asked != nil || known == nil else { return false }
                // The name, written in whatever language, is not nothing: a request that only the other one heard after it is
                // held to the rule of talk.
                let isNew = asked != nil && known == nil
                guard SecondHearing.rescues(asked ?? second.text, from: known ?? first.text, grammar: grammar(first),
                                            isAnotherLanguage: { !isNew && HeardLanguage.isPlainlyAnother($0) }) else { return false }
                // Asked again: the last partial may have acted meanwhile.
                return await takesAnotherHearing()
            }), clock: clock, decided: { outcome in
                ShortcutTrace.log("second hearing: stood=\(outcome.stood.rawValue) waited=\(outcome.waited.inMilliseconds) ms"
                    + " read=\(outcome.second != nil) heard=\(outcome.secondSound.inMilliseconds) ms")
                decided(outcome)
            })
    }

    private func takesAnotherHearing() async -> Bool {
        guard await sound?.heardSoFar() != true else { return false }
        return await panel?.takesAnotherHearing() == true
    }

    /// Only a model that is on this Mac already: nothing is downloaded and no language is reserved for it.
    public static let apple: BackedSpeechToText.OpenSecond = { locale, format in
        guard #available(macOS 26, *) else { return nil }
        switch await AppleSpeechInventory.system.reported(ofBCP47: locale) {
        case .ready, .reserved: return try await AppleSpeechProvider().makeSession(locale: locale, format: format)
        default: return nil
        }
    }
}

private extension Duration {
    var inMilliseconds: Int { Int(self / .milliseconds(1)) }
}
