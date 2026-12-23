import AppKit
import Foundation
import SwiftUI
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

private actor NotificationRecorder {
    private(set) var observedValues: [Bool] = []

    func record(_ value: Bool) {
        observedValues.append(value)
    }
}

@Suite("Voice always ready settings")
@MainActor
struct VoiceAlwaysReadyTests {
    private func makeDefaults() throws -> (UserDefaults, String) {
        let suite = "Versailles.VoiceAlwaysReadyTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (defaults, suite)
    }

    private func makeService(
        status: ParakeetCard.Status = .ready,
        onResidencyChanged: @escaping @Sendable () async -> Void = {}
    ) -> ParakeetService {
        ParakeetService(
            attribution: "CC BY 4.0",
            size: 630_000_000,
            current: { status },
            changes: { AsyncStream { $0.finish() } },
            download: {},
            cancel: {},
            remove: {},
            warmUp: {},
            readyProvider: { nil },
            voiceResidencyChanged: onResidencyChanged
        )
    }

    @Test func offByDefaultAndLoadsPersistedPreference() throws {
        let (defaults, suite) = try makeDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let initial = ParakeetControl(service: makeService(), defaults: defaults)
        #expect(initial.keepVoiceModelLoaded == false)
        #expect(VoiceModelResidency.keepVoiceModelLoaded(in: defaults) == false)

        VoiceModelResidency.setKeepVoiceModelLoaded(true, in: defaults)
        let reloaded = ParakeetControl(service: makeService(), defaults: defaults)
        #expect(reloaded.keepVoiceModelLoaded == true)
    }

    @Test func togglingWritesPreferenceBeforeNotifyingProvider() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let recorder = NotificationRecorder()
        let service = makeService {
            let current = UserDefaults(suiteName: suite).map { VoiceModelResidency.keepVoiceModelLoaded(in: $0) } ?? false
            await recorder.record(current)
        }
        let control = ParakeetControl(service: service, defaults: defaults)

        await control.setKeepVoiceModelLoaded(true)?.value
        #expect(control.keepVoiceModelLoaded == true)
        #expect(VoiceModelResidency.keepVoiceModelLoaded(in: defaults) == true)
        #expect(await recorder.observedValues == [true])

        // Setting the same value again must not trigger a duplicate notification.
        let duplicate = control.setKeepVoiceModelLoaded(true)
        #expect(duplicate == nil)
        #expect(await recorder.observedValues == [true])

