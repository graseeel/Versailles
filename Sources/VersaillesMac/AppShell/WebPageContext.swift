#if canImport(ApplicationServices)
import ApplicationServices
#endif
import Foundation
import VersaillesCore

/// What the gate learns about the page in front of a browser: its address and the sensitive
/// flows its signals suggest. Both are produced from facts already in the accessibility tree.
public struct WebPageFacts: Sendable, Hashable {
    public var url: URL?
    public var title: String?

    public init(url: URL?, title: String? = nil) {
        self.url = url
        self.title = title
    }
}

/// Generic, site-agnostic classification of a web page into `SensitiveFlow`s.
///
/// Signals come only from the page address, the window title and the *labels* of fields in the
/// accessibility snapshot (never their values, which can hold what the person typed).
///
/// Paying and banking are facts about the page. Writing to other people is a fact about what the step touches:
/// the message box, or a button beside a text box (`ConversationTarget`). A comment box somewhere on the page
/// says nothing about its video.
enum WebPageClassifier {
    // MARK: Signal tables (generic words, no site names)

    static let checkoutWords: Set<String> = [
        "checkout", "cart", "basket", "carrinho", "sacola", "pagamento", "pagamentos", "payment",
        "payments", "pay", "pagar", "billing", "cobranca", "finalizar", "purchase",
    ]
    static let cardFieldPhrases: [String] = [
        "card number", "credit card", "debit card", "cardholder", "name on card", "security code",
        "cvv", "cvc", "expiration date", "expiry date", "numero do cartao", "numero de cartao",
        "cartao de credito", "cartao de debito", "titular do cartao", "nome no cartao",
        "codigo de seguranca", "data de validade",
    ]
    static let messageWords: Set<String> = [
        "mensagem", "mensagens", "message", "messages", "reply", "responder", "compose",
        "escrever", "chat", "comment", "comentario",
    ]
    static let conversationPageWords: Set<String> = [
        "compose", "chat", "messages", "mensagens", "inbox", "conversation", "conversas", "dm",
    ]
    static let bankHostFragments: [String] = ["bank", "banco", "banque"]
    static let bankTitleWords: Set<String> = ["bank", "banco", "banking", "bancario", "banque"]
    static let accountWords: Set<String> = [
        "login", "log", "sign", "entrar", "acesso", "conta", "account", "extrato", "saldo", "pix",
        "transfer", "transferencia", "internet", "online",
    ]

    // MARK: Classification

    /// The flows of the page for `step`; without a step, `.messaging` tells whether the page has a place to
    /// write to other people.
    static func flows(url: URL?, title: String?, snapshot: AccessibilitySnapshot?,
                      step: ActionStep? = nil) -> Set<SensitiveFlow> {
        var flows = Set<SensitiveFlow>()
        let urlTokens = tokens(of: url.map(addressText) ?? "")
        let titleTokens = tokens(of: title ?? "")

        // One pass over the text inputs: each label is normalized once.
        var cardField = false
        var writingArea = false
        var messageFields: Set<ElementID> = []
        for element in snapshot?.elements ?? [] where isTextInput(element) {
            writingArea = true
            let label = normalized(labelText(of: element))
            if label.isEmpty { continue }
            if !cardField, containsCardPhrase(normalizedLabel: label) { cardField = true }
            if label.split(separator: " ").contains(where: { messageWords.contains(String($0)) }) {
                messageFields.insert(element.id)
            }
        }

        if cardField
            || !checkoutWords.isDisjoint(with: urlTokens)
            || !checkoutWords.isDisjoint(with: titleTokens) {
            flows.insert(.checkout)
        }

        if let host = url?.host?.lowercased(),
           bankHostFragments.contains(where: { host.contains($0) }) {
            flows.insert(.banking)
        } else if !bankTitleWords.isDisjoint(with: titleTokens), !accountWords.isDisjoint(with: titleTokens) {
            flows.insert(.banking)
        }

        let conversationPage = writingArea && (!conversationPageWords.isDisjoint(with: urlTokens)
            || !conversationPageWords.isDisjoint(with: titleTokens))
        if let step, let snapshot {
            let writesToPeople = { (field: ScreenElement) in
                (conversationPage || messageFields.contains(field.id)) && !ComposerNeighborhood.isSearchField(field)
            }
            if ConversationTarget(step.action, in: snapshot)
                .isInAConversation(writesToPeople: writesToPeople, unknown: conversationPage) {
                flows.insert(.messaging)
            }
        } else if conversationPage || !messageFields.isEmpty {
            flows.insert(.messaging)
        }
        return flows
    }

