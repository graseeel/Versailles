import SwiftUI
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

@MainActor @Observable
final class ProviderSelection {
    var group: ProviderFunctionGroup = .decision
    var editing: ProviderID?
    var custom: NewProvider?
    var isEditing: Bool { editing != nil || custom != nil }

    func open(_ entry: ConfiguredProvider) {
        group = entry.functionGroup
        editing = entry.id
        custom = nil
    }
}

struct ProviderList: View {
    let model: ShellModel
    @Bindable var selection: ProviderSelection
    let onboarding: Bool
    @State private var adding = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var sections: [ProviderGroupSection] { model.providerSections }

    var body: some View {
        HStack {
            SetupTabs(options: sections.map { ($0.group, $0.title) }, selection: $selection.group)
            Spacer()
            Button { adding = true } label: {
                AzougueIcon(systemName: "plus").font(.system(size: 17)).frame(height: 36)
            }.accessibilityLabel("Adicionar provedor").help("Adicionar provedor").fixedSize().popover(isPresented: $adding) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.newProviderChoices, id: \.self) { kind in
                        Button(kind.rawValue) {
                            adding = false
                            selection.group = .text
                            selection.editing = nil
                            selection.custom = kind
                        }
                    }
                    ForEach(model.remainingPresets, id: \.id) { entry in
                        Button(entry.displayName ?? entry.type.defaultDisplayName) {
                            adding = false
                            model.perform {
                                try await model.save(entry)
                                selection.open(entry)
                            }
                        }
                    }
                }.padding().buttonStyle(SetupButtonStyle())
            }
        }
        .onChange(of: selection.group) { _, new in
            if new != .text { selection.custom = nil }
            if let editing = selection.editing, !sections.contains(where: {
                $0.group == new && $0.entries.contains(where: { $0.provider.id == editing })
            }) { selection.editing = nil }
        }
        if let section = sections.first(where: { $0.group == selection.group }) {
            Text(section.explanation).font(.callout).foregroundStyle(.secondary)
            if model.state.currentStep == .completed && selection.group == .decision {
                Toggle("Usar apenas o FastPath para decidir", isOn: Binding(
                    get: { model.state.fastPathOnlyMode },
                    set: { local in model.perform { try await model.flow.setFastPathOnlyMode(local) } }
                )).disabled(model.state.fastPathOnlyMode && !model.state.configuredDecisionKeyPresent)
                Text("A escolha de transcrição e voz é independente.").font(.caption).foregroundStyle(.secondary)
            }
            if let custom = selection.custom {
                NewProviderEditor(model: model, kind: custom) { id in
                    selection.custom = nil
                    selection.editing = id
                }.id(custom)
            } else if let editing = selection.editing, let entry = section.entries.first(where: { $0.provider.id == editing }) {
                ProviderEditor(model: model, draft: ProviderDraft(entry.provider)) {
                    selection.editing = nil
                }.id(entry.provider)
            } else {
                VStack(spacing: 0) {
                    ForEach(section.entries, id: \.provider.id) { item in
                        ProviderRow(model: model, item: item, count: section.entries.count) {
                            selection.open(item.provider)
                        }
                        Divider()
                    }
                }
                .animation(reduced ? nil : .spring(response: 0.32, dampingFraction: 0.84),
                           value: section.entries.map(\.provider.id))
                if section.entries.count > 1 {
                    Text("Arraste pela alça ou use as setas para ordenar as reservas.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !onboarding {
                Text("Provedores de decisão e geração podem receber seu comando, textos e imagens da tela.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

struct ProviderBadge: View {
    let model: ShellModel
    let entry: ConfiguredProvider
    @Environment(\.colorScheme) private var scheme

    private var status: ProviderConnectionStatus {
        model.connectionStatuses[entry.id] ?? ProviderConnectionStatus(providerID: entry.id, state: .keySaved)
    }

    private var placeholder: String? {
        guard entry.enabled else { return "Desativado" }
        let subscription = entry.type == .chatGPTSubscription
        if subscription, model.chatGPT.phase == .waiting { return "Aguardando login…" }
        if let issue = model.issues.first(where: { $0.providerID == entry.id }) {
            guard issue.kind == .missingSecret else { return "Indisponível" }
            return subscription ? "Entre com o ChatGPT" : "Falta a chave"
        }
        if subscription && !model.chatGPT.isConnected {
            return model.chatGPT.phase == .loading ? "Verificando conta…" : "Entre com o ChatGPT"
        }
        return status.state == .keySaved && entry.secretRef == nil ? "Ainda não testado" : nil
    }

    var label: String {
        if let placeholder { return placeholder }
        let account: ChatGPTAccountState
        if entry.type == .chatGPTSubscription, case let .connected(email) = model.chatGPT.phase {
            account = .connected(email: email)
        } else if entry.type == .chatGPTSubscription, case let .signedOut(lastEmail) = model.chatGPT.phase {
            account = .signedOut(lastEmail: lastEmail)
        } else {
            account = .signedOut(lastEmail: nil)
        }
        return status.labelPtBR(for: entry, account: account)
    }

    var body: some View {
        let subscription = entry.type == .chatGPTSubscription
        Group {
            if let placeholder {
                Text(placeholder).foregroundStyle(entry.enabled ? Color.primary : .secondary)
            } else {
                let detail = status.detailPtBR(for: entry)
                badge(status).help(subscription ? [label, detail].compactMap { $0 }.joined(separator: "\n") : detail ?? label)
            }
        }
        .font(.callout.weight(.medium))
        .lineLimit(1)
        .truncationMode(.middle)
        .fixedSize(horizontal: !subscription, vertical: true)
        .privacySensitive(subscription)
    }

    @ViewBuilder private func badge(_ status: ProviderConnectionStatus) -> some View {
        switch status.state {
        case .keySaved:
            Label(label, systemImage: entry.type == .chatGPTSubscription ? "person.crop.circle" : "key.fill").labelStyle(AzougueLabel())
                .foregroundStyle(Color(dobra: scheme == .dark ? 0xffe0ad : 0x644524))
        case .verified:
            Label(label, systemImage: "checkmark.circle.fill").labelStyle(AzougueLabel())
                .foregroundStyle(Color(dobra: scheme == .dark ? 0x63e4a4 : 0x087542))
        case .failed:
            Label(label, systemImage: "exclamationmark.triangle.fill").labelStyle(AzougueLabel())
                .foregroundStyle(Color(dobra: scheme == .dark ? 0xffb469 : 0xb24b00))
        }
    }
}

private struct ProviderRow: View {
    let model: ShellModel
    let item: ProviderOrderEntry
    let count: Int
    let edit: () -> Void
    @GestureState private var offset = CGFloat.zero
    @Environment(\.accessibilityReduceMotion) private var reduced
    private let height: CGFloat = 65

    private func move(_ distance: Int) {
        let target = min(count - 1, max(0, item.indexInGroup + distance))
        guard target != item.indexInGroup else { return }
        model.perform { try await model.moveProvider(item.provider.id, to: target) }
    }

    var body: some View {
        let entry = item.provider
        let name = entry.displayName ?? entry.type.defaultDisplayName
        let listingError = model.modelListErrors[entry.id]
        let connectionError = entry.enabled ? model.connectionError(for: entry.id) : nil
        let showAccountBelow = entry.type == .chatGPTSubscription && listingError == nil && connectionError == nil
        HStack(spacing: 12) {
            if count > 1 {
                VStack(spacing: 3) {
                    ForEach(0..<3) { _ in
                        HStack(spacing: 3) { Circle().frame(width: 3); Circle().frame(width: 3) }
                            .frame(height: 3)
                    }
                }
                    .foregroundStyle(.secondary).frame(width: 28, height: 40).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 4)
                        .updating($offset) { value, state, _ in state = value.translation.height }
                        .onEnded { value in move(Int((value.translation.height / height).rounded())) })
                    .focusable()
                    .onKeyPress(.upArrow) { move(-1); return .handled }
                    .onKeyPress(.downArrow) { move(1); return .handled }
                    .accessibilityLabel("Ordenar " + name)
                    .accessibilityValue("Posição \(item.indexInGroup + 1) de \(count)")
                    .accessibilityAdjustableAction { direction in move(direction == .increment ? 1 : -1) }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(name).font(.headline).lineLimit(1).help(name)
                        Text((item.isPrimary ? "Principal" : "Reserva \(item.indexInGroup)") + " · " + entry.model)
                            .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if !showAccountBelow {
                        ProviderBadge(model: model, entry: entry)
                            .frame(maxWidth: entry.type == .chatGPTSubscription ? 135 : nil, alignment: .trailing)
                    }
                    Button("Configurar", action: edit).fixedSize().accessibilityLabel("Configurar " + name)
                }
                if showAccountBelow {
                    ProviderBadge(model: model, entry: entry)
                } else if let error = listingError {
                    SetupWarning(message: error, compact: true)
                } else if let error = connectionError {
                    Text(verbatim: error).font(.caption).lineLimit(1).help(error)
                }
            }
        }
        .frame(height: height)
        .background {
            if offset != 0 { RoundedRectangle(cornerRadius: 16).fill(Color(nsColor: .windowBackgroundColor)) }
        }
        .offset(y: reduced ? 0 : offset).zIndex(offset == 0 ? 0 : 1)
    }
}

private struct ProviderEditor: View {
    let model: ShellModel
    @State var draft: ProviderDraft
    let done: () -> Void

    var body: some View {
        @Bindable var fields = draft
        let entry = draft.entry
        let canConnect = entry.type != .chatGPTSubscription || model.chatGPT.isConnected
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(action: done) { Label("Lista", systemImage: "arrow.left").labelStyle(AzougueLabel()) }
                Text(entry.displayName ?? entry.type.defaultDisplayName).font(.headline)
                Spacer()
                Toggle("Ativo", isOn: $fields.entry.enabled)
            }
            if fields.key.isEmpty && entry == fields.original {
                if entry.type != .chatGPTSubscription {
                    ProviderBadge(model: model, entry: entry)
                }
                if entry.enabled, let error = model.connectionError(for: entry.id) {
                    Text(verbatim: error).font(.callout).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            if entry.type == .chatGPTSubscription {
                ChatGPTSignInControl(model: model.chatGPT)
            } else {
                if let url = entry.baseURL {
                    Text(verbatim: url.absoluteString).font(.caption).foregroundStyle(.secondary)
                }
                if entry.secretRef != nil {
                    SecureField("Nova chave de API", text: $fields.key).privacySensitive()
                        .onSubmit { submit(.save) }
                    Text("A chave fica nas Chaves do macOS. Deixe em branco para manter a atual.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ProviderModelField(model: model, name: $fields.entry.model, canList: entry.type != .jev && entry.type != .apple,
                               listingEnabled: canConnect, providerID: entry.id) {
                (fields.entry, draft.draftKey)
            }
            HStack {
                Button("Salvar") { submit(.save) }.buttonStyle(SetupButtonStyle(prominent: true))
                Button(entry.type == .jev ? "Testar localmente" : OnboardingStrings.testConnectionLabel(locale: model.state.locale)) {
                    submit(.test)
                }.disabled(!entry.enabled || !canConnect)
                if !fields.key.isEmpty || fields.original != entry { Text("O teste salva as alterações.").font(.caption) }
            }
            if entry.type == .jev {
                Button(ProviderConnectionTester.realCallActionTitlePtBR()) { submit(.paidJev) }
                    .disabled(!entry.enabled)
            }
        }.dobraSurface().onDisappear { draft.key = "" }
    }

    private func submit(_ operation: ProviderDraft.Operation) {
        draft.submit(operation, model: model, done: done)
    }
}

@MainActor @Observable
final class ProviderDraft {
    enum Operation { case save, test, paidJev }

    let original: ConfiguredProvider
    var entry: ConfiguredProvider
    var key = ""

    init(_ entry: ConfiguredProvider) {
        original = entry
        self.entry = entry
    }

    var draftKey: Secret? {
        entry.type == .chatGPTSubscription || key.isEmpty ? nil : Secret(key)
    }

    func submit(_ operation: Operation, model: ShellModel, done: @escaping () -> Void) {
        guard model.ready, !model.busy else { return }
        let secret = draftKey
        if secret != nil && key.trimmingCharacters(in: .whitespacesAndNewlines).count < OnboardingFlow.minimumAPIKeyLength {
            model.notice = "A chave é curta demais. Confira e tente novamente."
            return
        }
        key = ""
        let entry = self.entry
        let changed = entry != original
        model.perform {
            if operation == .save || secret != nil || changed { try await model.save(entry, key: secret) }
            switch operation {
            case .save: done()
            case .test: await model.checkProvider(entry)
            case .paidJev: await model.checkJevWithRealCall(entry)
            }
        }
    }
}
