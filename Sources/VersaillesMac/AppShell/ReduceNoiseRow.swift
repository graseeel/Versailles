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
