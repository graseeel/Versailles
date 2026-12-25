import Foundation
import VersaillesProviders
import VersaillesRuntime

/// What the Providers page shows of the ChatGPT account, copied from the model of the main thread.
struct ChatGPTPageState: Equatable, Sendable {
    var phase = ChatGPTSignInModel.Phase.loading
    var message: String?
    var retryNewAccount = false
    var showsAnotherAccount = false
    var showPlanNotice = false
    /// What the control said the last time it was on screen: a new saying may show the plan notice, which is shown once.
    var seen: String?
    var isConnected: Bool { if case .connected = phase { true } else { false } }
}

/// "Sign In with ChatGPT", for the ChatGPT provider, where the others have the API key. The model and the flow are the
/// Mac's (`ChatGPTSignInModel`); this is what the page says of them.
extension WindowsSettings {
    /// One model for as long as the app is open, so that closing the window does not end a sign-in under way.
    func account() async -> ChatGPTSignInModel {
        if let chatGPTModel { return chatGPTModel }
        let turns = turns
        let made = await ChatGPTSignInModel(
            secretStore: secrets, transport: transport, defaults: defaults, openBrowser: outside.openSignIn,
            onChange: { _ in turns.yield { await $0.chatGPTAccountChanged() } })
        // Another turn may have made it while this one waited.
        if let chatGPTModel { return chatGPTModel }
        chatGPTModel = made
        return made
    }

    func takeChatGPT(_ action: String) async {
        let model = await account()
        switch action {
        case "signIn": await model.signIn(newAccount: model.retryNewAccount)
        case "otherAccount": await model.signIn(newAccount: !model.retryNewAccount)
        case "cancel": await model.cancel()
        case "signOut": await model.signOut()
        case "usage": return outside.openURL(ChatGPTSubscriptionError.manageUsageURL)
        case "eligibility": return outside.openURL(ChatGPTSubscriptionError.eligibilityURL)
        default: return
        }
        await readChatGPT()
        // What the operation ends in comes by itself, maybe minutes later.
        let turns = turns
        Task {
            await model.settle()
            turns.yield { await $0.chatGPTSettled() }
        }
    }

    private func chatGPTSettled() async {
        await readChatGPT()
        showChanges()
    }

    /// Reads the saved account, when there is a ChatGPT provider or one is being added.
    func loadChatGPT() async {
        if showsChatGPT || provider.configuration.providers.contains(where: { $0.type == .chatGPTSubscription }) {
            await account().load()
        }
        await readChatGPT()
    }

    func readChatGPT() async {
        guard let model = chatGPTModel else { return }
        let now = await MainActor.run {
            (phase: model.phase, message: model.message, retry: model.retryNewAccount, another: model.showsAnotherAccount)
        }
        (chatGPT.phase, chatGPT.message, chatGPT.retryNewAccount, chatGPT.showsAnotherAccount) = (now.phase, now.message, now.retry, now.another)
        let seen = showsChatGPT ? "\(now.phase) \(now.message ?? "")" : nil
        guard seen != chatGPT.seen else { return }
        chatGPT.seen = seen
        chatGPT.showPlanNotice = seen == nil ? false : await model.takePlanNotice()
    }

    /// After a sign-in or a sign-out: the last test no longer speaks of this account, and the session is built again.
    private func chatGPTAccountChanged() async {
        let id = ChatGPTSubscriptionGenerator.Configuration.defaultID
        updateConnectionRecords { $0.removeAll { $0.providerID == id } }
        provider.connectionErrors[id] = nil
        await inspectProviders()
        await readChatGPT()
        await refreshWelcomeAfterProviderSave()
        _ = outside.sessionPartsChanged()
        showChanges()
    }

    private var showsChatGPT: Bool {
        switch provider.mode {
        case let .edit(state): state.entry.type == .chatGPTSubscription
        case let .addKind(state): state.kind == .chatGPT
        default: false
        }
    }

    /// `main`: the sign-in button is the one of the page. Not where Enter in a field already saves.
    func chatGPTLines(main: Bool) -> [SettingsLine] {
        let title = text("Conta do ChatGPT", "ChatGPT account")
        var lines: [SettingsLine] = []
        switch chatGPT.phase {
        case .loading:
            lines.append(.row(title, text("Verificando conta…", "Checking account…")))
        case .signedOut:
            lines += [
                .row(title, text("O login abre no navegador. Use seu plano para gerar texto sem chave de API.",
                                 "Sign-in opens in your browser. Use your plan to generate text without an API key.")),
                .button("provider.chatgpt.signIn",
                        chatGPT.message == nil ? text("Entrar com ChatGPT", "Sign In with ChatGPT") : text("Tente de novo", "Try Again"),
                        main ? .main : .plain),
            ]
            if chatGPT.showsAnotherAccount {
                lines.append(.button("provider.chatgpt.otherAccount",
                                     chatGPT.retryNewAccount ? text("Usar conta anterior", "Use Previous Account")
                                         : text("Usar outra conta", "Use Another Account")))
            }
        case .waiting:
            lines += [
                .row(title, text("Continue no navegador…", "Continue in your browser…")),
                .button("provider.chatgpt.cancel", text("Cancelar login", "Cancel Sign-In")),
            ]
        case let .connected(email):
            lines += [
                .row(title, email ?? ""),
                .status(.ok, text("Conectado", "Connected")),
                .button("provider.chatgpt.signOut", text("Sair", "Sign Out")),
            ]
            if chatGPT.showPlanNotice {
                lines.append(.note(text("Você está usando seu plano do ChatGPT", "You're using your ChatGPT plan")))
            }
            lines += [.row(""), .button("provider.chatgpt.usage", text("Gerenciar uso", "Manage Usage"), .link)]
        }
        if let message = chatGPT.message {
            lines += [.row(""), .status(.bad, message)]
        }
        if case .signedOut = chatGPT.phase {
            lines += [
                .row(""),
                .button("provider.chatgpt.eligibility",
                        text("Disponível para planos elegíveis do ChatGPT", "Available for eligible ChatGPT plans"), .link),
            ]
        }
        return lines
    }
}
