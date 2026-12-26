import Foundation
import Testing
import WinSDK
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
@testable import VersaillesWindows

/// In-memory `SecretStore` stub for `ChainedSecretStore` tests.
private final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Secret] = [:]

    func secret(for ref: SecretRef) async throws -> Secret? {
        lock.withLock { values[ref.name] }
    }

    func setSecret(_ secret: Secret, for ref: SecretRef) async throws {
        lock.withLock { values[ref.name] = secret }
    }

    func removeSecret(for ref: SecretRef) async throws {
        lock.withLock { values[ref.name] = nil }
    }
}

@Suite("WindowsOverlay confirmations")
struct WindowsOverlayConfirmationTests {
    private func makeRequest(expiresIn interval: TimeInterval = 30) -> ConfirmationRequest {
        ConfirmationRequest(
            id: UUID(),
            summary: "test confirmation",
            risk: .medium,
            step: ActionStep(id: UUID(), action: .wait(milliseconds: 1), origin: .planner),
            expiresAt: Date().addingTimeInterval(interval)
        )
    }

    /// Waits until the request has registered its continuation (or ~1s
    /// elapses), so resolve/cancel never race the registration.
    private func waitForPending(_ overlay: WindowsOverlay) async {
        for _ in 0..<100 where overlay.pendingConfirmationCount == 0 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    @Test("approved resolution returns true")
    func approved() async {
        let overlay = WindowsOverlay(headless: true)
        let request = makeRequest()
        let task = Task { await overlay.requestConfirmation(request) }
        await waitForPending(overlay)
        overlay.resolveConfirmation(id: request.id.uuidString, approved: true)
        #expect(await task.value == true)
    }

    @Test("denied resolution returns false")
    func denied() async {
        let overlay = WindowsOverlay(headless: true)
        let request = makeRequest()
        let task = Task { await overlay.requestConfirmation(request) }
        await waitForPending(overlay)
        overlay.resolveConfirmation(id: request.id.uuidString, approved: false)
        #expect(await task.value == false)
    }

    @Test("the agent test declines the presented question without approving it")
    func agentTestDeclines() async {
        let overlay = WindowsOverlay(headless: true)
        let request = makeRequest()
        let task = Task { await overlay.requestConfirmation(request) }
        await waitForPending(overlay)
        overlay.declinePresentedConfirmation()
        #expect(await task.value == false)
        #expect(overlay.pendingConfirmationCount == 0)
    }

    @Test("expiry resolves false automatically")
    func expires() async {
        let overlay = WindowsOverlay(headless: true)
        #expect(await overlay.requestConfirmation(makeRequest(expiresIn: 0.08)) == false)
    }

    @Test("task cancellation resolves false")
    func cancelled() async {
        let overlay = WindowsOverlay(headless: true)
        let task = Task { await overlay.requestConfirmation(makeRequest()) }
        await waitForPending(overlay)
        task.cancel()
        #expect(await task.value == false)
    }

    @Test("what the Mac refuses to ask is not asked")
    func refusesWhatTheMacRefuses() async {
        var blocked = makeRequest(), empty = makeRequest()
        blocked.step.risk = .blocked
        empty.summary = "  "
        for request in [blocked, empty] {
            let overlay = WindowsOverlay(headless: true)
            let asked = Task { await overlay.requestConfirmation(request) }
            await waitForPending(overlay)
            overlay.resolveConfirmation(id: request.id.uuidString, approved: true)
            #expect(await asked.value == false)
        }
    }

    @Test("a new question answers no to the one before, and a yes meant for it approves nothing")
    func aNewQuestionTakesItsPlace() async {
        let overlay = WindowsOverlay(headless: true)
        let first = makeRequest(), second = makeRequest()
        await overlay.inviteSpokenAnswer("a segunda", to: second.id)
        let before = Task { await overlay.requestConfirmation(first) }
        await waitForPending(overlay)
        let after = Task { await overlay.requestConfirmation(second) }
        for _ in 0..<100 where overlay.presentedHint != "a segunda" { try? await Task.sleep(for: .milliseconds(10)) }
        overlay.resolveConfirmation(id: first.id.uuidString, approved: true)
        #expect(await before.value == false)
        overlay.resolveConfirmation(id: second.id.uuidString, approved: true)
        #expect(await after.value == true)
    }

    @Test("inviteSpokenAnswer buffers before confirmation, yields to hint, and clears")
    func spokenAnswerInvitation() async {
        let overlay = WindowsOverlay(headless: true)
        let request = makeRequest()
        await overlay.inviteSpokenAnswer("Diga confirmar ou cancelar", to: request.id)
        #expect(overlay.presentedHint == nil)

        let task = Task { await overlay.requestConfirmation(request) }
        await waitForPending(overlay)
        #expect(overlay.presentedHint == "Diga confirmar ou cancelar")

        await overlay.showConfirmationHint("Segure o atalho e diga pode mandar")
        #expect(overlay.presentedHint == "Segure o atalho e diga pode mandar")

        await overlay.inviteSpokenAnswer(nil, to: request.id)
        overlay.resolveConfirmation(id: request.id.uuidString, approved: true)
        #expect(await task.value == true)
        #expect(overlay.presentedHint == nil)
    }
}

@Suite("ChainedSecretStore")
struct ChainedSecretStoreTests {
    /// `provider.openai.apiKey` maps to `OPENAI_API_KEY` in EnvironmentSecretStore.
    private let ref = SecretRef(name: "provider.openai.apiKey")

