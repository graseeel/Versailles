import VersaillesPlatform

/// What is playing on this computer, for "pausa" and "continua".
struct LinuxMedia: MediaPlaybackProbing {
    private let sound = CoreAudioPlaybackProbe()

    func isAudioPlaying() async -> Bool? { await sound.isAudioPlaying() }
    func isAnySoundPlaying() async -> Bool? { await sound.isAnySoundPlaying() }
}
