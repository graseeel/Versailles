import SwiftUI
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

enum NewProvider: String, CaseIterable {
    case chatGPT, claudeCode, openCode, quebraGalho, quebraGalhoAnthropic, openAI, anthropic

    var title: String {
        switch self {
        case .chatGPT: appText("ChatGPT (seu plano)", "ChatGPT (your plan)")
        case .claudeCode: appText("Claude (sua assinatura)", "Claude (your subscription)")
        case .openCode: "OpenCode"
        case .quebraGalho: "QuebraGalho"
        case .quebraGalhoAnthropic: appText("QuebraGalho (formato Anthropic)", "QuebraGalho (Anthropic format)")
        case .openAI: appText("Compatível com OpenAI", "OpenAI Compatible")
        case .anthropic: appText("Compatível com Anthropic", "Anthropic Compatible")
        }
    }

    var preset: ConfiguredProvider? {
        switch self {
        case .chatGPT: .chatGPTSubscription()
        case .claudeCode: .claudeCodeSubscription()
        case .openCode: .openCode()
        case .quebraGalho: .quebraGalho()
        case .quebraGalhoAnthropic: .quebraGalhoAnthropic()
        default: nil
        }
    }

    /// Set when one key of this provider both decides and writes.
    var sharedKeyService: SharedKeyService? {
        switch self {
        case .openCode: .openCode
        case .quebraGalho: .quebraGalho
        default: nil
        }
    }
}

struct NewProviderEditor: View {
    let model: ShellModel
    let kind: NewProvider
    let done: (VersaillesProviders.ProviderID?) -> Void
    /// What the service can still be turned on for, as it was when the form opened.
    @State private var uses: [SharedKeyService.Use]
    @State private var title = ""
    @State private var address = ""
    @State private var key = ""
    @State private var selected = ""

    init(model: ShellModel, kind: NewProvider, done: @escaping (VersaillesProviders.ProviderID?) -> Void) {
        self.model = model
        self.kind = kind
        self.done = done
        _uses = State(initialValue: kind.sharedKeyService.map(model.configuration.missingUses) ?? [])
    }

    var body: some View {
        if kind == .claudeCode {
            ClaudeCodeEditor(model: model, entry: nil, done: done)
        } else if let service = kind.sharedKeyService, !uses.isEmpty {
            SharedKeyEditor(model: model, service: service, uses: uses) { done(nil) }
        } else {
            standardEditor
        }
    }

    private var standardEditor: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(kind.title).font(.headline)
                Spacer()
                Button(kind == .chatGPT ? appText("Voltar", "Back") : appText("Cancelar", "Cancel")) { done(nil) }
            }
            if kind == .chatGPT {
                ChatGPTSignInControl(model: model.chatGPT)
            } else {
                if let endpoint = kind.preset?.baseURL?.absoluteString {
                    Text(verbatim: endpoint).foregroundStyle(Color.setupSecondary)
                } else {
                    TextField(appText("Nome do provedor", "Provider name"), text: $title)
                    TextField(appText("Endereço da API", "API address"), text: $address)
                }
                SecureField(appText("Chave de API", "API key"), text: $key).privacySensitive().onSubmit(save)
                Text(appText("Ao listar modelos, a chave é enviada ao endereço acima. Confira o endereço antes de continuar.", "Listing models sends the key to the address above. Check the address before you continue."))
                    .font(.caption).foregroundStyle(Color.setupSecondary)
                if let preset = kind.preset { ProviderKeyLink(entry: preset) }
            }
            ProviderModelField(model: model, name: $selected, canList: true,
                               listingEnabled: kind != .chatGPT || model.chatGPT.isConnected) {
                (try entry(listing: true), draftKey)
            }.id(kind == .chatGPT ? String(model.chatGPT.isConnected) : address + "|" + title)
            Button(appText("Salvar provedor", "Save Provider"), action: save)
                .buttonStyle(SetupButtonStyle(prominent: kind != .chatGPT || model.chatGPT.isConnected))
                .disabled(selected.isEmpty)
        }
        .dobraSurface().onAppear { if selected.isEmpty { selected = kind.preset?.model ?? "" } }.onDisappear { key = "" }
    }

    private var draftKey: Secret? {
        kind == .chatGPT || key.isEmpty ? nil : Secret(key)
    }

    private func save() {
        guard model.ready, !model.busy else { return }
        guard !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            model.notice = appText("Escolha ou digite o modelo antes de salvar.", "Choose or enter the model before saving.")
            return
        }
        let secret = draftKey
        if secret != nil && key.trimmingCharacters(in: .whitespacesAndNewlines).count < OnboardingFlow.minimumAPIKeyLength {
            model.notice = appText("A chave é curta demais. Confira e tente novamente.", "The key is too short. Check it and try again.")
            return
        }
        do {
            let provider = try entry(listing: false)
            key = ""
            model.perform {
                try await model.save(provider, key: secret)
                done(provider.id)
            }
        } catch { model.notice = appText("Confira o nome, o endereço e o modelo do provedor.", "Check the provider's name, address, and model.") }
    }

    private func entry(listing: Bool) throws -> ConfiguredProvider {
        try model.newProvider(kind, title: title, address: address,
                              name: listing && selected.isEmpty ? "models" : selected)
    }
}

