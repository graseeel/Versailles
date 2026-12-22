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
    /// Off, because of what it does to the other apps: while an engine with the system voice processing
    /// exists, even one only prepared and not listening, they receive the microphone about 27 dB lower
    /// (measured). It is a known macOS defect: https://bugs.webkit.org/show_bug.cgi?id=294623
    /// and https://bugzilla.mozilla.org/show_bug.cgi?id=1922313. Recognition worked well without it on the
    /// Mac where the app was used for real.
    public static let defaultReduceNoise = false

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