    @Test("primary wins over fallback")
    func primaryWins() async throws {
        let primary = InMemorySecretStore()
        let fallback = EnvironmentSecretStore(environment: ["OPENAI_API_KEY": "env-secret"])
        let store = ChainedSecretStore(primary: primary, fallback: fallback)
        try await primary.setSecret(Secret("primary-secret"), for: ref)
        #expect(try await store.secret(for: ref)?.reveal() == "primary-secret")
    }

    @Test("falls back when primary has no value")
    func fallsBack() async throws {
        let primary = InMemorySecretStore()
        let fallback = EnvironmentSecretStore(environment: ["OPENAI_API_KEY": "env-secret"])
        let store = ChainedSecretStore(primary: primary, fallback: fallback)
        #expect(try await store.secret(for: ref)?.reveal() == "env-secret")
    }

    @Test("writes always go to the primary store")
    func writesGoToPrimary() async throws {
        let primary = InMemorySecretStore()
        let fallback = EnvironmentSecretStore(environment: ["OPENAI_API_KEY": "env-secret"])
        let store = ChainedSecretStore(primary: primary, fallback: fallback)
        try await store.setSecret(Secret("written"), for: ref)
        #expect(try await primary.secret(for: ref)?.reveal() == "written")
        // Primary now shadows the fallback value.
        #expect(try await store.secret(for: ref)?.reveal() == "written")
    }

    @Test("removeSecret succeeds even with a read-only fallback")
    func removeWithReadOnlyFallback() async throws {
        let primary = InMemorySecretStore()
        let fallback = EnvironmentSecretStore(environment: ["OPENAI_API_KEY": "env-secret"])
        let store = ChainedSecretStore(primary: primary, fallback: fallback)
        try await primary.setSecret(Secret("temporary"), for: ref)
        try await store.removeSecret(for: ref)
        #expect(try await primary.secret(for: ref) == nil)
        // The env fallback still answers for its own mapped variable.
        #expect(try await store.secret(for: ref)?.reveal() == "env-secret")
    }
}

@Suite("WindowsSessionAssembly")
struct WindowsSessionAssemblyTests {
    @Test("headless assembly starts and stops cleanly", .timeLimit(.minutes(2)))
    func startAndStop() async {
        let assembly = WindowsSessionAssembly(voicesFolder: folderWithNoVoices())
        await assembly.start()
        await assembly.stop()
    }
}

@Suite("WindowsSessionAssembly settings")
struct WindowsSessionAssemblySettingsTests {
    /// Isolated assembly: temporary providers.json + in-memory secrets, so
    /// tests never touch the real user config or Credential Manager.
    private func makeAssembly() throws -> (WindowsSessionAssembly, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-win-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = ConfigurationStore(fileURL: dir.appendingPathComponent("providers.json"))
        return (WindowsSessionAssembly(secrets: InMemorySecretStore(), configurationStore: store, voicesFolder: folderWithNoVoices()), dir)
    }