    // MARK: Proof of a payment

    /// Whether the page itself shows that money moves, and not only a word of its name: the address of a checkout, a field or
    /// a choice of how to pay, or a button that pays.
    static func showsAPayment(url: URL?, snapshot: AccessibilitySnapshot?) -> Bool {
        if url.map(isCheckoutAddress) == true { return true }
        guard let snapshot else { return false }
        return ComposerNeighborhood.hasPayButton(in: snapshot) || snapshot.elements.contains(where: asksHowToPay)
    }

    /// Whether a part of the address is a checkout ("/carrinho", "/finalizar-compra", "pay.example.com") and no headline that
    /// has such a word in it ("/quem-deve-pagar-o-iptu").
    static func isCheckoutAddress(_ url: URL) -> Bool {
        addressParts(url).contains { part in
            let words = normalized(part).split(separator: " ").map(String.init).filter { !$0.contains(where: \.isNumber) }
            return words.contains(where: checkoutWords.contains) && words.allSatisfy { checkoutWords.contains($0) || besideCheckout.contains($0) }
        }
    }

    private static func addressParts(_ url: URL) -> [String] {
        (url.host?.split(separator: ".").map(String.init) ?? []) + url.pathComponents + (url.fragment?.split(separator: "/").map(String.init) ?? [])
    }

    private static let besideCheckout: Set<String> = [
        "compra", "compras", "pedido", "order", "shopping", "de", "do", "da", "of", "my", "meu", "minha", "secure", "step", "etapa",
        "one", "page", "onepage", "html", "htm", "php", "aspx", "jsp",
    ]

    // MARK: Only a headline

    /// Whether the word of paying is surely only of a headline: a post, the news, a product. The page has to show that it is one of those:
    /// "Pagamento da fatura de dezembro" is as long as a headline. What a model would be shown is looked at whole, and any doubt says no: an
    /// address nobody read, a name that says little more than where one pays, a password, a card, a bill, the summary of an order, or a
    /// button that pays, even one that waits for the form.
    static func isOnlyAHeadline(url: URL?, title: String?, snapshot: AccessibilitySnapshot) -> Bool {
        guard let url, let title, !addressParts(url).contains(where: { isTheNameOfAPayment($0) }), !isTheTitleOfAPayment(title),
              isToBeRead(snapshot.elements, title: title) || isACartOfSomething(title), !MoneyOnScreen.mayBeShown(in: snapshot.elements, title: title) else { return false }
        return !snapshot.elements.contains { element in
            isAPayButton(element) || asksHowToPay(element) || tellsOfAPayment(element)
                || isTextInput(element) && (element.subrole == "AXSecureTextField" || PaymentAndIdentityData.isBlockedField(element, flows: [.checkout])
                    || ConfirmationCategoryPolicy.isPaymentDetail(element))
        }
    }

    /// The page and its headings have no role of their own, and "Pagar caro no aluguel vira regra" is the name of both.
    private static func isAPayButton(_ element: ScreenElement) -> Bool {
        ComposerNeighborhood.isPayButton(element, offers: false)
            && (!["AXWebArea", "AXHeading"].contains(element.rawRole) || normalized([element.title, element.label].compactMap { $0 }.joined(separator: " ")).split(separator: " ").count <= 3)
    }

