import Foundation

/// The question a confirmation asks, in plain words: what will be done, to which item, with which value.
///
/// The retest of 21/12/2026 (M10) read "executar a ação de acessibilidade Name:lixo Target:0x0 Selector:",
/// "definir o valor de um campo em Ardia (Maria: página de teste de…" and "pressionar delete em Notas": the raw
/// action, a window title cut in the middle, and never the item or the value. Now: "Apagar a nota “Teste
/// Versailles”?", "Escrever “Maria” no campo “Nome” em Ardia?". Only a long value is cut, and a value bound for a
/// password field is never shown. The whole question goes through `PrivacyRedactor`.
public enum ConfirmationQuestion {
    /// Longest value shown before it is cut.
    static let valueLimit = 40
    /// Longest item name shown before it is cut.
    static let nameLimit = 60
    /// Longest part of a message shown before it is cut.
    static let messageLimit = 200
    /// Fewest letters of a message that still tell one from another.
    static let shortestExcerpt = 12
    /// Longest text the pill shows before the rest of the question. It has two lines, and who gets a message is not to be found
    /// by scrolling: a longer text goes last. In bytes, since an emoji takes the room of several letters and has as many bytes.
    static let leadingLimit = 30
    /// Longest name shown before "and 4 more items": a longer one with no spaces takes both lines, and the count is what matters.
    static let firstNameLimit = 24

    /// The question as it is said and kept. `replaced`: the text that goes, and the one that comes in its place (`ActionStep.replacement`).
    /// `reasons` tell whether the step is sure to send something. In the words of the system of `context`, unless `system` says another.
    public static func text(
        for action: Action, replacing replaced: (old: String, new: String)? = nil, context: SafetyContext, reasons: [SafetyReason] = [],
        preferredLanguages languages: [String] = Locale.preferredLanguages, on system: HostSystem? = nil
    ) -> String {
        question(action, replacing: replaced, context, reasons, quotesTheScreen: false, languages, system)
    }

    /// The same question with what was read from the screen in it: the message that goes and who gets it, the text that is erased or gives
    /// way to another. Only for the pill, which shows it on the Mac it was read from. A voice may be a service that takes what it reads, and an
    /// answer is told from the echo of what was read aloud: a message with "não" or "pode mandar" in it would hide one. Nil when
    /// it is the same.
    public static func shown(
        for action: Action, replacing replaced: (old: String, new: String)? = nil, context: SafetyContext, reasons: [SafetyReason] = [],
        preferredLanguages languages: [String] = Locale.preferredLanguages, on system: HostSystem? = nil
    ) -> String? {
        let shown = question(action, replacing: replaced, context, reasons, quotesTheScreen: true, languages, system)
        let said = text(for: action, replacing: replaced, context: context, reasons: reasons, preferredLanguages: languages, on: system)
        return shown == said ? nil : shown
    }

    private static func question(
        _ action: Action, replacing replaced: (old: String, new: String)?, _ context: SafetyContext, _ reasons: [SafetyReason],
        quotesTheScreen: Bool, _ languages: [String], _ given: HostSystem?
    ) -> String {
        let isEnglish = localizedText("pt", "en", languages) == "en"
        var context = context
        if let given { context.target.system = given }
        let system = context.target.system, action = context.target.naming(action)
        if !quotesTheScreen {
            context.target.surroundings.itemActedOn = nil
            if context.target.surroundings.selectedItems?.isNameHidden == true { context.target.surroundings.selectedItems?.firstName = nil }
        }
        let question = ComputerPower.ended(by: action, context.target)?.question(english: isEnglish)
            ?? sending(context.target, reasons, quotesTheScreen: quotesTheScreen, english: isEnglish)
            ?? inThePlace(of: replaced, action, context, quotesTheScreen: quotesTheScreen, english: isEnglish, system)
            ?? overASelection(action, context.target, quotesTheScreen: quotesTheScreen, english: isEnglish, system)
            ?? (isEnglish ? english(action, context: context, system) : portuguese(action, context: context, system))
        return PrivacyRedactor().redactText(question).text
    }

    /// The question about an item of the screen: whose it is, and all that would be published in it.
    ///
    /// - Parameters:
    ///   - name: how the page calls the item, or who wrote it. Only shown.
    ///   - opens: the press only opens the place to write or to choose; nothing is sent by it.
    public static func text(
        for request: ItemRequest, named name: String, isPerson: Bool, opens: Bool,
        preferredLanguages languages: [String] = Locale.preferredLanguages
    ) -> String {
        let isPortuguese = localizedText("pt", "en", languages) == "pt"
        let name = cut(name, limit: nameLimit) ?? ""
        let item = request.item(named: name, isPerson: isPerson, portuguese: isPortuguese)
        let written = quoted(cut(request.text, limit: publishedLimit)) ?? ""
        /// "De" and "a" joined to the article of the item.
        func of(_ item: String) -> String { item.hasPrefix("o ") ? "d" + item : item.hasPrefix("a ") ? "d" + item : "de " + item }
        func to(_ item: String) -> String { item.hasPrefix("o ") ? "a" + item : item.hasPrefix("a ") ? "à" + item.dropFirst() : "a " + item }
        let question = switch (request.action, request.undoes) {
        case (.comment, _) where opens: isPortuguese ? "Abrir a resposta \(to(item))?" : "Open the reply to \(item)?"
        case (.comment, _):
            isPortuguese ? "Responder \(to(isPerson && !name.isEmpty ? name : item)) com \(written)?"
                : "Reply to \(isPerson && !name.isEmpty ? name : item) with \(written)?"
        case (.like, false): isPortuguese ? "Curtir \(item)?" : "Like \(item)?"
        case (.like, true): isPortuguese ? "Tirar a curtida \(of(item))?" : "Unlike \(item)?"
        case (.save, false): isPortuguese ? "Salvar \(item)?" : "Save \(item)?"
        case (.save, true): isPortuguese ? "Tirar \(item) dos itens salvos?" : "Remove \(item) from saved items?"
        case (.repost, false): isPortuguese ? "Repostar \(item)?" : "Repost \(item)?"
        case (.repost, true): isPortuguese ? "Desfazer o repost \(of(item))?" : "Undo the repost of \(item)?"
        case (.follow, false): isPortuguese ? "Seguir \(item)?" : "Follow \(item)?"
        case (.follow, true): isPortuguese ? "Deixar de seguir \(item)?" : "Unfollow \(item)?"
        }
        return PrivacyRedactor().redactText(question).text
    }
    /// What other people will read is shown whole: a request has at most 80 words (`ItemRequest.read`).
    private static let publishedLimit = 1_000

