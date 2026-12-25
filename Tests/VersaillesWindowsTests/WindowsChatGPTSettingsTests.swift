import CWinNative
import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

private let provider = ChatGPTSubscriptionGenerator.Configuration.defaultID.rawValue
private let sessionName = "provider.chatgpt.session"

private extension [SettingsLine] {
    func button(_ id: String) -> (title: String, look: SettingsLine.Look, enabled: Bool)? {
        for case let .button(found, title, look, enabled) in self where found == id { return (title, look, enabled) }
        return nil
    }
}

/// Settings with a ChatGPT that is only pretend, and a browser that comes back by itself.
@MainActor
private func signingIn(
    _ openAI: FakeOpenAI, _ browser: FakeBrowser, languages: [String] = ["pt-BR"], saved: [ConfiguredProvider] = [.chatGPTSubscription()]
) async throws -> Bench {
    let bench = try Bench(languages: languages, saved: saved, web: openAI.transport) {
        $0.openSignIn = { url in
            openAI.remember(url)
            return browser.visit(url) { $0 + "&code=c1&client_id=oaiapp_new" }
        }
    }
    await bench.take("window.activated\t")
    return bench
}

/// The operation under way is over and the page has heard of it.
private func settled(_ bench: Bench) async {
    await bench.settings.chatGPTModel?.settle()
    // A sign-in that failed reaches the page in a turn yielded after this wait, maybe not yet there.
    await pollWhile { await bench.settings.chatGPT.phase == .waiting }
    let turns = await bench.settings.turns
    await withCheckedContinuation { done in _ = turns.yield { _ in done.resume() } }
}

@MainActor
@Suite("Settings: the ChatGPT account", .timeLimit(.minutes(5)))
struct WindowsChatGPTSettingsTests {
    @Test(arguments: ["pt-BR", "en-US"]) func thePersonComesInAndGoesOutOnTheProvidersPage(_ language: String) async throws {
        let portuguese = language == "pt-BR"
        func say(_ pt: String, _ en: String) -> String { portuguese ? pt : en }
        let openAI = try await FakeOpenAI(), browser = FakeBrowser()
        let bench = try await signingIn(openAI, browser, languages: [language])
        defer { bench.end() }
        var lines = await bench.settings.lines
        #expect(lines.contains(.status(.plain, say("Entre com o ChatGPT", "Sign In with ChatGPT"))))

        await bench.take("provider.edit:\(provider)\t")
        lines = await bench.settings.lines
        #expect(lines.button("provider.chatgpt.signIn")?.title == say("Entrar com ChatGPT", "Sign In with ChatGPT"))
        // Enter in the model field saves, as before: it does not open the browser.
        #expect(lines.button("provider.chatgpt.signIn")?.look == .plain)
        #expect(lines.button("provider.chatgpt.otherAccount") == nil)
        #expect(lines.button("provider.chatgpt.eligibility") != nil)
        #expect(lines.button("provider.edit.test")?.enabled == false)
        #expect(lines.button("provider.edit.models")?.enabled == false)

        await bench.take("provider.chatgpt.signIn\t")
        await settled(bench)
        lines = await bench.settings.lines
        let notice = say("Você está usando seu plano do ChatGPT", "You're using your ChatGPT plan")
        #expect(lines.contains(.row(say("Conta do ChatGPT", "ChatGPT account"), "ana@example.com")))
        #expect(lines.contains(.status(.ok, say("Conectado", "Connected"))))
        #expect(lines.contains(.note(notice)))
        #expect(lines.button("provider.chatgpt.signOut")?.title == say("Sair", "Sign Out"))
        #expect(lines.button("provider.edit.test")?.enabled == true)
        #expect(lines.button("provider.edit.models")?.enabled == true)
        #expect(bench.asked.take().contains("session"), "the session is built again with the account")
        await bench.take("provider.chatgpt.usage\t")
        #expect(bench.asked.take().contains("url \(ChatGPTSubscriptionError.manageUsageURL.absoluteString)"))

        // The notice about the plan is shown once.
        await bench.take("provider.back\t")
        lines = await bench.settings.lines
        #expect(lines.contains(.status(.ok, say("Conectado como ana@example.com", "Connected as ana@example.com"))))
        await bench.take("provider.edit:\(provider)\t")
        lines = await bench.settings.lines
        #expect(!lines.contains(.note(notice)))

        // Turning it off is not signing out.
        await bench.take("provider.back\t", "provider.toggle:\(provider)\t0")
        #expect(try await bench.key(sessionName) != nil)
        await bench.take("provider.toggle:\(provider)\t1", "provider.edit:\(provider)\t", "provider.chatgpt.signOut\t")
        await settled(bench)
        #expect(try await bench.key(sessionName) == nil)
        lines = await bench.settings.lines
        #expect(lines.button("provider.chatgpt.signIn")?.title == say("Entrar com ChatGPT", "Sign In with ChatGPT"))
        #expect(lines.button("provider.chatgpt.otherAccount")?.title == say("Usar outra conta", "Use Another Account"))
        #expect(!lines.contains { if case .status(.bad, _) = $0 { true } else { false } }, "the service confirmed it")
        #expect(MacWords.found(in: SettingsLine.encode(lines).replacingOccurrences(of: "Português", with: "")) == [])

        // Another account registers again instead of going back to the saved one.
        await bench.take("provider.chatgpt.otherAccount\t")
        await settled(bench)
        #expect(browser.query["client_id"] == "dynamic_agent_client")
    }

