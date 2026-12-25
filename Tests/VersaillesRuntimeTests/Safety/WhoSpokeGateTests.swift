import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// The same step, asked by the person and by words a video may have said.
@Suite("The gate knows who may have spoken")
struct WhoSpokeGateTests {
    private let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 41)

    /// `step` is a line of the action grammar, or the title of a button to click.
    private func allows(_ step: String, _ request: String, _ speaker: RequestSpeaker, origin: ActionOrigin = .planner) async throws -> Bool {
        let isLine = Action(line: step) != nil
        let button = ScreenElement(id: ElementID(rawValue: "b"), role: isLine ? .group : .button,
                                   rawRole: isLine ? "AXGroup" : "AXButton", title: isLine ? nil : step,
                                   frame: Rect(x: 0, y: 0, width: 90, height: 30), isEnabled: true, isFocused: isLine,
                                   actions: ["AXPress"], app: mail)
        let snapshot = AccessibilitySnapshot(app: mail, windowTitle: "Entrada", elements: [button], capturedAt: Date(),
                                             focusedElement: isLine ? button.id : nil)
        let action = try #require(Action(line: isLine ? step : "click @b"))
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        return await gate.evaluate(
            step: ActionStep(id: UUID(), action: action, origin: origin),
            context: StepGateContext(snapshot: snapshot, focusedApp: mail, screenTextInPrompt: origin == .planner,
                                     clipboard: ClipboardAssessment(isEmpty: false, textLength: 4),
                                     userRequestText: request, turnID: UUID(), speaker: speaker)) == .allow
    }

    @Test("sending, publishing, paying, buying, deleting and quitting wait for the person", arguments: [
        ("Enviar", "manda oi pra Ana"), ("Publicar", "publica a foto"), ("Comprar", "compra esse livro"),
        ("Pagar", "paga a conta"), ("Apagar", "apaga essa mensagem"), ("press cmd+q", "fecha o Mail"),
    ])
    func asksWhenItMayBeAVideo(_ step: String, _ request: String) async throws {
        #expect(try await allows(step, request, .person), "the person's own request runs as before")
        for speaker in [RequestSpeaker.anyone, .overheard] { #expect(try await !allows(step, request, speaker), "\(speaker)") }
    }

    @Test("copying and pasting wait only when a video may have asked, or when the words asked for something else", arguments: [
        ("press cmd+c", "copia isso", "resume isso"), ("press cmd+v", "cola aqui", "copia isso"),
        ("press cmd+c", "copy this", "sum this up"), ("press cmd+v", "paste it here", "copy this"),
    ])
    func copyingAndPasting(_ step: String, _ request: String, _ another: String) async throws {
        for speaker in [RequestSpeaker.person, .caller, .anyone] {
            for origin in [ActionOrigin.planner, .fastPath] { #expect(try await allows(step, request, speaker, origin: origin), "\(speaker) \(origin)") }
        }
        #expect(try await !allows(step, another, .anyone))
        for speaker in [RequestSpeaker.overheard, .loudspeaker] { #expect(try await !allows(step, request, speaker), "\(speaker)") }
        #expect(try await !allows(step, request, .person, origin: .untrusted))
    }

    @Test("cutting asks whoever asked, as before")
    func cutting() async throws {
        #expect(try await !allows("press cmd+x", "recorta isso", .person))
        #expect(try await !allows("press cmd+x", "recorta isso", .anyone))
    }

    @Test("quitting by the local grammar asks too", arguments: [("press cmd+q", "fecha o Mail"), ("press cmd+q", "quit Mail")])
    func localStepsAskToo(_ step: String, _ request: String) async throws {
        #expect(try await allows(step, request, .person, origin: .fastPath))
        for speaker in [RequestSpeaker.anyone, .overheard] { #expect(try await !allows(step, request, speaker, origin: .fastPath), "\(speaker)") }
    }

    @Test("clicking, typing, opening, scrolling, tabs and windows go on without a question", arguments: [
        ("Próxima", "clica em próxima"), ("Caixa de entrada", "abre a caixa de entrada"), ("Pausar", "pausa a música"),
        ("Buscar", "busca por notas"), ("press cmd+t", "nova aba"), ("press cmd+w", "fecha a aba"), ("press space", "pausa"),
        ("press page-down", "desce a página"),
    ])
    func harmlessStepsNeverAsk(_ step: String, _ request: String) async throws {
        for speaker in [RequestSpeaker.person, .anyone, .overheard, .loudspeaker] { #expect(try await allows(step, request, speaker), "\(speaker)") }
    }

    @Test("a button that commits to something waits when a video may have named it, and only then", arguments: [
        "Aceito os termos", "Encerrar reunião", "Iniciar gravação", "Ativar microfone", "Tornar público", "Go live", "Apostar", "Votar",
        "Connect wallet", "Deploy", "Seguir", "Denunciar", "Continuar", "OK", "Abrir câmera",
    ])
    func buttonsThatCommit(_ button: String) async throws {
        #expect(try await !allows(button, "clica em \(button)", .loudspeaker))
        #expect(try await allows(button, "clica em \(button)", .person))
    }

    @Test("an installer or an archive waits too", arguments: ["dmg", "pkg", "zip"])
    func downloads(_ kind: String) async throws {
        #expect(try await !allows("open-url https://example.com/app.\(kind)", "abre esse endereço", .loudspeaker))
        #expect(try await allows("open-url https://example.com/app.\(kind)", "abre esse endereço", .person))
        #expect(try await allows("open-url https://example.com/app", "abre esse endereço", .loudspeaker))
    }

    @Test("accepting, calling, joining, blocking and replacing wait too", arguments: [
        ("Aceitar", "clica em aceitar"), ("Ligar", "liga pra Ana"), ("Participar", "entra na reunião"), ("Bloquear", "bloqueia a Ana"),
        ("Substituir", "substitui o arquivo"), ("Accept", "click accept"), ("Join now", "join the meeting"),
        ("open-url tel:+5511999999999", "liga pra esse número"),
    ])
    func whatAnswersOrCutsOffAsks(_ step: String, _ request: String) async throws {
        #expect(try await !allows(step, request, .anyone))
        guard !step.hasPrefix("open-url") else { return }
        #expect(try await allows(step, request, .person))
        #expect(try await allows(step, request, .caller))
    }

    @Test("called by name with nothing playing, a send and a payment wait, and the rest runs", arguments: [
        ("Enviar", "manda oi pra Ana", false), ("Pagar", "paga a conta", false), ("Apagar", "apaga essa mensagem", true),
        ("Seguir", "clica em seguir", true),
    ])
    func aCallInSilence(_ step: String, _ request: String, runs: Bool) async throws {
        #expect(try await allows(step, request, .caller) == runs)
        #expect(try await allows(step, request, .person))
    }

    @Test func whoMayHaveSpoken() {
        for playing in [true, false, nil] as [Bool?] {
            #expect(RequestOrigin.shortcut.speaker(soundPlaying: playing) == .person)
            #expect(RequestOrigin.typed.speaker(soundPlaying: playing) == .person)
            #expect(RequestOrigin.openMicrophone.speaker(soundPlaying: playing) == (playing == true ? .loudspeaker : .anyone))
            #expect(RequestOrigin.wakePhrase.speaker(soundPlaying: playing) == (playing == false ? .caller : .loudspeaker))
        }
    }
}