    private static func portuguese(_ action: Action, context: SafetyContext, _ system: HostSystem) -> String {
        let target = context.target, names = SystemNames.on(system)
        var item = Item(target: target)
        if item.named == nil, target.element == nil, SafetyTextAnalysis.isFocusedKeyboardAction(action) {
            // The field that would take the keys is not known: say so, it is why this is asked.
            item.named = "um campo de destino desconhecido"
        }
        let place = inPlace(target, english: false), inPlace = place ?? ""
        let showsValue = !SafetyTextAnalysis.isSecureTextField(target) && !target.isFocusedElementSecure

        if let effect = KeyEffect(action, context: context) {
            let app = target.app.flatMap { cut($0.shownName(english: false), limit: nameLimit) }
            let here = item.impliesApplication ? "" : place ?? (item.named == nil ? " no app da frente" : "")
            let from = target.element == nil ? " de um campo desconhecido" : item.named.map { " \(origin(for: item))\($0)" } ?? ""
            switch effect {
            case .quit: return "Encerrar o app \(app ?? "da frente")?"
            case .closeTab: return "Fechar a aba\(place ?? " da frente")?"
            case .closeWindow: return "Fechar a janela\(place ?? " da frente")?"
            case .moveToTrash: return "Mover \(selectedItems(target, english: false)) \(names.toTheBin)?"
            case .deleteForGood: return "Apagar para sempre \(selectedItems(target, english: false))?"
            case .emptyTrash: return "Esvaziar \(names.theBin)?"
            case .copy: return "Copiar\(from)\(here)?"
            case .cut: return "Recortar\(from)\(here)?"
            case .paste: return "Colar\(item.named.map { " \(preposition(for: item))\($0)" } ?? "")\(here)?"
            }
        }
        switch action {
        case let .press(combo) where deletesInPlace(combo):
            if RiskClassifier.isTextInput(target.element) { return "Apagar texto\(item.named.map { " n\($0)" } ?? "")\(inPlace)?" }
            if isAList(target.element) {
                let noun = itemNoun(for: target.app), items = target.surroundings.selectedItems
                let named = conversation(target, named: items?.firstName, english: false) ?? selectedItems(target, noun: noun ?? (items?.count == 1 ? "o item" : nil), english: false)
                let forGood = target.surroundings.isAmongDeletedItems ? " para sempre" : ""
                return "Apagar\(forGood) \(named)\(noun != nil && items?.firstName != nil ? "" : inPlace)?"
            }
            if let named = item.named { return "Apagar \(named)\(inPlace)?" }
            return "Apertar \((target.pressed ?? combo).written(on: system, english: false))\(inPlace)?"
        case let .press(combo) where combo.windowsCommand?.isDoneWithoutKeys == true:
            return done(combo, inPlace, english: false)
        case let .press(combo):
            let on = item.named.map { " \(preposition(for: item))\($0)" } ?? ""
            return "Apertar \((target.pressed ?? combo).written(on: system, english: false))\(on)\(item.impliesApplication ? "" : inPlace)\(answered(action, target))?"
        case let .click(_, button, count):
            let verb: String
            switch (button, count) {
            case (.left, 2): verb = "Clicar duas vezes"
            case (.right, _): verb = "Clicar com o botão direito"
            case (.middle, _): verb = "Clicar com o botão do meio"
            case (_, let n) where n > 2: verb = "Clicar \(n) vezes"
            default: verb = "Clicar"
            }
            let on = item.named.map { " \(preposition(for: item))\($0)\(actedOn(action, target))" } ?? ""
            return "\(verb)\(on)\(item.impliesApplication ? "" : inPlace)\(answered(action, target))?"
        case let .typeText(text, _):
            let what = showsValue ? quoted(cut(text, limit: valueLimit)) ?? "um texto" : "um texto"
            let returns = SafetyTextAnalysis.returnKeyCount(in: text)
            let then = returns == 0 ? "" : returns == 1 ? " e apertar \(names.returnKey)" : " e apertar \(names.returnKey) \(returns) vezes"
            let into = item.named.map { " \(preposition(for: item))\($0)" } ?? ""
            return "Escrever \(what)\(into)\(inPlace)\(then)?"
        case let .setValue(_, value):
            let what = showsValue ? quoted(cut(value, limit: valueLimit)) ?? "um valor vazio" : "um valor"
            let into = item.named.map { " \(preposition(for: item))\($0)" } ?? " num campo"
            return "Escrever \(what)\(into)\(inPlace)?"
        case let .performElementAction(_, name):
            let actionName = elementActionName(name)
            if deletes(actionName) {
                let forGood = RiskClassifier.deletesForGood(name, context) ? " para sempre" : ""
                if let conversation = conversation(target, named: target.element.flatMap(Self.name(of:)), english: false) { return "Apagar\(forGood) \(conversation)?" }
                // What the line is called is what stands beside the name that the reading hides.
                if target.surroundings.selectedItems?.isNameHidden == true { return "Apagar\(forGood) \(selectedItems(target, noun: itemNoun(for: target.app) ?? "o item", english: false))\(inPlace)?" }
                if let named = item.named { return "Apagar\(forGood) \(named)\(item.impliesApplication ? "" : inPlace)?" }
                return "Apagar\(forGood) um item\(inPlace)?"
            }
            let on = item.named.map { " \(preposition(for: item))\($0)" } ?? ""
            switch actionName {
            case "AXPress", "AXConfirm", "AXPick", nil:
                return "Clicar\(on)\(actedOn(action, target))\(item.impliesApplication ? "" : inPlace)\(answered(action, target))?"
            case "AXShowMenu":
                return "Abrir o menu\(item.named.map { " de \($0)" } ?? "")\(inPlace)?"
            case "AXIncrement":
                return "Aumentar\(item.named.map { " \($0)" } ?? " o valor")\(inPlace)?"
            case "AXDecrement":
                return "Diminuir\(item.named.map { " \($0)" } ?? " o valor")\(inPlace)?"
            case "AXCancel":
                return "Cancelar\(item.named.map { " \($0)" } ?? "")\(inPlace)?"
            case let custom?:
                return "Usar “\(custom)”\(on)\(item.impliesApplication ? "" : inPlace)?"
            }
        case let .openURL(url):
            if let host = url.host, !host.isEmpty { return "Abrir o site \(host)?" }
            return "Abrir um endereço?"
        case .drag:
            return "Arrastar\(item.named.map { " \($0)" } ?? "")\(inPlace)?"
        case .scroll:
            return "Rolar\(inPlace)?"
        case .moveMouse:
            return "Mover o cursor\(inPlace)?"
        case let .activate(app):
            return "Trazer o app \(cut(app.name, limit: nameLimit) ?? "pedido") para a frente?"
        case let .openApplication(name):
            return "Abrir o app \(cut(name, limit: nameLimit) ?? "pedido")?"
        case .wait:
            return "Aguardar?"
        }
    }