    /// Whether the page shows that it is one to read or to look at: a post with its own buttons, a product with the one that puts it in a
    /// cart, or text that runs on.
    private static func isToBeRead(_ elements: [ScreenElement], title: String) -> Bool {
        var isLiked = false, isAnswered = false, read = 0, told: Set<String> = []
        // "Pagamento da sua reserva": there "Comprar" ends it, and only a cart is of a product.
        let opensWithPaying = parts(of: title).contains { normalized($0).split(separator: " ").first.map { checkoutWords.subtracting(carts).contains(String($0)) } == true }
        let isAnArticle = elements.contains { $0.subrole == "AXDocumentArticle" }
        for element in elements where !isTextInput(element) {
            if [.button, .link].contains(element.role) {
                let words = normalized([element.title, element.label].compactMap { $0 }.joined(separator: " ")).split(separator: " ").map(String.init)
                guard let first = words.first, words.count <= 14 else { continue }
                // "Adicionar ao carrinho", "adicione à sacola", "add to cart".
                if !carts.isDisjoint(with: words), first == "add" || ["adicion", "coloc"].contains(where: first.hasPrefix) { return true }
                // A link with these is a part of the site: "Comprar por categoria", "shoes like these".
                guard element.role == .button else { continue }
                if words.count <= 6, !opensWithPaying, ["comprar", "compre", "buy"].contains(first) { return true }
                isLiked = isLiked || !likes.isDisjoint(with: words)
                isAnswered = isAnswered || !answers.isDisjoint(with: words)
                if isLiked, isAnswered { return true }
            } else if element.role == .staticText, let text = element.value ?? element.label ?? element.title, !title.contains(text), told.insert(text).inserted {
                // The name of the page is there again as its heading. What to do next is said in short sentences.
                let words = wordsRunningOn(text)
                read += words
                if words >= (isAnArticle ? paragraph : 20) || read >= 40 { return true }
            }
        }
        return false
    }
    private static let likes: Set<String> = ["curtir", "gostei", "like", "upvote"]
    private static let answers: Set<String> = ["responder", "comentar", "repostar", "compartilhar", "reply", "comment", "repost", "share"]
    private static let paragraph = 12

    /// How many words `text` has, when it is a paragraph that tells something. What a page of paying says at its foot is to whoever pays ("ao
    /// continuar, você concorda…", "o boleto pode levar três dias"), and is none.
    private static func wordsRunningOn(_ text: String) -> Int {
        guard text.contains(where: { ".,;:!?".contains($0) }) else { return 0 }
        let words = normalized(text).split(separator: " ").map(String.init)
        return words.count >= paragraph && toWhoPays.isDisjoint(with: words) && !words.contains(where: SubscriptionButton.isAWayToPay) ? words.count : 0
    }
    private static let toWhoPays: Set<String> = [
        "voce", "seu", "sua", "seus", "suas", "you", "your", "termos", "terms", "privacidade", "privacy", "continuar", "continue", "clique", "click", "abaixo", "below", "tela", "screen",
        "comprovante", "receipt", "vencimento", "fatura", "invoice", "reembolso", "refund",
    ]

    /// "Meu carrinho de brinquedo", "sacola de pano": that cart is a thing, and no money is in its name. "Carrinho de compras" is the other one.
    private static func isACartOfSomething(_ title: String) -> Bool {
        let said = title.split(whereSeparator: \.isWhitespace).map(String.init), words = said.map(normalized)
        guard Set(tokens(of: title)).intersection(checkoutWords).isSubset(of: carts) else { return false }
        return said.indices.dropLast(2).contains { index in
            carts.contains(words[index]) && words[index + 1] == "de" && said[index + 2].first?.isLowercase == true
                && !besideCheckout.contains(words[index + 2]) && !["pedidos", "produtos", "itens"].contains(words[index + 2])
        }
    }

