import AppKit
import SwiftUI
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesMac
import VersaillesRuntime

/// After a spoken yes that does not count, the question says how to answer it.
@Suite("The question on the pill says how to answer it")
@MainActor
struct ConfirmationHintTests {
    private func render(_ hint: String?, invitation: String? = nil, words: String? = nil,
                        question: String = "Enviar para Ana?", width: CGFloat = 528) throws -> NSBitmapImageRep {
        let signals = PillSignals()
        signals.confirmationHint = hint
        signals.invitation = invitation
        signals.answerWords = words
        let view = DobraButtons(controls: .confirmation(question), signals: signals, initiallyVisible: true) { _ in }
            .environment(\.pillThemeOverride, .dark)
            .environment(\.pillReduceTransparencyOverride, true)
            .frame(width: width, height: 36)
            .background(Color.black)
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(x: 0, y: 0, width: width, height: 36)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    /// Lit points of the words, left of the buttons, in the upper and in the lower part.
    private func ink(_ rep: NSBitmapImageRep) -> (upper: Int, lower: Int) {
        let scale = rep.pixelsHigh / 36
        var upper = 0, lower = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<(300 * scale) where (rep.colorAt(x: x, y: y)?.brightnessComponent ?? 0) > 0.4 {
                if y < 20 * scale { upper += 1 } else { lower += 1 }
            }
        }
        return (upper, lower)
    }