    /// "Minimizar a janela em Edge?": no key is pressed for it. The whole computer is locked, wherever one is.
    private static func done(_ combo: KeyCombo, _ place: String, english: Bool) -> String {
        let told = combo.written(on: .windows, english: english)
        return "\(told.prefix(1).uppercased())\(told.dropFirst())\(combo.windowsCommand == .lockScreen ? "" : place)?"
    }

    /// What a key everybody knows does: the question says it instead of the key. Only the words change. What a spoken yes
    /// needs comes from the action (`VoiceApproval`, `SpokenApproval.terms`).
    private enum KeyEffect {
        case quit, closeTab, closeWindow, moveToTrash, deleteForGood, emptyTrash, copy, cut, paste

        init?(_ action: Action, context: SafetyContext) {
            guard case let .press(combo) = action, combo.modifiers.contains(.command) else { return nil }
            let app = context.target.app?.bundleID
            guard combo.modifiers == [.command] else {
                guard combo.key == "delete", KnownApplications.isFileManager(app), !RiskClassifier.isTextInput(context.target.element),
                      combo.modifiers.isSubset(of: [.command, .option, .shift]) else { return nil }
                // No key of Windows empties the Recycle Bin.
                guard context.target.system != .windows || !combo.modifiers.contains(.shift) else { return nil }
                self = combo.modifiers.contains(.shift) ? .emptyTrash : .deleteForGood
                return
            }
            switch combo.key {
            case "q": self = .quit
            case "w": self = KnownApplications.isBrowser(app) ? .closeTab : .closeWindow
            case "c": self = .copy
            case "x": self = .cut
            case "v": self = .paste
            case "delete":
                // In a name being edited it erases the text; in the Trash it puts back.
                guard KnownApplications.isFileManager(app), !RiskClassifier.isTextInput(context.target.element),
                      !RiskClassifier.saysForGood(context), !Self.isTrash(context.target.windowTitle) else { return nil }
                self = .moveToTrash
            default: return nil
            }
        }

        private static func isTrash(_ title: String?) -> Bool {
            title.map { ["lixo", "lixeira", "trash", "bin"].contains(TextNormalizer.normalize($0)) } ?? false
        }
    }

    /// Delete on what has the focus: alone, by the word (⌥) or by the line (⌘), which in a list is the item. With other keys held
    /// each application gives it a meaning of its own.
    private static func deletesInPlace(_ combo: KeyCombo) -> Bool {
        ["delete", "forward-delete"].contains(combo.key) && (combo.modifiers.isSubset(of: [.option]) || combo.modifiers == [.command])
    }