    /// "Pagamento | Loja", "Carrinho (3) - Loja", "Loja: Finalizar compra", "Pagar boleto - Banco". After a colon only the bare name counts:
    /// "Pagamento por aproximação: como funciona" is a headline.
    private static func isTheTitleOfAPayment(_ title: String) -> Bool {
        parts(of: title).contains { isTheNameOfAPayment($0) || $0.split(separator: ":").contains { isTheNameOfAPayment(String($0), besides: 0) } }
    }

    private static func parts(of title: String) -> [String] {
        title.replacingOccurrences(of: #"\s[-–—/·•:»]+\s|\s*\|\s*"#, with: "\n", options: .regularExpression).split(separator: "\n").map(String.init)
    }

    /// Whether `part` has a word of paying and says at most `besides` other things, which a headline does ("Quem deve pagar o IPTU"). A cart
    /// may be any: "Carrinho de bebê" is already something else.
    private static func isTheNameOfAPayment(_ part: String, besides: Int = 1) -> Bool {
        let words = normalized(part).split(separator: " ").map(String.init).filter { !$0.contains(where: \.isNumber) }
        let paying = words.filter(checkoutWords.contains)
        guard !paying.isEmpty else { return false }
        let others = words.filter { !checkoutWords.contains($0) && !besideCheckout.contains($0) && !linking.contains($0) && !SubscriptionButton.isAWayToPay($0) && !["boletos", "cartoes", "cards"].contains($0) }
        return others.count <= (paying.allSatisfy(carts.contains) ? 0 : besides)
    }

    private static let carts: Set<String> = ["cart", "basket", "carrinho", "sacola"]
    private static let linking: Set<String> = [
        "o", "a", "os", "as", "e", "um", "uma", "dos", "das", "em", "no", "na", "por", "para", "pra", "com", "seu", "sua", "the", "an", "and", "to", "for", "in", "on",
        "with", "your",
    ]

    /// The words of a label. In a sentence somebody may only tell of a payment, unless there is a card in it. "Formas de pagamento", at the
    /// foot of a store, is not of one going on.
    private static func tellsOfAPayment(_ element: ScreenElement) -> Bool {
        guard !isTextInput(element) else { return false }
        return [element.title, element.label, element.value].contains { text in
            guard let text else { return false }
            guard text.split(maxSplits: labelWords, whereSeparator: \.isWhitespace).count <= labelWords else { return SubscriptionButton.namesACard(text) }
            return SubscriptionButton.tellsOfAPayment(text) && !waysOfAStore.contains(normalized(text))
        }
    }
    private static let labelWords = 6
    private static let waysOfAStore: Set<String> = ["formas de pagamento", "metodos de pagamento", "meios de pagamento", "payment methods"]

    /// Labels only, never what was typed or chosen there.
    private static func asksHowToPay(_ element: ScreenElement) -> Bool {
        if isTextInput(element) {
            let label = labelText(of: element)
            return containsCardPhrase(normalizedLabel: normalized(label)) || SubscriptionButton.tellsOfAPayment(label)
        }
        guard [.radio, .checkbox, .popUpButton].contains(element.role) else { return false }
        return [element.title, element.label].contains { $0.map(SubscriptionButton.isOnlyAWayToPay) == true }
    }

    // MARK: Helpers

    /// Host, path and fragment, as words. The query string is left out: it carries what was typed.
    static func addressText(_ url: URL) -> String {
        [url.host, url.path, url.fragment].compactMap { $0 }.joined(separator: " ")
    }

    static func tokens(of text: String) -> Set<String> {
        Set(normalized(text).split(separator: " ").map(String.init))
    }

    static func normalized(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        var out = ""
        var pendingSpace = false
        for character in folded {
            if character.isLetter || character.isNumber {
                if pendingSpace, !out.isEmpty { out.append(" ") }
                pendingSpace = false
                out.append(contentsOf: character.lowercased())
            } else {
                pendingSpace = true
            }
        }
        return out
    }

    private static func containsCardPhrase(normalizedLabel label: String) -> Bool {
        let haystack = " " + label + " "
        return cardFieldPhrases.contains { haystack.contains(" " + $0 + " ") }
    }

    private static func labelText(of element: ScreenElement) -> String {
        [element.title, element.label, element.placeholder, element.help]
            .compactMap { $0 }
            .joined(separator: " ")
    }

    static func isTextInput(_ element: ScreenElement) -> Bool {
        element.role == .textArea || element.role == .textField || element.role == .comboBox
    }
}

/// What a step touches, to tell whether it may write or send to other people. The same rule serves a page and
/// an application whose whole purpose is conversation.
struct ConversationTarget {
    private enum Touch {
        /// Goes to the element that has the focus; nil when the snapshot does not say which one.
        case focus(ScreenElement?)
        case element(ScreenElement?)
        case point(Point)
        /// Scrolling, waiting, opening something: nothing is written.
        case nothing
        case unknown
    }

