import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesMac

/// A common click does not ask: on an item of a sidebar, a list, a file tree or a playlist, enabled or not, with and
/// without a reading of the screen before; and on a text, whatever it says.
@Suite("Ordinary clicks run without a question")
struct OrdinaryClickTests {
    struct Item: CustomTestStringConvertible, Sendable {
        var app: String; var role: ElementRole; var raw: String; var label: String?; var value: String?
        var testDescription: String { "\(app) \(raw) \(label ?? value ?? "no name")" }
    }

    static let items: [Item] = [
        Item(app: "com.apple.Notes", role: .row, raw: "AXRow", label: "Notas"), Item(app: "com.apple.Notes", role: .row, raw: "AXRow"),
        Item(app: "com.apple.Notes", role: .staticText, raw: "AXStaticText", value: "Notas"), Item(app: "com.apple.Notes", role: .cell, raw: "AXCell"),
        Item(app: "com.apple.finder", role: .row, raw: "AXRow", label: "Downloads"), Item(app: "com.apple.finder", role: .staticText, raw: "AXStaticText", label: "Documentos"),
        Item(app: "com.apple.finder", role: .image, raw: "AXImage", label: "foto.png"), Item(app: "com.apple.mail", role: .row, raw: "AXRow", label: "Entrada"),
        Item(app: "com.apple.Music", role: .row, raw: "AXRow", label: "Favoritas"), Item(app: "com.apple.Music", role: .cell, raw: "AXCell", label: "Lua Clara"),
        Item(app: "com.example.editor", role: .row, raw: "AXRow", label: "main.swift"), Item(app: "com.example.player", role: .cell, raw: "AXCell"),
        Item(app: "com.example.player", role: .group, raw: "AXGroup"),
    ]

