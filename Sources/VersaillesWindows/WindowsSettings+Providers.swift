import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// What the Providers page remembers.
struct ProviderPageState {
    struct Feedback: Equatable, Sendable {
        var tone: SettingsLine.Tone
        var message: String
    }

    struct EditState: Equatable, Sendable {
        var original: ConfiguredProvider
        var entry: ConfiguredProvider
        /// Typed and not saved yet. Never sent back in `SettingsLine`.
        var key = ""
        var hasSavedKey = false
        var testing = false
        var loadingModels = false
        var modelCatalog: [String]?
        var modelListError: String?
        var feedback: Feedback?

        var hasUnsavedChanges: Bool { !key.isEmpty || entry != original }
        var draftKey: Secret? {
            entry.type == .chatGPTSubscription || entry.type == .claudeCodeSubscription || key.isEmpty ? nil : Secret(key)
        }
    }

    struct NewState: Equatable, Sendable {
        var kind: NewProvider
        var title = ""
        var address = ""
        var model = ""
        /// Typed and not saved yet. Never sent back in `SettingsLine`.
        var key = ""
        /// Set for services whose one key both decides and writes (OpenCode, QuebraGalho).
        var shared: SharedKeyForm?
        /// Which use of `shared` is currently loading or showing its model catalog.
        var listingUse: SharedKeyService.Use?
        var loadingModels = false
        var modelCatalog: [String]?
        var modelListError: String?
        var saving = false
        var feedback: Feedback?

        var draftKey: Secret? {
            if let shared { return shared.secret }
            return kind == .chatGPT || kind == .claudeCode || key.isEmpty ? nil : Secret(key)
        }
    }

    enum Mode: Equatable, Sendable {
        case list
        case edit(EditState)
        case add
        case addKind(NewState)
    }

    /// Providers shown in the page (loaded from `providers.json`, or the Windows defaults before the first save).
    var configuration = ProvidersConfiguration.defaults(on: .windows)
    /// True when `providers.json` exists on disk.
    var hasSavedFile = false
    var isUnreadable = false
    /// Build issues from the last inspection (`ProviderFactory`).
    var issues: [ProviderBuildIssue] = []
    var hasDecisionKey = false
    var decisionKeyProblem: SecretAccessProblem?
    /// Persisted connection state per provider (closed codes from `onboarding.json`).
    var connectionStatuses: [ProviderID: ProviderConnectionStatus] = [:]
    /// Detailed report message from the last test in this session (memory only).
    var connectionErrors: [ProviderID: String] = [:]
    var notice: Feedback?
    /// The local-only choice beside `providers.json` (`onboarding.json`), read and written through `LocalOnlyChoice`.
    var localOnly = false
    var localOnlyUnreadable = false
    var onboardingCompleted = false
    /// Where the Claude subscription stands, checked when its editor opens and after its own actions.
    var claudeState: ClaudeCodeSubscriptionModel.State?
    var mode: Mode = .list
    /// In-flight network work (connection test or model listing), cancelled on navigation or edits.
    var activeTask: Task<Void, Never>?
}

/// Providers: who understands the request, writes the answers, and handles online voice.
extension WindowsSettings {
    func takeProviders(_ id: String, _ value: String) async -> Taken {
        switch id {
        case "provider.add":
            cancelProviderTask()
            provider.notice = nil
            provider.mode = .add
        case "provider.back":
            cancelProviderTask()
            provider.mode = .list
            await readChatGPT()
        case "provider.geminiWrite":
            await enableGeminiForWriting()
        case "provider.localOnly":
            await setLocalOnly(value == "1")
        case "provider.edit.otherUse":
            await turnOnOtherUse()
        case "provider.edit.enabled":
            await setEditEnabled(value == "1")
        case "provider.edit.claudeModel":
            editCurrent { $0.entry.model = value }
        case "provider.edit.model":
            editCurrent { $0.entry.model = value }
        case "provider.edit.testClaude":
            await testClaudeConnection()
        case "provider.edit.claudeNotice":
            await outside.showClaudeNotice()
        case "provider.edit.key":
            editCurrent { $0.key = value.trimmingCharacters(in: .whitespacesAndNewlines) }
        case "provider.edit.plan":
            if let plan = OpenCodePlan(rawValue: value) {
                editCurrent { $0.entry = $0.entry.paid(by: plan) }
            }
        case "provider.edit.models":
            startModelListingForEdit()
        case "provider.edit.modelSearch":
            editCurrent {
                $0.entry.model = value
                $0.modelCatalog = nil
                $0.modelListError = nil
            }
            next = "provider.edit.model"
        case "provider.edit.modelSearch.close":
            editCurrent { $0.modelCatalog = nil }
            next = "provider.edit.model"
        case "provider.edit.save":
            await submitEdit(.save)
        case "provider.edit.test":
            await submitEdit(.test)
        case "provider.edit.paidTest":
            await submitEdit(.paidJev)
        case "provider.new.title":
            editNew { $0.title = value }
        case "provider.new.address":
            editNew { $0.address = value }
        case "provider.new.model":
            editNew { $0.model = value }
        case "provider.new.claudeModel":
            editNew { $0.model = value }
        case "provider.new.claudeNotice":
            await outside.showClaudeNotice()
        case "provider.new.key":
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            editNew {
                if $0.shared != nil { $0.shared?.key = trimmed } else { $0.key = trimmed }
            }
        case "provider.new.plan":
            if let plan = OpenCodePlan(rawValue: value) {
                editNew { $0.shared?.choose(plan) }
            }
        case "provider.new.ownKey":
            editNew {
                let another = !($0.shared?.ownKey ?? false)
                $0.shared?.useAnotherKey(another)
            }
        case "provider.new.models":
            startModelListingForNew(use: nil)
        case "provider.new.modelSearch":
            editNew {
                if let use = $0.listingUse, $0.shared != nil {
                    $0.shared?.names[use] = value
                } else {
                    $0.model = value
                }
                $0.modelCatalog = nil
                $0.modelListError = nil
                $0.listingUse = nil
            }
        case "provider.new.modelSearch.close":
            editNew {
                $0.modelCatalog = nil
                $0.listingUse = nil
            }
        case "provider.new.save":
            await submitNew()
        case "provider.new.testKey":
            await testOpenCodeKeyForNew()
        default:
            if let action = id.dropPrefix("provider.chatgpt.") {
                await takeChatGPT(action)
            } else if let suffix = id.dropPrefix("provider.edit:") {
                await openProviderEditor(ProviderID(rawValue: suffix))
            } else if let suffix = id.dropPrefix("provider.up:") {
                await moveProvider(ProviderID(rawValue: suffix), by: -1)
            } else if let suffix = id.dropPrefix("provider.down:") {
                await moveProvider(ProviderID(rawValue: suffix), by: 1)
            } else if let suffix = id.dropPrefix("provider.toggle:") {
                await toggleProvider(ProviderID(rawValue: suffix), enabled: value == "1")
            } else if let suffix = id.dropPrefix("provider.addKind:"), let kind = NewProvider(rawValue: suffix) {
                await openNewProviderForm(kind)
            } else if let suffix = id.dropPrefix("provider.addPreset:") {
                await addPreset(ProviderID(rawValue: suffix))
            } else if let suffix = id.dropPrefix("provider.keyPage:") {
                openKeyPage(for: suffix)
                return .quiet
            } else if let suffix = id.dropPrefix("provider.decideWith:"), let service = SharedKeyService(rawValue: suffix) {
                await turnOnDecision(of: service)
            } else if let suffix = id.dropPrefix("provider.new.use:"), let use = SharedKeyService.Use.fromKey(suffix) {
                editNew {
                    if value == "1" { $0.shared?.chosen.insert(use) } else { $0.shared?.chosen.remove(use) }
                }
            } else if let suffix = id.dropPrefix("provider.new.model:"), let use = SharedKeyService.Use.fromKey(suffix) {
                editNew { $0.shared?.names[use] = value }
            } else if let suffix = id.dropPrefix("provider.new.models:"), let use = SharedKeyService.Use.fromKey(suffix) {
                startModelListingForNew(use: use)
            } else {
                return .elsewhere
            }
        }
        return .shown
    }

    /// The provider that the voice over the internet takes its address and its key from.
    var lender: ConfiguredProvider? {
        guard provider.hasSavedFile else { return nil }
        return WindowsProviderForm.current(in: provider.configuration)
    }

    /// Unsaved keys and in-flight requests end when the window closes.
    func closeProviders() async {
        cancelProviderTask()
        provider.mode = .list
        provider.notice = nil
    }

    private var editing: ProviderEditing {
        ProviderEditing(configuration: provider.configuration, issues: provider.issues, secrets: secrets, transport: transport)
    }

