import Foundation
import VersaillesCore
import VersaillesPlatform

/// How the microphone is prepared before its audio reaches the recognizer: the model behind
/// "Reduzir ruído" in Ajustes.
///
/// With the option on, the input asks the system for voice processing (noise suppression and
/// echo cancellation, so the assistant's own voice does not come back through the microphone).
/// With it off, the recognizer gets the raw microphone signal.
///
/// The value lives in `UserDefaults` under ``reduceNoiseKey``, like the other app preferences,
/// so Ajustes can read and write it with ``load(from:)`` / ``save(to:)`` or bind it with
/// `@AppStorage(VoiceInputSettings.reduceNoiseKey)`. ``VoicePipeline`` reads it at every
/// `start`, so a change applies to the next time the app listens.
///
/// Why it is a plain struct and not part of `providers.json`: that file holds provider
/// entries only, with a strict schema (unknown keys are rejected), and the microphone is not
/// a provider.
public struct VoiceInputSettings: Hashable, Sendable {
    /// `UserDefaults` key of "Reduzir ruído". The stored value is a `Bool`.
    public static let reduceNoiseKey = "Versailles.reduceNoise"

    /// What "Reduzir ruído" is until the person chooses.
    ///
    /// **Provisional.** The issue asks for it on by default only if a measurement with the
    /// system voice processing confirms it pays off, and starting off if it makes recognition
    /// worse in a quiet room. That measurement needs the real microphone and has not been made
    /// (see `docs/arquitetura/notas-2/lalande.md`). Until it is, the default is the behaviour
    /// the pipeline already had, which always asked for voice processing. If the real test
    /// shows a loss in a quiet room, changing this constant is the whole change.
    public static let defaultReduceNoise = true

    /// Whether the microphone input runs the system voice processing.
    public var reduceNoise: Bool

    public init(reduceNoise: Bool = VoiceInputSettings.defaultReduceNoise) {
        self.reduceNoise = reduceNoise
    }

    /// Reads the saved choice, or the default when nothing usable was saved.
    public static func load(from defaults: UserDefaults = .standard) -> VoiceInputSettings {
        // `object(forKey:)`, not `bool(forKey:)`: a missing key must read as the default,
        // not as `false`.
        guard let stored = defaults.object(forKey: reduceNoiseKey) as? Bool else {
            return VoiceInputSettings()
        }
        return VoiceInputSettings(reduceNoise: stored)
    }

    /// Saves the choice so the next launch, and the next listening session, see it.
    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(reduceNoise, forKey: Self.reduceNoiseKey)
    }

    /// The microphone configuration this choice asks for.
    public func inputConfiguration(format: AudioFormat?) -> AudioInputConfiguration {
        AudioInputConfiguration(format: format, voiceProcessing: reduceNoise)
    }
}