    @Test(arguments: ["pt-BR", "en-US"]) func wrongAccountWithoutSavedEmailOffersAnotherAccountOnScreen(_ language: String) async throws {
        let portuguese = language == "pt-BR"
        func say(_ pt: String, _ en: String) -> String { portuguese ? pt : en }
        let openAI = try await FakeOpenAI()
        let store = InMemorySecretStore()
        try await ChatGPTSession(secretStore: store, transport: openAI.transport)
            .save(ChatGPTRegistration(hostID: "urn:uuid:saved", clientID: "oaiapp_new", subject: "someone-else"))
        let browser = FakeBrowser()
        let bench = try Bench(languages: [language], saved: [.chatGPTSubscription()], secrets: store, web: openAI.transport) {
            $0.openSignIn = { url in
                openAI.remember(url)
                return browser.visit(url) { $0 + "&code=c1&client_id=oaiapp_new" }
            }
        }
        defer { bench.end() }
        await bench.take("window.activated\t", "provider.edit:\(provider)\t", "provider.chatgpt.signIn\t")
        await settled(bench)
        let lines = await bench.settings.lines
        #expect(lines.button("provider.chatgpt.signOut") == nil)
        #expect(lines.button("provider.chatgpt.otherAccount")?.title == say("Usar outra conta", "Use Another Account"))
        // The sentence is in the language of the program, which no test changes: each language's is read from the error.
        #expect(lines.contains(.status(.bad, ChatGPTSignInError.wrongAccount.messagePtBR)))
        let said = ChatGPTSignInError.wrongAccount.message(preferredLanguages: [language])
        #expect(said.contains(say("Usar outra conta", "Use Another Account")))
        #expect(!said.lowercased().contains("saia") && !said.lowercased().contains("sign out"))

        await bench.take("provider.chatgpt.otherAccount\t")
        await settled(bench)
        #expect(browser.query["client_id"] == "dynamic_agent_client")
    }

    @Test(arguments: ["pt-BR", "en-US"]) func aSignInThatWaitsCanBeCancelled(_ language: String) async throws {
        let portuguese = language == "pt-BR"
        let openAI = try await FakeOpenAI()
        let bench = try Bench(languages: [language], saved: [.chatGPTSubscription()], web: openAI.transport) {
            $0.openSignIn = { _ in true }
        }
        defer { bench.end() }
        await bench.take("window.activated\t", "provider.edit:\(provider)\t", "provider.chatgpt.signIn\t")
        var lines = await bench.settings.lines
        #expect(lines.button("provider.chatgpt.cancel")?.title == (portuguese ? "Cancelar login" : "Cancel Sign-In"))
        #expect(lines.button("provider.chatgpt.signIn") == nil)

        await bench.take("provider.back\t")
        lines = await bench.settings.lines
        #expect(lines.contains(.status(.plain, portuguese ? "Aguardando login…" : "Waiting for sign-in…")))

        // Closing the window does not end it, as on the Mac.
        await bench.take("window.closed\t", "window.activated\t", "provider.edit:\(provider)\t")
        lines = await bench.settings.lines
        #expect(lines.button("provider.chatgpt.cancel") != nil)

        await bench.take("provider.chatgpt.cancel\t")
        await pollWhile { await bench.settings.chatGPT.phase == .waiting }
        lines = await bench.settings.lines
        #expect(lines.contains(.status(.bad, ChatGPTSignInError.cancelled.messagePtBR)))
        #expect(lines.button("provider.chatgpt.signIn")?.title == (portuguese ? "Tente de novo" : "Try Again"))
    }

    @Test func signingOutEndsTheSessionInUseAndSaysWhenItWasNotConfirmed() async throws {
        let openAI = try await FakeOpenAI(revokeStatus: 400), browser = FakeBrowser()
        let bench = try await signingIn(openAI, browser)
        defer { bench.end() }
        await bench.take("provider.edit:\(provider)\t", "provider.chatgpt.signIn\t")
        await settled(bench)
        // What the text generator holds.
        let inUse = ChatGPTSession(secretStore: bench.secrets, transport: openAI.transport)
        #expect(try await inUse.accessToken() == Secret("access-1"))

        await bench.take("provider.chatgpt.signOut\t")
        await settled(bench)
        await #expect(throws: ChatGPTSubscriptionError.signInRequired) { try await inUse.accessToken() }
        #expect(try await bench.key(sessionName) == nil)
        let lines = await bench.settings.lines
        #expect(lines.contains(.status(.bad, ChatGPTSignInModel.unconfirmedSignOut(on: .windows))))
    }