@MainActor @Observable
final class ModelListing {
    struct Catalog: Identifiable {
        let id = UUID()
        let names: [String]

        func matching(_ search: String) -> [String] {
            let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
            return query.isEmpty ? names : names.filter { $0.localizedStandardContains(query) }
        }
    }

    var catalog: Catalog?
    private(set) var error: String?
    private var request: Task<Void, Never>?
    var loading: Bool { request != nil }

    func load(model: ShellModel, draft: () throws -> (ConfiguredProvider, Secret?)) {
        guard model.ready, !model.busy, !loading else { return }
        error = nil
        do {
            let (entry, key) = try draft()
            request = Task {
                let names = await model.availableModels(entry, key: key)
                guard !Task.isCancelled else { return }
                request = nil
                if names.isEmpty { error = model.notice }
                else { catalog = Catalog(names: names) }
            }
        } catch {
            self.error = appText("Confira o nome e o endereço do provedor antes de listar os modelos.", "Check the provider's name and address before listing models.")
            model.notice = self.error
        }
    }

    func cancel() {
        request?.cancel()
        request = nil
        catalog = nil
    }
}

struct ProviderModelField: View {
    let model: ShellModel
    @Binding var name: String
    let canList: Bool
    var listingEnabled = true
    var providerID: ProviderID?
    @State var listing = ModelListing()
    let draft: () throws -> (ConfiguredProvider, Secret?)

    var body: some View {
        @Bindable var state = listing
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField(appText("Modelo", "Model"), text: $name)
                if canList {
                    Button {
                        listing.load(model: model, draft: draft)
                    } label: {
                        Label(appText("Listar modelos", "List Models"), systemImage: "list.bullet").labelStyle(DobraLabel())
                            .opacity(listing.loading ? 0 : 1)
                    }
                    .buttonStyle(SetupButtonStyle()).fixedSize()
                    .disabled(!listingEnabled || listing.loading || model.busy)
                    .accessibilityLabel(listing.loading ? appText("Carregando…", "Loading…") : appText("Listar modelos", "List Models"))
                    .overlay {
                        if listing.loading {
                            HStack(spacing: 7) {
                                MareProgress()
                                Text(appText("Carregando…", "Loading…")).font(.system(size: 13, weight: .medium))
                            }
                            .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    // The presentation carries its data. A boolean alone can capture the empty first render.
                    .popover(item: $state.catalog) { catalog in
                        ModelPicker(catalog: catalog, selected: name) { choice in
                            guard listing.catalog?.id == catalog.id else { return }
                            listing.catalog = nil
                            name = choice
                        }
                    }
                }
            }
            if let error = listingError {
                SetupWarning(message: error)
            }
        }.onDisappear { listing.cancel() }
    }

    private var listingError: String? {
        if let providerID { return model.modelListErrors[providerID] }
        return listing.error
    }
}
