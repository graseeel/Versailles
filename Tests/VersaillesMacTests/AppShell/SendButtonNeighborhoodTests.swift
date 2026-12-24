import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesMac

/// What decides whether a button may send is the text box beside it, not the page: the page as the app describes
/// it to the gate.
@Suite("Buttons beside a text box")
struct SendButtonNeighborhoodTests {
    private let browser = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 11)

    private func node(_ id: String, _ role: ElementRole, _ rawRole: String, _ label: String? = nil,
                      focused: Bool = false) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, label: label,
                      frame: Rect(x: 10, y: 10, width: 200, height: 60), isEnabled: true, isFocused: focused,
                      actions: ["AXPress"], app: browser)
    }

    private func decide(_ line: String, title: String, url: String, elements: [ScreenElement],
                        request: String) async throws -> StepGateDecision {
        let snapshot = AccessibilitySnapshot(app: browser, windowTitle: title, elements: elements, capturedAt: Date(),
                                             focusedElement: elements.first(where: \.isFocused)?.id)
        let step = ActionStep(id: UUID(), action: try #require(Action(line: line)), origin: .planner)
        let page = WebPageFacts(url: URL(string: url))
        let extra = await SessionGateEnrichment(readClipboard: { nil }, readPage: { _ in page })
            .enrichment(for: step, snapshot: snapshot)
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        return await gate.evaluate(step: step, input: SafetyStepGateInput(
            snapshot: snapshot, focusedApp: browser, screenTextInPrompt: true, url: extra.url,
            sensitiveFlows: extra.sensitiveFlows, userRequestText: request, isWebPage: extra.isWebPage))
    }

    @Test("the send icon of a chat box on a page asks when nobody asked to send", arguments: [
        ("Digite aqui…", "Loja", "https://loja.example/ajuda"),
        ("Conversar em #geral", "#geral | Discord", "https://discord.com/channels/1/2"),
        ("Type here…", "Support", "https://help.example/contact"),
    ])
    func unnamedSendButton(_ box: String, _ title: String, _ url: String) async throws {
        let decision = try await decide(
            "click @e2", title: title, url: url,
            elements: [node("e1", .textArea, "AXTextArea", box, focused: true), node("e2", .button, "AXButton")],
            request: "resume a conversa")
        guard case .confirm = decision else { Issue.record("\(box): \(decision)"); return }
    }

    @Test("play on a video page that also has a comment box does not ask", arguments: [
        "click @e2", "click @e3", "press space",
    ])
    func playWithACommentBox(_ line: String) async throws {
        let decision = try await decide(
            line, title: "Go Easy - YouTube", url: "https://www.youtube.com/watch?v=abc",
            elements: [node("e2", .group, "AXGroup", focused: true), node("e3", .button, "AXButton", "Reproduzir (k)"),
                       node("e4", .textField, "AXTextField", "Adicione um comentário…")],
            request: "dá play no vídeo")
        #expect(decision == .allow, "\(line): \(decision)")
    }

    // MARK: Distance and groups

    private func placed(_ id: String, _ role: ElementRole, _ rawRole: String, _ label: String? = nil, in parent: String? = nil,
                        x: Double, y: Double, width: Double = 32, height: Double = 32, focused: Bool = false) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, label: label,
                      frame: Rect(x: x, y: y, width: width, height: height), isEnabled: true, isFocused: focused,
                      actions: ["AXPress"], parent: parent.map(ElementID.init(rawValue:)), app: browser)
    }

    /// A video page as the reading gives it: the player above, the comment box with its icon below.
    private var videoPage: [ScreenElement] {
        [placed("w", .group, "AXWebArea", x: 0, y: 0, width: 1200, height: 2000),
         placed("main", .group, "AXGroup", in: "w", x: 0, y: 0, width: 1200, height: 2000),
         placed("player", .group, "AXGroup", in: "main", x: 0, y: 0, width: 900, height: 500, focused: true),
         placed("control", .button, "AXButton", in: "player", x: 40, y: 460),
         placed("form", .group, "AXGroup", in: "main", x: 0, y: 900, width: 900, height: 100),
         placed("box", .textField, "AXTextField", "Adicione um comentário…", in: "form", x: 60, y: 910, width: 700, height: 40),
         placed("icon", .button, "AXButton", in: "form", x: 800, y: 955),
         placed("image", .image, "AXImage", in: "form", x: 850, y: 955)]
    }

    @Test("on a video page the player runs and the icons of the comment box ask", arguments: [
        ("click @player", true), ("click @control", true), ("press space", true), ("click @icon", false),
        ("click @image", false),
    ])
    func playerAndCommentBox(_ line: String, _ runs: Bool) async throws {
        for request in ["dá play no vídeo", "resume a página"] {
            let decision = try await decide(line, title: "Go Easy", url: "https://video.example/watch", elements: videoPage,
                                            request: request)
            #expect((decision == .allow) == runs, "\(line): \(decision)")
        }
        if !runs {
            #expect(try await decide(line, title: "Go Easy", url: "https://video.example/watch", elements: videoPage,
                                     request: "comenta que adorei") == .allow)
        }
    }

    @Test("a click at a point is judged by the control there, or by the text box beside it")
    func clicksAtAPoint() async throws {
        let page = { (line: String) in
            try await self.flows(line, app: self.browser, elements: self.videoPage, declared: nil)
        }
        #expect(try await page("click 56,476").isEmpty)
        #expect(try await page("click 456,250").isEmpty)
        #expect(try await page("click 816,970") == [.messaging])
    }

    @Test("beside a message box 'OK' may send; beside a search field nothing does")
    func agreeingLabelsAndSearch() async throws {
        func click(_ box: String, _ button: String?) async throws -> StepGateDecision {
            try await decide("click @b", title: "Página", url: "https://site.example/", elements: [
                placed("t", .textField, "AXTextField", box, x: 0, y: 0, width: 300),
                placed("b", .button, "AXButton", button, x: 310, y: 0),
            ], request: "resume a página")
        }
        #expect(try await click("Escreva uma mensagem", "OK") != .allow)
        #expect(try await click("Escreva uma mensagem", "Emoji") == .allow)
        #expect(try await click("Nome", "OK") == .allow)
        #expect(try await click("Nome", nil) != .allow)
        #expect(try await click("Pesquisar", nil) == .allow)
    }

    // MARK: What an application declares

    private func flows(_ line: String, app: AppRef, elements: [ScreenElement],
                       declared: ApplicationDeclaration?) async throws -> Set<SensitiveFlow> {
        let snapshot = AccessibilitySnapshot(app: app, windowTitle: "Ana", elements: elements, capturedAt: Date(),
                                             focusedElement: elements.first(where: \.isFocused)?.id)
        let step = ActionStep(id: UUID(), action: try #require(Action(line: line)), origin: .planner)
        return await SessionGateEnrichment(readClipboard: { nil }, readPage: { _ in nil }, readDeclaration: { _ in declared })
            .enrichment(for: step, snapshot: snapshot).sensitiveFlows
    }

    @Test("an application that declares itself a social network is a conversation; one that edits documents is not")
    func declaredKinds() async throws {
        let app = AppRef(bundleID: "com.example.talk", name: "Talk", pid: 21)
        let window = [placed("row", .row, "AXRow", "Ana", x: 0, y: 0, width: 200),
                      placed("t", .textArea, "AXTextArea", x: 210, y: 500, width: 600, focused: true),
                      placed("send", .button, "AXButton", x: 820, y: 500)]
        let social = ApplicationDeclaration(category: "public.app-category.social-networking", editsDocuments: true)
        #expect(try await flows("press return", app: app, elements: window, declared: social) == [.messaging])
        #expect(try await flows("click @send", app: app, elements: window, declared: social) == [.messaging])
        #expect(try await flows("click @row", app: app, elements: window, declared: social).isEmpty)
        #expect(try await flows("scroll @t 0,-300", app: app, elements: window, declared: social).isEmpty)
        let editor = ApplicationDeclaration(category: "public.app-category.productivity", editsDocuments: true)
        #expect(try await flows("press return", app: app, elements: window, declared: editor) == [.documentEditing, .plainReturn])
        #expect(try await flows("click @send", app: app, elements: window, declared: editor) == [.documentEditing])
        // Nothing known: the button beside the text may send, and Core asks about Return.
        #expect(try await flows("click @send", app: app, elements: window, declared: nil) == [.messaging])
        #expect(try await flows("press a", app: app, elements: window, declared: nil).isEmpty)
    }

    @Test("Return sends when the field has a button to send at its end; a toolbar above it or a search field is none")
    func returnByTheButtonOfTheField() async throws {
        let app = AppRef(bundleID: "com.example.talk", name: "Talk", pid: 21)
        func pressReturn(_ label: String?, _ button: String?, x: Double, y: Double) async throws -> Set<SensitiveFlow> {
            try await flows("press return", app: app, elements: [
                placed("t", .textArea, "AXTextArea", label, x: 100, y: 500, width: 600, height: 60, focused: true),
                placed("b", .button, "AXButton", button, x: x, y: y)], declared: nil)
        }
        #expect(try await pressReturn(nil, nil, x: 710, y: 510) == [.messaging])
        #expect(try await pressReturn(nil, "Publicar", x: 100, y: 570) == [.messaging])
        #expect(try await pressReturn(nil, nil, x: 110, y: 460).isEmpty)
        #expect(try await pressReturn(nil, "Negrito", x: 710, y: 510).isEmpty)
        #expect(try await pressReturn(nil, "Enviar", x: 710, y: 20).isEmpty)
        #expect(try await pressReturn("O que você procura?", nil, x: 710, y: 510).isEmpty)
    }

    /// A line break is put before a new text only where Return sends nothing (`RiskClassifier.returnOnlyBreaksTheLine`).
    @Test("what is written in an e-mail goes to people, and there Return only breaks the line; in a conversation it sends")
    func returnInTheTextOfAnEMail() async throws {
        let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 23), messages = AppRef(bundleID: "com.apple.MobileSMS", name: "Mensagens", pid: 24)
        let chat = AppRef(bundleID: "com.tinyspeck.slackmacgap", name: "Slack", pid: 25)
        let window = [placed("t", .textArea, "AXTextArea", x: 100, y: 100, width: 600, height: 400, focused: true)]
        let work = ApplicationDeclaration(category: "public.app-category.productivity"), talk = ApplicationDeclaration(category: "public.app-category.social-networking")
        for line in ["press return", #"type "oi\n""#] {
            #expect(try await flows(line, app: mail, elements: window, declared: work) == [.messaging, .plainReturn], "\(line)")
            #expect(try await flows(line, app: messages, elements: window, declared: talk) == [.messaging], "\(line)")
            #expect(try await flows(line, app: chat, elements: window, declared: work) == [.messaging], "a chat made for work: \(line)")
            #expect(try await flows(line, app: mail, elements: window, declared: nil) == [.messaging], "nothing says so: \(line)")
        }
        #expect(try await flows(#"type "oi""#, app: mail, elements: window, declared: work) == [.messaging], "no Return is pressed")
    }

    @Test("the declaration is read from Info.plist")
    func declarationFromInfo() async {
        let editor = ApplicationDeclaration(info: [
            "LSApplicationCategoryType": "public.app-category.productivity",
            "CFBundleDocumentTypes": [["CFBundleTypeRole": "Viewer"], ["CFBundleTypeRole": "Editor"]],
        ])
        #expect(editor == ApplicationDeclaration(category: "public.app-category.productivity", editsDocuments: true))
        #expect(!ApplicationDeclaration(info: ["CFBundleDocumentTypes": [["CFBundleTypeRole": "Viewer"]]]).editsDocuments)
        #expect(await ApplicationDeclaration.installed(AppRef(bundleID: "com.example.missing", name: "x", pid: 1)) == nil)
    }

    @Test("a control inside a sheet, a popover or a dialog is in a notice; one in the window is not")
    func insideANotice() async throws {
        let app = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 22)
        var dialog = placed("d", .group, "AXGroup", in: "win", x: 0, y: 0)
        dialog.subrole = "AXDialog"
        let tree = [placed("win", .window, "AXWindow", x: 0, y: 0, width: 800, height: 600), dialog,
                    placed("sheet", .other, "AXSheet", in: "win", x: 0, y: 0),
                    placed("a", .button, "AXButton", "Fechar", in: "sheet", x: 0, y: 0),
                    placed("b", .button, "AXButton", "Fechar", in: "d", x: 0, y: 0),
                    placed("c", .button, "AXButton", "Fechar", in: "win", x: 0, y: 0)]
        #expect(try await flows("click @a", app: app, elements: tree, declared: nil) == [.notice])
        #expect(try await flows("element-action @b AXPress", app: app, elements: tree, declared: nil) == [.notice])
        #expect(try await flows("click @c", app: app, elements: tree, declared: nil).isEmpty)
    }
}