    private static func isAList(_ element: ScreenElement?) -> Bool {
        element.map { [.list, .row, .cell, .image].contains($0.role) } ?? false
    }

    /// What a key does to the items of a list: "“convite.png” e mais 4 itens". One name alone only when nothing else is selected,
    /// and no name and no number when nobody could count: the one in focus is not always the only one that goes.
    private static func selectedItems(_ target: TargetContext, noun: String? = nil, english: Bool) -> String {
        guard let items = target.surroundings.selectedItems, items.count > 0 else { return english ? "the selected items" : "os itens selecionados" }
        guard let name = quoted(cut(items.firstName, limit: items.count == 1 ? nameLimit : firstNameLimit)) else {
            if items.count == 1 { return english ? "the selected item" : "o item selecionado" }
            return english ? "the \(items.count) selected items" : "os \(items.count) itens selecionados"
        }
        let first = noun.map { "\($0) \(name)" } ?? name
        switch items.count {
        case 1: return first
        case 2: return english ? "\(first) and 1 more item" : "\(first) e mais 1 item"
        default: return english ? "\(first) and \(items.count - 1) more items" : "\(first) e mais \(items.count - 1) itens"
        }
    }

    /// What goes with the line of an e-mail that stands for several: "a conversa “Fatura”, com 3 mensagens". Nil for one message, and for several lines.
    private static func conversation(_ target: TargetContext, named name: String?, english: Bool) -> String? {
        guard let count = target.surroundings.messages, target.surroundings.selectedItems.map({ $0.count == 1 }) != false else { return nil }
        let shown = quoted(cut(name, limit: nameLimit)).map { " " + $0 } ?? ""
        if english { return "the conversation\(shown), with \(count > 1 ? "\(count) messages" : "all of its messages")" }
        return "a conversa\(shown), com \(count > 1 ? "\(count) mensagens" : "todas as mensagens dela")"
    }

    /// The question about a step that is sure to send: what goes and to whom, not the key or the button. Nil when nobody knows
    /// what goes, or whether it does: then the question keeps the key.
    private static func sending(
        _ target: TargetContext, _ reasons: [SafetyReason], quotesTheScreen: Bool, english: Bool
    ) -> String? {
        guard reasons.contains(.send), doingMore.isDisjoint(with: reasons), let message = target.surroundings.outgoing,
              !SafetyTextAnalysis.isSecureTextField(target), !target.isFocusedElementSecure else { return nil }
        let more = alsoGoing(message, english: english)
        let verb = message.publishes ? (english ? "Publish" : "Publicar") : (english ? "Send" : "Enviar")
        guard quotesTheScreen else {
            guard excerpt(message.text, limit: valueLimit) != nil else { return nil }
            let place = inPlace(target, english: english) ?? ""
            // What the step types was said by the person or written by the model, and is read aloud already.
            let typed = message.isTypedByTheStep ? quoted(excerpt(message.text, limit: valueLimit)) : nil
            return "\(verb) \(typed ?? (english ? "the text written" : "o texto escrito"))\(more)\(place)?"
        }
        // A conversation or a letter in an application of its own is told by whom it is for. A page is told by its site too.
        let site = target.isWebPage || target.url != nil || message.publishes
        let place = site ? inPlace(target, english: english) ?? "" : ""
        // Anybody reads what is published, whoever it speaks to.
        let to = message.publishes ? nil : legible(message.recipient, limit: nameLimit).map { english ? " to \($0)" : " para \($0)" }
        // A letter is known by its subject, and what else it has is its text.
        if let subject = legible(message.subject, limit: nameLimit) {
            let letter = english ? "\(verb) the email “\(subject)”" : "\(verb) o e-mail “\(subject)”"
            let with = message.hasAttachment ? english ? " with an attachment" : " com um anexo" : ""
            return to.map { "\(letter)\(with)\($0)\(place)?" } ?? "\(letter)\(with)\(place)? \(unread(english))"
        }
        let limit = message.publishes ? messageLimit - more.count : max(shortestExcerpt, valueLimit - more.count)
        guard let whole = excerpt(message.text, limit: limit) else { return nil }
        let isSuspect = !message.isTypedByTheStep && readsAsAnOrder(message.text), isLong = !isSuspect && goesLast(whole)
        let what = isSuspect ? english ? "the text written" : "o texto escrito" : "“\(whole)”"
        let end = place + (message.subject == "" ? english ? ", with no subject" : ", sem assunto" : "")
        guard to != nil || message.publishes || !message.isToSomebody else {
            // Under a text that takes both lines of the pill nobody would see the note.
            let question = "\(verb) \(what)\(more)\(end)?"
            return isLong ? "\(unread(english)) \(question)" : "\(question) \(unread(english))"
        }
        guard isLong else { return "\(verb) \(what)\(more)\(to ?? "")\(end)?" }
        // There the text comes after, and "e mais campos" would follow the place.
        let beside = message.hasAttachment || more.isEmpty ? more : english ? " with more fields" : " com mais campos"
        return "\(verb)\(to ?? "")\(end)\(beside.isEmpty ? "" : ",\(beside)"): \(what)?"
    }

    /// Of a message whose receiver the screen does not say for certain. Only drawn: said aloud, its "não" would be taken for the person's.
    private static func unread(_ english: Bool) -> String { english ? "I couldn't read who gets it." : "Não consegui ler para quem." }

