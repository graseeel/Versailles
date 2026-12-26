import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

/// A keyring nobody opened: there may be a key in it.
private struct ClosedKeyring: SecretStore {
    private let problem = LinuxSecretStore.problem("read", refusal: 1, code: 2)
    func secret(for ref: SecretRef) async throws -> Secret? { throw problem }
    func setSecret(_ secret: Secret, for ref: SecretRef) async throws { throw problem }
    func removeSecret(for ref: SecretRef) async throws { throw problem }
}

private extension Bench {
    var welcome: OnboardingStateStore { OnboardingStateStore(beside: store) }
    var isLocalOnly: Bool { get throws { try LocalOnlyChoice.isOn(in: welcome) } }
    /// Every text of the window, in the language of the bench.
    var texts: String { get async { await SettingsLine.encode(settings.lines) } }
}

@Suite struct LinuxModelsTests {
    private func assembly(_ bench: Bench) async throws -> WindowsSessionAssembly {
        for key in try bench.store.load().providers.compactMap(\.secretRef) { try await bench.secrets.setSecret(Secret("chave-inventada"), for: key) }
        return WindowsSessionAssembly(secrets: bench.secrets, transport: MockHTTPTransport(), configurationStore: bench.store)
    }

    private func models(of assembly: WindowsSessionAssembly) async -> WindowsSessionAssembly.Models {
        let (registry, keyProblem) = await assembly.buildRegistry()
        return await assembly.models(in: registry, keyProblem: keyProblem)
    }

    @Test(arguments: [ConfiguredProvider.jev(), .geminiDecision()]) func eachServiceThatDecidesIsAsked(_ service: ConfiguredProvider) async throws {
        let bench = try Bench(saved: [service, .quebraGalho()])
        defer { bench.end() }
        let assembly = try await assembly(bench), models = await models(of: assembly)
        #expect(models.decision?.id == service.id)
        #expect(models.generators.count == 1)
    }

    /// Without who decides, asking a text model would send the screen out and end in nothing.
    @Test func aTextModelAloneIsNotAskedAndThePersonHearsWhatIsMissing() async throws {
        let bench = try Bench(saved: [.quebraGalho()])
        defer { bench.end() }
        let assembly = try await assembly(bench), models = await self.models(of: assembly)
        #expect(models.decision == nil && models.generators.isEmpty)
        #expect(models.missingDecision == .notConfigured)
        try LocalOnlyChoice.set(true, in: bench.welcome)
        #expect(await self.models(of: assembly).missingDecision == .localMode, "who chose it is missing nothing")
    }

    /// The key may be there: asking for another one would be wrong.
    @Test func aClosedKeyringIsSaidAsItIs() async throws {
        let bench = try Bench(saved: [.quebraGalho(), .jev()])
        defer { bench.end() }
        let assembly = WindowsSessionAssembly(secrets: ClosedKeyring(), transport: MockHTTPTransport(), configurationStore: bench.store)
        #expect(await models(of: assembly).missingDecision == .unreadableKey(.keychainUnavailable(code: 1312)))
    }

    @Test func theWelcomeIsForWhoHasNoServiceAndNeverSaidToDoWithoutOne() async throws {
        let new = try Bench(), ready = try Bench(saved: [.quebraGalho()])
        defer { new.end(); ready.end() }
        #expect(try await assembly(ready).needsWelcome == false)
        let assembly = WindowsSessionAssembly(secrets: new.secrets, configurationStore: new.store)
        #expect(assembly.needsWelcome)
        try LocalOnlyChoice.set(true, in: new.welcome)
        #expect(!assembly.needsWelcome)
    }
}

@Suite struct LinuxLocalOnlySettingsTests {
    @Test func theChoiceIsSavedAndTheSessionIsBuiltAgain() async throws {
        let bench = try Bench(saved: [.quebraGalho()])
        defer { bench.end() }
        for on in [true, false] {
            _ = bench.asked.take()
            await bench.take("provider.localOnly\t\(on ? 1 : 0)")
            #expect(try bench.isLocalOnly == on)
            #expect(await bench.settings.lines.contains(.toggle("provider.localOnly", on)))
            #expect(bench.asked.take().contains("session"))
        }
    }

