import Foundation

/// Whether the local voice model stays in memory between uses (`keepVoiceModelLoaded`, off by default).
///
/// Off: the ~1.3 GB peak / ~680 MB resident Parakeet graphs leave memory 60 s after the last use, and the next
/// press reloads them from the compiled disk cache in ~0.5 s, hidden behind the first second of speech (measured
/// 20/12/2026 on an M1). On: they stay loaded until the app quits, which
/// only helps utterances shorter than the reload and the first use after launch. The Settings control is not
/// here; it writes this key and then calls `ParakeetSpeechToTextProvider.voiceResidencyChanged()`.
public enum VoiceModelResidency {
    public static let keepVoiceModelLoadedKey = "Versailles.keepVoiceModelLoaded"

    public static func keepVoiceModelLoaded(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: keepVoiceModelLoadedKey)
    }

    public static func setKeepVoiceModelLoaded(_ keep: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(keep, forKey: keepVoiceModelLoadedKey)
    }
}
