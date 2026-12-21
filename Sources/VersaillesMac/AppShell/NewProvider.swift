import SwiftUI
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

enum NewProvider: String, CaseIterable {
    case chatGPT = "ChatGPT (seu plano)"
    case claudeCode = "Claude (sua assinatura)"
    case quebraGalho = "QuebraGalho"
    case quebraGalhoAnthropic = "QuebraGalho (formato Anthropic)"
    case openAI = "Compatível com OpenAI"
    case anthropic = "Compatível com Anthropic"

    var title: String {
        self == .claudeCode && !SpokenMessages.isPortuguese() ? "Claude (your subscription)" : rawValue
    }

    var preset: ConfiguredProvider? {
        switch self {
        case .chatGPT: .chatGPTSubscription()
        case .claudeCode: .claudeCodeSubscription()
        case .quebraGalho: .quebraGalho()
        case .quebraGalhoAnthropic: .quebraGalhoAnthropic()
        default: nil
        }
    }
}

struct NewProviderEditor: View {
    let model: ShellModel
    let kind: NewProvider
    let done: (VersaillesProviders.ProviderID?) -> Void
    @State private var title = ""
    @State private var address = ""
    @State private var key = ""
    @State private var selected = ""

    var body: some View {
        if kind == .claudeCode {
            ClaudeCodeEditor(model: model, entry: nil, done: done)
        } else {
            standardEditor
        }
    }

    private var standardEditor: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(kind.rawValue).font(.headline)
                Spacer()
                Button(kind == .chatGPT ? "Voltar" : "Cancelar") { done(nil) }
            }
            if kind == .chatGPT {
                ChatGPTSignInControl(model: model.chatGPT)
            } else {
                if let endpoint = kind.preset?.baseURL?.absoluteString {
                    Text(verbatim: endpoint).foregroundStyle(.secondary)
                } else {
                    TextField("Nome do provedor", text: $title)
                    TextField("Endereço da API", text: $address)
                }
                SecureField("Chave de API", text: $key).privacySensitive().onSubmit(save)
                Text("Ao listar modelos, a chave é enviada ao endereço acima. Confira o endereço antes de continuar.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ProviderModelField(model: model, name: $selected, canList: true,
                               listingEnabled: kind != .chatGPT || model.chatGPT.isConnected) {
                (try entry(listing: true), draftKey)
            }.id(kind == .chatGPT ? String(model.chatGPT.isConnected) : address + "|" + title)
            Button("Salvar provedor", action: save)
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
            model.notice = "Escolha ou digite o modelo antes de salvar."
            return
        }
        let secret = draftKey
        if secret != nil && key.trimmingCharacters(in: .whitespacesAndNewlines).count < OnboardingFlow.minimumAPIKeyLength {
            model.notice = "A chave é curta demais. Confira e tente novamente."
            return
        }
        do {
            let provider = try entry(listing: false)
            key = ""
            model.perform {
                try await model.save(provider, key: secret)
                done(provider.id)
            }
        } catch { model.notice = "Confira o nome, o endereço e o modelo do provedor." }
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
            self.error = "Confira o nome e o endereço do provedor antes de listar os modelos."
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
                TextField("Modelo", text: $name)
                if canList {
                    Button {
                        listing.load(model: model, draft: draft)
                    } label: {
                        Label("Listar modelos", systemImage: "list.bullet").labelStyle(DobraLabel())
                            .opacity(listing.loading ? 0 : 1)
                    }
                    .buttonStyle(SetupButtonStyle()).fixedSize()
                    .disabled(!listingEnabled || listing.loading || model.busy)
                    .accessibilityLabel(listing.loading ? "Carregando…" : "Listar modelos")
                    .overlay {
                        if listing.loading {
                            HStack(spacing: 7) {
                                MareProgress()
                                Text("Carregando…").font(.system(size: 13, weight: .medium))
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
