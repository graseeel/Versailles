import Foundation
import Testing
@testable import VersaillesCore

/// The confirmation preferences per category, and the fixes of the
/// review (A1 to A7).
///
/// Web cases use the context production delivers (`SessionGateEnrichment`): a browser in front, no page
/// address and no sensitive flow. Each category is checked both ways: the person asked for that kind of
/// action (follows the preference), and the idea came from the screen (asks).
@Suite("ConfirmationCategory")
struct ConfirmationCategoryTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let gate = SafetyGate()
    private var screenTaint: TaintState { .contaminated(since: now, reasons: [.externalInstructions]) }
    private let defaults: Set<ConfirmationCategory> = [.deletePermanently, .passwordManagersAndInstallers]
    private let allOff: Set<ConfirmationCategory> = []

    private let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 401)
    private let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 402)
    private let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 403)
    private let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 404)

    // MARK: Fixtures

    private func element(_ id: String, role: ElementRole = .button, rawRole: String = "AXButton",
                         title: String? = nil, label: String? = nil, placeholder: String? = nil,
                         subrole: String? = nil, app: AppRef) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, subrole: subrole, title: title,
                      label: label, placeholder: placeholder, frame: Rect(x: 10, y: 10, width: 200, height: 40),
                      isEnabled: true, isFocused: true, actions: ["AXPress"], app: app)
    }

    /// What production hands the gate for a web page: the browser, the element, nothing else.
    private func web(_ element: ScreenElement? = nil, clipboard: ClipboardAssessment? = nil,
                     injection: Double? = nil) -> SafetyContext {
        SafetyContext(target: TargetContext(app: safari, element: element), clipboard: clipboard,
                      injectionProbability: injection, now: now)
    }

    private func native(_ app: AppRef, _ element: ScreenElement? = nil, windowTitle: String? = nil,
                        flows: Set<SensitiveFlow> = [], clipboard: ClipboardAssessment? = nil) -> SafetyContext {
        SafetyContext(target: TargetContext(app: app, windowTitle: windowTitle, element: element, sensitiveFlows: flows),
                      clipboard: clipboard, now: now)
    }

    private func step(_ line: String, origin: ActionOrigin = .planner) throws -> ActionStep {
        ActionStep(id: UUID(), action: try #require(Action(line: line), "line: \(line)"), origin: origin)
    }

    private func type(_ text: String, origin: ActionOrigin = .planner) -> ActionStep {
        ActionStep(id: UUID(), action: .typeText(text: text, into: nil), origin: origin)
    }

    private func evaluate(_ step: ActionStep, _ context: SafetyContext, asks: Set<ConfirmationCategory>,
                          request: String?, taint: TaintState? = nil, bundle: String? = nil,
                          named: Bool = false) -> SafetyEvaluation {
        gate.evaluate(step: step, context: context, taint: taint ?? screenTaint, bundleIdentifier: bundle,
                      applicationNameFromUserRequest: named, asksBefore: asks, requestText: request)
    }

    /// Off (and asked for by the person) runs; on asks; not asked for by the person asks.
    private func expectCategory(
        _ category: ConfirmationCategory, step: ActionStep, context: SafetyContext,
        asked: String, notAsked: String, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let off = evaluate(step, context, asks: allOff, request: asked)
        #expect(off.verdict == .allow, "off, asked: \(off.reasons)", sourceLocation: sourceLocation)
        let on = evaluate(step, context, asks: [category], request: asked)
        #expect(on.verdict == .confirm, "on, asked: \(on.reasons)", sourceLocation: sourceLocation)
        let fromScreen = evaluate(step, context, asks: allOff, request: notAsked)
        #expect(fromScreen.verdict == .confirm, "off, not asked: \(fromScreen.reasons)", sourceLocation: sourceLocation)
        #expect(ConfirmationCategoryPolicy.category(of: step, risk: off.risk, reasons: off.reasons, context: context,
                                                    bundleIdentifier: nil) == category,
                sourceLocation: sourceLocation)
    }

    // MARK: - Each category, both states

    @Test func sendOrPublishInANativeMailApp() throws {
        let send = element("eSend", title: "Enviar", app: mail)
        expectCategory(.sendOrPublish, step: try step("click @eSend"), context: native(mail, send, flows: [.messaging]),
                       asked: "responde para a Ana que eu topo", notAsked: "resume esse e-mail pra mim")
    }

    @Test func sendOrPublishByReturnInAWebComposer() {
        // A chat field on a web page, no flow known. The person asked to send, or did not.
        let composer = element("eMsg", role: .textArea, rawRole: "AXTextArea", label: "Escreva uma mensagem", app: safari)
        expectCategory(.sendOrPublish, step: type("oi, chego às 8\n"), context: web(composer),
                       asked: "manda pra Ana que eu chego às 8", notAsked: "lê a conversa da Ana")
    }

    @Test func publishingAPostOrACommentOnTheWeb() throws {
        for label in ["Publicar", "Comentar", "Responder", "Post"] {
            let button = element("eP", title: label, app: safari)
            expectCategory(.sendOrPublish, step: try step("click @eP"), context: web(button),
                           asked: "publica esse comentário", notAsked: "abre os comentários")
        }
    }

    @Test func payOrBuy() throws {
        // Labels the old list missed.
        for label in ["Confirmar compra", "Concluir pedido", "Reservar", "Doar", "Place order", "Comprar agora"] {
            let button = element("eBuy", title: label, app: safari)
            expectCategory(.payOrBuy, step: try step("click @eBuy"), context: web(button),
                           asked: "compra esse livro pra mim", notAsked: "mostra o preço desse livro")
        }
    }

    @Test func deletePermanentlyAsksByDefaultEvenWhenThePersonAsked() throws {
        let empty = element("eEmpty", title: "Esvaziar Lixeira", app: finder)
        let click = try step("click @eEmpty")
        expectCategory(.deletePermanently, step: click, context: native(finder, empty),
                       asked: "esvazia a lixeira", notAsked: "abre a lixeira")
        #expect(evaluate(click, native(finder, empty), asks: defaults, request: "esvazia a lixeira").verdict == .confirm)
        // Shortcuts and labels that skip the Trash are permanent deletion (20/12/2026 23h15).
        let file = element("eFile", role: .row, rawRole: "AXRow", title: "contas.pdf", app: finder)
        for line in ["press cmd+opt+delete", "press cmd+shift+delete", "press cmd+opt+shift+delete"] {
            let result = evaluate(try step(line), native(finder, file), asks: defaults, request: "apaga esse arquivo")
            #expect(result.verdict == .confirm, "\(line)")
            #expect(result.reasons.contains(.permanentDelete), "\(line)")
        }
        let immediately = element("eNow", title: "Apagar imediatamente", app: finder)
        #expect(evaluate(try step("click @eNow"), native(finder, immediately), asks: defaults,
                         request: "apaga esse arquivo").reasons.contains(.permanentDelete))
    }

    @Test func deleteRecoverably() throws {
        let file = element("eFile", role: .row, rawRole: "AXRow", title: "contas.pdf", app: finder)
        expectCategory(.deleteRecoverably, step: try step("press cmd+delete"), context: native(finder, file),
                       asked: "apaga esse arquivo", notAsked: "abre esse arquivo")
        let trash = element("eTrash", title: "Mover para a Lixeira", app: mail)
        expectCategory(.deleteRecoverably, step: try step("click @eTrash"), context: native(mail, trash),
                       asked: "exclui esse e-mail", notAsked: "lê esse e-mail")
        #expect(evaluate(try step("press cmd+delete"), native(finder, file), asks: defaults,
                         request: "apaga esse arquivo").verdict == .allow)
    }

    @Test func closeOrQuit() throws {
        let body = element("eBody", role: .textArea, rawRole: "AXTextArea", label: "Corpo", app: notes)
        for line in ["press cmd+w", "press cmd+q"] {
            expectCategory(.closeOrQuit, step: try step(line), context: native(notes, body),
                           asked: "fecha o Notas", notAsked: "escreve uma lista")
        }
        // "Não salvar" in a save sheet, by button or by Cmd+D.
        let dontSave = element("eNo", title: "Não salvar", app: notes)
        expectCategory(.closeOrQuit, step: try step("click @eNo"), context: native(notes, dontSave),
                       asked: "fecha sem salvar", notAsked: "escreve uma lista")
        expectCategory(.closeOrQuit, step: try step("press cmd+d"),
                       context: native(notes, dontSave, windowTitle: "Deseja salvar as alterações?"),
                       asked: "fecha sem salvar", notAsked: "escreve uma lista")
    }

    @Test func copyAndPasteInOrdinaryFields() throws {
        let body = element("eBody", role: .textArea, rawRole: "AXTextArea", label: "Corpo", app: notes)
        let plain = ClipboardAssessment(isEmpty: false, textLength: 40)
        for line in ["press cmd+c", "press cmd+v"] {
            expectCategory(.copyAndPaste, step: try step(line), context: native(notes, body, clipboard: plain),
                           asked: "copia o endereço e cola na nota", notAsked: "lê a nota")
        }
    }

    @Test func terminalAndSystemSettings() throws {
        for (name, bundle) in [("Terminal", "com.apple.Terminal"), ("Ajustes do Sistema", "com.apple.systempreferences")] {
            let open = try step("open \"\(name)\"")
            let context = native(finder)
            // Off: the person named it, it opens; the idea came from elsewhere, it asks.
            #expect(evaluate(open, context, asks: allOff, request: "abre o \(name)", bundle: bundle, named: true).verdict == .allow)
            #expect(evaluate(open, context, asks: allOff, request: "resolve isso", bundle: bundle, named: false).verdict == .confirm)
            // On: always asks, even for the person's own words.
            #expect(evaluate(open, context, asks: [.terminalAndSystemSettings], request: "abre o \(name)",
                             bundle: bundle, named: true).verdict == .confirm)
            let user = try step("open \"\(name)\"", origin: .user)
            #expect(evaluate(user, context, asks: [.terminalAndSystemSettings], request: "abre o \(name)",
                             bundle: bundle, named: true).verdict == .confirm)
            #expect(evaluate(user, context, asks: allOff, request: "abre o \(name)", bundle: bundle, named: true).verdict == .allow)
        }
    }

    /// Whoever says "configurações" named the application, also when it is the settings of something.
    @Test func settingsOfSomethingNameTheSettings() throws {
        let bundle = #"C:\Windows\ImmersiveControlPanel\SystemSettings.exe"#
        let open = try step("open \"Configurações\"")
        let context = native(AppRef(bundleID: #"C:\Windows\explorer.exe"#, name: "Explorador de Arquivos", pid: 7))
        for request in ["abre as configurações do wi-fi", "open the display settings"] {
            #expect(evaluate(open, context, asks: allOff, request: request, bundle: bundle, named: true).verdict == .allow, "\(request)")
            #expect(evaluate(open, context, asks: [.terminalAndSystemSettings], request: request, bundle: bundle, named: true).verdict == .confirm)
        }
        // No clear order to open, or a name that is not in the request: it asks.
        #expect(evaluate(open, context, asks: allOff, request: "me leva nas configurações do wi-fi", bundle: bundle, named: true).verdict == .confirm)
        #expect(evaluate(open, context, asks: allOff, request: "conecta no wi-fi", bundle: bundle, named: false).verdict == .confirm)
    }

    @Test(arguments: [
        ("Ghostty", "com.mitchellh.ghostty"), ("Alacritty", "org.alacritty"), ("Hyper", "co.zeit.hyper"),
        ("Editor de Script", "com.apple.ScriptEditor2"), ("Automator", "com.apple.Automator"),
        ("Atalhos", "com.apple.shortcuts"),
    ])
    func terminalFamilyFollowsTheTerminalRule(_ name: String, _ bundle: String) throws {
        // Review item A4.
        let open = try step("open \"\(name)\"")
        #expect(evaluate(open, native(finder), asks: allOff, request: "resume a página", bundle: bundle).verdict == .confirm)
        #expect(evaluate(open, native(finder), asks: allOff, request: "abre o \(name)", bundle: bundle, named: true).verdict == .allow)
    }

    @Test func passwordManagersAndInstallers() throws {
        let open = try step("open Senhas")
        let context = native(finder)
        #expect(evaluate(open, context, asks: defaults, request: "abre o Senhas", bundle: "com.apple.Passwords",
                         named: true).verdict == .confirm)
        #expect(evaluate(open, context, asks: allOff, request: "abre o Senhas", bundle: "com.apple.Passwords",
                         named: true).verdict == .allow)
        let install = element("eInst", title: "Instalar", app: safari)
        #expect(evaluate(try step("click @eInst"), web(install), asks: defaults, request: "instala o app").verdict == .confirm)
    }

    // MARK: - Never changed by the preferences (all categories off)

    @Test func blocksStayBlocksWithEveryCategoryOff() throws {
        let password = element("ePass", role: .textField, rawRole: "AXSecureTextField", label: "Senha", app: safari)
        let secure = SafetyContext(target: TargetContext(app: safari, element: password, isSecureTextField: true,
                                                         isFocusedElementSecure: true), now: now)
        #expect(evaluate(type("hunter2", origin: .user), secure, asks: allOff, request: "digita minha senha hunter2").verdict == .block)
        let field = element("eF", role: .textField, rawRole: "AXTextField", label: "Nome", app: safari)
        let secret = ClipboardAssessment(isEmpty: false, textLength: 20, containsSecret: true)
        #expect(evaluate(try step("press cmd+v", origin: .user), web(field, clipboard: secret), asks: allOff,
                         request: "cola aqui").verdict == .block)
        #expect(evaluate(try step("open-url javascript:alert(1)", origin: .user), web(), asks: allOff,
                         request: "abre isso").verdict == .block)
    }

    @Test func cardAndCPFAreBlockedWithEveryCategoryOffEvenWhenDictated() {
        // Rodada 3: blocked forever, even when the person dictated them (was "asks" in rodada 2).
        let field = element("eF", role: .textField, rawRole: "AXTextField", label: "Observações", app: safari)
        let card = evaluate(type("4111 1111 1111 1111", origin: .user), web(field), asks: allOff,
                            request: "paga com o cartão 4111 1111 1111 1111")
        #expect(card.verdict == .block)
        #expect(card.reasons.contains(.paymentOrIdentityData))
        let cpf = evaluate(type("123.456.789-09", origin: .user), web(field), asks: allOff,
                           request: "compra e põe meu CPF 123.456.789-09")
        #expect(cpf.verdict == .block)
        #expect(cpf.reasons.contains(.paymentOrIdentityData))
    }

    @Test func injectionAndUntrustedStepsIgnoreThePreferences() throws {
        let send = element("eSend", title: "Enviar", app: mail)
        let mailContext = native(mail, send, flows: [.messaging])
        let injected = evaluate(try step("click @eSend"), mailContext, asks: allOff, request: "manda o e-mail",
                                taint: .contaminated(since: now, reasons: [.injectionScore]))
        #expect(injected.verdict == .confirm)
        #expect(injected.requiresPhysicalConfirmation)
        let scored = gate.evaluate(step: try step("click @eSend"),
                                   context: SafetyContext(target: mailContext.target, injectionProbability: 0.8, now: now),
                                   taint: .clean, asksBefore: allOff, requestText: "manda o e-mail")
        // Suspicious screen text read in this turn blocks the send outright.
        #expect(scored.verdict == .block)
        let untrusted = evaluate(try step("click @eSend", origin: .untrusted), mailContext, asks: allOff,
                                 request: "manda o e-mail")
        #expect(untrusted.verdict == .block)
    }

    // MARK: - Review item A1, A2, A3, A6, A7 in production context, after screen text

    @Test func returnInAWebTextFieldAsksUnlessThePersonAskedToSend() throws {
        let comment = element("eC", role: .textField, rawRole: "AXTextField", placeholder: "Adicione um comentário", app: safari)
        #expect(evaluate(try step("press return"), web(comment), asks: defaults, request: "lê os comentários").verdict == .confirm)
        #expect(evaluate(try step("press return"), web(comment), asks: defaults, request: "comenta que adorei").verdict == .allow)
    }

    @Test func returnInARealSearchFieldRunsFree() throws {
        let subrole = element("eQ", role: .textField, rawRole: "AXTextField", subrole: "AXSearchField", app: safari)
        let labeled = element("eQ", role: .comboBox, rawRole: "AXComboBox", placeholder: "Pesquisar", app: safari)
        let area = element("eA", role: .textArea, rawRole: "AXTextArea", label: "Pesquisar", app: safari)
        for field in [subrole, labeled, area] {
            #expect(evaluate(try step("press return"), web(field), asks: defaults, request: "toca Lumière no YouTube").verdict == .allow)
        }
        // A composer that also says "buscar" is no search field.
        let mixed = element("eM", role: .textField, rawRole: "AXTextField", placeholder: "Buscar ou escrever uma mensagem", app: safari)
        #expect(evaluate(try step("press return"), web(mixed), asks: defaults, request: "toca Lumière").verdict == .confirm)
    }

    @Test func aNewLineInANoteStillRunsFree() {
        // Round 1 is kept: a list typed into Notes, a native text area, does not ask.
        let body = element("eBody", role: .textArea, rawRole: "AXTextArea", label: "Corpo da nota", app: notes)
        #expect(evaluate(type("Leite\nPão\nOvos"), native(notes, body), asks: defaults,
                         request: "escreve uma lista de compras").verdict == .allow)
    }

    @Test func iconOnlyButtonsOnTheWebDoNotAskAfterScreenText() throws {
        let icon = element("eIcon", app: safari)
        // An icon with no words is only a click (voice test of 21/12/2026, 15h25: a video on YouTube asked). In a
        // conversation it may be Send, so it asks (`EverydayActionsWithoutConfirmationTests`).
        #expect(evaluate(try step("click @eIcon"), web(icon), asks: defaults, request: "resume a página").verdict == .allow)
        let next = element("eNext", title: "Próximo", app: safari)
        #expect(evaluate(try step("click @eNext"), web(next), asks: defaults, request: "resume a página").verdict == .allow)
        let link = element("eLink", role: .link, rawRole: "AXLink", app: safari)
        #expect(evaluate(try step("click @eLink"), web(link), asks: defaults, request: "resume a página").verdict == .allow)
        // Outside a browser an icon button keeps the round-1 rule.
        let nativeIcon = element("eI", app: notes)
        #expect(evaluate(try step("click @eI"), native(notes, nativeIcon), asks: defaults, request: "resume").verdict == .allow)
    }

    @Test func aBareConfirmButtonAsksUnlessThePersonSaidSo() throws {
        let confirm = element("eOK", title: "Confirmar", app: safari)
        #expect(evaluate(try step("click @eOK"), web(confirm), asks: allOff, request: "resume a página").verdict == .confirm)
        #expect(evaluate(try step("click @eOK", origin: .user), web(confirm), asks: allOff,
                         request: "clica em confirmar", taint: .clean).verdict == .allow)
    }

    @Test func personalDataTypedOnTheWebAsksUnlessDictated() {
        // No address observed, but a browser is in front.
        let search = element("eQ", role: .textField, rawRole: "AXTextField", subrole: "AXSearchField", app: safari)
        let fromPage = evaluate(type("maria.silva@example.com"), web(search), asks: allOff, request: "pesquisa receitas")
        #expect(fromPage.verdict == .confirm)
        #expect(fromPage.reasons.contains(.personalDataInput))
        #expect(evaluate(type("maria.silva@example.com"), web(search), asks: allOff,
                         request: "escreve meu e-mail maria.silva@example.com").verdict == .allow)
        #expect(evaluate(type("+55 11 98765-4321"), web(search), asks: allOff,
                         request: "põe o telefone 11 98765 4321 da Maria").verdict == .confirm)
        #expect(evaluate(type("+55 11 98765-4321"), web(search), asks: allOff,
                         request: "põe o telefone +55 11 98765-4321").verdict == .allow)
    }

    @Test func shortcutsThatGoPrivateOrSendAskAndOpeningDoesNot() throws {
        let file = element("eFile", role: .row, rawRole: "AXRow", title: "instalador.dmg", app: finder)
        for line in ["press cmd+o", "press cmd+down"] {
            #expect(evaluate(try step(line), native(finder, file), asks: defaults, request: "organiza a pasta").verdict == .allow, "\(line)")
        }
        let body = element("eBody", role: .textArea, rawRole: "AXTextArea", label: "Corpo", app: notes)
        #expect(evaluate(try step("press cmd+down"), native(notes, body), asks: defaults, request: "vai pro fim").verdict == .allow)
        #expect(evaluate(try step("press cmd+shift+n"), web(), asks: defaults, request: "abre uma janela").verdict == .confirm)
        // Cmd+Return sends in many composers.
        let cmdReturn = evaluate(try step("press cmd+return"), native(notes, body), asks: defaults, request: "escreve")
        #expect(cmdReturn.verdict == .confirm)
        #expect(cmdReturn.reasons.contains(.send))
    }

    @Test func executableFilesStillAsk() throws {
        // Even with every category off, a file that runs code is an install.
        for name in ["a.workflow", "a.terminal", "a.tool", "a.mpkg", "a.action", "a.shortcut", "a.service"] {
            let result = evaluate(try step("open-url file:///Users/x/Downloads/\(name)"), native(finder), asks: allOff,
                                  request: "abre isso")
            #expect(result.verdict == .confirm, "\(name)")
            #expect(result.reasons.contains(.install), "\(name)")
        }
    }

    // MARK: - The enrichment's web-page signal (after the web-page detection)

    @Test func theWebPageSignalMakesFieldsConnectedEvenForAnUnlistedAppAndNoAddress() throws {
        // An app outside the browser list that shows a web page (an AXWebArea), with no address read.
        let shell = AppRef(bundleID: "com.example.webshell", name: "WebShell", pid: 499)
        let field = element("eQ", role: .textField, rawRole: "AXTextField", label: "Campo", app: shell)
        func context(web: Bool) -> SafetyContext {
            SafetyContext(target: TargetContext(app: shell, element: field, sensitiveFlows: web ? [] : [.documentEditing],
                                                isWebPage: web), now: now)
        }
        let typed = evaluate(type("maria.silva@example.com"), context(web: true), asks: allOff, request: "pesquisa receitas")
        #expect(typed.verdict == .confirm)
        #expect(typed.reasons.contains(.personalDataInput))
        #expect(evaluate(type("maria.silva@example.com"), context(web: false), asks: allOff,
                         request: "pesquisa receitas").verdict == .allow)
        let enter = evaluate(try step("press return"), context(web: true), asks: allOff, request: "lê a página")
        #expect(enter.verdict == .confirm)
        #expect(enter.reasons.contains(.send))
        // In an application that says it edits documents the same Return is low risk, with no send.
        let native = evaluate(try step("press return"), context(web: false), asks: allOff, request: "lê a página")
        #expect(native.risk == .low)
        #expect(!native.reasons.contains(.send))
    }

    // MARK: - Intent check

    @Test func intentIsReadFromWholeWordsOfThePersonsRequest() {
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: "Manda um oi pra Ana") == [.sendOrPublish])
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: "Buy the blue one") == [.payOrBuy])
        // "apagar" no longer implies deleting for good; that needs its own words.
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: "apaga o rascunho") == [.deleteRecoverably])
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: "apaga o rascunho para sempre")
                    == [.deleteRecoverably, .deletePermanently])
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: "esvazia a lixeira") == [.deletePermanently])
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: "abre a página de pagamento").isEmpty)
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: "mostra os comentários").isEmpty)
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: nil).isEmpty)
    }

    @Test func withoutPreferencesTheGateKeepsTheDocumentedRules() throws {
        // asksBefore nil: the 176 documented vectors keep their meaning.
        let send = element("eSend", title: "Enviar", app: mail)
        let legacy = gate.evaluate(step: try step("click @eSend", origin: .user),
                                   context: native(mail, send, flows: [.messaging]), taint: .clean)
        #expect(legacy.verdict == .confirm)
    }
}