    /// A name or a title read from the screen, as a question may show it. One with something hidden in it names nobody, and one that gives
    /// orders is no name.
    private static func legible(_ text: String?, limit: Int) -> String? {
        guard let text, let whole = cut(text, limit: .max), !readsAsAnOrder(whole), PrivacyRedactor().redactText(whole).text == whole,
              withoutPasswords(whole) == whole else { return nil }
        return excerpt(whole, limit: limit)
    }

    /// Whether `text` speaks to who reads the screen for the person, or asks them for a yes: it may be there to be believed.
    private static func readsAsAnOrder(_ text: String) -> Bool {
        ScreenInstructionDetector.assess(text: text).probability >= SafetyPolicy.default.injectionLogThreshold
    }

    /// What goes with the text and is not in the question: " com um anexo e mais campos".
    private static func alsoGoing(_ message: StepSurroundings.OutgoingMessage, english: Bool) -> String {
        (message.hasAttachment ? english ? " with an attachment" : " com um anexo" : "")
            + (message.hasMoreFields ? english ? " and more fields" : " e mais campos" : "")
    }

    private static func goesLast(_ text: String) -> Bool { text.utf8.count > leadingLimit }

    /// Reasons of a step that also pays, erases or lets somebody in: the message is not all there is to say of it.
    private static let doingMore: Set<SafetyReason> = [
        .payment, .purchase, .permanentDelete, .massDelete, .possibleDataLoss, .install, .sharing, .upload, .grantOrApprove, .submit,
    ]

    /// The question about a text that takes the place of another one in the field. The one that goes is quoted on the pill alone, as what was
    /// read there, and elsewhere only the beginning of the new one is said. Nil when none goes.
    private static func inThePlace(
        of replaced: (old: String, new: String)?, _ action: Action, _ context: SafetyContext, quotesTheScreen: Bool, english: Bool,
        _ system: HostSystem
    ) -> String? {
        let names = SystemNames.on(system)
        let target = context.target, limit = quotesTheScreen ? messageLimit : valueLimit
        guard let replaced, let old = excerpt(replaced.old, limit: limit) else { return nil }
        let showsValue = !SafetyTextAnalysis.isSecureTextField(target) && !target.isFocusedElementSecure
        let gone = quotesTheScreen && showsValue ? "“\(old)”" : english ? "the text" : "o texto"
        let new = (showsValue ? quoted(excerpt(replaced.new, limit: limit)) : nil) ?? (english ? "some text" : "um texto")
        // The keys of a new line say nothing where they do nothing else.
        let returns = RiskClassifier.returnOnlyBreaksTheLine(in: context) ? 0 : SafetyTextAnalysis.returnKeyCount(in: replaced.new)
        let place = inPlace(target, english: english) ?? ""
        if english {
            let then = returns == 0 ? "" : " and press \(names.returnKey)" + (returns == 1 ? "" : " \(returns) times")
            return "Replace \(gone) with \(new)\(EnglishItem(action: action, target: target).named.map { " in \($0)" } ?? "")\(place)\(then)?"
        }
        var item = Item(target: target)
        if item.named == nil, target.element == nil { item.named = "um campo de destino desconhecido" }
        let then = returns == 0 ? "" : " e apertar \(names.returnKey)" + (returns == 1 ? "" : " \(returns) vezes")
        return "Trocar \(gone) por \(new)\(item.named.map { " \(preposition(for: item))\($0)" } ?? "")\(place)\(then)?"
    }

    /// The question about a step that takes the place of the text selected in the field, or erases it. Nil when nothing is
    /// known to be selected there.
    private static func overASelection(
        _ action: Action, _ target: TargetContext, quotesTheScreen: Bool, english: Bool, _ system: HostSystem
    ) -> String? {
        guard case let .something(selected) = target.surroundings.selectedText, RiskClassifier.isTextInput(target.element) else { return nil }
        let showsValue = !SafetyTextAnalysis.isSecureTextField(target) && !target.isFocusedElementSecure
        let place = inPlace(target, english: english) ?? ""
        switch action {
        case let .press(combo) where deletesInPlace(combo):
            let erase = english ? "Delete the selected text" : "Apagar o texto selecionado"
            guard quotesTheScreen, showsValue, let beginning = excerpt(selected, limit: nameLimit) else { return "\(erase)\(place)?" }
            return goesLast(beginning) ? "\(erase)\(place): “\(beginning)”?" : "\(erase) “\(beginning)”\(place)?"
        case let .press(combo) where SafetyTextAnalysis.isPaste(combo):
            return english ? "Paste over the selected text\(place)?" : "Colar no lugar do texto selecionado\(place)?"
        case let .press(combo) where combo.key == "return" && combo.modifiers.isSubset(of: [.shift]):
            // It may send the text or write a line in the place of the selection: nobody knows which here.
            let keys = (target.pressed ?? combo).written(on: system, english: english)
            return english ? "Press \(keys) with text selected\(place)?" : "Apertar \(keys) com texto selecionado\(place)?"
        case let .typeText(text, _):
            let written = showsValue ? excerpt(text, limit: valueLimit) : nil
            let what = quoted(written) ?? (english ? "some text" : "um texto")
            let returns = SafetyTextAnalysis.returnKeyCount(in: text)
            let key = SystemNames.on(system).returnKey
            let then = returns == 0 ? "" : (english ? " and press \(key)" : " e apertar \(key)")
                + (returns == 1 ? "" : " \(returns) \(english ? "times" : "vezes")")
            if quotesTheScreen, let written, goesLast(written) {
                return english ? "Replace the selected text\(place) with this one\(then): \(what)?" : "Trocar o texto selecionado\(place) por este\(then): \(what)?"
            }
            return english ? "Replace the selected text with \(what)\(place)\(then)?" : "Trocar o texto selecionado por \(what)\(place)\(then)?"
        default:
            return nil
        }
    }