    @Test("in the microphone left open, only what is for the assistant is a request", .timeLimit(.minutes(2)))
    func openMicrophoneRule() async throws {
        let (assembly, dir) = try makeAssembly()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(!assembly.isForTheConversation("abre o navegador", soundPlaying: false), "nothing to route with yet")
        await assembly.start()
        #expect(assembly.isForTheConversation("abre o navegador", soundPlaying: false))
        #expect(!assembly.isForTheConversation("e depois ela disse que vinha jantar", soundPlaying: false))
        // Over a video, whose words these could be: only its name, or what moves the screen.
        #expect(!assembly.isForTheConversation("abre o navegador", soundPlaying: true))
        #expect(assembly.isForTheConversation("rola para baixo", soundPlaying: true))
        #expect(assembly.isForTheConversation("Versailles, abre o navegador", soundPlaying: true))
        await assembly.stop()
    }

    @Test("a few words go on with what was just answered, in silence and until it is forgotten", .timeLimit(.minutes(2)))
    func openMicrophoneGoesOn() async throws {
        let (assembly, dir) = try makeAssembly()
        defer { try? FileManager.default.removeItem(at: dir) }
        await assembly.start()
        #expect(!assembly.isForTheConversation("menos 200", soundPlaying: false), "nothing to go on with yet")
        let sum = try #require(SpokenArithmetic.answer("quanto é 500 mais 300", locale: "pt-BR"))
        assembly.recentRequest.conversation.note(
            .init(said: "quanto é 500 mais 300", outcome: .answered(sum.text), thread: .sum(sum.value)), at: .now)
        #expect(assembly.isForTheConversation("menos 200", soundPlaying: false))
        #expect(!assembly.isForTheConversation("menos 200", soundPlaying: true), "a video says such things too")
        assembly.recentRequest.conversation.forget()
        #expect(!assembly.isForTheConversation("menos 200", soundPlaying: false))
        await assembly.stop()
    }

    @Test("the open microphone answers which one was meant", .timeLimit(.minutes(2)))
    func openMicrophoneAnswersWhichOne() async throws {
        let (assembly, dir) = try makeAssembly()
        defer { try? FileManager.default.removeItem(at: dir) }
        await assembly.start()
        #expect(!assembly.isForTheConversation("o da Débora", soundPlaying: false))
        let items = ["Débora Lima", "Caio Prado"].map { name in
            ItemButtonFinder.Item(
                holder: nil, button: ScreenElement(id: ElementID(rawValue: name), role: .button, rawRole: "Button", label: "Curtir"), isDone: false,
                name: name, isPerson: true, opening: TextNormalizer.words(TextNormalizer.normalize(name)),
                words: TextNormalizer.words(TextNormalizer.normalize(name)), frame: nil)
        }
        let screen = AccessibilitySnapshot(app: AppRef(bundleID: "exemplo", name: "Exemplo", pid: 1), windowTitle: "Exemplo", elements: items.map(\.button), capturedAt: Date())
        let request = try #require(ItemRequest.read("curte esse post"))
        assembly.recentRequest.ask(ItemQuestion(request, said: "curte esse post", by: .person, items: items, on: screen), at: .now)
        #expect(assembly.isForTheConversation("o da Débora", soundPlaying: false))
        #expect(!assembly.isForTheConversation("o da Débora", soundPlaying: true))
        await assembly.stop()
    }

    @Test("a screen that takes too long to read is a no")
    func answersOnlyInTime() async {
        // Neither ends by itself: only being given up on ends it.
        let forever: @Sendable () async -> Void = { try? await Task.sleep(for: .seconds(3600)) }
        #expect(await WindowsSessionAssembly.answers(before: forever) { true })
        #expect(await !WindowsSessionAssembly.answers(before: forever) { false })
        #expect(await !WindowsSessionAssembly.answers(before: {}) { await forever(); return true })
    }

