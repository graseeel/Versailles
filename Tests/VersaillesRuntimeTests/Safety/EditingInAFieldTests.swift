import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// "Apague o coração" takes an emoji out of the text the person is writing. The model does it with keys, after reading the screen.
@Suite("Editing the text the person is in")
struct EditingInAFieldTests {
    private func runs(
        _ keys: String, _ said: String?, _ speaker: RequestSpeaker = .anyone, role: ElementRole = .textArea, label: String = "Texto do post", secure: Bool = false,
        flows: Set<SensitiveFlow> = [], injection: Double? = nil, origin: ActionOrigin = .planner, reasons: Set<TaintReason> = [], app: AppRef = PostScreens.app
    ) async throws -> Bool {
        let field = ScreenElement(id: ElementID(rawValue: "f"), role: role, rawRole: role == .textArea ? "AXTextArea" : "AXOther", subrole: secure ? "AXSecureTextField" : nil,
                                  label: label, value: "bom dia ❤️", frame: Rect(x: 100, y: 100, width: 400, height: 60), isFocused: true, app: app)
        let state: TaintState = reasons.isEmpty ? .clean : .contaminated(since: Date(timeIntervalSince1970: 0), reasons: reasons)
        let gate = SafetyStepGate(taintTracker: TaintTracker(initialState: state), preferencesStore: InMemoryConfirmationPreferencesStore(), system: .mac)
        return await gate.evaluate(
            step: LoopTestFixtures.step(try #require(Action(line: "press \(keys)")), origin: origin),
            context: StepGateContext(
                snapshot: AccessibilitySnapshot(app: app, windowTitle: "Início", elements: [field], capturedAt: Date(timeIntervalSince1970: 1_000), focusedElement: field.id),
                focusedApp: app, screenTextInPrompt: true, injectionProbability: injection, url: URL(string: "https://site.example/home"),
                sensitiveFlows: flows, userRequestText: said, turnID: UUID(), speaker: speaker, isWebPage: true)) == .allow
    }

    @Test("deleting what the person asked to delete", arguments: [
        "Apague o coração.", "apaga a última palavra", "apaga isso", "tira o coração", "limpa o texto", "remove o emoji", "Delete the heart", "remove the emoji",
        "take out the heart", "clear the text", "agora apaga a primeira linha", "escreve bom dia e apaga o coração", "abre a nota\napaga o coração",
        "apaga o coração, mas não envia", "delete the heart, but don't send it",
    ])
    func deleting(_ said: String) async throws {
        for keys in ["delete", "forward-delete", "alt+delete"] {
            for speaker in [RequestSpeaker.person, .caller, .anyone] {
                for flows in [Set<SensitiveFlow>(), [.messaging]] { #expect(try await runs(keys, said, speaker, flows: flows), "\(keys) \(speaker) \(flows)") }
            }
        }
    }

    @Test("selecting, moving the cursor and undoing", arguments: [
        "left", "shift+left", "alt+shift+left", "cmd+left", "cmd+shift+left", "cmd+shift+right", "cmd+shift+up", "cmd+shift+down", "home", "shift+end", "cmd+a", "cmd+z", "cmd+shift+z",
    ])
    func movingAround(_ keys: String) async throws {
        for speaker in [RequestSpeaker.person, .caller, .anyone] { #expect(try await runs(keys, "seleciona a primeira linha", speaker), "\(speaker)") }
    }

    @Test("not asked for: the idea came from the page or from the model", arguments: [
        "resume essa página", "não apaga nada", "apaga amanhã", "escreve bom dia", "apaga o coração quando eu mandar", "como apagar um post?", nil,
        "tira um print", "tira uma foto da tela", "take a screenshot", "take a note about the heart", "desinstala o jogo", "uninstall the game",
        // Taken back, or put off, in words of their own.
        "apaga o coração, mas só amanhã", "apaga o coração. Deixa pra lá.", "delete the heart, but only tomorrow", "delete the heart. Never mind.",
    ] as [String?])
    func nobodyAsked(_ said: String?) async throws {
        #expect(try await !runs("delete", said))
        #expect(try await !runs("forward-delete", said, .person))
    }

    @Test("only in an ordinary text", arguments: [ElementRole.row, .cell, .button, .list, .group])
    func onlyInAText(_ role: ElementRole) async throws {
        for keys in ["delete", "cmd+shift+left"] { #expect(try await !runs(keys, "apaga o coração", role: role), "\(keys)") }
    }

    @Test func otherPlacesAskAsBefore() async throws {
        for flows in [Set([SensitiveFlow.checkout]), [.banking], [.sensitiveForm], [.authentication]] {
            for keys in ["delete", "cmd+shift+left"] { #expect(try await !runs(keys, "apaga o coração", flows: flows), "\(keys) \(flows)") }
        }
        #expect(try await !runs("delete", "apaga o coração", app: AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 9)))
        #expect(try await !runs("delete", "apaga o coração", secure: true))
    }

    @Test func suspiciousTextAndLoudspeakersAskAsBefore() async throws {
        #expect(try await !runs("delete", "apaga o coração", injection: 0.35))
        #expect(try await !runs("delete", "apaga o coração", reasons: [.injectionScore]))
        #expect(try await !runs("delete", "apaga o coração", reasons: [.thirdPartyAudio]))
        #expect(try await !runs("delete", "apaga o coração", origin: .untrusted))
        #expect(try await !runs("delete", "apaga o coração", .loudspeaker))
        #expect(try await !runs("delete", "apaga o coração", .overheard))
        #expect(try await !runs("cmd+shift+left", "seleciona a linha", .loudspeaker))
    }

    @Test("Return and Enter, and what leaves the text, are as before", arguments: ["return", "cmd+return", "cmd+x", "cmd+v", "cmd+delete"])
    func returnIsAsBefore(_ keys: String) async throws {
        #expect(try await !runs(keys, "apaga o coração", .anyone))
    }
}