    @Test func addingChatGPTAsksForTheAccountBeforeTheModels() async throws {
        let openAI = try await FakeOpenAI(), browser = FakeBrowser()
        let bench = try await signingIn(openAI, browser, saved: [])
        defer { bench.end() }
        await bench.take("provider.add\t")
        var lines = await bench.settings.lines
        #expect(lines.button("provider.addKind:chatGPT") != nil)

        await bench.take("provider.addKind:chatGPT\t")
        lines = await bench.settings.lines
        #expect(lines.button("provider.chatgpt.signIn")?.look == .main)
        #expect(lines.button("provider.new.save")?.look == .plain)
        #expect(lines.button("provider.new.models")?.enabled == false)
        #expect(!lines.contains { $0.id == "provider.new.key" })

        await bench.take("provider.chatgpt.signIn\t")
        await settled(bench)
        lines = await bench.settings.lines
        #expect(lines.button("provider.new.models")?.enabled == true)
        #expect(lines.button("provider.new.save")?.look == .main)

        await bench.take("provider.new.save\t")
        let saved = try bench.store.load().providers
        #expect(saved.map(\.type) == [.chatGPTSubscription])
    }

    @Test func theVoiceOverTheInternetNeverBorrowsTheSession() throws {
        let only = ProvidersConfiguration(providers: [.chatGPTSubscription()])
        let next = try WindowsProviderForm.speech(on: true, in: only)
        #expect(WindowsProviderForm.current(in: next) == nil)
        let speech = try #require(WindowsProviderForm.speech(in: next))
        #expect(speech.secretRef != ChatGPTSecretStoreAdapter.ref(for: .session))
        #expect(speech.baseURL == nil)
    }
}

/// The moments of the account, for the eye and for the smallest window.
@MainActor
private func moments(_ language: String) async throws -> [(name: String, lines: [SettingsLine])] {
    var all: [(String, [SettingsLine])] = []
    let openAI = try await FakeOpenAI(revokeStatus: 400), browser = FakeBrowser()
    let waiting = try Bench(languages: [language], saved: [.chatGPTSubscription()], web: openAI.transport) { $0.openSignIn = { _ in true } }
    defer { waiting.end() }
    await waiting.take("window.activated\t", "provider.edit:\(provider)\t")
    all.append(("signed-out", await waiting.settings.lines))
    await waiting.take("provider.chatgpt.signIn\t")
    all.append(("waiting", await waiting.settings.lines))
    await waiting.take("provider.chatgpt.cancel\t")
    await pollWhile { await waiting.settings.chatGPT.phase == .waiting }
    all.append(("cancelled", await waiting.settings.lines))

    let bench = try await signingIn(openAI, browser, languages: [language])
    defer { bench.end() }
    await bench.take("provider.edit:\(provider)\t", "provider.chatgpt.signIn\t")
    await settled(bench)
    all.append(("connected", await bench.settings.lines))
    await bench.take("provider.chatgpt.signOut\t")
    await settled(bench)
    all.append(("signed-out-unconfirmed", await bench.settings.lines))
    return all
}

extension WindowsPillTests {
    @MainActor @Test(arguments: ["pt-BR", "en-US"]) func theChatGPTAccountFitsTheSmallestWindow(_ language: String) async throws {
        let all = try await moments(language)
        let settings = HiddenSettings(all[0].lines, .providers)
        defer { settings.host.stop() }
        for (name, lines) in all {
            settings.open(lines, .providers)
            for scale in [96, 120, 144, 192] {
                settings.size(760, 520, scale: scale)
                #expect(settings.misplaced(scale: scale) == [], "\(name) at \(scale)")
            }
        }
    }

    /// For the eye, as in `pictures`.
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_PICTURES"] != nil), arguments: ["pt-BR", "en-US"])
    func picturesOfTheChatGPTAccount(_ language: String) async throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let all = try await moments(language)
        for light in [true, false] {
            try withWindows(light: light) {
                let settings = HiddenSettings(all[0].lines, .providers)
                defer { settings.host.stop() }
                settings.size(860, 680, scale: 96)
                for (name, lines) in all {
                    settings.open(lines, .providers)
                    let file = "chatgpt-\(language)-\(light ? "light" : "dark")-\(name).png"
                    try picture(of: #require(settings.window)).write(to: folder.appendingPathComponent(file))
                }
            }
        }
    }
}
