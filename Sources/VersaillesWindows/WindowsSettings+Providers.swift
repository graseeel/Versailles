import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// What the Providers page remembers.
struct ProviderPageState {
    /// The provider as it is saved, and as the person left the fields. `draft` is nil while they are the same.
    var saved = WindowsProviderForm(), draft: WindowsProviderForm?
    var isUnreadable = false, hasSavedKey = false
    /// What the last save or test said, until something changes.
    var result: SettingsLine?
    var test: Task<Void, Never>?
    var form: WindowsProviderForm { draft ?? saved }
}

/// Providers: who understands the request and writes the answers.
extension WindowsSettings {
    func takeProviders(_ id: String, _ value: String) async -> Taken {
        switch id {
        case "provider.type": await edit { $0.choose(value) }
        case "provider.model": await edit { $0.model = value }
        case "provider.key": await edit { $0.key = value.trimmingCharacters(in: .whitespacesAndNewlines) }
        case "provider.address": await edit { $0.address = value }
        case "provider.decides": await edit { $0.decides = value == "1" }
        case "provider.save": await save()
        default: return .elsewhere
        }
        return .shown
    }

    /// The provider that the voice over the internet takes its address and its key from.
    var lender: ConfiguredProvider? { provider.saved.saved }

    /// What was typed and not saved ends with the window.
    func closeProviders() async { await edit { $0 = provider.saved } }

    func readProvider() async {
        let configuration = try? store.loadIfPresent() ?? ProvidersConfiguration()
        provider.isUnreadable = configuration == nil
        provider.saved = WindowsProviderForm(configuration ?? ProvidersConfiguration())
        hearing.online = configuration.flatMap(WindowsProviderForm.speech)
        // Once another provider takes its place, nothing else says which server its key is for. The one of this page has the last word.
        for entry in (configuration?.providers ?? []) + [provider.saved.saved].compactMap({ $0 }) {
            if let ref = entry.secretRef { defaults.set(entry.baseURL?.absoluteString ?? "", forKey: Self.addressKey(ref)) }
        }
        await lookForKey()
    }

    /// Of the provider that is chosen, not only of the saved one.
    private func lookForKey() async { provider.hasSavedKey = await hasKey(provider.form, in: (try? store.load()) ?? ProvidersConfiguration()) }

    /// One is saved that may go to the address of these fields.
    private func hasKey(_ form: WindowsProviderForm, in configuration: ProvidersConfiguration) async -> Bool {
        guard let ref = form.secretRef(in: configuration),
              form.mayUse(ref, in: configuration, typedFor: defaults.string(forKey: Self.addressKey(ref))) else { return false }
        return (try? await secrets.secret(for: ref)) ?? nil != nil
    }

    /// Where the address a key was typed for is kept.
    private static func addressKey(_ ref: SecretRef) -> String { "Versailles.keyAddress.\(ref.name)" }

    private func edit(_ change: (inout WindowsProviderForm) -> Void) async {
        var form = provider.form
        change(&form)
        provider.draft = form == provider.saved ? nil : form
        // A test of what the fields no longer say is about something else.
        provider.test?.cancel()
        (provider.test, provider.result) = (nil, nil)
        await lookForKey()
    }

    /// All of it or nothing, and then the test.
    private func save() async {
        guard provider.test == nil else { return }
        guard let before = try? store.loadIfPresent() ?? ProvidersConfiguration() else { return provider.isUnreadable = true }
        let form = provider.form, ref = form.secretRef(in: before)
        do {
            let after = try form.apply(to: before, hasKey: await hasKey(form, in: before))
            if form.kind.entry.type == .claudeCodeSubscription, !(await outside.acceptsClaudeRisk()) {
                return refuse("Sem aceitar o risco, nada foi salvo.", "Without accepting the risk, nothing was saved.")
            }
            try store.save(after)
            if let ref, !form.key.isEmpty {
                do { try await secrets.setSecret(Secret(form.key), for: ref) } catch {
                    try store.save(before)
                    return refuse("O Windows não guardou a chave, e nada foi alterado.", "Windows did not store the key, and nothing was changed.")
                }
            }
        } catch WindowsProviderForm.Problem.noModel {
            return refuse("Escolha ou digite o modelo antes de salvar.", "Choose or enter the model before saving.")
        } catch WindowsProviderForm.Problem.model {
            return provider.result = .status(.bad, badModel)
        } catch WindowsProviderForm.Problem.address {
            return refuse("Endereço não aceito. Use https://, sem espaços. http:// só vale para este computador.",
                          "Address not accepted. Use https://, without spaces. http:// only works for this computer.")
        } catch {
            return provider.result = .status(.bad, notSaved)
        }
        provider.draft = nil
        await readProvider()
        _ = outside.sessionPartsChanged()
        guard let entry = provider.saved.saved else { return }
        provider.result = .status(.plain, text("Testando…", "Testing…"))
        provider.test = Task {
            let report = await outside.test(entry)
            guard !Task.isCancelled else { return }
            (provider.test, provider.result) = (nil, .status(report.isSuccess ? .ok : .bad, report.messagePtBR))
            showChanges()
        }
    }

