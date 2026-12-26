import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

extension ShellModel {
    var providerSections: [ProviderGroupSection] { configuration.groupedForUI() }

    func orderedProviders(moving id: ProviderID, to index: Int) -> ProvidersConfiguration {
        var copy = configuration
        copy.move(providerID: id, toIndex: index)
        return copy
    }

    /// The rules, over the providers as they are now.
    var editing: ProviderEditing {
        ProviderEditing(configuration: configuration, issues: issues, secrets: secrets, transport: modelTransport)
    }

    var newProviderChoices: [NewProvider] { editing.newProviderChoices }

    func newProvider(_ kind: NewProvider, title: String, address: String, name: String) throws -> ConfiguredProvider {
        try editing.newProvider(kind, title: title, address: address, name: name)
    }

    func checkProvider(_ entry: ConfiguredProvider) async {
        if entry.type == .jev, entry.sharedKeyService == nil {
            await test(entry)
            return
        }
        let report = await flow.testProviderConnection(providerID: entry.id, in: configuration)
        if entry.type == .chatGPTSubscription { await chatGPT.load() }
        await presentConnectionReport(report)
    }

    func checkJevWithRealCall(_ entry: ConfiguredProvider) async {
        guard entry.needsPaidTest, entry.enabled else { return }
        let report = await flow.testProviderWithRealCall(providerID: entry.id, in: configuration)
        await presentConnectionReport(report)
    }

    func fetchModelList(_ entry: ConfiguredProvider, key: Secret?) async -> ModelListResult? {
        if entry.type == .chatGPTSubscription {
            let tester = ProviderConnectionTester(secretStore: secrets, transport: modelTransport)
            let result = await tester.listModels(for: entry)
            await chatGPT.load()
            return result
        }
        return await editing.models(for: entry, key: key)
    }
}