    private func cancelProviderTask() {
        provider.activeTask?.cancel()
        provider.activeTask = nil
    }

    func readProvider() async {
        do {
            let loaded = try store.loadIfPresent()
            provider.isUnreadable = false
            provider.hasSavedFile = loaded != nil
            provider.configuration = loaded ?? .defaults(on: .windows)
        } catch {
            provider.isUnreadable = true
            await recordSettingsFailure(code: "settings.load")
            return
        }
        hearing.online = provider.hasSavedFile ? WindowsProviderForm.speech(in: provider.configuration) : nil
        hearing.onlineReply = provider.hasSavedFile ? WindowsProviderForm.speechReply(in: provider.configuration) : nil
        await inspectProviders()
        refreshConnectionStatuses()
        readLocalOnly()
        if provider.claudeState == nil, provider.configuration.providers.contains(where: { $0.type == .claudeCodeSubscription }) {
            provider.claudeState = await outside.claudeState()
        }
        await loadChatGPT()
        if case var .edit(state) = provider.mode,
           let fresh = provider.configuration.providers.first(where: { $0.id == state.original.id && $0.effectiveKind == state.original.effectiveKind }) {
            let unchanged = !state.hasUnsavedChanges
            state.original = fresh
            if unchanged { state.entry = fresh }
            state.hasSavedKey = await hasSavedKey(for: fresh)
            provider.mode = .edit(state)
        }
    }

    func inspectProviders() async {
        let factory = ProviderFactory(
            secretStore: secrets,
            transport: transport,
            platformFactories: .decisions,
            claudeCodeConsent: ClaudeCodeRiskConsent(defaults: defaults)
        )
        provider.issues = await factory.build(configuration: provider.configuration).issues
        let (present, problem) = await readDecisionKey(in: provider.configuration)
        provider.hasDecisionKey = present
        provider.decisionKeyProblem = problem
    }

    private func readDecisionKey(in configuration: ProvidersConfiguration) async -> (present: Bool, problem: SecretAccessProblem?) {
        let decisionRefs = configuration.providers
            .filter { $0.enabled && $0.effectiveKind == .decision }
            .compactMap(\.secretRef)
        var problem: SecretAccessProblem?
        for ref in decisionRefs {
            do {
                if let secret = try await secrets.secret(for: ref), !secret.reveal().isEmpty {
                    return (true, nil)
                }
            } catch {
                if problem == nil {
                    if let known = SecretAccessProblem(error: error) {
                        problem = known
                    } else if case let .system(_, code) = error as? VersaillesError {
                        problem = .other(code: code)
                    } else {
                        problem = .other(code: -1)
                    }
                }
            }
        }
        return (false, problem)
    }

    private func hasSavedKey(for entry: ConfiguredProvider) async -> Bool {
        guard let ref = entry.secretRef,
              entry.type != .chatGPTSubscription,
              entry.type != .claudeCodeSubscription else { return false }
        return ((try? await secrets.secret(for: ref))?.reveal().isEmpty == false)
    }

    // MARK: - Persisted connection statuses (closed codes in onboarding.json)

    private func loadOnboardingState() -> OnboardingState? {
        try? onboardingStore.loadIfPresent()
    }

    private func readLocalOnly() {
        provider.onboardingCompleted = loadOnboardingState()?.currentStep == .completed
        do {
            provider.localOnly = try LocalOnlyChoice.isOn(in: onboardingStore)
            provider.localOnlyUnreadable = false
        } catch {
            provider.localOnly = false
            provider.localOnlyUnreadable = true
        }
    }

    private func setLocalOnly(_ enabled: Bool) async {
        do {
            try LocalOnlyChoice.set(enabled, in: onboardingStore)
            provider.localOnly = enabled
            provider.localOnlyUnreadable = false
            _ = outside.sessionPartsChanged()
        } catch {
            provider.localOnlyUnreadable = true
            provider.notice = .init(tone: .bad, message: text("Não deu para salvar a sua escolha de modo local.", "Your local-mode choice could not be saved."))
        }
    }

    private func refreshConnectionStatuses() {
        let records = loadOnboardingState()?.providerConnectionRecords ?? []
        var statuses: [ProviderID: ProviderConnectionStatus] = [:]
        for entry in provider.configuration.providers {
            if let record = records.first(where: { $0.providerID == entry.id }) {
                statuses[entry.id] = ProviderConnectionStatus(
                    providerID: entry.id,
                    state: record.outcome == .passed ? .verified : .failed,
                    code: record.code
                )
            } else {
                statuses[entry.id] = ProviderConnectionStatus(providerID: entry.id, state: .keySaved)
            }
        }
        provider.connectionStatuses = statuses
    }

    func updateConnectionRecords(_ mutate: (inout [ProviderConnectionRecord]) -> Void) {
        // Never overwrite an unreadable onboarding.json.
        let existing: OnboardingState
        do {
            if let saved = try onboardingStore.loadIfPresent() {
                existing = saved
            } else if welcome {
                existing = welcomeState.state
            } else {
                // An existing user editing Providers in Settings without onboarding.json must never fall back into welcome.
                existing = OnboardingState(currentStep: .completed)
            }
        } catch {
            return
        }
        var next = existing
        mutate(&next.providerConnectionRecords)
        try? onboardingStore.save(next)
        refreshConnectionStatuses()
    }

    private func recordConnectionReport(_ report: ProviderConnectionReport, entry: ConfiguredProvider) {
        if report.failure == .cancelled || report.failure == .noFreeEndpoint { return }
        provider.connectionErrors[entry.id] = report.isSuccess ? nil : report.messagePtBR
        let record: ProviderConnectionRecord
        if report.isSuccess {
            let code = report.performedPaidCall ? "paid_call_ok" : (entry.type == .apple ? "local_only" : "connection_ok")
            record = ProviderConnectionRecord(providerID: entry.id, outcome: .passed, code: code)
        } else {
            let code: String = switch report.failure {
            case .missingSecret: "missing_secret"
            case .secretStoreError: "secret_store_error"
            case .invalidConfiguration: "invalid_configuration"
            case .rejectedKey: "rejected_key"
            case .insufficientBalance: "insufficient_balance"
            case .endpointNotFound: "endpoint_not_found"
            case .serverError: "server_error"
            case .unreachable: "unreachable"
            case .timeout: "timeout"
            case .noFreeEndpoint: "no_free_endpoint"
            case .requestRejected: "request_rejected"
            case .rateLimited: "rate_limited"
            case .decoding, .cancelled, nil: "custom_failed"
            }
            record = ProviderConnectionRecord(providerID: entry.id, outcome: .failed, code: code)
        }
        updateConnectionRecords { records in
            records.removeAll { $0.providerID == record.providerID }
            records.append(record)
        }
    }

    // MARK: - Actions on the list

    private func openProviderEditor(_ id: ProviderID) async {
        guard let entry = provider.configuration.providers.first(where: { $0.id == id }) else { return }
        cancelProviderTask()
        provider.notice = nil
        let saved = await hasSavedKey(for: entry)
        provider.mode = .edit(.init(original: entry, entry: entry, hasSavedKey: saved))
        if entry.type == .claudeCodeSubscription { provider.claudeState = await outside.claudeState() }
        await loadChatGPT()
        next = entry.secretRef != nil && entry.type != .chatGPTSubscription && entry.type != .claudeCodeSubscription
            ? "provider.edit.key" : "provider.edit.model"
    }

    private func moveProvider(_ id: ProviderID, by offset: Int) async {
        guard !provider.isUnreadable else { return }
        let sections = provider.configuration.groupedForUI(preferredLanguages: languages)
        guard let section = sections.first(where: { $0.entries.contains { $0.provider.id == id } }),
              let current = section.entries.firstIndex(where: { $0.provider.id == id }) else { return }
        let target = min(max(current + offset, 0), section.entries.count - 1)
        guard target != current else { return }
        var proposed = provider.configuration
        proposed.move(providerID: id, toIndex: target)
        if let error = await persistConfiguration(proposed, key: nil, secretRefs: []) {
            provider.notice = .init(tone: .bad, message: error)
        } else {
            provider.notice = nil
        }
    }

    private func toggleProvider(_ id: ProviderID, enabled: Bool) async {
        guard !provider.isUnreadable else { return }
        var proposed = provider.configuration
        guard let index = proposed.providers.firstIndex(where: { $0.id == id }) else { return }
        if enabled, proposed.providers[index].type == .claudeCodeSubscription, !(await outside.acceptsClaudeRisk()) {
            provider.notice = .init(tone: .bad, message: text("Sem aceitar o risco, nada foi salvo.", "Without accepting the risk, nothing was saved."))
            return
        }
        proposed.providers[index].enabled = enabled
        if let error = await persistConfiguration(proposed, key: nil, secretRefs: []) {
            provider.notice = .init(tone: .bad, message: error)
        } else {
            provider.notice = nil
            if !enabled, proposed.providers[index].type == .claudeCodeSubscription {
                await outside.revokeClaudeRisk()
                provider.claudeState = .riskNotAccepted
            }
        }
    }