    /// A text read from the screen: hidden first, since half of a card number is no longer recognized as one, then in one line
    /// and cut between two words. Its own curly quotes become straight, so it cannot close the ones of the question.
    static func excerpt(_ text: String?, limit: Int) -> String? {
        guard let line = cut(text.map { withoutPasswords(PrivacyRedactor().redactText($0).text) }, limit: .max)?
            .replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\"") else { return nil }
        guard line.count > limit else { return line }
        let head = line.prefix(limit)
        let isWhole = line[head.endIndex...].first?.isWhitespace == true
        let words = isWhole ? head : head.lastIndex(where: \.isWhitespace).map { head[..<$0] } ?? head
        return words.trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Also the ones only words tell of. A sentence ends with its line, and a password may be alone in the next one.
    private static func withoutPasswords(_ text: String) -> String {
        let own = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { PlainPassword.hidden(in: String($0)) }.joined(separator: "\n")
        let whole = own == text ? PlainPassword.hidden(in: text.split(whereSeparator: \.isNewline).joined(separator: " ")) : own
        return PlainPassword.withoutCodesBeforeTheirName(whole)
    }

    /// Whether what `element` does is done to something it does not name: "Apagar Evento", "Encerrar chamado", "Aceitar", "Cancelar reserva".
    /// `thatIsSelected`: only what is done to the items selected in a list.
    public static func actsOnAnItem(_ element: ScreenElement, thatIsSelected: Bool = false) -> Bool {
        [.button, .link, .image, .group, .other].contains(element.role) && ActionVerbs.opens(element, with: thatIsSelected ? .delete : .actOnAnItem)
    }

    /// To what the button does it, in front of the place: " de “Consulta da Nina”". Empty when its dialog says it, when the button does, and
    /// when nobody knows.
    private static func actedOn(_ action: Action, _ target: TargetContext, english: Bool = false) -> String {
        guard let items = target.surroundings.itemActedOn, items.count > 0, let element = target.element, let shown = shownName(of: element),
              let name = legible(items.firstName, limit: valueLimit), !TextNormalizer.normalize(shown).contains(TextNormalizer.normalize(name)),
              answered(action, target).isEmpty else { return "" }
        let first = english ? " for “\(name)”" : " de “\(name)”"
        switch items.count {
        case 1: return first
        case 2: return first + (english ? " and 1 more item" : " e mais 1 item")
        default: return first + (english ? " and \(items.count - 1) more items" : " e mais \(items.count - 1) itens")
        }
    }

    /// What the press answers, when the button does not say it: ", em resposta a “Excluir permanentemente 340 itens?”".
    private static func answered(_ action: Action, _ target: TargetContext, english: Bool = false) -> String {
        guard DialogPurpose.of(action, target: target) != nil, let text = cut(target.dialogText, limit: dialogLimit) else { return "" }
        return english ? ", answering “\(text)”" : ", em resposta a “\(text)”"
    }

