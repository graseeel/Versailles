import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// Apple's recognizer behind the one the person chose, for what is said to the pill with the shortcut held or with its
/// microphone open. Parakeet hears well and writes in any language; Apple's is held to the person's, and gets right the short
/// orders the other writes in a language nobody spoke (`SecondHearing.rescues`).
@MainActor
public final class HeldSecondHearing {
    /// The pill that listens, once there is one. Without it, the chosen recognizer's words stand.
    public weak var panel: InvocationPanelController?

    public init() {}

    /// `line`: what the request before left to go on with (`RecentRequest`).
    public func behind(
        _ speech: any SpeechToTextProvider, second: @escaping BackedSpeechToText.OpenSecond = HeldSecondHearing.apple,
        fastPath: FastPathEngine, line: @escaping @Sendable () -> String?, clock: any WakeClock = ContinuousWakeClock(),
        decided: @escaping @Sendable (BackedSpeechToText.Outcome) -> Void = { _ in }
    ) -> any SpeechToTextProvider {
        let grammar: @Sendable (Transcript) -> SecondHearing.Grammar = { .init(fastPath, locale: $0.locale, line: line()) }
        return BackedSpeechToText(speech, second: second, rules: .init(
            // Held by the recognizer for as long as it listens; the panel is not.
            standsAlone: { [self] first in
                // The grammar first: a clear request does not even wait for its turn on the main thread.
                if SecondHearing.standsAlone(first.text, grammar: grammar(first)) { return true }
                return await panel?.takesAnotherHearing() != true
            },
            rescues: { [self] second, first in
                guard SecondHearing.rescues(second.text, from: first.text, grammar: grammar(first),
                                            isAnotherLanguage: { HeardLanguage.isPlainlyAnother($0) }) else { return false }
                // Asked again: the last partial may have acted meanwhile.
                return await panel?.takesAnotherHearing() == true
            }), clock: clock, decided: { outcome in
                ShortcutTrace.log("second hearing: stood=\(outcome.stood.rawValue) waited=\(outcome.waited.inMilliseconds) ms"
                    + " read=\(outcome.second != nil) heard=\(outcome.secondSound.inMilliseconds) ms")
                decided(outcome)
            })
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
