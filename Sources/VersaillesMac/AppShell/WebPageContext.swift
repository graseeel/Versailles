import ApplicationServices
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
/// accessibility snapshot (never their values, which can hold what the person typed). A match can
/// only make the gate stricter, so ambiguous pages err toward the sensitive side.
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

    static func flows(url: URL?, title: String?, snapshot: AccessibilitySnapshot?) -> Set<SensitiveFlow> {
        var flows = Set<SensitiveFlow>()
        let urlTokens = tokens(of: url.map(addressText) ?? "")
        let titleTokens = tokens(of: title ?? "")

        // One pass over the text inputs: each label is normalized once.
        var cardField = false
        var writingArea = false
        var writingAreaTalksAboutMessages = false
        for element in snapshot?.elements ?? [] where isTextInput(element) {
            writingArea = true
            let label = normalized(labelText(of: element))
            if label.isEmpty { continue }
            if !cardField, containsCardPhrase(normalizedLabel: label) { cardField = true }
            if !writingAreaTalksAboutMessages,
               label.split(separator: " ").contains(where: { messageWords.contains(String($0)) }) {
                writingAreaTalksAboutMessages = true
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

        let conversationPage = !conversationPageWords.isDisjoint(with: urlTokens)
            || !conversationPageWords.isDisjoint(with: titleTokens)
        if writingAreaTalksAboutMessages || (conversationPage && writingArea) {
            flows.insert(.messaging)
        }
        return flows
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

    private static func isTextInput(_ element: ScreenElement) -> Bool {
        element.role == .textArea || element.role == .textField || element.role == .comboBox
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
}