        await control.setKeepVoiceModelLoaded(false)?.value
        #expect(control.keepVoiceModelLoaded == false)
        #expect(VoiceModelResidency.keepVoiceModelLoaded(in: defaults) == false)
        #expect(await recorder.observedValues == [true, false])
    }

    @Test func rapidTogglesSerializeNotificationsAndPreserveFinalValue() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let recorder = NotificationRecorder()
        let service = makeService {
            await recorder.record(UserDefaults(suiteName: suite).map { VoiceModelResidency.keepVoiceModelLoaded(in: $0) } ?? false)
        }
        let control = ParakeetControl(service: service, defaults: defaults)

        _ = control.setKeepVoiceModelLoaded(true)
        _ = control.setKeepVoiceModelLoaded(false)
        let finalTask = control.setKeepVoiceModelLoaded(true)
        await finalTask?.value

        #expect(control.keepVoiceModelLoaded == true)
        #expect(VoiceModelResidency.keepVoiceModelLoaded(in: defaults) == true)
        #expect(await recorder.observedValues.count == 3)
        #expect(await recorder.observedValues.last == true)
    }

    @Test func observeAndRefreshSyncExternalDefaultsChanges() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let control = ParakeetControl(service: makeService(), defaults: defaults)
        #expect(control.keepVoiceModelLoaded == false)

        VoiceModelResidency.setKeepVoiceModelLoaded(true, in: defaults)
        await control.observe()
        #expect(control.keepVoiceModelLoaded == true)

        VoiceModelResidency.setKeepVoiceModelLoaded(false, in: defaults)
        control.refreshVoiceResidency()
        #expect(control.keepVoiceModelLoaded == false)
    }

    /// The setup has no room for one more line: the badge is drawn, and the card is as tall as without it.
    @Test(arguments: [OnboardingLocale.ptBR, .en])
    func theRecommendedCardShowsItsBadgeAndGrowsNoTaller(locale: OnboardingLocale) throws {
        func option(memoryGB: UInt64) throws -> SpeechOptionDescriptor {
            let mac = HardwareInfo(chip: "Test", architecture: "arm64", physicalMemoryBytes: memoryGB << 30, hasNeuralEngine: true,
                                   osName: "macOS", osVersion: OSVersion(major: 27, minor: 0, patch: 0))
            return try #require(SpeechRecommendation.recommend(for: mac, locale: locale).options.first { $0.option == .parakeetLocal })
        }
        func card(_ option: SpeechOptionDescriptor) throws -> (height: CGFloat, picture: Data) {
            let host = NSHostingView(rootView: ParakeetCard(
                title: option.title, badge: option.badge, appleVoice: true, locale: locale, status: .missing, attribution: "CC BY 4.0",
                size: 630_000_000, preparing: false, settings: false, selected: false,
                download: {}, cancel: {}, use: {}, remove: {}).frame(width: 470))
            host.frame = CGRect(origin: .zero, size: host.fittingSize)
            let image = try SetupContrastTests.draw(host, size: host.bounds.size, scale: 1)
            return (host.bounds.height, try #require(image.representation(using: .png, properties: [:])))
        }
        let recommended = try option(memoryGB: 16), other = try option(memoryGB: 8)
        #expect(recommended.badge == OnboardingStrings.recommendedBadge(locale: locale) && other.badge == nil)
        let badged = try card(recommended), plain = try card(other)
        #expect(badged.picture != plain.picture)
        #expect(badged.height == plain.height)
    }

    @Test func visibleOnlyInSettingsWhenParakeetIsSelected() {
        #expect(VoiceAlwaysReadyRow.isVisible(onboarding: false, selectedEngine: .parakeetLocal, skippedSteps: []) == true)

        #expect(VoiceAlwaysReadyRow.isVisible(onboarding: true, selectedEngine: .parakeetLocal, skippedSteps: []) == false)
        #expect(VoiceAlwaysReadyRow.isVisible(onboarding: false, selectedEngine: .appleSpeech, skippedSteps: []) == false)
        #expect(VoiceAlwaysReadyRow.isVisible(onboarding: false, selectedEngine: .cloudBYOK, skippedSteps: []) == false)
        #expect(VoiceAlwaysReadyRow.isVisible(onboarding: false, selectedEngine: nil, skippedSteps: []) == false)
        #expect(VoiceAlwaysReadyRow.isVisible(onboarding: false, selectedEngine: .parakeetLocal, skippedSteps: [.voice]) == false)
    }

    @Test func copyFollowsSystemLanguageInPortugueseAndEnglish() {
        for languages in [["pt-BR"], ["pt-PT", "en-US"], ["pt"]] {
            let pt = VoiceAlwaysReadyCopy(preferredLanguages: languages)
            #expect(pt.title == "Manter a voz sempre pronta")
            #expect(pt.detail.contains("pode ocupar até 1,3 GB"))
            #expect(pt.detail.localizedCaseInsensitiveContains("atalho"))
        }

        for languages in [["en-US"], ["en-GB", "pt-BR"], ["fr-FR"], []] {
            let en = VoiceAlwaysReadyCopy(preferredLanguages: languages)
            #expect(en.title == "Keep voice always ready")
            #expect(en.detail.contains("can take up to 1.3 GB"))
            #expect(en.detail.localizedCaseInsensitiveContains("shortcut"))
        }
    }

    @Test func shellModelUsesInjectedDefaultsAndRefreshesOnLoad() async throws {
        let (defaults, suite) = try makeDefaults()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let shortcut = GlobalShortcut {}
        defer {
            shortcut.unregister()
            try? FileManager.default.removeItem(at: directory)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }

        let permissions = FakePermissionsProvider(statuses: Dictionary(
            uniqueKeysWithValues: OnboardingFlow.minimumRequiredPermissions.map { ($0, .granted) }
        ))
        let hardware = FakeHardwareProfile(hardwareInfo: HardwareInfo(
            chip: "Apple M1", architecture: "arm64", physicalMemoryBytes: 8 << 30,
            hasNeuralEngine: true, osName: "macOS", osVersion: OSVersion(major: 27, minor: 3, patch: 0)
        ))
        let model = ShellModel(
            permissions: permissions,
            hardware: hardware,
            secrets: InMemorySecretStore(),
            transport: MockHTTPTransport(),
            factories: PlatformProviderFactories(),
            shortcut: shortcut,
            store: ConfigurationStore(fileURL: directory.appendingPathComponent("providers.json")),
            progress: OnboardingStateStore(fileURL: directory.appendingPathComponent("onboarding.json")),
            defaults: defaults,
            parakeetManager: ParakeetModelManager(modelDirectory: directory.appendingPathComponent("parakeet")),
            runDemo: { _ in .succeeded },
            onMute: { _ in }
        )

        #expect(model.parakeet.keepVoiceModelLoaded == false)
        await model.parakeet.setKeepVoiceModelLoaded(true)?.value
        #expect(VoiceModelResidency.keepVoiceModelLoaded(in: defaults) == true)

        VoiceModelResidency.setKeepVoiceModelLoaded(false, in: defaults)
        await model.load()
        #expect(model.parakeet.keepVoiceModelLoaded == false)
    }

    @Test func rowLaysOutCompactlyInBothLanguagesAndWidths() {
        for languages in [["pt-BR"], ["en-US"]] {
            for width: CGFloat in [540, 816] {
                let row = VoiceAlwaysReadyRow(
                    keepLoaded: false,
                    preferredLanguages: languages,
                    onChange: { _ in }
                ).frame(width: width)
                let host = NSHostingView(rootView: row)
                let size = host.fittingSize
                #expect(size.width > 0)
                #expect(size.height >= 44 && size.height <= 120)
            }
        }
    }
}
