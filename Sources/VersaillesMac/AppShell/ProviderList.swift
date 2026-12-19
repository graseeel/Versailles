import SwiftUI
import VersaillesCore
import VersaillesRuntime

struct ProviderList: View {
    let model: ShellModel
    @State private var expanded: Int? = 0

    var body: some View {
        HStack {
            Text("Maior prioridade tem preferência.").foregroundStyle(.secondary)
            Spacer()
            Menu("Adicionar provedor") {
                ForEach(model.remainingPresets, id: \.id) { entry in
                    Button(entry.displayName ?? entry.type.defaultDisplayName) {
                        model.perform {
                            try await model.save(entry)
                            expanded = model.configuration.providers.count - 1
                        }
                    }
                }
            }.fixedSize().disabled(model.remainingPresets.isEmpty)
        }
        Text("Provedores de decisão e geração podem receber seu comando, textos e imagens da tela. O teste verifica a configuração local, sem consultar a API.")
            .font(.callout).foregroundStyle(Color.action)
        if model.state.currentStep == .completed {
            Toggle("Usar apenas o FastPath para decidir", isOn: Binding(
                get: { model.state.fastPathOnlyMode },
                set: { local in model.perform { try await model.flow.setFastPathOnlyMode(local) } }
            )).disabled(model.state.fastPathOnlyMode && !model.state.configuredDecisionKeyPresent)
            Text("A escolha de transcrição e voz é independente.").font(.caption).foregroundStyle(.secondary)
        }
        ForEach(Array(model.configuration.providers.enumerated()), id: \.offset) { index, entry in
            DisclosureGroup(isExpanded: Binding(get: { expanded == index }, set: { expanded = $0 ? index : nil })) {
                if expanded == index {
                    ProviderEditor(model: model, original: entry, draft: entry).id(entry)
                }
            } label: {
                HStack {
                    Text(entry.displayName ?? entry.type.defaultDisplayName).bold()
                    Text(entry.model).lineLimit(1).foregroundStyle(.secondary)
                    Spacer()
                    if !entry.enabled {
                        Text("Desativado")
                    } else if let issue = model.issues.first(where: { $0.providerID == entry.id }) {
                        Text(issue.kind == .missingSecret ? "Falta a chave" : "Indisponível").foregroundStyle(.orange)
                    } else {
                        Text("Prioridade \(entry.priority)").foregroundStyle(Color.action)
                    }
                }
            }.dobraSurface()
        }
    }
}

private struct ProviderEditor: View {
    let model: ShellModel
    let original: ConfiguredProvider
    @State var draft: ConfiguredProvider
    @State private var key = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Toggle("Ativo", isOn: $draft.enabled)
                Spacer()
                Stepper("Prioridade \(draft.priority)", value: $draft.priority, in: 0...1000)
            }
            if let url = draft.baseURL {
                Text(url.absoluteString).font(.caption).foregroundStyle(.secondary)
            }
            if draft.secretRef != nil {
                SecureField("Nova chave de API", text: $key)
                    .textFieldStyle(.roundedBorder)
                    .privacySensitive()
                Text("A chave fica nas Chaves do macOS. Deixe em branco para manter a atual.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Salvar") { submit(test: false) }
                if draft.effectiveKind == .decision || draft.effectiveKind == .generator {
                    Button(OnboardingStrings.testConnectionLabel(locale: model.state.locale)) { submit(test: true) }
                        .disabled(!draft.enabled)
                    if !key.isEmpty || original != draft {
                        Text("O teste salva as alterações.").font(.caption)
                    }
                }
            }
        }.padding(.top, 10).onDisappear { key = "" }
    }

    private func submit(test: Bool) {
        let secret = key.isEmpty ? nil : Secret(key)
        key = ""
        let entry = draft
        model.perform {
            if secret != nil || entry != original { try await model.save(entry, key: secret) }
            if test { await model.test(entry) }
        }
    }
}
