import Foundation
import Testing
@testable import VersaillesMac
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport

/// Nobody hears a spoken reply without having asked for them, and whoever chose keeps the choice.
@MainActor @Suite struct SpokenRepliesDefaultTests {
    @Test(arguments: [(nil, true), (false, false), (true, true)] as [(Bool?, Bool)])
    func repliesStaySilentUntilThePersonChooses(saved: Bool?, silent: Bool) throws {
        let suite = "Versailles.SpokenRepliesDefaultTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        if let saved { defaults.set(saved, forKey: "Versailles.silent") }
        let first = model(defaults)
        #expect(first.silent == silent)
        first.mute(!silent)
        #expect(model(defaults).silent == !silent, "the next launch keeps the choice")
    }

    private func model(_ defaults: UserDefaults) -> ShellModel {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return ShellModel(
            permissions: FakePermissionsProvider(statuses: [:]),
            hardware: FakeHardwareProfile(hardwareInfo: HardwareInfo(
                chip: "Apple M1", architecture: "arm64", physicalMemoryBytes: 8 << 30,
                hasNeuralEngine: true, osName: "macOS", osVersion: OSVersion(major: 27, minor: 3, patch: 0))),
            secrets: InMemorySecretStore(), transport: MockHTTPTransport(), factories: PlatformProviderFactories(),
            shortcut: GlobalShortcut {},
            store: ConfigurationStore(fileURL: directory.appendingPathComponent("providers.json")),
            progress: OnboardingStateStore(fileURL: directory.appendingPathComponent("onboarding.json")),
            defaults: defaults,
            parakeetManager: ParakeetModelManager(modelDirectory: directory.appendingPathComponent("parakeet")),
            runDemo: { _ in .succeeded }, onMute: { _ in })
    }
}