    private func addPreset(_ id: ProviderID) async {
        guard !provider.isUnreadable,
              let preset = provider.configuration.remainingPresets(on: .windows).first(where: { $0.id == id }) else { return }
        var proposed = provider.configuration
        proposed.providers.append(preset)
        if let error = await persistConfiguration(proposed, key: nil, secretRefs: []) {
            provider.notice = .init(tone: .bad, message: error)
            return
        }
        await openProviderEditor(preset.id)
    }

    private func openNewProviderForm(_ kind: NewProvider) async {
        cancelProviderTask()
        provider.notice = nil
        if let service = kind.sharedKeyService {
            let missing = provider.configuration.missingUses(of: service)
            if !missing.isEmpty {
                var shared = SharedKeyForm(service, uses: missing, in: editing)
                if await shared.hasSavedKey(in: editing) { shared.savedKeyWasFound() }
                provider.mode = .addKind(.init(kind: kind, shared: shared))
                return
            }
        }
        let preset = kind.preset
        provider.mode = .addKind(.init(
            kind: kind,
            title: preset?.displayName ?? "",
            address: preset?.baseURL?.absoluteString ?? "",
            model: preset?.model ?? ""
        ))
        if kind == .claudeCode { provider.claudeState = await outside.claudeState() }
        await loadChatGPT()
    }

    private func enableGeminiForWriting() async {
        let writer = editing.geminiForWriting
        if let error = await saveEntries([writer], key: nil) {
            if case var .edit(state) = provider.mode {
                state.feedback = .init(tone: .bad, message: error)
                provider.mode = .edit(state)
            } else {
                provider.notice = .init(tone: .bad, message: error)
            }
        } else {
            provider.notice = .init(tone: .ok, message: text("Gemini também ativo para escrever.", "Gemini is now enabled for writing too."))
        }
    }

    private func turnOnDecision(of service: SharedKeyService) async {
        if let error = await turnOn(.decision, of: service) {
            provider.notice = .init(tone: .bad, message: error)
        } else {
            provider.notice = .init(tone: .ok, message: text("Configurações do provedor salvas.", "Provider settings saved."))
        }
    }

    /// Saves the other use of this entry's shared key, with a model the account has.
    private func turnOnOtherUse() async {
        guard case let .edit(state) = provider.mode,
              let service = state.entry.sharedKeyService,
              let use = SharedKeyService.Use.allCases.first(where: { $0.group == state.entry.functionGroup }) else { return }
        let error = await turnOn(use.other, of: service, withKeyOf: state.original)
        if case var .edit(current) = provider.mode, current.original.id == state.entry.id {
            current.feedback = .init(tone: error == nil ? .ok : .bad,
                                     message: error ?? text("Configurações do provedor salvas.", "Provider settings saved."))
            provider.mode = .edit(current)
        }
    }

    /// The entry of one use of a shared key, saved with the key already kept. Nil error message on success.
    private func turnOn(_ use: SharedKeyService.Use, of service: SharedKeyService, withKeyOf chosen: ConfiguredProvider? = nil) async -> String? {
        do {
            let entry = try await editing.working(use, of: service, withKeyOf: chosen)
            return await saveEntries([entry], key: nil)
        } catch let error as UnsuitableModel {
            return error.message(preferredLanguages: languages)
        } catch {
            return notSaved
        }
    }

    private func openKeyPage(for identifier: String) {
        let entry = provider.configuration.providers.first(where: { $0.id.rawValue == identifier })
            ?? DecisionKeyHelp.sources.first(where: { $0.entry.id.rawValue == identifier })?.entry
            ?? NewProvider.allCases.compactMap(\.preset).first(where: { $0.id.rawValue == identifier })
        guard let entry, let url = ProviderKeyPage.url(for: entry), url.scheme?.lowercased() == "https" else { return }
        outside.openURL(url)
    }

    // MARK: - Editing an existing provider

    /// Turning the Claude subscription on asks about the risk right away, like the Mac editor.
    private func setEditEnabled(_ enabled: Bool) async {
        guard case let .edit(state) = provider.mode else { return }
        if enabled, state.entry.type == .claudeCodeSubscription, !(await outside.acceptsClaudeRisk()) {
            editCurrent {
                $0.feedback = .init(tone: .bad, message: text("Sem aceitar o risco, o provedor continua desligado.", "Without accepting the risk, the provider stays off."))
            }
            return
        }
        editCurrent { $0.entry.enabled = enabled }
        if enabled, state.entry.type == .claudeCodeSubscription {
            provider.claudeState = await outside.claudeState()
        }
    }

    private func testClaudeConnection() async {
        guard case var .edit(state) = provider.mode, !state.testing,
              state.entry.type == .claudeCodeSubscription else { return }
        state.testing = true
        state.feedback = .init(tone: .plain, message: text("Testando…", "Testing…"))
        provider.mode = .edit(state)
        let result = await outside.testClaude(state.entry.model)
        provider.claudeState = result.isSuccess ? .ready : await outside.claudeState()
        if case var .edit(current) = provider.mode, current.original.id == state.entry.id {
            current.testing = false
            current.feedback = .init(tone: result.isSuccess ? .ok : .bad, message: result.message)
            provider.mode = .edit(current)
        }
    }

    private func editCurrent(_ change: (inout ProviderPageState.EditState) -> Void) {
        guard case var .edit(state) = provider.mode else { return }
        cancelProviderTask()
        state.testing = false
        state.loadingModels = false
        state.feedback = nil
        change(&state)
        provider.mode = .edit(state)
    }

    private enum EditOperation { case save, test, paidJev }

    private func submitEdit(_ operation: EditOperation) async {
        guard case var .edit(state) = provider.mode, !state.testing else { return }
        guard !provider.isUnreadable else { return }

        state.entry.model = state.entry.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !state.entry.model.isEmpty else {
            state.feedback = .init(tone: .bad, message: text("Escolha ou digite o modelo antes de salvar.", "Choose or enter the model before saving."))
            provider.mode = .edit(state)
            return
        }
        let secret = state.draftKey
        if secret != nil && state.key.count < OnboardingFlow.minimumAPIKeyLength {
            state.feedback = .init(tone: .bad, message: shortKeyMessage)
            provider.mode = .edit(state)
            return
        }
        if state.entry.enabled, state.entry.type == .claudeCodeSubscription, !(await outside.acceptsClaudeRisk()) {
            state.feedback = .init(tone: .bad, message: text("Sem aceitar o risco, nada foi salvo.", "Without accepting the risk, nothing was saved."))
            provider.mode = .edit(state)
            return
        }

        let changed = state.entry != state.original
        let asksPlan = secret != nil && state.entry.openCodePlan != nil && state.entry.openCodePlan == state.original.openCodePlan
        var savedEntry = state.entry

        if operation == .save || secret != nil || changed {
            let entriesToSave: [ConfiguredProvider]
            if let secret, asksPlan {
                let followed = await editing.following(secret, in: state.entry)
                savedEntry = followed[0]
                entriesToSave = followed
            } else {
                entriesToSave = [state.entry]
            }
            if let error = await saveEntries(entriesToSave, key: secret) {
                state.feedback = .init(tone: .bad, message: error)
                provider.mode = .edit(state)
                return
            }
            state.key = ""
            state.original = savedEntry
            state.entry = savedEntry
            state.hasSavedKey = await hasSavedKey(for: savedEntry)
            if savedEntry.type == .claudeCodeSubscription, !savedEntry.enabled {
                await outside.revokeClaudeRisk()
                provider.claudeState = .riskNotAccepted
            }
            state.modelCatalog = nil
            state.modelListError = nil
        }

        switch operation {
        case .save:
            provider.notice = .init(tone: .ok, message: text("Configurações do provedor salvas.", "Provider settings saved."))
            provider.mode = .list
            await readChatGPT()
        case .test:
            if savedEntry.type == .jev && savedEntry.sharedKeyService == nil {
                let report = await localCheck(savedEntry)
                state.feedback = .init(tone: report.isSuccess ? .ok : .bad, message: report.messagePtBR)
                if !report.isSuccess { provider.connectionErrors[savedEntry.id] = report.messagePtBR }
                provider.mode = .edit(state)
            } else {
                startConnectionTest(savedEntry, paid: false, state: state)
            }
        case .paidJev:
            guard savedEntry.needsPaidTest, savedEntry.enabled else { return }
            startConnectionTest(savedEntry, paid: true, state: state)
        }
    }