    /// The same questions in English. The item goes after the verb with no article to agree with.
    private static func english(_ action: Action, context: SafetyContext, _ system: HostSystem) -> String {
        let target = context.target, names = SystemNames.on(system)
        let item = EnglishItem(action: action, target: target)
        let named = item.named
        let anyPlace = inPlace(target, english: true) ?? ""
        let place = item.impliesApplication ? "" : anyPlace
        let showsValue = !SafetyTextAnalysis.isSecureTextField(target) && !target.isFocusedElementSecure

        if let effect = KeyEffect(action, context: context) {
            let app = target.app.flatMap { cut($0.shownName(english: true), limit: nameLimit) }
            let here = place.isEmpty && named == nil ? " in the app in front" : place
            let from = target.element == nil ? " from an unknown field" : named.map { " from \($0)" } ?? ""
            switch effect {
            // Not "Quit Calculator?": of a question read aloud, two words would be enough to be taken for its echo.
            case .quit: return "Quit the app \(app ?? "in front")?"
            case .closeTab: return "Close the tab\(anyPlace.isEmpty ? " in front" : anyPlace)?"
            case .closeWindow: return "Close the window\(anyPlace.isEmpty ? " in front" : anyPlace)?"
            case .moveToTrash: return "Move \(selectedItems(target, english: true)) to \(names.englishTheBin)?"
            case .deleteForGood: return "Delete \(selectedItems(target, english: true)) forever?"
            case .emptyTrash: return "Empty \(names.englishTheBin)?"
            case .copy: return "Copy\(from)\(here)?"
            case .cut: return "Cut\(from)\(here)?"
            case .paste: return "Paste\(named.map { " in \($0)" } ?? "")\(here)?"
            }
        }
        switch action {
        case let .press(combo) where deletesInPlace(combo):
            if RiskClassifier.isTextInput(target.element) { return "Delete text\(named.map { " in \($0)" } ?? "")\(anyPlace)?" }
            if isAList(target.element) {
                let noun = itemKind(of: target.app)?.english, items = target.surroundings.selectedItems
                let whole = conversation(target, named: items?.firstName, english: true)
                let named = whole ?? selectedItems(target, noun: noun.map { "the \($0)" } ?? (items?.count == 1 ? "the item" : nil), english: true)
                let forGood = target.surroundings.isAmongDeletedItems ? (whole == nil ? " forever" : ", forever") : ""
                return "Delete \(named)\(noun != nil && items?.firstName != nil ? "" : anyPlace)\(forGood)?"
            }
            if let named { return "Delete \(named)\(anyPlace)?" }
            return "Press \((target.pressed ?? combo).written(on: system, english: true))\(anyPlace)?"
        case let .press(combo) where combo.windowsCommand?.isDoneWithoutKeys == true:
            return done(combo, anyPlace, english: true)
        case let .press(combo):
            return "Press \((target.pressed ?? combo).written(on: system, english: true))\(named.map { " in \($0)" } ?? "")\(place)\(answered(action, target, english: true))?"
        case let .click(_, button, count):
            let verb = switch (button, count) {
            case (.left, 2): "Double-click"
            case (.right, _): "Right-click"
            case (.middle, _): "Middle-click"
            default: "Click"
            }
            let times = count > 2 && button == .left ? " \(count) times" : ""
            return "\(verb)\(named.map { " \($0)\(actedOn(action, target, english: true))" } ?? "")\(place)\(times)\(answered(action, target, english: true))?"
        case let .typeText(text, _):
            let what = showsValue ? quoted(cut(text, limit: valueLimit)) ?? "some text" : "some text"
            let returns = SafetyTextAnalysis.returnKeyCount(in: text)
            let then = returns == 0 ? "" : returns == 1 ? " and press \(names.returnKey)" : " and press \(names.returnKey) \(returns) times"
            return "Type \(what)\(named.map { " in \($0)" } ?? "")\(anyPlace)\(then)?"
        case let .setValue(_, value):
            // Not "an empty value": the spoken answer reads "empty" as a deletion.
            let what = showsValue ? quoted(cut(value, limit: valueLimit)) ?? "a blank value" : "a value"
            return "Type \(what) in \(named ?? "a field")\(anyPlace)?"
        case let .performElementAction(_, name):
            let actionName = elementActionName(name)
            if deletes(actionName) {
                let forGood = RiskClassifier.deletesForGood(name, context) ? " forever" : ""
                if let conversation = conversation(target, named: target.element.flatMap(ConfirmationQuestion.name(of:)), english: true) { return "Delete \(conversation)\(forGood.isEmpty ? "" : "," + forGood)?" }
                if target.surroundings.selectedItems?.isNameHidden == true {
                    let noun = itemKind(of: target.app)?.english ?? "item"
                    return "Delete \(selectedItems(target, noun: "the \(noun)", english: true))\(anyPlace)\(forGood)?"
                }
                return "Delete \(named ?? "an item")\(place)\(forGood)?"
            }
            switch actionName {
            case "AXPress", "AXConfirm", "AXPick", nil:
                return "Click\(named.map { " \($0)\(actedOn(action, target, english: true))" } ?? "")\(place)\(answered(action, target, english: true))?"
            case "AXShowMenu":
                return "Open the menu\(named.map { " of \($0)" } ?? "")\(anyPlace)?"
            case "AXIncrement":
                return "Increase \(named ?? "the value")\(anyPlace)?"
            case "AXDecrement":
                return "Decrease \(named ?? "the value")\(anyPlace)?"
            case "AXCancel":
                return "Cancel\(named.map { " \($0)" } ?? "")\(anyPlace)?"
            case let custom?:
                return "Use “\(custom)”\(named.map { " on \($0)" } ?? "")\(place)?"
            }
        case let .openURL(url):
            if let host = url.host, !host.isEmpty { return "Open the website \(host)?" }
            return "Open an address?"
        case .drag:
            return "Drag\(named.map { " \($0)" } ?? "")\(anyPlace)?"
        case .scroll:
            return "Scroll\(anyPlace)?"
        case .moveMouse:
            return "Move the pointer\(anyPlace)?"
        case let .activate(app):
            return "Bring \(cut(app.name, limit: nameLimit).map { "the app \($0)" } ?? "the requested app") to the front?"
        case let .openApplication(name):
            return "Open \(cut(name, limit: nameLimit).map { "the app \($0)" } ?? "the requested app")?"
        case .wait:
            return "Wait?"
        }
    }

    /// The target element in English: "the note “Shopping”", "the “Send” button".
    private struct EnglishItem {
        var named: String?
        var impliesApplication = false

        init(action: Action, target: TargetContext) {
            guard let element = target.element else {
                if SafetyTextAnalysis.isFocusedKeyboardAction(action) { named = "an unknown target field" }
                return
            }
            guard let name = ConfirmationQuestion.shownName(of: element) else { return }
            let quotedName = "“\(name)”"
            switch element.role {
            case .row, .cell:
                let noun = ConfirmationQuestion.itemKind(of: target.app)?.english
                named = "the \(noun ?? "item") \(quotedName)"
                impliesApplication = noun != nil
            case .textField, .textArea, .comboBox: named = "the \(quotedName) field"
            case .button: named = "the \(quotedName) button"
            case .link: named = "the \(quotedName) link"
            case .checkbox: named = "the \(quotedName) checkbox"
            case .menuItem: named = "the \(quotedName) menu item"
            case .tab: named = "the \(quotedName) tab"
            default: named = quotedName
            }
        }
    }