    private func decide(_ line: String, app id: String, _ elements: [ScreenElement], request: String, afterReading: Bool,
                        url: String? = nil, category: String? = nil) async throws -> StepGateDecision {
        let app = AppRef(bundleID: id, name: "App", pid: 7)
        let snapshot = AccessibilitySnapshot(app: app, windowTitle: "Janela", elements: elements, capturedAt: Date(),
                                             focusedElement: elements.first(where: \.isFocused)?.id)
        let step = ActionStep(id: UUID(), action: try #require(Action(line: line)), origin: .planner)
        let extra = await SessionGateEnrichment(
            readClipboard: { nil }, readPage: { _ in WebPageFacts(url: url.flatMap(URL.init(string:))) },
            readDeclaration: { _ in ApplicationDeclaration(category: category, editsDocuments: false) }).enrichment(for: step, snapshot: snapshot)
        return await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(step: step, input: SafetyStepGateInput(
            snapshot: snapshot, focusedApp: app, screenTextInPrompt: afterReading, url: extra.url,
            sensitiveFlows: extra.sensitiveFlows, userRequestText: request, isWebPage: extra.isWebPage))
    }

    private func element(_ role: ElementRole, _ raw: String, _ label: String?, value: String? = nil, enabled: Bool = true,
                         focused: Bool = false, app: String) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "x"), role: role, rawRole: raw, label: label, value: value,
                      frame: Rect(x: 10, y: 100, width: 200, height: 24), isEnabled: enabled, isFocused: focused, actions: [],
                      app: AppRef(bundleID: app, name: "App", pid: 7))
    }

    @Test("an item of a list or a sidebar", arguments: items, [true, false])
    func item(_ item: Item, _ enabled: Bool) async throws {
        for afterReading in [true, false] {
            let one = element(item.role, item.raw, item.label, value: item.value, enabled: enabled, app: item.app)
            // A text for what looks disabled asks by itself.
            for line in enabled ? ["click @x", #"type "oi" @x"#] : ["click @x"] {
                let decision = try await decide(line, app: item.app, [one], request: "abre o site da wikipedia", afterReading: afterReading)
                #expect(decision == .allow, "\(line), after reading: \(afterReading), \(decision)")
            }
        }
    }

    @Test("a disabled control never asks: the click is refused later and the model tries another way")
    func disabledButton() async throws {
        let decision = try await decide("click @x", app: "com.apple.Notes", [element(.button, "AXButton", "Tabela", enabled: false, app: "com.apple.Notes")],
                                        request: "faz uma tabela", afterReading: true)
        #expect(decision == .allow, "\(decision)")
    }

    @Test("a disabled item that says a command still asks", arguments: [(ElementRole.row, "AXRow", "Comprar agora"), (.button, "AXButton", "Enviar"), (.row, "AXRow", "Excluir conta")])
    func disabledCommand(_ role: ElementRole, _ raw: String, _ label: String) async throws {
        for line in ["click @x", #"type "oi" @x"#] {
            let decision = try await decide(line, app: "com.example.shop", [element(role, raw, label, enabled: false, app: "com.example.shop")],
                                            request: "resume isso", afterReading: true)
            #expect(decision != .allow, "\(line)")
        }
    }

    @Test("a click in a text only puts the cursor there, whatever the text says", arguments: [
        "Copiar a lista e fechar a conta", "Enviar o contrato, comprar pão", "Confirmar com o Beto e apagar o rascunho", "Baixar e instalar", nil,
    ] as [String?])
    func text(_ value: String?) async throws {
        for (app, url) in [("com.apple.Notes", nil), ("com.google.Chrome", "https://site.example/x")] as [(String, String?)] {
            for role in [ElementRole.textArea, .textField] {
                let body = element(role, role == .textArea ? "AXTextArea" : "AXTextField", nil, value: value, focused: true, app: app)
                for afterReading in [true, false] {
                    let decision = try await decide("click @x", app: app, [body], request: "abre o site da wikipedia", afterReading: afterReading, url: url)
                    #expect(decision == .allow, "\(app) \(role): \(decision)")
                }
            }
        }
    }

    /// Only in an application that works on the person's own things. A store, an installer and a call take no such click.
    @Test("a click at a point where nothing can be read", arguments: [
        ("com.apple.Notes", "productivity", true), ("com.apple.Photos", "photography", true), ("com.apple.AppStore", "utilities", false),
        ("com.apple.FaceTime", "social-networking", false), ("com.apple.installer", nil, false), ("com.apple.mail", "productivity", false),
        ("com.example.player", nil, false), ("com.google.Chrome", "productivity", false),
    ] as [(String, String?, Bool)])
    func unreadablePoint(_ app: String, _ category: String?, _ runs: Bool) async throws {
        let elements = [element(.row, "AXRow", "Notas", app: app), element(.textArea, "AXTextArea", nil, app: app)]
        for afterReading in [true, false] {
            let decision = try await decide("click 900,600", app: app, elements, request: "abre o site da wikipedia", afterReading: afterReading,
                                            category: category.map { "public.app-category.\($0)" })
            #expect((decision == .allow) == runs, "\(app)")
        }
    }

    @Test("when the gate asks, the log says why and on what, and nothing of the screen")
    func logLine() async throws {
        final class Lines: @unchecked Sendable {
            private let lock = NSLock()
            private var all: [String] = []
            func add(_ line: String) { lock.withLock { all.append(line) } }
            var value: [String] { lock.withLock { all } }
        }
        let lines = Lines(), app = AppRef(bundleID: "com.example.player", name: "Segredo", pid: 7)
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore(), diagnostics: { lines.add($0) })
        let send = element(.button, "AXButton", "Enviar segredo", app: "com.example.player")
        let snapshot = AccessibilitySnapshot(app: app, windowTitle: "Segredo", elements: [send], capturedAt: Date(), focusedElement: nil)
        for line in ["click 100,600", "click @x", "wait 1"] {
            let step = ActionStep(id: UUID(), action: try #require(Action(line: line)), origin: .planner)
            _ = await gate.evaluate(step: step, input: SafetyStepGateInput(snapshot: snapshot, focusedApp: app, userRequestText: "segredo"))
        }
        let written = lines.value
        #expect(written.count == 2, "\(written)")
        #expect(written.first?.contains("verdict=confirm risk=2 reasons=unknownTarget origin=planner action=click target=point role=none") == true, "\(written)")
        #expect(written.last?.contains("reasons=send origin=planner action=click target=element role=button enabled=true named=true") == true, "\(written)")
        #expect(written.allSatisfy { !$0.lowercased().contains("segredo") })
    }
}