    private let touch: Touch
    private let snapshot: AccessibilitySnapshot
    private let isReturn: Bool

    init(_ action: Action, in snapshot: AccessibilitySnapshot) {
        self.snapshot = snapshot
        switch action {
        // Cmd+Return is a shortcut to send.
        case let .press(combo): isReturn = ["return", "enter"].contains(combo.key) && !combo.modifiers.contains(.command)
        // Each line break is typed as Return.
        case let .typeText(text, _), let .setValue(_, text): isReturn = text.contains(where: \.isNewline)
        default: isReturn = false
        }
        func element(_ id: ElementID?) -> ScreenElement? { id.flatMap { id in snapshot.elements.first { $0.id == id } } }
        let focus = element(snapshot.focusedElement) ?? snapshot.elements.first(where: \.isFocused)
        if SessionGateEnrichment.isPasteAction(action, snapshot: snapshot) {
            touch = .focus(focus)
            return
        }
        func target(_ target: ActionTarget) -> Touch {
            switch target {
            case let .element(id): return .element(element(id))
            case .focused: return .focus(focus)
            case let .point(point): return .point(point)
            }
        }
        switch action {
        case .press: touch = .focus(focus)
        case let .typeText(_, into): touch = into.map(target) ?? .focus(focus)
        case let .click(into, _, _): touch = target(into)
        case let .setValue(id, _), let .performElementAction(id, _): touch = .element(element(id))
        case .scroll, .wait, .moveMouse, .openApplication, .openURL, .activate: touch = .nothing
        case .drag: touch = .unknown
        }
    }

    /// The text field where this step presses Return, alone or as a line break of a text; nil when it presses none, or
    /// the snapshot does not show where.
    var fieldThatGetsReturn: ScreenElement? {
        guard isReturn else { return nil }
        switch touch {
        case let .focus(field?), let .element(field?): return WebPageClassifier.isTextInput(field) ? field : nil
        default: return nil
        }
    }

    /// Whether the step names a control or a place on the screen.
    var isAControl: Bool {
        switch touch {
        // An e-mail or a conversation of the list opens; it sends nothing.
        case let .element(element?): return !ComposerNeighborhood.isNamedItem(element)
        case .element, .point: return true
        case .focus, .nothing, .unknown: return false
        }
    }

    /// - Parameters:
    ///   - writesToPeople: whether what is written in a text field goes to other people.
    ///   - unknown: the answer when the snapshot does not show what the step touches.
    func isInAConversation(writesToPeople: (ScreenElement) -> Bool, unknown: Bool) -> Bool {
        switch touch {
        case .nothing: return false
        case .unknown, .focus(nil), .element(nil): return unknown
        case let .point(point):
            return ComposerNeighborhood.maySend(at: point, in: snapshot, isConversation: writesToPeople)
        case let .focus(element?), let .element(element?):
            if WebPageClassifier.isTextInput(element) { return writesToPeople(element) }
            return ComposerNeighborhood.maySend(element, in: snapshot, isConversation: writesToPeople)
        }
    }
}

/// Reads the address of the page in front of a browser through the accessibility tree: no
/// AppleScript and no extra permission. `AXWebArea` normally exposes `AXURL`; when it does not,
/// the address bar text field is the fallback. One bounded walk per call, never a page scan.
public enum WebPageReader {
    /// A browser by bundle id (`KnownApplications.isBrowser`, the one list in Core, case-insensitive, with a
    /// generic rule for new browsers such as `com.ardia.browser`; Review item E7), or any app whose snapshot
    /// already shows a web area.
    static func isBrowser(_ app: AppRef, snapshot: AccessibilitySnapshot?) -> Bool {
        if KnownApplications.isBrowser(app.bundleID) { return true }
        return snapshot?.elements.contains { $0.rawRole == "AXWebArea" } ?? false
    }