    private func localCheck(_ entry: ConfiguredProvider) async -> ProviderConnectionReport {
        let factory = ProviderFactory(secretStore: secrets, transport: transport, platformFactories: .decisions)
        let built = await factory.build(configuration: ProvidersConfiguration(providers: [entry]))
        let ok = entry.enabled && built.issues.isEmpty
        return ProviderConnectionReport(
            providerID: entry.id,
            isSuccess: ok,
            messagePtBR: ok
                ? text("Provedor pronto na verificação local. A API não foi consultada.", "Provider ready in the local check. The API wasn't contacted.")
                : text("Provedor indisponível. Confira a chave e se ele está ativo.", "Provider unavailable. Check the key and whether it's turned on.")
        )
    }

    private func startConnectionTest(_ entry: ConfiguredProvider, paid: Bool, state: ProviderPageState.EditState) {
        cancelProviderTask()
        var working = state
        working.testing = true
        working.feedback = .init(tone: .plain, message: text("Testando…", "Testing…"))
        provider.mode = .edit(working)
        let tester = paid ? outside.testPaid : outside.test
        provider.activeTask = Task {
            let report = await tester(entry)
            guard !Task.isCancelled else { return }
            provider.activeTask = nil
            recordConnectionReport(report, entry: entry)
            if case var .edit(current) = provider.mode, current.original.id == entry.id {
                current.testing = false
                current.feedback = .init(tone: report.isSuccess ? .ok : .bad, message: report.messagePtBR)
                provider.mode = .edit(current)
            }
            showChanges()
        }
    }

    private func startModelListingForEdit() {
        guard case var .edit(state) = provider.mode, !state.loadingModels, !state.testing else { return }
        cancelProviderTask()
        state.loadingModels = true
        state.modelListError = nil
        state.modelCatalog = nil
        provider.mode = .edit(state)
        let entry = state.entry
        let key = state.draftKey
        let rules = editing
        provider.activeTask = Task {
            let result = await rules.models(for: entry, key: key)
            guard !Task.isCancelled else { return }
            provider.activeTask = nil
            guard case var .edit(current) = provider.mode, current.original.id == entry.id else { return }
            current.loadingModels = false
            switch result {
            case let .loaded(models) where !models.isEmpty:
                let names = entry.type == .chatGPTSubscription ? models.map(\.id) : Array(Set(models.map(\.id))).sorted()
                current.modelCatalog = names
                current.modelListError = nil
                next = "provider.edit.modelSearch"
            case let .unavailable(report):
                current.modelListError = report.messagePtBR
            default:
                current.modelListError = text("Lista indisponível. Digite o modelo.", "List unavailable. Enter the model.")
            }
            provider.mode = .edit(current)
            showChanges()
        }
    }

    // MARK: - Adding a new provider

    private func editNew(_ change: (inout ProviderPageState.NewState) -> Void) {
        guard case var .addKind(state) = provider.mode else { return }
        cancelProviderTask()
        state.loadingModels = false
        state.saving = false
        state.feedback = nil
        change(&state)
        provider.mode = .addKind(state)
    }

