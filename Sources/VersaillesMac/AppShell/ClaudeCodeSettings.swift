import SwiftUI
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

extension ShellModel {
    var claudeEntry: ConfiguredProvider? {
        configuration.providers.first { $0.type == .claudeCodeSubscription }
    }

    func refreshClaudeState() async {
        claudeState = nil
        let state = await claudeCode.state()
        guard !Task.isCancelled else { return }
        claudeState = state
    }

    func saveClaude(model: String, enabled: Bool, acceptingRisk: Bool = false) async throws {
        guard !enabled || acceptingRisk || claudeCode.consent.isAccepted else {
            throw VersaillesError.invalidInput("Claude subscription requires consent")
        }
        let proposed = try claudeCode.choosingModel(model, in: configuration)
        guard var entry = proposed.providers.first(where: { $0.type == .claudeCodeSubscription }) else {
            throw VersaillesError.invalidInput("Missing Claude subscription")
        }
        entry.enabled = enabled
        try await save(entry)
        if !enabled {
            await claudeCode.revokeRisk()
            claudeState = .riskNotAccepted
        } else if acceptingRisk {
            claudeCode.acceptRisk()
            claudeState = nil
        }
        notice = SpokenMessages.isPortuguese() ? "Ajustes do provedor salvos." : "Provider settings saved."
    }
}

enum ClaudeCodeLabels {
    static func model(_ name: String) -> String {
        switch name {
        case ConfiguredProvider.defaultClaudeCodeModel: "Haiku 5.5"
        case "sonnet": "Sonnet 5.5"
        case "opus": "Opus 5.5"
        default: name
        }
    }

    static func status(_ state: ClaudeCodeSubscriptionModel.State?, portuguese pt: Bool) -> String {
        switch state {
        case .riskNotAccepted: pt ? "Aceite pendente" : "Consent required"
        case .notInstalled: pt ? "Não instalado" : "Not installed"
        case .notSignedIn: pt ? "Não conectado" : "Signed out"
        case .ready: pt ? "Pronto" : "Ready"
        case nil: pt ? "Verificando…" : "Checking…"
        }
    }
}

struct ClaudeCodeNoticeSheet: View {
    let cancel: () -> Void
    let accept: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(ClaudeCodeRiskNotice.title(), systemImage: "exclamationmark.triangle.fill")
                .labelStyle(DobraLabel()).font(.title3.bold())
            Text(ClaudeCodeRiskNotice.body())
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(ClaudeCodeRiskNotice.cancelButton(), action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(ClaudeCodeRiskNotice.acceptButton(), action: accept)
                    .buttonStyle(SetupButtonStyle(prominent: true))
            }
        }
        .buttonStyle(SetupButtonStyle())
        .padding(24).frame(width: 464)
    }
}

struct ClaudeCodeEditor: View {
    let model: ShellModel
    let entry: ConfiguredProvider?
    let done: (ProviderID?) -> Void
    @State private var showingNotice = false
    @State private var testing = false
    @State private var result: ClaudeCodeSubscriptionModel.TestResult?
    @Environment(\.colorScheme) private var scheme

    private var pt: Bool { SpokenMessages.isPortuguese() }
    private var active: Bool { entry?.enabled == true && model.claudeState != .riskNotAccepted }
    private var selected: String { entry?.model ?? ConfiguredProvider.defaultClaudeCodeModel }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button(action: { done(nil) }) { Label(pt ? "Lista" : "List", systemImage: "arrow.left").labelStyle(DobraLabel()) }
                Text(NewProvider.claudeCode.title).font(.headline)
                Spacer()
                Toggle(pt ? "Ativo" : "Enabled", isOn: Binding(get: { active }, set: { on in
                    if on { showingNotice = true }
                    else { save(enabled: false) }
                })).disabled(testing)
            }
            if active {
                connection
            } else {
                SetupWarning(message: ClaudeCodeSubscriptionModel.message(for: .riskNotAccepted) ?? "")
                Button(pt ? "Ver aviso" : "View notice") { showingNotice = true }
            }
            SetupTabs(options: ClaudeCodeSubscriptionModel.suggestedModels.map { ($0, ClaudeCodeLabels.model($0)) },
                      selection: Binding(get: { selected }, set: { save(enabled: true, name: $0) }))
                .accessibilityLabel(pt ? "Modelo" : "Model")
                .disabled(!active || testing)
            if active {
                HStack {
                    Button(OnboardingStrings.testConnectionLabel(locale: pt ? .ptBR : .en)) { testing = true }
                        .buttonStyle(SetupButtonStyle(prominent: true))
                        .disabled(testing || model.claudeState == nil)
                    Spacer()
                    Button(pt ? "Ver aviso de novo" : "View notice again") { showingNotice = true }
                        .font(.callout).buttonStyle(.plain).foregroundStyle(Color.setupAccent)
                }
                Text(pt ? "O teste usa o limite do seu plano." : "The test counts toward your plan’s usage limit.")
                    .font(.caption).foregroundStyle(Color.setupSecondary)
            }
        }
        .dobraSurface()
        .onAppear { if entry == nil { showingNotice = true } }
        .sheet(isPresented: $showingNotice) {
            ClaudeCodeNoticeSheet(cancel: {
                showingNotice = false
                if entry == nil { done(nil) }
            }) {
                showingNotice = false
                if !active { save(enabled: true, acceptingRisk: true) }
            }
        }
        .task(id: testing) {
            guard testing else { return }
            let response = await model.claudeCode.testConnection(model: selected)
            guard !Task.isCancelled else { return }
            let state = response.isSuccess ? ClaudeCodeSubscriptionModel.State.ready : await model.claudeCode.state()
            guard !Task.isCancelled else { return }
            model.claudeState = state
            result = response
            testing = false
        }
    }

    @ViewBuilder private var connection: some View {
        if testing || model.claudeState == nil {
            HStack {
                MareProgress().accessibilityHidden(true)
                Text(testing ? (pt ? "Testando conexão…" : "Testing connection…")
                     : ClaudeCodeLabels.status(nil, portuguese: pt))
            }
        } else if let result, !result.isSuccess {
            SetupWarning(message: result.message)
        } else if let state = model.claudeState, let message = ClaudeCodeSubscriptionModel.message(for: state) {
            SetupWarning(message: message)
        } else {
            Label(result?.message ?? ClaudeCodeLabels.status(.ready, portuguese: pt), systemImage: "checkmark.circle.fill")
                .labelStyle(DobraLabel()).font(.callout.weight(.medium))
                .foregroundStyle(Color(dobra: scheme == .dark ? 0x63e4a4 : 0x087542))
        }
    }

    private func save(enabled: Bool, name: String? = nil, acceptingRisk: Bool = false) {
        model.perform {
            try await model.saveClaude(model: name ?? selected, enabled: enabled, acceptingRisk: acceptingRisk)
            if entry == nil { done(model.claudeEntry?.id) }
            result = nil
        }
    }
}