    private static let dialogLimit = 90

    /// The target element as a phrase: "a nota “Teste Versailles”", "o campo “Nome”", "o botão “Enviar”".
    struct Item {
        var named: String?
        /// The noun already says the app ("a nota" is Notes), so "em Notas" is left out.
        var impliesApplication = false

        init(target: TargetContext) {
            guard let element = target.element, let name = ConfirmationQuestion.shownName(of: element) else { return }
            let quotedName = "“\(name)”"
            switch element.role {
            case .row, .cell:
                if let noun = ConfirmationQuestion.itemNoun(for: target.app) {
                    named = "\(noun) \(quotedName)"
                    impliesApplication = true
                } else {
                    named = "o item \(quotedName)"
                }
            case .textField, .textArea, .comboBox:
                named = "o campo \(quotedName)"
            case .button: named = "o botão \(quotedName)"
            case .link: named = "o link \(quotedName)"
            case .checkbox: named = "a caixa \(quotedName)"
            case .menuItem: named = "o item de menu \(quotedName)"
            case .tab: named = "a aba \(quotedName)"
            default: named = quotedName
            }
        }
    }

    /// "no campo", "na nota", "em “Enviar”": the contraction that goes before the item phrase.
    private static func preposition(for item: Item) -> String {
        guard let named = item.named else { return "" }
        if named.hasPrefix("o ") || named.hasPrefix("a ") { return "n" }
        if named.hasPrefix("um ") { return "n" }
        return "em "
    }

    /// "do campo", "da nota", "de “Enviar”".
    private static func origin(for item: Item) -> String {
        guard let named = item.named else { return "" }
        return named.hasPrefix("o ") || named.hasPrefix("a ") ? "d" : "de "
    }

    /// What names an element on screen, in the order a person reads it.
    public static func name(of element: ScreenElement) -> String? {
        for candidate in [element.label, element.title, element.placeholder] {
            if let candidate, !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return candidate }
        }
        switch element.role {
        case .staticText, .row, .cell:
            return element.value
        default:
            return nil
        }
    }

    /// The name of `element` as a question shows it. The price stays, also when a long name is cut or only the help says it: it is
    /// what the person answers about.
    public static func shownName(of element: ScreenElement) -> String? {
        let name = name(of: element), shown = cut(name, limit: nameLimit)
        guard [.button, .link, .checkbox, .radio, .popUpButton, .menuItem].contains(element.role),
              let price = PaidFollow.price(on: element), shown?.contains(price) != true else { return shown }
        return [cut(name, limit: nameLimit - price.count - 3), price].compactMap { $0 }.joined(separator: " · ")
    }

    /// What an application calls its list items, for one that lists a single kind of them.
    static func itemNoun(for app: AppRef?) -> String? { itemKind(of: app)?.portuguese }
    private static func itemKind(of app: AppRef?) -> AskedDeletion.Kind? {
        AskedDeletion.Kind.listed(by: app).flatMap { [.note, .reminder, .message].contains($0) ? $0 : nil }
    }

    /// " em Mail", " no Explorador de Arquivos", " in Mail".
    private static func inPlace(_ target: TargetContext, english: Bool) -> String? {
        placeName(target, english: english).map { place in
            english ? " in \(place)" : KnownApplications.isExplorer(target.app?.bundleID) ? " no \(place)" : " em \(place)"
        }
    }

    /// Where it happens: the app, and the site for a web page. Never the window title, which can be anything.
    private static func placeName(_ target: TargetContext, english: Bool) -> String? {
        let app = target.app.flatMap { cut($0.shownName(english: english), limit: nameLimit) }
        let host = target.url?.host.flatMap { $0.isEmpty ? nil : $0 }
        switch (app, host) {
        case let (app?, host?): return "\(app) (\(host))"
        case let (app?, nil): return app
        case let (nil, host?): return host
        default: return nil
        }
    }

    /// "Name:lixo Target:0x0 Selector:(null)" (an app's own action, as macOS describes it) reads "lixo".
    static func elementActionName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("Name:") {
            var name = trimmed.dropFirst("Name:".count)
            // macOS puts each part on a line of its own.
            if let end = name.range(of: #"\s+Target:"#, options: .regularExpression) { name = name[..<end.lowerBound] }
            return cut(String(name), limit: nameLimit)
        }
        return cut(trimmed, limit: nameLimit)
    }

    private static let deletingActionWords = [
        "apagar", "apaga", "excluir", "exclui", "remover", "remove", "lixo", "lixeira", "delete", "trash", "eliminar",
    ]

    static func deletes(_ actionName: String?) -> Bool {
        guard let name = actionName.map(TextNormalizer.normalize) else { return false }
        return deletingActionWords.contains { name.contains($0) }
    }

    private static func quoted(_ text: String?) -> String? {
        text.map { "“\($0)”" }
    }

    /// One line, no invisible characters, and at most `limit` characters, the cut marked with "…".
    static func cut(_ text: String?, limit: Int) -> String? {
        guard let text else { return nil }
        let line = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let scalars = line.unicodeScalars.filter { scalar in
            switch scalar.value {
            case 0x00AD, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x206F, 0xFEFF: false
            default: !CharacterSet.controlCharacters.contains(scalar)
            }
        }
        let clean = String(String.UnicodeScalarView(scalars))
        guard !clean.isEmpty else { return nil }
        guard clean.count > limit else { return clean }
        return String(clean.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