    /// Many people in Brazil have Windows in English: its own texts say nothing about what they speak.
    @Test("speech is Portuguese for who has it in the languages of Windows, or lives in Brazil or Portugal")
    func speechFollowsThePerson() {
        var region = [WCHAR](repeating: 0, count: 10)
        _ = GetUserDefaultGeoName(&region, 10)
        let portuguese = ["BR", "PT"].contains(String(decoding: region.prefix { $0 != 0 }, as: UTF16.self))
            || GetUserDefaultLCID() & 0x3FF == 0x16 // LANG_PORTUGUESE
            || personLanguages().contains { $0.hasPrefix("pt") }
        #expect(WindowsSessionAssembly.speechLocale() == (portuguese ? "pt-BR" : "en-US"))
    }

    @Test("An editor gets the text itself, other windows get keys")
    @MainActor func textForNotepadsEditor() throws {
        let edit = Array("EDIT".utf16) + [0], notepads = Array("RichEditD2DPT".utf16) + [0], button = Array("BUTTON".utf16) + [0]
        var kind = WNDCLASSW()
        #expect(GetClassInfoW(nil, edit, &kind))
        let registered = notepads.withUnsafeBufferPointer { name in
            kind.lpszClassName = name.baseAddress
            kind.hInstance = GetModuleHandleW(nil)
            return RegisterClassW(&kind)
        }
        #expect(registered != 0)
        func window(_ name: [WCHAR]) -> HWND? {
            CreateWindowExW(0, name, nil, DWORD(ES_MULTILINE), 0, 0, 100, 100, nil, nil, GetModuleHandleW(nil), nil)
        }
        let editor = try #require(window(notepads)), field = try #require(window(edit)), other = try #require(window(button))
        defer { DestroyWindow(editor); DestroyWindow(field); DestroyWindow(other) }
        #expect(try WindowsInputDriver.insert("O mar é ", into: editor))
        #expect(try WindowsInputDriver.insert("azul 🌊", into: editor))
        var text = [WCHAR](repeating: 0, count: 64)
        let length = GetWindowTextW(editor, &text, 64)
        #expect(String(decoding: text.prefix(Int(length)), as: UTF16.self) == "O mar é azul 🌊")
        #expect(try WindowsInputDriver.insert("meio", into: field))
        #expect(try !WindowsInputDriver.insert("x", into: other))
        #expect(try !WindowsInputDriver.insert("x", into: nil))
    }

    @Test("moving the mouse, clicking, or pressing a key stops an active request")
    func movingTheMouseStopsARequest() throws {
        let (assembly, dir) = try makeAssembly()
        defer { try? FileManager.default.removeItem(at: dir) }
        let configuration = assembly.sessionConfiguration()
        #expect(configuration.interruptOnMouseMove)
        #expect(configuration.interruptOnMouseClick && configuration.interruptOnKeyPress)
        #expect(assembly.makeExecutor().configuration.interruptOnMouseMove)
    }
}

@Suite("OpenAISpeechConfiguration prompt")
struct OpenAISpeechPromptTests {
    @Test("config options prompt feeds sttPrompt and empty stays nil")
    func promptFromConfig() {
        let withPrompt = ProviderConfig(
            id: ProviderID(rawValue: "stt"),
            kind: .speechToText,
            vendor: "openai",
            model: "whisper-1",
            priority: 1,
            options: ["prompt": "GitHub, Versailles"]
        )
        #expect(OpenAISpeechConfiguration(config: withPrompt).sttPrompt == "GitHub, Versailles")
        let blank = ProviderConfig(
            id: ProviderID(rawValue: "stt"),
            kind: .speechToText,
            vendor: "openai",
            model: "whisper-1",
            priority: 1,
            options: ["prompt": "   "]
        )
        #expect(OpenAISpeechConfiguration(config: blank).sttPrompt == nil)
    }
}
