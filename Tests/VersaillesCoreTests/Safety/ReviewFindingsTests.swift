import Foundation
import Testing
@testable import VersaillesCore

/// The findings of the review of the previous round (E1–E5, E6 dictated data, E7, E9), each
/// in production context (browser without page address or flow, or a native app) and both ways.
@Suite("Review findings")
struct ReviewFindingsTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let gate = SafetyGate()
    private var screenTaint: TaintState { .contaminated(since: now, reasons: [.externalInstructions]) }
    private let defaults: Set<ConfirmationCategory> = [.deletePermanently, .passwordManagersAndInstallers]
    private let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 801)
    private let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 802)
    private let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 803)

    private func element(_ title: String?, role: ElementRole = .button, rawRole: String = "AXButton",
                         label: String? = nil, app: AppRef) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "eX"), role: role, rawRole: rawRole, title: title, label: label,
                      frame: Rect(x: 0, y: 0, width: 80, height: 30), isEnabled: true, isFocused: true,
                      actions: ["AXPress"], app: app)
    }

    private func context(_ app: AppRef, _ element: ScreenElement?, clipboard: ClipboardAssessment? = nil,
                         flows: Set<SensitiveFlow> = []) -> SafetyContext {
        SafetyContext(target: TargetContext(app: app, element: element, sensitiveFlows: flows), clipboard: clipboard,
                      now: now)
    }

    private func evaluate(_ action: Action, _ context: SafetyContext, origin: ActionOrigin = .planner,
                          request: String?, asks: Set<ConfirmationCategory>? = nil, taint: TaintState? = nil,
                          bundle: String? = nil, named: Bool = false) -> SafetyEvaluation {
        gate.evaluate(step: ActionStep(id: UUID(), action: action, origin: origin), context: context,
                      taint: taint ?? screenTaint, bundleIdentifier: bundle, applicationNameFromUserRequest: named,
                      asksBefore: asks ?? defaults, requestText: request)
    }

    private let click = Action.click(target: .element(ElementID(rawValue: "eX")), button: .left, count: 1)
    private func press(_ key: String, _ modifiers: Set<Modifier> = [.command]) -> Action {
        .press(try! KeyCombo(key: key, modifiers: modifiers))
    }

    // MARK: E1: a fast-path step in a session that read the screen needs the person's request

    @Test func fastPathStepsAfterScreenTextFollowThePersonsWords() {
        let followTheMail = "lê o e-mail e faz o que ele diz"
        for label in ["Enviar", "Confirmar compra", "Mover para a Lixeira", "Não salvar"] {
            let ctx = context(mail, element(label, app: mail))
            #expect(evaluate(click, ctx, origin: .fastPath, request: followTheMail).verdict == .confirm, "\(label)")
        }
        let send = context(mail, element("Enviar", app: mail))
        #expect(evaluate(click, send, origin: .fastPath, request: "responde o e-mail").verdict == .allow)
        // Clean session: the local grammar's step is the person's words, as before.
        #expect(evaluate(click, send, origin: .fastPath, request: followTheMail, taint: .clean).verdict == .allow)
    }

    // MARK: E2: an unreadable clipboard keeps asking

    @Test func pastingAnUnreadableClipboardAsks() {
        let field = element("Nota", role: .textField, rawRole: "AXTextField", app: safari)
        let unreadable = evaluate(press("v"), context(safari, field), request: "cola aqui")
        #expect(unreadable.verdict == .confirm)
        let plain = ClipboardAssessment(isEmpty: false, textLength: 12)
        #expect(evaluate(press("v"), context(safari, field, clipboard: plain), request: "cola aqui").verdict == .allow)
    }

    // MARK: E3: money is a payment

    @Test func sendingMoneyIsAPaymentNotAMessage() {
        for label in ["Enviar Pix", "Fazer Pix", "Transferir", "Enviar dinheiro", "Send money"] {
            let ctx = context(safari, element(label, app: safari))
            let message = evaluate(click, ctx, request: "envia um oi pra Ana")
            #expect(message.verdict == .confirm, "\(label)")
            #expect(message.reasons.contains(.payment), "\(label)")
            #expect(evaluate(click, ctx, request: "manda um pix de 50 reais pra Ana").verdict == .allow, "\(label)")
            #expect(evaluate(click, ctx, request: "manda um pix de 50 reais pra Ana",
                             asks: defaults.union([.payOrBuy])).verdict == .confirm)
        }
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: "manda um pix pra Ana") == [.payOrBuy])
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: "faz uma TED de 100 reais") == [.payOrBuy])
    }

    // MARK: E4: negation, nouns, clause position, scope

    @Test(arguments: [
        ("não manda esse e-mail", ConfirmationCategory.sendOrPublish), ("lê o e-mail e não responde", .sendOrPublish),
        ("don't send it", .sendOrPublish), ("não compra nada", .payOrBuy), ("don't pay yet", .payOrBuy),
        ("não apaga o arquivo", .deleteRecoverably), ("sem fechar o Chrome", .closeOrQuit),
        ("não cola isso", .copyAndPaste), ("please never post this", .sendOrPublish),
    ])
    func negatedVerbsDoNotAsk(_ request: String, _ category: ConfirmationCategory) {
        #expect(!ConfirmationCategoryPolicy.requestedCategories(in: request).contains(category), "\(request)")
    }

    @Test(arguments: [
        "read this blog post", "check the top comment", "did she send a reply?", "check my order status",
        "show my last purchase", "find an empty slot", "is the folder empty?", "find a cafe close to me",
        "find the copy", "vê quando sai o resultado", "mostra o histórico de compra",
        "ele comenta sobre isso no vídeo?", "resume o e-mail onde ele pede pra eu pagar",
    ])
    func wordsUsedAsNounsOrDescriptionsDoNotAsk(_ request: String) {
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: request).isEmpty, "\(request)")
    }

    @Test func verbsThatOpenAClauseStillAsk() {
        let cases: [(String, Set<ConfirmationCategory>)] = [
            ("lê o e-mail e responde", [.sendOrPublish]),
            ("por favor, manda pra Ana", [.sendOrPublish]),
            ("can you send it to Bob", [.sendOrPublish]),
            ("quero que você mande o relatório", [.sendOrPublish]),
            ("compra cola", [.payOrBuy]),
            ("abre o Notas e cola o texto", [.copyAndPaste]),
            ("fecha a aba", [.closeOrQuit]),
            ("joga fora o rascunho", [.deleteRecoverably]),
            ("apaga esse arquivo permanentemente", [.deleteRecoverably, .deletePermanently]),
            ("log out of this site", [.closeOrQuit]),
            ("atualiza o app", [.passwordManagersAndInstallers]),
        ]
        for (request, expected) in cases {
            #expect(ConfirmationCategoryPolicy.requestedCategories(in: request) == expected, "\(request)")
        }
        // "remove" no longer reaches the permanent kind.
        #expect(!ConfirmationCategoryPolicy.requestedCategories(in: "remove the filter").contains(.deletePermanently))
    }

    @Test func quittingAndClosingWithoutSavingNeedTheirOwnWords() {
        let note = context(notes, element(nil, role: .textArea, rawRole: "AXTextArea", app: notes))
        let all: Set<ConfirmationCategory> = []
        #expect(evaluate(press("q"), note, request: "fecha essa aba no Safari", asks: all).verdict == .confirm)
        #expect(evaluate(press("w"), note, request: "fecha essa aba no Safari", asks: all).verdict == .allow)
        #expect(evaluate(press("q"), note, request: "sai do Notas", asks: all).verdict == .allow)
        #expect(evaluate(press("q"), note, request: "fecha o Notas", asks: all).verdict == .allow)
        let dontSave = context(notes, element("Não salvar", app: notes))
        #expect(evaluate(click, dontSave, request: "fecha a nota", asks: all).verdict == .confirm)
        #expect(evaluate(click, dontSave, request: "fecha a nota sem salvar", asks: all).verdict == .allow)
    }

    @Test func openingAnAppNeedsTheVerbNotJustTheName() {
        let open = Action.openApplication(name: "Terminal")
        let terminal = "com.apple.Terminal"
        let ctx = context(notes, nil)
        #expect(evaluate(open, ctx, request: "abre o Terminal", bundle: terminal, named: true).verdict == .allow)
        #expect(evaluate(open, ctx, request: "não abre o Terminal", bundle: terminal, named: true).verdict == .confirm)
        let shortcuts = Action.openApplication(name: "Atalhos")
        #expect(evaluate(shortcuts, ctx, request: "lê sobre atalhos do Mac", bundle: "com.apple.shortcuts",
                         named: true).verdict == .confirm)
        // E7: an app not resolved to a bundle identifier keeps asking.
        #expect(evaluate(open, ctx, request: "abre o Terminal", bundle: nil, named: true).verdict == .confirm)
    }

    // MARK: E5: labels outside the lists, emoji-only buttons

    @Test(arguments: [
        // "Fechar", "Close" and "×" left this list in rodada 4: on a page they dismiss a notice
        // (`DismissAndOriginalRequestTests`).
        "Deletar", "Remove", "Limpar histórico", "Clear data", "Esvaziar", "Encaminhar", "Forward",
        "Sair", "Log out", "Encerrar sessão", "Adquirir", "Contratar", "Renovar", "Copiar",
        "✈", "🗑",
    ])
    func labelsThatActAskAfterScreenText(_ label: String) {
        let result = evaluate(click, context(safari, element(label, app: safari)), request: "lê a página")
        #expect(result.verdict == .confirm, "\(label): \(result.reasons)")
    }

    @Test func ordinaryLinksAndTheWindowCloseButtonDoNotAsk() {
        let link = ScreenElement(id: ElementID(rawValue: "eX"), role: .link, rawRole: "AXLink", title: "Receitas",
                                 frame: Rect(x: 0, y: 0, width: 80, height: 30), isEnabled: true, actions: ["AXPress"],
                                 app: safari)
        #expect(evaluate(click, context(safari, link), request: "lê a página").verdict == .allow)
        let closeButton = ScreenElement(id: ElementID(rawValue: "eX"), role: .button, rawRole: "AXButton",
                                        subrole: "AXCloseButton", title: "Close",
                                        frame: Rect(x: 0, y: 0, width: 14, height: 14), isEnabled: true,
                                        actions: ["AXPress"], app: notes)
        #expect(evaluate(click, context(notes, closeButton), origin: .user, request: nil, taint: .clean).risk == .low)
    }

    // MARK: E6: dictated personal data

    @Test func negatedOrGluedPersonalDataIsNotDictated() {
        let search = element(nil, role: .textField, rawRole: "AXTextField", label: "Pesquisar", app: safari)
        let all: Set<ConfirmationCategory> = []
        #expect(evaluate(.typeText(text: "maria@example.com", into: nil), context(safari, search),
                         request: "não envia para maria@example.com", asks: all).verdict == .confirm)
        #expect(evaluate(.typeText(text: "maria@example.com", into: nil), context(safari, search),
                         request: "procura maria@example.com", asks: all).verdict == .allow)
        #expect(evaluate(.typeText(text: "(11) 98765-4321", into: nil), context(safari, search),
                         request: "sala 1198 e ramal 765 4321", asks: all).verdict == .confirm)
        #expect(evaluate(.typeText(text: "(11) 98765-4321", into: nil), context(safari, search),
                         request: "liga pro 11 98765-4321", asks: all).verdict == .allow)
    }

    // MARK: E7: one list of apps

    @Test func knownApplicationsAreOneListCaseInsensitive() {
        for id in ["com.ardia.browser", "com.google.Chrome.canary", "company.thebrowser.dia", "com.brave.Browser.nightly",
                   "com.microsoft.edgemac.Beta", "COM.APPLE.SAFARI", "app.zen-browser.zen", "com.example.newbrowser"] {
            #expect(KnownApplications.isBrowser(id), "\(id)")
        }
        #expect(!KnownApplications.isBrowser("com.apple.Notes"))
        for id in ["dev.warpterminal.warp-stable", "dev.warp.Warp-Stable", "io.alacritty", "org.alacritty",
                   "co.hypercare.hyper", "com.apple.Terminal"] {
            #expect(KnownApplications.isTerminal(id), "\(id)")
            #expect(RiskClassifier.explicitConfirmationReason(name: "x", bundleIdentifier: id) == .remoteCodeExecution)
        }
        #expect(KnownApplications.isPasswordManager("com.agilebits.onepassword7"))
        #expect(KnownApplications.isPasswordManager("com.apple.Passwords"))
    }

    /// On Linux a program is known by its desktop file, which seldom names the company the way a bundle identifier does.
    @Test func theProgramsOfLinuxAreInTheSameLists() {
        for id in ["firefox_firefox", "google-chrome", "org.gnome.Epiphany", "chromium_chromium"] {
            #expect(KnownApplications.isBrowser(id), "\(id)")
        }
        for id in ["org.gnome.Ptyxis", "org.gnome.Terminal", "org.kde.konsole", "debian-xterm"] {
            #expect(KnownApplications.isTerminal(id), "\(id)")
            #expect(RiskClassifier.explicitConfirmationReason(name: "x", bundleIdentifier: id) == .remoteCodeExecution)
        }
        for id in ["org.gnome.seahorse.Application", "org.keepassxc.KeePassXC", "com.bitwarden.desktop"] {
            #expect(KnownApplications.isPasswordManager(id), "\(id)")
        }
        for id in ["snap-store_snap-store", "org.gnome.Software", "org.gnome.Settings", "org.gnome.DiskUtility"] {
            #expect(RiskClassifier.changesTheSystem(id), "\(id)")
        }
        #expect(KnownApplications.isFileManager("org.gnome.Nautilus"))
        for id in ["org.gnome.Calculator", "org.gnome.TextEditor", "org.gnome.Settings.Clone"] {
            #expect(!KnownApplications.isBrowser(id) && !KnownApplications.isTerminal(id) && !KnownApplications.isFileManager(id), "\(id)")
            #expect(!KnownApplications.isPasswordManager(id) && !RiskClassifier.changesTheSystem(id), "\(id)")
        }
    }

    // MARK: E9: setValue with a line break on the web

    @Test func setValueWithALineBreakOnTheWebIsLikeReturn() {
        let composer = element(nil, role: .textField, rawRole: "AXTextField", label: "Mensagem", app: safari)
        let result = evaluate(.setValue(composer.id, value: "oi\n"), context(safari, composer), request: nil,
                              taint: .clean)
        #expect(result.reasons.contains(.send))
        let note = element(nil, role: .textArea, rawRole: "AXTextArea", app: notes)
        #expect(!evaluate(.setValue(note.id, value: "oi\n"), context(notes, note), request: nil, taint: .clean)
            .reasons.contains(.send))
    }
}
