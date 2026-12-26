import SwiftUI
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// The form of a shared key service (`SharedKeyForm`), as the window and the shell use it.
@Observable @MainActor
final class SharedKeyDraft {
    private(set) var form: SharedKeyForm
    var chosen: Set<SharedKeyService.Use> { get { form.chosen } set { form.chosen = newValue } }
    var names: [SharedKeyService.Use: String] { get { form.names } set { form.names = newValue } }
    var key: String { get { form.key } set { form.key = newValue } }
    var service: SharedKeyService { form.service }
    var uses: [SharedKeyService.Use] { form.uses }
    var ownKey: Bool { form.ownKey }
    var plan: OpenCodePlan { form.plan }
    var found: Bool { form.found }
    var needsKey: Bool { form.needsKey }
    var secret: Secret? { form.secret }
    var canSave: Bool { form.canSave }

    init(model: ShellModel, service: SharedKeyService, uses: [SharedKeyService.Use]) {
        form = SharedKeyForm(service, uses: uses, in: model.editing)
    }

    func entry(for use: SharedKeyService.Use, model: ShellModel) -> ConfiguredProvider { form.entry(for: use, in: model.editing) }

    func lookForSavedKey(model: ShellModel) async {
        if await form.hasSavedKey(in: model.editing) { form.savedKeyWasFound() }
    }

    func useAnotherKey(_ another: Bool) { form.useAnotherKey(another) }

    func choose(_ plan: OpenCodePlan) { form.choose(plan) }

    /// Proves the key at no cost, then sets the plan and the models by what the account has.
    func test(model: ShellModel) {
        guard service == .openCode, !tooShort(model) else { return }
        let secret = secret
        model.perform { [self] in
            let entry = entry(for: uses[0], model: model)
            let (report, account) = await model.editing.openCodeTester(for: entry, key: secret).checkOpenCodeKey(entry)
            if report.isSuccess { try await adopt(account, key: secret, model: model) }
            model.notice = report.messagePtBR
        }
    }

    func save(model: ShellModel, done: @escaping () -> Void) {
        guard model.ready, !model.busy, canSave, !tooShort(model) else { return }
        // The field keeps the key if a model is refused, and loses it if the form closes: from here on, this copy.
        let secret = secret
        model.perform { [self] in
            if form.hasToAsk(with: secret) {
                let entry = entry(for: uses[0], model: model)
                try await adopt(model.editing.openCodeTester(for: entry, key: secret).openCodeAccount(for: entry), key: secret, model: model)
            }
            try await model.save(uses.filter(chosen.contains).map { entry(for: $0, model: model) }, key: secret)
            done()
        }
    }

    private func adopt(_ account: ProviderConnectionTester.OpenCodeAccount?, key secret: Secret?, model: ShellModel) async throws {
        let typed = key
        form.take(account)
        if let models = await model.editing.openCodeModels(for: entry(for: uses[0], model: model), key: secret) {
            try form.take(models, in: model.editing)
        }
        form.asked(about: typed, found: account != nil)
    }

    private func tooShort(_ model: ShellModel) -> Bool {
        guard secret != nil, key.trimmingCharacters(in: .whitespacesAndNewlines).count < OnboardingFlow.minimumAPIKeyLength else { return false }
        model.notice = appText("A chave é curta demais. Confira e tente novamente.", "The key is too short. Check it and try again.")
        return true
    }
}

/// Adds a service whose one key decides and writes: the key once, and a model for each use.
struct SharedKeyEditor: View {
    let model: ShellModel
    let service: SharedKeyService
    let uses: [SharedKeyService.Use]
    let done: () -> Void
    @State private var draft: SharedKeyDraft

    init(model: ShellModel, service: SharedKeyService, uses: [SharedKeyService.Use], done: @escaping () -> Void) {
        self.init(model: model, draft: SharedKeyDraft(model: model, service: service, uses: uses), done: done)
    }

    init(model: ShellModel, draft: SharedKeyDraft, done: @escaping () -> Void) {
        self.model = model
        service = draft.service
        uses = draft.uses
        self.done = done
        _draft = State(initialValue: draft)
    }