    private func startModelListingForNew(use: SharedKeyService.Use?) {
        guard case var .addKind(state) = provider.mode, !state.loadingModels, !state.saving else { return }
        let entry: ConfiguredProvider
        if let use, let shared = state.shared {
            entry = shared.entry(for: use, in: editing)
        } else {
            let modelName = state.model.trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                entry = try editing.newProvider(state.kind, title: state.title, address: state.address,
                                                name: modelName.isEmpty ? "models" : modelName)
            } catch {
                state.modelListError = text("Confira o nome e o endereço do provedor antes de listar os modelos.",
                                            "Check the provider's name and address before listing models.")
                provider.mode = .addKind(state)
                return
            }
        }
        cancelProviderTask()
        state.loadingModels = true
        state.listingUse = use
        state.modelListError = nil
        state.modelCatalog = nil
        provider.mode = .addKind(state)
        let key = state.draftKey
        let rules = editing
        provider.activeTask = Task {
            let result = await rules.models(for: entry, key: key)
            guard !Task.isCancelled else { return }
            provider.activeTask = nil
            guard case var .addKind(current) = provider.mode, current.kind == state.kind else { return }
            current.loadingModels = false
            switch result {
            case let .loaded(models) where !models.isEmpty:
                current.modelCatalog = Array(Set(models.map(\.id))).sorted()
                current.modelListError = nil
                next = "provider.new.modelSearch"
            case let .unavailable(report):
                current.modelListError = report.messagePtBR
                current.listingUse = nil
            default:
                current.modelListError = text("Lista indisponível. Digite o modelo.", "List unavailable. Enter the model.")
                current.listingUse = nil
            }
            provider.mode = .addKind(current)
            showChanges()
        }
    }

    /// Proves an OpenCode key at no cost, then sets the plan and the models by what the account has.
    private func testOpenCodeKeyForNew() async {
        guard case var .addKind(state) = provider.mode, var shared = state.shared,
              shared.service == .openCode, !state.saving else { return }
        let secret = shared.secret
        if secret != nil && shared.key.count < OnboardingFlow.minimumAPIKeyLength {
            state.feedback = .init(tone: .bad, message: shortKeyMessage)
            provider.mode = .addKind(state)
            return
        }
        state.saving = true
        provider.mode = .addKind(state)
        let probe = shared.entry(for: shared.uses[0], in: editing)
        let (report, account) = await editing.openCodeTester(for: probe, key: secret).checkOpenCodeKey(probe)
        guard case var .addKind(current) = provider.mode, current.kind == state.kind else { return }
        current.saving = false
        if report.isSuccess {
            shared.take(account)
            do {
                if let models = await editing.openCodeModels(for: shared.entry(for: shared.uses[0], in: editing), key: secret) {
                    try shared.take(models, in: editing)
                }
                shared.asked(about: shared.key, found: account != nil)
                current.shared = shared
                current.feedback = .init(tone: .ok, message: report.messagePtBR)
            } catch let error as UnsuitableModel {
                current.shared = shared
                current.feedback = .init(tone: .bad, message: error.message(preferredLanguages: languages))
            } catch {
                current.shared = shared
                current.feedback = .init(tone: .bad, message: notSaved)
            }
        } else {
            current.feedback = .init(tone: .bad, message: report.messagePtBR)
        }
        provider.mode = .addKind(current)
    }

    private func submitNew() async {
        guard case var .addKind(state) = provider.mode, !state.saving else { return }
        guard !provider.isUnreadable else { return }

        if var shared = state.shared {
            guard shared.canSave else {
                state.feedback = .init(tone: .bad, message: text("Escolha ao menos um uso e preencha o modelo e a chave antes de salvar.",
                                                                 "Choose at least one use and fill in the model and key before saving."))
                provider.mode = .addKind(state)
                return
            }
            let secret = shared.secret
            if secret != nil && shared.key.count < OnboardingFlow.minimumAPIKeyLength {
                state.feedback = .init(tone: .bad, message: shortKeyMessage)
                provider.mode = .addKind(state)
                return
            }
            if shared.hasToAsk(with: secret) {
                let probe = shared.entry(for: shared.uses.first(where: { shared.chosen.contains($0) }) ?? shared.uses[0], in: editing)
                let account = await editing.openCodeTester(for: probe, key: secret).openCodeAccount(for: probe)
                shared.take(account)
                if let models = await editing.openCodeModels(for: shared.entry(for: shared.uses[0], in: editing), key: secret) {
                    do {
                        try shared.take(models, in: editing)
                        shared.asked(about: shared.key, found: account != nil)
                    } catch let error as UnsuitableModel {
                        state.shared = shared
                        state.feedback = .init(tone: .bad, message: error.message(preferredLanguages: languages))
                        provider.mode = .addKind(state)
                        return
                    } catch {
                        state.shared = shared
                        state.feedback = .init(tone: .bad, message: notSaved)
                        provider.mode = .addKind(state)
                        return
                    }
                }
            }
            let orderedUses = shared.uses.filter { shared.chosen.contains($0) }
            let entries = orderedUses.map { shared.entry(for: $0, in: editing) }
            if let error = await saveEntries(entries, key: secret) {
                state.shared = shared
                state.feedback = .init(tone: .bad, message: error)
                provider.mode = .addKind(state)
                return
            }
            provider.notice = .init(tone: .ok, message: text("Configurações do provedor salvas.", "Provider settings saved."))
            provider.mode = .list
            return
        }

        let modelName = state.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !modelName.isEmpty else {
            state.feedback = .init(tone: .bad, message: text("Escolha ou digite o modelo antes de salvar.", "Choose or enter the model before saving."))
            provider.mode = .addKind(state)
            return
        }
        let secret = state.draftKey
        if secret != nil && state.key.count < OnboardingFlow.minimumAPIKeyLength {
            state.feedback = .init(tone: .bad, message: shortKeyMessage)
            provider.mode = .addKind(state)
            return
        }
        if state.kind == .claudeCode, !(await outside.acceptsClaudeRisk()) {
            state.feedback = .init(tone: .bad, message: text("Sem aceitar o risco, nada foi salvo.", "Without accepting the risk, nothing was saved."))
            provider.mode = .addKind(state)
            return
        }
        let newEntry: ConfiguredProvider
        do {
            newEntry = try editing.newProvider(state.kind, title: state.title, address: state.address, name: modelName)
        } catch {
            state.feedback = .init(tone: .bad, message: text("Confira o nome, o endereço e o modelo do provedor.",
                                                             "Check the provider's name, address, and model."))
            provider.mode = .addKind(state)
            return
        }
        if let error = await saveEntries([newEntry], key: secret) {
            state.feedback = .init(tone: .bad, message: error)
            provider.mode = .addKind(state)
            return
        }
        await openProviderEditor(newEntry.id)
        if case var .edit(opened) = provider.mode {
            opened.feedback = .init(tone: .ok, message: text("Provedor adicionado e salvo.", "Provider added and saved."))
            provider.mode = .edit(opened)
        }
    }

    // MARK: - Persistence (never deletes other providers)

    /// Saves `entries` into `providers.json` without removing any other provider, and stores `key` in the Credential Manager.
    /// Returns a plain-language error message on failure, or `nil` on success.
    private func saveEntries(_ entries: [ConfiguredProvider], key: Secret?) async -> String? {
        let fitted: [ConfiguredProvider]
        do {
            fitted = try await editing.fitted(entries, key: key)
        } catch let error as UnsuitableModel {
            return error.message(preferredLanguages: languages)
        } catch {
            return notSaved
        }

        for entry in fitted {
            if let issue = ConfigurationValidator.validate(entry) {
                if issue.contains("baseURL") {
                    return text("Endereço não aceito. Use https://, sem espaços. http:// só vale para este computador.",
                                "Address not accepted. Use https://, without spaces. http:// only works for this computer.")
                }
                return badModel
            }
        }

        var proposed = provider.configuration
        for entry in fitted {
            if let index = proposed.providers.firstIndex(where: { $0.id == entry.id && $0.effectiveKind == entry.effectiveKind }) {
                proposed.providers[index] = entry
            } else {
                proposed.providers.append(entry)
            }
        }

        let refs = fitted.compactMap(\.secretRef).filter { _ in
            fitted.allSatisfy { $0.type != .chatGPTSubscription && $0.type != .claudeCodeSubscription }
        }
        return await persistConfiguration(proposed, key: key, secretRefs: refs)
    }

    private func persistConfiguration(_ proposed: ProvidersConfiguration, key: Secret?, secretRefs: [SecretRef]) async -> String? {
        var proposed = proposed
        if let primary = WindowsProviderForm.current(in: proposed) {
            WindowsProviderForm.lend(primary, in: &proposed)
        }
        let hadBefore: Bool
        let before: ProvidersConfiguration?
        do {
            before = try store.loadIfPresent()
            hadBefore = before != nil
        } catch {
            provider.isUnreadable = true
            await recordSettingsFailure(code: "settings.load")
            return unreadableMessage
        }

        do {
            try store.save(proposed)
        } catch {
            await recordSettingsFailure(code: "settings.save")
            return notSaved
        }

        if let key {
            let uniqueRefs = Array(Set(secretRefs))
            do {
                for ref in uniqueRefs {
                    try await secrets.setSecret(key, for: ref)
                }
            } catch {
                if hadBefore, let before {
                    try? store.save(before)
                } else {
                    try? FileManager.default.removeItem(at: store.fileURL)
                }
                await recordSettingsFailure(code: "settings.save")
                return text("O Windows não guardou a chave, e nada foi alterado.", "Windows did not store the key, and nothing was changed.")
            }
            do {
                for ref in uniqueRefs {
                    let confirmed = try await secrets.secret(for: ref)
                    guard confirmed == key else {
                        throw VersaillesError.providerUnavailable("The credential manager did not confirm the saved key")
                    }
                }
            } catch {
                if hadBefore, let before {
                    try? store.save(before)
                } else {
                    try? FileManager.default.removeItem(at: store.fileURL)
                }
                await recordSettingsFailure(code: "settings.save")
                return text("O Windows não confirmou a chave no Gerenciador de Credenciais. Nada foi alterado; tente salvar de novo.",
                            "Windows could not confirm the key in Credential Manager. Nothing was changed; try saving again.")
            }
        }

        // Invalidate stored connection records for changed providers or changed key owners.
        let beforeMap = Dictionary((before?.providers ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let nowMap = Dictionary(proposed.providers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let keyRefSet = Set(key != nil ? secretRefs : [])
        let invalidated = Set(proposed.providers.compactMap { entry -> ProviderID? in
            if let ref = entry.secretRef, keyRefSet.contains(ref) { return entry.id }
            guard let was = beforeMap[entry.id] else { return nil }
            let changed = entry.type != was.type || entry.model != was.model
                || entry.baseURL != was.baseURL || entry.secretRef != was.secretRef
            return changed ? entry.id : nil
        })
        updateConnectionRecords { records in
            records.removeAll { record in
                nowMap[record.providerID] == nil || invalidated.contains(record.providerID)
            }
        }
        for id in invalidated { provider.connectionErrors[id] = nil }

        // A decision key just saved takes the person out of local-only mode, like the welcome does.
        let keySavedForDecision = proposed.providers.contains { entry in
            entry.enabled && entry.effectiveKind == .decision && entry.secretRef.map { secretRefs.contains($0) } == true
        }
        if key != nil, keySavedForDecision { try? LocalOnlyChoice.set(false, in: onboardingStore) }

        await readProvider()
        await refreshWelcomeAfterProviderSave()
        _ = outside.sessionPartsChanged()
        return nil
    }

    // MARK: - Texts

    var notSaved: String {
        text("Não deu para salvar. Veja se há espaço no disco e tente de novo.", "Could not save. Check the space on the disk and try again.")
    }

    var badModel: String {
        text("Esse nome de modelo não é aceito. Use letras, números e . _ : / @ + -, sem espaços.",
             "That model name is not accepted. Use letters, numbers and . _ : / @ + -, without spaces.")
    }

    private var shortKeyMessage: String {
        text("A chave é curta demais. Confira e tente novamente.", "The key is too short. Check it and try again.")
    }

    private var unreadableMessage: String {
        let file = store.fileURL.path.replacingOccurrences(of: "/", with: "\\")
        return text("Não deu para ler os provedores salvos, então nada muda. O arquivo é \(file)",
                    "The saved providers could not be read, so nothing changes. The file is \(file)")
    }

    // MARK: - Page rendering (`SettingsLine`)

    var providersPage: [SettingsLine] {
        [
            .page(.providers, title: text("Provedores", "Providers"),
                  detail: text("Quem entende o pedido e escreve as respostas. Pode receber seu comando, textos e imagens da tela.",
                               "Who understands the request and writes the answers. It may get your command, texts and images of the screen.")),
        ] + providerContentLines
    }

    /// Shared between the Providers tab and step 4 of the welcome guide.
    var providerContentLines: [SettingsLine] {
        var lines: [SettingsLine] = []
        if provider.isUnreadable {
            lines += [.row(""), .status(.bad, unreadableMessage)]
        }

        switch provider.mode {
        case .list:
            lines += listLines
        case let .edit(state):
            lines += editLines(state)
        case .add:
            lines += addChoicesLines
        case let .addKind(state):
            lines += newProviderLines(state)
        }

        return lines
    }

    private var listLines: [SettingsLine] {
        var lines: [SettingsLine] = []

        if let problem = provider.decisionKeyProblem {
            lines += [
                .group(text("Acesso à chave", "Key access")),
                .row(text("Cofre de chaves do Windows", "Windows Credential Manager"),
                     problem.message(preferredLanguages: languages, on: .windows)),
                .status(.bad, problem.shortLabel(preferredLanguages: languages, on: .windows)),
            ]
        } else if !provider.hasDecisionKey, !provider.localOnly {
            lines += decisionMissingLines
        }

        if provider.localOnly || provider.onboardingCompleted || !provider.hasSavedFile {
            lines += localOnlyLines
        }

        if let notice = provider.notice {
            lines += [.row(""), .status(notice.tone, notice.message)]
        }

        let sections = provider.configuration.groupedForUI(preferredLanguages: languages)
        for (sectionIndex, section) in sections.enumerated() {
            lines.append(.group(section.title))
            if sectionIndex == 0 {
                lines.append(.button("provider.add", text("Adicionar provedor", "Add provider"), .link))
            }
            lines.append(.note(section.explanation))

            if section.entries.isEmpty {
                lines.append(.row(
                    text("Nenhum provedor neste grupo", "No providers in this group"),
                    text("Use Adicionar provedor para incluir um.", "Use Add provider to include one.")
                ))
            } else {
                for item in section.entries {
                    lines += providerRowLines(item, count: section.entries.count)
                }
                if section.entries.count > 1 {
                    lines.append(.note(text("Use as setas para ordenar as reservas. Se o principal falhar, o Versailles tenta a próxima reserva.",
                                            "Use the arrows to reorder backups. If the primary fails, Versailles tries the next backup.")))
                }
            }
        }

        lines.append(.note(text("Provedores de decisão e geração podem receber seu comando, textos e imagens da tela.",
                                "Decision and text providers may receive your command, text and images from your screen.")))
        return lines
    }

    /// Where the Claude subscription stands, and the notice again. `active` as on the Mac: turned on and risk accepted.
    private func claudeStateLines(active: Bool, noticeID: String) -> [SettingsLine] {
        var lines: [SettingsLine] = [.row("")]
        if let message = provider.claudeState.flatMap({ ClaudeCodeSubscriptionModel.message(for: $0, preferredLanguages: languages, on: .windows) }) {
            lines.append(.status(.bad, message))
        } else if provider.claudeState == .ready {
            lines.append(.status(.ok, ClaudeCodeLabels.status(.ready, preferredLanguages: languages)))
        } else {
            lines.append(.status(.plain, ClaudeCodeLabels.status(nil, preferredLanguages: languages)))
        }
        lines.append(.button(noticeID, active ? text("Ver aviso de novo", "View notice again") : text("Ver aviso", "View notice"), .link))
        return lines
    }

    private var localOnlyLines: [SettingsLine] {
        var lines: [SettingsLine] = [
            .row(text("Usar só o modo local, sem internet", "Use only local mode, no internet")),
            .toggle("provider.localOnly", provider.localOnly,
                    enabled: !provider.localOnlyUnreadable),
            .note(text("Comandos simples, como abrir um app ou rolar a página, funcionam. Pedidos que precisam de um modelo, não. A transcrição e a voz são escolhidas à parte.",
                       "Simple commands, like opening an app or scrolling the page, work. Requests that need a model don't. Transcription and voice are chosen separately.")),
        ]
        if provider.localOnlyUnreadable {
            lines.append(.status(.bad, text("Não deu para ler a sua escolha de modo local.", "Your local-mode choice could not be read.")))
        }
        return lines
    }

    private var decisionMissingLines: [SettingsLine] {
        var lines: [SettingsLine] = [
            .group(text("Falta quem decide", "Decision key missing")),
            .row(text("Nenhum provedor de decisão pronto", "No decision provider ready"),
                 DecisionKeyHelp.text(.key, preferredLanguages: languages, on: .windows)),
        ]
        if let service = editing.writerThatCanDecide {
            lines.append(.button(
                "provider.decideWith:\(service.rawValue)",
                text("Usar a chave do \(service.displayName) para decidir", "Use the \(service.displayName) key for deciding"),
                .main
            ))
        } else {
            lines.append(.row(
                text("Conseguir uma chave", "Get a key"),
                DecisionKeyHelp.geminiFreeTier(preferredLanguages: languages)
            ))
            lines.append(.row(""))
            for source in DecisionKeyHelp.sources {
                lines.append(.button("provider.keyPage:\(source.entry.id.rawValue)", source.name, .link))
            }
        }
        return lines
    }

    private func providerRowLines(_ item: ProviderOrderEntry, count: Int) -> [SettingsLine] {
        let entry = item.provider
        let name = uniqueDisplayName(of: entry)
        let role = item.isPrimary ? text("Principal", "Primary") : text("Reserva \(item.indexInGroup)", "Backup \(item.indexInGroup)")
        let modelName = entry.type == .claudeCodeSubscription ? ClaudeCodeLabels.model(entry.model) : entry.model
        let detail = "\(role) · \(modelName)"
        var row: [SettingsLine] = [
            .row(name, detail),
            badge(for: entry),
        ]
        if count > 1 {
            row.append(.icon("provider.up:\(entry.id.rawValue)", text("Subir", "Move up"), .up, enabled: item.indexInGroup > 0))
            row.append(.icon("provider.down:\(entry.id.rawValue)", text("Descer", "Move down"), .down, enabled: item.indexInGroup < count - 1))
        }
        row.append(.toggle("provider.toggle:\(entry.id.rawValue)", entry.enabled))
        row.append(.button("provider.edit:\(entry.id.rawValue)", text("Configurar", "Configure")))
        return row
    }

    private func editLines(_ state: ProviderPageState.EditState) -> [SettingsLine] {
        let entry = state.entry
        let name = displayName(of: entry)
        let canList = entry.type != .apple && entry.type != .claudeCodeSubscription && (entry.type != .jev || entry.sharedKeyService != nil)
        let keyHint = state.hasSavedKey
            ? text("Chave salva. Deixe em branco para manter.", "Key saved. Leave blank to keep it.")
            : text("Cole sua chave de API", "Paste your API key")

        var lines: [SettingsLine] = [
            .group(name),
            .button("provider.back", text("Voltar à lista", "Back to list"), .link),
            .note(entry.functionGroup.explanation(preferredLanguages: languages)),
            .row(text("Ativo", "Enabled"), state.hasUnsavedChanges ? text("Alterações ainda não salvas.", "Unsaved changes.") : ""),
        ]
        if !state.hasUnsavedChanges, entry.type != .claudeCodeSubscription {
            lines.append(badge(for: entry))
        }
        lines.append(.toggle("provider.edit.enabled", entry.enabled))
        if entry.type == .chatGPTSubscription { lines += chatGPTLines(main: false) }
        // Without the account there is nothing to list or to test.
        let canConnect = entry.type != .chatGPTSubscription || chatGPT.isConnected

        if entry.type == .claudeCodeSubscription {
            lines += claudeStateLines(active: entry.enabled && provider.claudeState != .riskNotAccepted, noticeID: "provider.edit.claudeNotice")
        }

        if entry.enabled, let issue = provider.issues.first(where: { $0.providerID == entry.id }), let problem = issue.secretAccessProblem {
            lines += [.row(""), .status(.bad, problem.message(preferredLanguages: languages, on: .windows))]
        } else if !state.hasUnsavedChanges, entry.enabled, let error = connectionError(for: entry) {
            lines += [.row(""), .status(.bad, error)]
        }

        if let url = entry.baseURL, entry.type != .chatGPTSubscription, entry.type != .claudeCodeSubscription {
            lines.append(.row(text("Endereço da API", "API address"), url.absoluteString))
        }

        if entry.secretRef != nil, entry.type != .chatGPTSubscription, entry.type != .claudeCodeSubscription {
            lines += [
                .row(text("Chave de API", "API key"),
                     text("Fica guardada no Gerenciador de Credenciais do Windows. Deixe em branco para manter a atual.",
                          "Kept in the Windows Credential Manager. Leave blank to keep the current one.")),
                .secret("provider.edit.key", typed: !state.key.isEmpty, hint: keyHint),
            ]
            if let page = ProviderKeyPage.url(for: entry) {
                lines += [
                    .row(text("Onde pegar a chave", "Where to get a key"), page.absoluteString),
                    .button("provider.keyPage:\(entry.id.rawValue)", text("Conseguir uma chave", "Get a key"), .link),
                ]
            }
            if entry.type == .geminiDecision {
                if editing.geminiAlsoWrites {
                    lines.append(.row(text("Usar para escrever", "Use for writing"),
                                      text("A mesma chave também serve para escrever.", "The same key also works for writing.")))
                } else {
                    lines += [
                        .row(text("Usar para escrever", "Use for writing"),
                             text("Use a mesma chave do Gemini também para gerar texto.", "Use the same Gemini key for writing too.")),
                        .button("provider.geminiWrite", text("Usar esta chave também para escrever", "Use this key for writing too")),
                    ]
                }
            }
            if state.key.isEmpty, let service = entry.sharedKeyService,
               let use = SharedKeyService.Use.allCases.first(where: { $0.group == entry.functionGroup }) {
                let other = use.other
                let alsoTitle = other == .decision
                    ? text("Usar esta chave também para decidir", "Use this key for deciding too")
                    : text("Usar esta chave também para escrever", "Use this key for writing too")
                let sharedNote = other == .decision
                    ? text("A mesma chave também serve para decidir.", "The same key also works for deciding.")
                    : text("A mesma chave também serve para escrever.", "The same key also works for writing.")
                if provider.configuration.missingUses(of: service).contains(other) {
                    lines += [
                        .row(other == .decision ? text("Usar para decidir", "Use for deciding") : text("Usar para escrever", "Use for writing"), ""),
                        .button("provider.edit.otherUse", alsoTitle),
                    ]
                } else {
                    lines.append(.note(sharedNote))
                }
            }
        }

        if let plan = entry.openCodePlan {
            lines += [
                .row(text("Plano do OpenCode", "OpenCode plan"), text("Escolha como esta chave paga.", "Choose how this key pays.")),
                .list("provider.edit.plan", value: plan.rawValue, width: 200,
                      OpenCodePlan.allCases.map { .init(value: $0.rawValue, title: $0.title(preferredLanguages: languages)) }),
            ]
        }

        if entry.type == .claudeCodeSubscription {
            lines += [
                .row(text("Modelo", "Model"), ""),
                .list("provider.edit.claudeModel", value: entry.model, width: 200,
                      ClaudeCodeSubscriptionModel.suggestedModels.map { .init(value: $0, title: ClaudeCodeLabels.model($0)) }),
            ]
        } else {
            lines += [
                .row(text("Modelo", "Model"), state.loadingModels ? text("Carregando modelos…", "Loading models…") : ""),
                .text("provider.edit.model", value: entry.model, width: 260, hint: text("Nome do modelo", "Model name")),
            ]
        }
        if canList {
            lines.append(.button("provider.edit.models",
                                 state.loadingModels ? text("Carregando…", "Loading…") : text("Listar modelos", "List Models"),
                                 enabled: canConnect && !state.loadingModels && !state.testing))
        }
        if let catalog = state.modelCatalog {
            lines += [
                .row(text("Escolher modelo", "Choose model"),
                     text("Digite para filtrar e pressione Enter para escolher.", "Type to filter and press Enter to choose.")),
                .button("provider.edit.modelSearch.close", text("Fechar", "Close")),
                .search("provider.edit.modelSearch", value: entry.model,
                        hint: text("Buscar modelos", "Search models"),
                        of: text("de", "of"),
                        none: text("Nenhum modelo encontrado.", "No models found."),
                        rows: 7,
                        catalog.map { .init(value: $0, title: $0) }),
            ]
        }
        if let listError = state.modelListError {
            lines += [.row(""), .status(.bad, listError)]
        }

        lines.append(.row("", state.hasUnsavedChanges ? text("O teste salva as alterações.", "Testing saves your changes.") : ""))
        if let feedback = state.feedback {
            lines.append(.status(feedback.tone, feedback.message))
        }
        if entry.type == .claudeCodeSubscription {
            lines.append(.button(
                "provider.edit.testClaude",
                text("Testar conexão", "Test connection"),
                enabled: entry.enabled && !state.testing && provider.claudeState != nil
            ))
        } else {
            lines.append(.button(
                "provider.edit.test",
                entry.needsPaidTest ? text("Testar localmente", "Test Locally") : text("Testar conexão", "Test connection"),
                enabled: canConnect && entry.enabled && !state.testing
            ))
        }
        lines.append(.button("provider.edit.save", text("Salvar", "Save"), .main, enabled: !state.testing))
        if entry.type == .claudeCodeSubscription {
            lines.append(.note(text("O teste usa o limite do seu plano.", "The test counts toward your plan's usage limit.")))
        }

        if entry.needsPaidTest {
            lines += [
                .row(text("Chamada real", "Real call"),
                     text("O Jev não tem teste gratuito; esta opção faz uma chamada mínima paga para conferir a chave.",
                          "Jev has no free test; this option makes one minimal paid call to verify the key.")),
                .button("provider.edit.paidTest",
                        text("Testar com chamada real (pode custar centavos)", "Test with a Real Call (May Cost a Few Cents)"),
                        enabled: entry.enabled && !state.testing),
            ]
        }

        if entry.type == .geminiDecision || entry.type == .gemini {
            lines.append(.note(DecisionKeyHelp.geminiFreeTier(preferredLanguages: languages)))
        }

        return lines
    }

    private var addChoicesLines: [SettingsLine] {
        var lines: [SettingsLine] = [
            .group(text("Adicionar provedor", "Add provider")),
            .button("provider.back", text("Voltar à lista", "Back to list"), .link),
            .note(text("Escolha um provedor para somar à sua lista. Os provedores que você já tem continuam salvos.",
                       "Choose a provider to add to your list. The providers you already have stay saved.")),
        ]

        for kind in editing.newProviderChoices {
            lines += [
                .row(kind.title(preferredLanguages: languages), description(for: kind)),
                .button("provider.addKind:\(kind.rawValue)", text("Adicionar", "Add")),
            ]
        }

        for preset in provider.configuration.remainingPresets(on: .windows) {
            let groupTitle = preset.functionGroup.title(preferredLanguages: languages)
            lines += [
                .row(displayName(of: preset), "\(groupTitle) · \(preset.model)"),
                .button("provider.addPreset:\(preset.id.rawValue)", text("Adicionar", "Add")),
            ]
        }

        return lines
    }

    private func newProviderLines(_ state: ProviderPageState.NewState) -> [SettingsLine] {
        var lines: [SettingsLine] = [
            .group(state.kind.title(preferredLanguages: languages)),
            .button("provider.back", text("Voltar à lista", "Back to list"), .link),
        ]

        if let shared = state.shared {
            lines.append(.note(text("Uma chave só pode servir para decidir e para escrever.",
                                    "One key can be used for both deciding and writing.")))
            for use in shared.uses {
                lines += [
                    .row(use.switchTitle(preferredLanguages: languages)),
                    .toggle("provider.new.use:\(use.keyName)", shared.chosen.contains(use)),
                ]
            }
            if shared.service == .openCode {
                lines += [
                    .row(text("Plano do OpenCode", "OpenCode plan"), shared.planNote(preferredLanguages: languages)),
                    .list("provider.new.plan", value: shared.plan.rawValue, width: 200,
                          OpenCodePlan.allCases.map { .init(value: $0.rawValue, title: $0.title(preferredLanguages: languages)) }),
                ]
            }
            if shared.needsKey {
                lines += [
                    .row(text("Chave de API", "API key"),
                         text("A chave só vai para \(shared.service.host). Fica guardada no Gerenciador de Credenciais do Windows.",
                              "The key only goes to \(shared.service.host). Kept in the Windows Credential Manager.")),
                    .secret("provider.new.key", typed: !shared.key.isEmpty, hint: text("Cole sua chave de API", "Paste your API key")),
                ]
                if shared.keySaved {
                    lines.append(.button("provider.new.ownKey", text("Usar a chave salva", "Use saved key"), .link))
                }
            } else {
                lines += [
                    .row(text("Chave de API", "API key"),
                         text("Já existe uma chave salva do \(shared.service.displayName).", "A \(shared.service.displayName) key is already saved.")),
                    .button("provider.new.ownKey", text("Usar outra chave", "Use another key"), .link),
                ]
            }
            if let preset = state.kind.preset, let page = ProviderKeyPage.url(for: preset) {
                lines += [
                    .row(text("Onde pegar a chave", "Where to get a key"), page.absoluteString),
                    .button("provider.keyPage:\(preset.id.rawValue)", text("Conseguir uma chave", "Get a key"), .link),
                ]
            }
            for use in shared.uses where shared.chosen.contains(use) {
                let title = use == .decision ? text("Modelo para decidir", "Model for deciding") : text("Modelo para escrever", "Model for writing")
                let isLoading = state.loadingModels && state.listingUse == use
                lines += [
                    .row(title, isLoading ? text("Carregando modelos…", "Loading models…") : ""),
                    .text("provider.new.model:\(use.keyName)", value: shared.names[use] ?? "", width: 260, hint: text("Nome do modelo", "Model name")),
                    .button("provider.new.models:\(use.keyName)", isLoading ? text("Carregando…", "Loading…") : text("Listar modelos", "List Models"),
                            enabled: !state.loadingModels),
                ]
                if state.listingUse == use, let catalog = state.modelCatalog {
                    lines += [
                        .row(text("Escolher modelo", "Choose model"),
                             text("Digite para filtrar e pressione Enter para escolher.", "Type to filter and press Enter to choose.")),
                        .button("provider.new.modelSearch.close", text("Fechar", "Close")),
                        .search("provider.new.modelSearch", value: shared.names[use] ?? "",
                                hint: text("Buscar modelos", "Search models"),
                                of: text("de", "of"),
                                none: text("Nenhum modelo encontrado.", "No models found."),
                                rows: 7,
                                catalog.map { .init(value: $0, title: $0) }),
                    ]
                }
            }
            if let listError = state.modelListError {
                lines += [.row(""), .status(.bad, listError)]
            }
            lines.append(.row(""))
            if let feedback = state.feedback { lines.append(.status(feedback.tone, feedback.message)) }
            if shared.service == .openCode {
                lines.append(.button("provider.new.testKey", text("Testar chave", "Test Key"),
                                     enabled: !(shared.needsKey && shared.key.isEmpty) && !state.saving))
            }
            lines.append(.button("provider.new.save", text("Salvar provedor", "Save Provider"), .main, enabled: shared.canSave && !state.saving))
            return lines
        }

        if state.kind == .openAI || state.kind == .anthropic {
            lines += [
                .row(text("Nome do provedor", "Provider name")),
                .text("provider.new.title", value: state.title, width: 318, hint: text("Ex.: Meu servidor", "e.g. My server")),
                .row(text("Endereço da API", "API address")),
                .text("provider.new.address", value: state.address, width: 318, hint: "https://"),
            ]
        } else if state.kind != .chatGPT, let endpoint = state.kind.preset?.baseURL?.absoluteString {
            lines.append(.row(text("Endereço da API", "API address"), endpoint))
        }

        if state.kind == .chatGPT {
            lines += chatGPTLines(main: true)
        } else if state.kind != .claudeCode {
            lines += [
                .row(text("Chave de API", "API key"),
                     text("Ao listar modelos, a chave é enviada ao endereço acima. Confira o endereço antes de continuar.",
                          "Listing models sends the key to the address above. Check the address before you continue.")),
                .secret("provider.new.key", typed: !state.key.isEmpty, hint: text("Cole sua chave de API", "Paste your API key")),
            ]
            if let preset = state.kind.preset, let page = ProviderKeyPage.url(for: preset) {
                lines += [
                    .row(text("Onde pegar a chave", "Where to get a key"), page.absoluteString),
                    .button("provider.keyPage:\(preset.id.rawValue)", text("Conseguir uma chave", "Get a key"), .link),
                ]
            }
        }

        if state.kind == .claudeCode {
            lines += claudeStateLines(active: false, noticeID: "provider.new.claudeNotice")
            lines += [
                .row(text("Modelo", "Model"), ""),
                .list("provider.new.claudeModel", value: state.model, width: 200,
                      ClaudeCodeSubscriptionModel.suggestedModels.map { .init(value: $0, title: ClaudeCodeLabels.model($0)) }),
            ]
        } else {
            lines += [
                .row(text("Modelo", "Model"), state.loadingModels ? text("Carregando modelos…", "Loading models…") : ""),
                .text("provider.new.model", value: state.model, width: 260, hint: text("Nome do modelo", "Model name")),
            ]
            lines.append(.button("provider.new.models",
                                 state.loadingModels ? text("Carregando…", "Loading…") : text("Listar modelos", "List Models"),
                                 enabled: !state.loadingModels && (state.kind != .chatGPT || chatGPT.isConnected)))
        }
        if let catalog = state.modelCatalog {
            lines += [
                .row(text("Escolher modelo", "Choose model"),
                     text("Digite para filtrar e pressione Enter para escolher.", "Type to filter and press Enter to choose.")),
                .button("provider.new.modelSearch.close", text("Fechar", "Close")),
                .search("provider.new.modelSearch", value: state.model,
                        hint: text("Buscar modelos", "Search models"),
                        of: text("de", "of"),
                        none: text("Nenhum modelo encontrado.", "No models found."),
                        rows: 7,
                        catalog.map { .init(value: $0, title: $0) }),
            ]
        }
        if let listError = state.modelListError {
            lines += [.row(""), .status(.bad, listError)]
        }

        lines.append(.row(""))
        if let feedback = state.feedback { lines.append(.status(feedback.tone, feedback.message)) }
        lines.append(.button("provider.new.save", text("Salvar provedor", "Save Provider"),
                             state.kind != .chatGPT || chatGPT.isConnected ? .main : .plain, enabled: !state.saving))
        return lines
    }

    // MARK: - Badges & labels

    private func displayName(of entry: ConfiguredProvider) -> String {
        if entry.type == .claudeCodeSubscription {
            return NewProvider.claudeCode.title(preferredLanguages: languages)
        }
        return entry.displayName ?? entry.type.defaultDisplayName(on: .windows)
    }

    /// Disambiguates entries that share the same display name so screen readers can tell rows apart.
    private func uniqueDisplayName(of entry: ConfiguredProvider) -> String {
        let base = displayName(of: entry)
        let sameCount = provider.configuration.providers.filter { displayName(of: $0) == base }.count
        return sameCount > 1 ? "\(base) (\(entry.id.rawValue))" : base
    }

    private func badge(for entry: ConfiguredProvider) -> SettingsLine {
        guard entry.enabled else {
            return .status(.plain, text("Desativado", "Disabled"))
        }
        if entry.type == .claudeCodeSubscription {
            if let state = provider.claudeState {
                return .status(state == .ready ? .ok : .plain, ClaudeCodeLabels.status(state, preferredLanguages: languages))
            }
            return .status(.plain, ClaudeCodeLabels.status(nil, preferredLanguages: languages))
        }
        if entry.type == .chatGPTSubscription, chatGPT.phase == .waiting {
            return .status(.plain, text("Aguardando login…", "Waiting for sign-in…"))
        }
        if let issue = provider.issues.first(where: { $0.providerID == entry.id }) {
            if let problem = issue.secretAccessProblem {
                return .status(.bad, problem.shortLabel(preferredLanguages: languages, on: .windows))
            }
            if issue.kind == .missingSecret {
                let label = entry.type == .chatGPTSubscription
                    ? text("Entre com o ChatGPT", "Sign In with ChatGPT")
                    : text("Falta a chave", "Key missing")
                return .status(.plain, label)
            }
            return .status(.bad, text("Indisponível", "Unavailable"))
        }
        if entry.type == .chatGPTSubscription, !chatGPT.isConnected {
            return .status(.plain, chatGPT.phase == .loading
                ? text("Verificando conta…", "Checking account…")
                : text("Entre com o ChatGPT", "Sign In with ChatGPT"))
        }
        let status = provider.connectionStatuses[entry.id] ?? ProviderConnectionStatus(providerID: entry.id, state: .keySaved)
        switch status.state {
        case .verified:
            return .status(.ok, status.label(preferredLanguages: languages))
        case .failed:
            return .status(.bad, status.label(preferredLanguages: languages))
        case .keySaved:
            if entry.secretRef == nil {
                return .status(.plain, text("Ainda não testado", "Not tested yet"))
            }
            if entry.type == .chatGPTSubscription, case let .connected(email) = chatGPT.phase {
                return .status(.ok, status.labelPtBR(for: entry, account: .connected(email: email), preferredLanguages: languages))
            }
            return .status(.plain, status.label(preferredLanguages: languages))
        }
    }

    private func connectionError(for entry: ConfiguredProvider) -> String? {
        if let message = provider.connectionErrors[entry.id] { return message }
        guard let status = provider.connectionStatuses[entry.id], status.state == .failed else { return nil }
        return status.detail(preferredLanguages: languages, on: .windows)
    }

    private func description(for kind: NewProvider) -> String {
        switch kind {
        case .openCode:
            return text("Uma chave para decidir e escrever (Saldo da API ou Plano Go).", "One key for deciding and writing (API Balance or Go Plan).")
        case .quebraGalho:
            return text("Uma chave para decidir e escrever (formato OpenAI).", "One key for deciding and writing (OpenAI format).")
        case .quebraGalhoAnthropic:
            return text("Escreve respostas no formato Anthropic.", "Writes answers in Anthropic format.")
        case .claudeCode:
            return text("Usa a sua assinatura do Claude instalada neste computador.", "Uses your Claude subscription installed on this computer.")
        case .openAI:
            return text("Qualquer servidor com API compatível com OpenAI.", "Any server with an OpenAI-compatible API.")
        case .anthropic:
            return text("Qualquer servidor com API compatível com Anthropic.", "Any server with an Anthropic-compatible API.")
        case .chatGPT:
            return text("Usa o seu plano do ChatGPT.", "Uses your ChatGPT plan.")
        }
    }
}

private extension String {
    func dropPrefix(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}

private extension SharedKeyService.Use {
    var keyName: String { self == .decision ? "decision" : "text" }

    static func fromKey(_ raw: String) -> SharedKeyService.Use? {
        switch raw {
        case "decision": .decision
        case "text": .text
        default: nil
        }
    }
}