    @Test func theLineGoesUnderTheQuestion() throws {
        let plain = try render(nil), hinted = try render("Clique no botão ou segure Fn+Control e diga “pode mandar”")
        if let folder = ProcessInfo.processInfo.environment["PILL_IMAGES"] {
            let longest = try render("Clique no botão ou segure Option+Espaço e diga “pode mandar”")
            for (name, rep) in [("sem", plain), ("com", hinted), ("longa", longest)] {
                try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("dica-\(name).png"))
            }
        }
        #expect(ink(hinted).upper > 0 && ink(hinted).lower > 0, "the question and the line are both there")
        #expect(ink(hinted).upper + ink(hinted).lower > ink(plain).upper + ink(plain).lower)
    }

    nonisolated private static let invitations = [["pt-BR"], ["en-US"]].flatMap {
        [SpokenMessages.answerByVoice(preferredLanguages: $0), SpokenMessages.answerByVoice(after: "Versailles", preferredLanguages: $0),
         SpokenMessages.answerWithTheShortcut("Option+Espaço", saying: "pode apagar", preferredLanguages: $0)]
    }

    @Test("a question of one line says from the start that it can be answered by voice", arguments: invitations)
    func theInvitation(_ invitation: String) throws {
        for question in ["Enviar para Ana?", "Clicar no botão “Enviar”?"] {
            let plain = try render(nil, question: question), inviting = try render(nil, invitation: invitation, question: question)
            if let folder = ProcessInfo.processInfo.environment["PILL_IMAGES"] {
                try inviting.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: folder).appendingPathComponent("convite-\(question.count)-\(invitation.count).png"))
            }
            #expect(ink(inviting).upper > 0 && ink(inviting).lower > ink(plain).lower, "\(question)")
        }
    }

    @Test("a question that needs more than one line stays as it was drawn", arguments: [
        "Clicar no botão “Enviar para todos os contatos da lista” em Mail, na janela “Rascunhos”?", "Enviar?\nPara Ana",
    ])
    func noRoomForTheInvitation(question: String) throws {
        for invitation in Self.invitations {
            #expect(try render(nil, invitation: invitation, question: question).tiffRepresentation == render(nil, question: question).tiffRepresentation)
        }
    }

    /// What is under the two lines is only seen by scrolling: there, another name is drawn the same.
    @Test("who gets a message and how many items go are in sight, however long the text is", arguments: ["pt-BR", "en-US"])
    func whatMattersIsInSight(language: String) throws {
        /// The widest pill, without its mark.
        func isInSight(_ one: String, _ other: String) throws -> Bool {
            try render(nil, question: one, width: 572).tiffRepresentation != render(nil, question: other, width: 572).tiffRepresentation
        }
        func asked(_ action: Action, _ reasons: [SafetyReason], _ change: (inout StepSurroundings) -> Void) -> String {
            var target = TargetContext(app: AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 1))
            change(&target.surroundings)
            let context = SafetyContext(target: target, now: .distantPast)
            return ConfirmationQuestion.shown(for: action, context: context, reasons: reasons, preferredLanguages: [language])
                ?? ConfirmationQuestion.text(for: action, context: context, reasons: reasons, preferredLanguages: [language])
        }
        let long = "Oi, tudo bem? Amanhã a reunião vai ser às dez, na sala do fundo, e cada um leva a sua planilha impressa."
        for text in [long, "OI! VOU ATRASAR DEZ MINUTOS.", String(repeating: "k", count: 30), String(repeating: "k", count: 90), String(repeating: "😂", count: 30)] {
            let questions = try ["Pedro", "Paulo"].map { person in
                asked(.press(try KeyCombo(key: "return")), [.send]) { $0.outgoing = .init(text: text, recipient: person) }
            }
            #expect(try isInSight(questions[0], questions[1]), "\(questions[0])")
        }
        for name in ["relatorio_de_vendas_consolidado_dezembro_2026.xlsx", "Contrato de prestação de serviços assinado pelas partes.pdf"] {
            let questions = try [5, 8].map { count in
                asked(.press(try KeyCombo(key: "delete", modifiers: [.command])), []) { $0.selectedItems = .init(count: count, firstName: name) }
            }
            #expect(try isInSight(questions[0], questions[1]), "\(questions[0])")
        }
        #expect(try !isInSight("Enviar “\(long)” para Pedro em Conversa?", "Enviar “\(long)” para Paulo em Conversa?"), "the text first hides it")
    }

    @Test("what the person says, and how to answer after a yes that did not count, take its place")
    func theInvitationGivesWay() throws {
        let invitation = Self.invitations[0]
        #expect(try render("Clique no botão", invitation: invitation).tiffRepresentation == render("Clique no botão").tiffRepresentation)
        #expect(try render(nil, invitation: invitation, words: "pode man").tiffRepresentation == render(nil, words: "pode man").tiffRepresentation)
    }

    @Test("the question is drawn with the text of the screen in it, redacted like any other")
    func theTextOfTheScreenIsDrawn() async {
        let plain = "Enviar o texto escrito em Conversa?"
        for (shown, drawn) in [
            ("Enviar “Vou sim” para Pedro em Conversa?", "Enviar “Vou sim” para Pedro em Conversa?"),
            ("Enviar “é o token=example ” para Pedro em Conversa?", "Enviar “é o token=<redacted> ” para Pedro em Conversa?"), (nil, plain),
        ] as [(String?, String)] {
            let overlay = NotchOverlay(reduceMotion: { true })
            var question = ConfirmationRequest(id: UUID(), summary: plain, risk: .medium,
                                               step: ActionStep(id: UUID(), action: .wait(milliseconds: 1), origin: .planner), expiresAt: .distantFuture)
            question.shown = shown
            let asking = Task { await overlay.requestConfirmation(question) }
            await waitWhile(every: .milliseconds(10)) { !overlay.isAsking }
            #expect(overlay.presentedSummary == drawn)
            asking.cancel()
            _ = await asking.value
        }
    }

    @Test func theOverlaysInFrontPassItOn() async {
        final class Base: Overlay, @unchecked Sendable {
            var hints: [String] = []
            func show(state: AgentState, detail: String?) async {}
            func highlight(_ rect: Rect, style: HighlightStyle) async {}
            func showPointerIntent(at point: VersaillesCore.Point) async {}
            func requestConfirmation(_ request: ConfirmationRequest) async -> Bool { false }
            func showConfirmationHint(_ text: String) async { hints.append(text) }
            var invitations: [String?] = [], questions: [UUID] = []
            func inviteSpokenAnswer(_ text: String?, to question: UUID) async { invitations.append(text); questions.append(question) }
            func hide() async {}
        }
        let base = Base()
        let front = HeldSpeechOverlay(base: HumanOverlay(base: base), absorb: { _, _ in true }), question = UUID()
        await front.showConfirmationHint("clique")
        #expect(base.hints == ["clique"])
        await front.inviteSpokenAnswer("diga", to: question)
        await front.inviteSpokenAnswer(nil, to: question)
        #expect(base.invitations == ["diga", nil] && base.questions == [question, question])
    }
}