    #if canImport(ApplicationServices)
    static let messagingTimeout: Float = 0.2
    static let nodeLimit = 500
    static let depthLimit = 14
    static let timeBudget: TimeInterval = 0.15

    /// Production reader. Runs off the caller's executor; AX calls block.
    @Sendable
    public static func read(_ app: AppRef) async -> WebPageFacts? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: readSynchronously(pid: app.pid))
            }
        }
    }

    static func readSynchronously(pid: Int32) -> WebPageFacts? {
        let application = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(application, messagingTimeout)
        guard let window = element(application, "AXFocusedWindow") ?? element(application, "AXMainWindow") else {
            return nil
        }
        let deadline = Date().addingTimeInterval(timeBudget)
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var index = 0
        var visited = 0
        var addressBar: URL?
        while index < queue.count, visited < nodeLimit, Date() < deadline {
            let (node, depth) = queue[index]
            index += 1
            visited += 1
            let role = string(node, "AXRole")
            if role == "AXWebArea" {
                if let url = url(node, "AXURL") { return WebPageFacts(url: url, title: string(node, "AXTitle")) }
                continue // Never walk into page content.
            }
            if addressBar == nil, role == "AXTextField" || role == "AXComboBox", looksLikeAddressBar(node),
               let text = string(node, "AXValue") {
                addressBar = address(fromBarText: text)
            }
            guard depth < depthLimit, let children = children(node) else { continue }
            for child in children { queue.append((child, depth + 1)) }
        }
        return addressBar.map { WebPageFacts(url: $0) }
    }

    /// An address typed in the bar becomes a URL only when it has no spaces and looks like one;
    /// text being typed into a search box stays out.
    static func address(fromBarText raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if text.contains("://") { return URL(string: text) }
        guard text.contains(".") || text.hasPrefix("localhost") else { return nil }
        return URL(string: "https://" + text)
    }

    private static let addressBarWords: [String] = [
        "address", "url", "endereco", "enderezo", "location", "search or enter", "pesquis", "omnibox",
    ]

    private static func looksLikeAddressBar(_ node: AXUIElement) -> Bool {
        let hints = ["AXIdentifier", "AXDescription", "AXTitle", "AXPlaceholderValue", "AXHelp"]
            .compactMap { string(node, $0) }
            .joined(separator: " ")
        let text = WebPageClassifier.normalized(hints)
        return addressBarWords.contains { text.contains($0) }
    }

    // MARK: AX primitives

    private static func copy(_ node: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    private static func element(_ node: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = copy(node, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let child = value as! AXUIElement
        _ = AXUIElementSetMessagingTimeout(child, messagingTimeout)
        return child
    }

    private static func children(_ node: AXUIElement) -> [AXUIElement]? {
        guard let values = copy(node, "AXChildren") as? [AXUIElement] else { return nil }
        for value in values { _ = AXUIElementSetMessagingTimeout(value, messagingTimeout) }
        return values
    }

    private static func string(_ node: AXUIElement, _ attribute: String) -> String? {
        copy(node, attribute) as? String
    }

    private static func url(_ node: AXUIElement, _ attribute: String) -> URL? {
        guard let value = copy(node, attribute) else { return nil }
        if CFGetTypeID(value) == CFURLGetTypeID() { return (value as! CFURL) as URL }
        if let text = value as? String { return URL(string: text) }
        return nil
    }
    #endif
}
