import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

/// A computer with no voice model on it, whatever is installed on the one that runs the tests: loading a real one takes seconds from
/// every other test, and its answer is not the test's.
func folderWithNoVoices() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("versailles-win-tests-\(UUID().uuidString)", isDirectory: true)
}

extension WindowsSessionAssembly {
    /// The app ends, and with it the process, a moment before the listening after a request closes its microphone. A test goes on: it waits
    /// for that, however busy the main actor is, before it lets the recording go.
    func stopAndClose() async {
        await stop()
        while await !wakeStateForTest().idle, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

/// A session put together as the app does, with settings of its own in a temporary folder. Nobody is really asked.
final class SessionBench {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-win-tests-\(UUID().uuidString)", isDirectory: true)
    let transport = MockHTTPTransport()
    let assembly: WindowsSessionAssembly
    let router: InvokedRouter

    /// `welcome`: what is in the file of the welcome, when there is one. `over`: another way to the models than `transport`.
    init(_ providers: [ConfiguredProvider], hasKeys: Bool = true, welcome: Data? = nil, over other: (any HTTPTransport)? = nil,
         presence: (@MainActor @Sendable () -> SessionPresence)? = nil) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")), secrets = InMemorySecretStore()
        try store.save(ProvidersConfiguration(providers: providers))
        if hasKeys {
            for ref in providers.compactMap(\.secretRef) { try await secrets.setSecret(Secret("chave-inventada"), for: ref) }
        }
        try welcome?.write(to: folder.appendingPathComponent("onboarding.json"))
        let opened = try await Self.open(store: store, secrets: secrets, transport: other ?? transport, presence: presence)
        assembly = opened.assembly
        router = opened.router
    }

    /// A session over the same saved configuration and keys as a settings bench.
    init(store: ConfigurationStore, secrets: any SecretStore) async throws {
        let opened = try await Self.open(store: store, secrets: secrets, transport: transport)
        assembly = opened.assembly
        router = opened.router
    }

    private static func open(store: ConfigurationStore, secrets: any SecretStore, transport: any HTTPTransport,
                             presence: (@MainActor @Sendable () -> SessionPresence)? = nil) async throws
        -> (assembly: WindowsSessionAssembly, router: InvokedRouter) {
        let assembly = WindowsSessionAssembly(secrets: secrets, transport: transport, configurationStore: store, voicesFolder: folderWithNoVoices(), presence: presence)
        let router = try #require(await assembly.makeRouter(registry: assembly.buildRegistry()) as? InvokedRouter)
        return (assembly, router)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }
}
