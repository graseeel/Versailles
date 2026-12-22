import Foundation
import SwiftUI
import VersaillesRuntime

/// User-facing strings for "Reduzir ruído", following the system language.
struct ReduceNoiseCopy: Equatable, Sendable {
    let title: String
    let detail: String

    init(preferredLanguages: [String] = Locale.preferredLanguages) {
        title = appText("Reduzir ruído", "Reduce noise", preferredLanguages: preferredLanguages)
        detail = appText("Ajuda em lugar barulhento. Enquanto estiver ligado, outros apps podem receber o som do microfone bem mais baixo.",
                         "Helps in noisy places. While it's on, other apps may get a much quieter microphone.",
                         preferredLanguages: preferredLanguages)
    }
}

/// User-facing strings for "Abaixar o som enquanto você fala", following the system language.
struct LowerSoundCopy: Equatable, Sendable {
    let title: String
    let detail: String

    init(preferredLanguages: [String] = Locale.preferredLanguages) {
        title = appText("Abaixar o som enquanto você fala", "Lower the sound while you speak", preferredLanguages: preferredLanguages)
        detail = appText("A música e os vídeos ficam mais baixos enquanto o Versailles ouve você, e voltam em seguida.",
                         "Music and videos get quieter while Versailles listens to you, then come back.",
                         preferredLanguages: preferredLanguages)
    }
}

/// Settings row for `ListeningVolume`. Never in the onboarding.
struct LowerSoundRow: View {
    let isOn: Bool
    var disabled = false
    var preferredLanguages = Locale.preferredLanguages
    let onChange: @MainActor (Bool) -> Void

    var body: some View {
        let copy = LowerSoundCopy(preferredLanguages: preferredLanguages)
        SettingSwitchRow(title: copy.title, detail: copy.detail, isOn: isOn, disabled: disabled, onChange: onChange)
    }
}

/// Settings row for the system voice processing of the microphone (`VoiceInputSettings`). Never in the onboarding.
struct ReduceNoiseRow: View {
    let isOn: Bool
    var disabled = false
    var preferredLanguages = Locale.preferredLanguages
    let onChange: @MainActor (Bool) -> Void

    var body: some View {
        let copy = ReduceNoiseCopy(preferredLanguages: preferredLanguages)
        SettingSwitchRow(title: copy.title, detail: copy.detail, isOn: isOn, disabled: disabled, onChange: onChange)
    }
}