    @Test func aChoiceThatCannotBeReadCountsAsYesAndItsFileStays() async throws {
        let bench = try Bench(saved: [.quebraGalho()]), broken = Data("{".utf8)
        defer { bench.end() }
        try broken.write(to: bench.welcome.fileURL)
        await bench.take("window.activated", "provider.localOnly\t0")
        #expect(await bench.settings.lines.contains(.toggle("provider.localOnly", true)))
        #expect(await bench.texts.contains(bench.welcome.fileURL.path))
        #expect(try Data(contentsOf: bench.welcome.fileURL) == broken)
    }

    @Test func aKeyThatDecidesTurnsItOffAndAnotherOneIsSavedWithoutATest() async throws {
        let tested = Asked()
        let bench = try Bench { outside in
            outside.test = { tested.note("test"); return ProviderConnectionReport(providerID: $0.id, isSuccess: true, messagePtBR: "Funciona") }
        }
        defer { bench.end() }
        await bench.take("provider.localOnly\t1", "provider.decides\t0", "provider.key\tchave-inventada", "provider.save")
        #expect(try bench.isLocalOnly)
        #expect(await bench.settings.test == nil)
        #expect(tested.take().isEmpty, "a test would send something out")

        await bench.take("provider.decides\t1", "provider.key\tchave-inventada", "provider.save")
        #expect(try !bench.isLocalOnly)
        await bench.settings.test?.value
        #expect(tested.take() == ["test"])
        #expect(await bench.status == .status(.ok, "Funciona"))
    }

    @Test func aTextModelThatWorksIsNotEnough() async throws {
        let bench = try Bench { $0.test = { ProviderConnectionReport(providerID: $0.id, isSuccess: true, messagePtBR: "Funciona") } }
        defer { bench.end() }
        await bench.take("provider.decides\t0", "provider.key\tchave-inventada", "provider.save")
        await bench.settings.test?.value
        #expect(await bench.status == .status(.plain, "Funciona " + SpokenMessages.needsDecisionKey(preferredLanguages: ["pt-BR"])))
    }

    @Test func aTestUnderWayStopsWithTheChoice() async throws {
        let (answer, ending) = AsyncStream<Void>.makeStream()
        let bench = try Bench {
            $0.test = { service in
                for await _ in answer {}
                return ProviderConnectionReport(providerID: service.id, isSuccess: true, messagePtBR: "Funciona")
            }
        }
        defer { bench.end() }
        await bench.take("provider.key\tchave-inventada", "provider.save")
        let test = try #require(await bench.settings.test)
        await bench.take("provider.localOnly\t1")
        #expect(test.isCancelled)
        #expect(await bench.settings.test == nil)
        ending.finish()
        await test.value
        #expect(await bench.status != .status(.ok, "Funciona"))
    }
}

@Suite struct LinuxKeyringTests {
    @Test func theFileThatCannotBeReadIsNamedAsItIsHere() async throws {
        let bench = try Bench()
        defer { bench.end() }
        try Data("{".utf8).write(to: bench.store.fileURL)
        await bench.settings.show(welcome: false)
        #expect(await bench.texts.contains(bench.store.fileURL.path))
    }

    @Test func aRefusalOfTheKeyringIsKnownByWhatItIs() {
        func problem(_ refusal: Int32) -> SecretAccessProblem? { SecretAccessProblem(error: LinuxSecretStore.problem("read", refusal: refusal, code: 7)) }
        #expect(problem(1) == .keychainUnavailable(code: 1312))
        #expect(problem(2) == .cancelled(code: 1223))
        #expect(problem(0) == .other(code: 7))
    }

    @Test(arguments: ["pt-BR", "en-US"]) func aClosedKeyringIsNotAMissingKeyAndNothingIsLost(_ language: String) async throws {
        let bench = try Bench(languages: [language], saved: [.quebraGalho()], secrets: ClosedKeyring())
        defer { bench.end() }
        let before = try Data(contentsOf: bench.store.fileURL)
        let why = SecretAccessProblem.keychainUnavailable(code: 1312).message(preferredLanguages: [language])
        await bench.settings.show(welcome: false)
        #expect(await bench.status == .status(.bad, why))
        for change in ["provider.model\toutro-modelo", "provider.key\tchave-inventada"] {
            await bench.take(change, "provider.save")
            #expect(await bench.status == .status(.bad, why))
            #expect(await bench.settings.test == nil)
            #expect(try Data(contentsOf: bench.store.fileURL) == before)
        }
    }
}