    private func refuse(_ portuguese: String, _ english: String) { provider.result = .status(.bad, text(portuguese, english)) }
    var notSaved: String {
        text("Não deu para salvar. Veja se há espaço no disco e tente de novo.", "Could not save. Check the space on the disk and try again.")
    }
    var badModel: String {
        text("Esse nome de modelo não é aceito. Use letras, números e . _ : / @ + -, sem espaços.",
             "That model name is not accepted. Use letters, numbers and . _ : / @ + -, without spaces.")
    }

    private var providerStatus: SettingsLine {
        if provider.isUnreadable {
            let file = store.fileURL.path.replacingOccurrences(of: "/", with: "\\")
            return .status(.bad, text("Não deu para ler os provedores salvos, então nada muda. O arquivo é \(file)",
                                      "The saved providers could not be read, so nothing changes. The file is \(file)"))
        }
        return provider.result ?? .status(.plain, provider.draft == nil ? "" : text("Ainda não salvo", "Not saved yet"))
    }

    var providersPage: [SettingsLine] {
        let form = provider.form, kind = form.kind
        var lines: [SettingsLine] = [
            .page(.providers, title: text("Provedores", "Providers"),
                  detail: text("Quem entende o pedido e escreve as respostas. Pode receber seu comando, textos e imagens da tela.",
                               "Who understands the request and writes the answers. It may get your command, texts and images of the screen.")),
        ]
        if welcome {
            lines.append(.note(text("Boas-vindas ao Versailles! Escolha seu provedor, cole a chave e clique em Salvar e testar. Depois, veja o atalho na seção Atalho.",
                                    "Welcome to Versailles! Choose your provider, paste the key and click Save and test. Then see your shortcut in the Shortcut section.")))
        }
        lines += [
            .group(text("Seu provedor", "Your provider")),
            .row(text("Provedor", "Provider")),
            .list("provider.type", value: form.label, width: 318, form.choices.map { .init(value: $0.label, title: text($0.portuguese, $0.english)) }),
            .row(text("Modelo", "Model")),
            .text("provider.model", value: form.model, width: 318, hint: text("Nome do modelo", "Model name")),
        ]
        if kind.hasKey {
            lines += [
                .row(text("Chave de API", "API key"), text("Fica guardada no Gerenciador de Credenciais do Windows.", "Kept in the Windows Credential Manager.")),
                .secret("provider.key", typed: !form.key.isEmpty,
                        hint: provider.hasSavedKey ? text("Chave salva. Deixe em branco para manter.", "Key saved. Leave blank to keep it.") : ""),
            ]
        }
        if kind.hasAddress {
            lines += [
                .row(text("Endereço da API", "API address")),
                .text("provider.address", value: form.address, width: 318, hint: kind.label == "openAICompatible" ? "https://" : text("Endereço padrão", "Default address")),
            ]
        }
        if form.service != nil {
            lines += [
                .row(text("Usar a mesma chave para decidir", "Use the same key to decide"),
                     text("Decidir é escolher o que fazer na tela.", "Deciding is choosing what to do on the screen.")),
                .toggle("provider.decides", form.decides),
            ]
        }
        return lines + [.row(""), providerStatus, .button("provider.save", text("Salvar e testar", "Save and test"), .main)]
    }
}
