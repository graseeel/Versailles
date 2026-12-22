import AppKit
import Foundation
import SwiftUI
import Testing
@testable import VersaillesMac
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport

@MainActor @Suite struct ReduceNoiseRowTests {
    private func withModel(_ body: @MainActor (ShellModel, UserDefaults) async throws -> Void) async throws {
        let suite = "Versailles.ReduceNoiseRowTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let shortcut = GlobalShortcut {}
        defer {
            shortcut.unregister()
            try? FileManager.default.removeItem(at: directory)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let model = ShellModel(
            permissions: FakePermissionsProvider(statuses: [:]),
            hardware: FakeHardwareProfile(hardwareInfo: HardwareInfo(
                chip: "Apple M1", architecture: "arm64", physicalMemoryBytes: 8 << 30,
                hasNeuralEngine: true, osName: "macOS", osVersion: OSVersion(major: 27, minor: 3, patch: 0))),
            secrets: InMemorySecretStore(), transport: MockHTTPTransport(), factories: PlatformProviderFactories(),
            shortcut: shortcut,
            store: ConfigurationStore(fileURL: directory.appendingPathComponent("providers.json")),
            progress: OnboardingStateStore(fileURL: directory.appendingPathComponent("onboarding.json")),
            defaults: defaults,
            parakeetManager: ParakeetModelManager(modelDirectory: directory.appendingPathComponent("parakeet")),
            runDemo: { _ in .succeeded }, onMute: { _ in })
        try await body(model, defaults)
    }

    @Test func aChangeIsSavedBeforeTheMicrophoneIsPreparedAgain() async throws {
        try await withModel { model, defaults in
            #expect(!model.reduceNoise)
            var seen: [Bool] = []
            model.reduceNoiseChanged = { seen.append(VoiceInputSettings.load(from: defaults).reduceNoise) }
            model.setReduceNoise(true)
            #expect(model.reduceNoise)
            model.setReduceNoise(false)
            #expect(!model.reduceNoise)
            #expect(seen == [true, false])
        }
    }

    @Test func theSoundIsLoweredUntilThePersonChooses() async throws {
        try await withModel { model, defaults in
            #expect(model.lowersSound)
            #expect(ListeningVolume.isEnabled(in: defaults))
            model.setLowersSound(false)
            #expect(!model.lowersSound)
            #expect(!ListeningVolume.isEnabled(in: defaults))
        }
    }

    @Test func soundCopyFollowsTheSystemLanguage() {
        let pt = LowerSoundCopy(preferredLanguages: ["pt-BR"])
        #expect(pt.title == "Abaixar o som enquanto você fala")
        #expect(pt.detail == "A música e os vídeos ficam mais baixos enquanto o Versailles ouve você, e voltam em seguida.")
        let en = LowerSoundCopy(preferredLanguages: ["en-US"])
        #expect(en.title == "Lower the sound while you speak")
        #expect(en.detail == "Music and videos get quieter while Versailles listens to you, then come back.")
    }

    @Test func copyFollowsTheSystemLanguage() {
        let pt = ReduceNoiseCopy(preferredLanguages: ["pt-BR"])
        #expect(pt.title == "Reduzir ruído")
        #expect(pt.detail == "Ajuda em lugar barulhento. Enquanto estiver ligado, outros apps podem receber o som do microfone bem mais baixo.")
        let en = ReduceNoiseCopy(preferredLanguages: ["en-US"])
        #expect(en.title == "Reduce noise")
        #expect(en.detail == "Helps in noisy places. While it's on, other apps may get a much quieter microphone.")
    }

    private func height(_ view: AnyView) -> CGFloat {
        NSHostingView(rootView: view.toggleStyle(SetupSwitch()).frame(width: 548)).fittingSize.height
    }

    private func choices(_ model: ShellModel, onboarding: Bool) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 10) {
            VoiceChoices(model: model, active: false, onboarding: onboarding)
        })
    }

    /// The voice choices in Settings have the rows of the noise and of the sound, and the ones in the onboarding do not. With
    /// `VERSAILLES_SETTINGS_SNAPSHOTS`, also writes the images, in the language of the process.
    @Test func theRowsAreInSettingsAndNotInTheOnboarding() async throws {
        try await withModel { model, _ in
            let folder = ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_SNAPSHOTS"]
            let noise = height(AnyView(ReduceNoiseRow(isOn: false, onChange: { _ in })))
            let sound = height(AnyView(LowerSoundRow(isOn: true, onChange: { _ in })))
            #expect(noise >= 44 && noise <= 120)
            #expect(sound >= 44 && sound <= 120)
            // Not loaded yet, there are no voices to list: only "Modo silencioso" and, in Settings, the rows after it.
            #expect(height(choices(model, onboarding: false)) == height(choices(model, onboarding: true)) + 10 + sound + 10 + noise)
            guard let folder else { return }
            await model.load()
            let language = Locale.preferredLanguages.first?.hasPrefix("pt") == true ? "pt" : "en"
            for on in [false, true] {
                model.setReduceNoise(on)
                for scheme in [ColorScheme.light, .dark] {
                    let view = choices(model, onboarding: false)
                        .buttonStyle(SetupButtonStyle()).toggleStyle(SetupSwitch()).tint(Color.setupAccent)
                        .frame(width: 548).padding(24)
                        .background(scheme == .dark ? Color(dobra: 0x222328) : Color(dobra: 0xfbf9f5))
                        .environment(\.colorScheme, scheme)
                    let host = NSHostingView(rootView: view)
                    host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                    host.frame.size = host.fittingSize
                    host.layoutSubtreeIfNeeded()
                    let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try #require(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder)
                        .appendingPathComponent("voz-\(language)-\(scheme == .dark ? "escuro" : "claro")-\(on ? "ligado" : "desligado").png"))
                }
            }
        }
    }
}