    var body: some View {
        @Bindable var fields = draft
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(service.displayName).font(.headline)
                Spacer()
                Button(appText("Cancelar", "Cancel"), action: done)
            }
            if draft.needsKey {
                SecureField(appText("Chave de API", "API key"), text: $fields.key).privacySensitive().onSubmit(save)
                HStack {
                    ProviderKeyLink(entry: service.preset(.decision))
                    if draft.ownKey {
                        Button(appText("Usar a chave salva", "Use the saved key")) { draft.useAnotherKey(false) }.disabled(model.busy)
                    }
                    Spacer()
                    Text(appText("A chave só vai para \(service.host).", "The key only goes to \(service.host)."))
                        .font(.caption).foregroundStyle(Color.setupSecondary)
                }
            } else {
                HStack {
                    Text(appText("Usa a chave do \(service.displayName) que já está salva.", "Uses the \(service.displayName) key that is already saved."))
                        .font(.callout).foregroundStyle(Color.setupSecondary)
                    Spacer()
                    Button(appText("Usar outra chave", "Use Another Key")) { draft.useAnotherKey(true) }.disabled(model.busy)
                }
            }
            if service == .openCode {
                OpenCodePlanField(plan: draft.plan, note: draft.form.planNote(), choose: draft.choose).disabled(model.busy)
            }
            ForEach(uses, id: \.self) { use in
                if uses.count > 1 {
                    Toggle(use.switchTitle, isOn: Binding(
                        get: { draft.chosen.contains(use) },
                        set: { on in if on { draft.chosen.insert(use) } else { draft.chosen.remove(use) } }
                    ))
                } else {
                    Text(use.switchTitle).font(.callout.weight(.medium))
                }
                if draft.chosen.contains(use) {
                    ProviderModelField(model: model, name: name(for: use), canList: true) {
                        (draft.entry(for: use, model: model), draft.secret)
                    }
                }
            }
            HStack {
                Button(appText("Salvar provedor", "Save Provider"), action: save)
                    .buttonStyle(SetupButtonStyle(prominent: true))
                    .disabled(!draft.canSave)
                if service == .openCode {
                    Button(appText("Testar chave", "Test Key")) { draft.test(model: model) }
                        .disabled(draft.needsKey && draft.key.isEmpty)
                }
            }
        }
        .dobraSurface()
        .task { await draft.lookForSavedKey(model: model) }
        .onDisappear { draft.key = "" }
    }

    private func name(for use: SharedKeyService.Use) -> Binding<String> {
        Binding(get: { draft.names[use] ?? "" }, set: { draft.names[use] = $0 })
    }

    private func save() { draft.save(model: model, done: done) }
}

/// What pays for OpenCode, found by the app and open to change.
struct OpenCodePlanField: View {
    let plan: OpenCodePlan
    var note: String?
    let choose: (OpenCodePlan) -> Void

    var body: some View {
        HStack {
            Picker(appText("Pago com", "Paid with"), selection: Binding(get: { plan }, set: { if $0 != plan { choose($0) } })) {
                ForEach([OpenCodePlan.balance, .go], id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).fixedSize()
            if let note { Text(note).font(.caption).foregroundStyle(Color.setupSecondary) }
        }
    }
}

/// In the editor of one use: the same key can do the other one too.
struct SharedKeyNotes: View {
    let model: ShellModel
    let entry: ConfiguredProvider

    var body: some View {
        if let service = entry.sharedKeyService, let use = SharedKeyService.Use.allCases.first(where: { $0.group == entry.functionGroup }) {
            let other = use.other
            if model.configuration.missingUses(of: service).contains(other) {
                Button(other == .decision ? appText("Usar esta chave também para decidir", "Use this key for deciding too")
                    : appText("Usar esta chave também para escrever", "Use this key for writing too")) {
                    model.perform { try await model.turnOn(other, of: service, withKeyOf: entry) }
                }
            } else {
                Text(other == .decision ? appText("A mesma chave também serve para decidir.", "The same key also works for deciding.")
                    : appText("A mesma chave também serve para escrever.", "The same key also works for writing."))
                    .font(.caption).foregroundStyle(Color.setupSecondary)
            }
        }
    }
}

extension ShellModel {
    func turnOn(_ use: SharedKeyService.Use, of service: SharedKeyService, withKeyOf chosen: ConfiguredProvider? = nil) async throws {
        try await save(editing.working(use, of: service, withKeyOf: chosen))
    }

    func entry(
        turningOn use: SharedKeyService.Use, of service: SharedKeyService, model: String? = nil, withKeyOf chosen: ConfiguredProvider? = nil,
        ownKey: Bool = false, plan: OpenCodePlan? = nil
    ) -> ConfiguredProvider {
        editing.entry(turningOn: use, of: service, model: model, withKeyOf: chosen, ownKey: ownKey, plan: plan)
    }

    var writerThatCanDecide: SharedKeyService? { editing.writerThatCanDecide }

    func hasSavedKey(for preset: ConfiguredProvider, of service: SharedKeyService) async -> Bool {
        await editing.hasSavedKey(for: preset, of: service)
    }
}
