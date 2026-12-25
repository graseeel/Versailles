import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

/// A session put together as the app does, with settings of its own in a temporary folder. Nobody is really asked.
final class SessionBench {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-win-tests-\(UUID().uuidString)", isDirectory: true)
    let transport = MockHTTPTransport()
    let assembly: WindowsSessionAssembly
    let router: InvokedRouter

    /// `welcome`: what is in the file of the welcome, when there is one.
    init(_ providers: [ConfiguredProvider], hasKeys: Bool = true, welcome: Data? = nil) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")), secrets = InMemorySecretStore()
        try store.save(ProvidersConfiguration(providers: providers))
        if hasKeys {
            for ref in providers.compactMap(\.secretRef) { try await secrets.setSecret(Secret("chave-inventada"), for: ref) }
        }
        try welcome?.write(to: folder.appendingPathComponent("onboarding.json"))
        let opened = try await Self.open(store: store, secrets: secrets, transport: transport)
        assembly = opened.assembly
        router = opened.router
    }

    /// A session over the same saved configuration and keys as a settings bench.
    init(store: ConfigurationStore, secrets: any SecretStore) async throws {
        let opened = try await Self.open(store: store, secrets: secrets, transport: transport)
        assembly = opened.assembly
        router = opened.router
    }

    private static func open(store: ConfigurationStore, secrets: any SecretStore,
                             transport: any HTTPTransport) async throws -> (assembly: WindowsSessionAssembly, router: InvokedRouter) {
        let assembly = WindowsSessionAssembly(secrets: secrets, transport: transport, configurationStore: store)
        let router = try #require(await assembly.makeRouter(registry: assembly.buildRegistry()) as? InvokedRouter)
        return (assembly, router)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }
}
