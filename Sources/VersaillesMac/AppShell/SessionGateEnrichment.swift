import AppKit
import Foundation
import VersaillesCore
import VersaillesRuntime

/// Session-scoped safety facts that the observer does not collect. Every value here can only
/// make the gate stricter: absent facts stay `nil`, and the gate treats them conservatively.
///
/// - Clipboard: read only for paste actions (`Cmd+V`, `AXPaste`, or "Colar"/"Paste" menu items),
///   classified in memory and never retained.
/// - Sensitive flows: messaging apps mark `return` and paste as sending.
/// - Web pages: in a browser, the page URL is read from the accessibility tree (`AXWebArea`/`AXURL`,
///   address bar as fallback) once per gated step, and the page is classified generically
///   (checkout, banking, messaging) from its address, title and field labels.
/// - Injection score and effective input are not produced by the composition yet.
///   A guessed effective input would weaken `reconstructedInput`, so it is left out.
public struct SessionGateEnrichment: StepGateContextEnrichmentProvider {
    public typealias ClipboardReader = @Sendable () async -> String?

    /// Reads the page in front of a browser. Returns `nil` when the address is not exposed.
    public typealias PageReader = @Sendable (AppRef) async -> WebPageFacts?

    private let readClipboard: ClipboardReader
    private let readPage: PageReader

    public init(
        readClipboard: @escaping ClipboardReader = SessionGateEnrichment.generalPasteboardText,
        readPage: @escaping PageReader = WebPageReader.read
    ) {
        self.readClipboard = readClipboard
        self.readPage = readPage
    }

    @MainActor
    public static func generalPasteboardText() -> String? {
        NSPasteboard.general.string(forType: .string)
    }

    static let messagingBundles: Set<String> = [
        "com.apple.MobileSMS", "com.apple.mail", "com.tinyspeck.slackmacgap", "net.whatsapp.WhatsApp",
        "desktop.WhatsApp", "ru.keepcoder.Telegram", "com.hnc.Discord", "com.microsoft.teams2",
        "com.microsoft.Outlook", "com.facebook.archon", "org.whispersystems.signal-desktop",
    ]

    private static let pasteActionIdentifiers: Set<String> = [
        "axpaste", "axpasteandmatchstyle", "paste", "pasteandmatchstyle",
        "paste:", "pasteandmatchstyle:",
    ]

    private static let pasteMenuLabels: [String] = [
        "paste", "paste and match style", "paste without formatting", "paste special",
        "colar", "colar e manter estilo", "colar e ajustar estilo", "colar e combinar estilo",
        "colar sem formatacao", "colar especial",
    ]

    public func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment {
        var result = StepGateContextEnrichment()
        if Self.isPasteAction(step.action, snapshot: snapshot) {
            // An unreadable clipboard stays nil: the gate then asks for confirmation.
            result.clipboard = await readClipboard().map(Self.assess)
        }
        if let bundle = snapshot?.app.bundleID, Self.messagingBundles.contains(bundle) {
            result.sensitiveFlows.insert(.messaging)
        }
        if let snapshot, WebPageReader.isBrowser(snapshot.app, snapshot: snapshot) {
            // Said even when the address cannot be read: the gate treats the page's fields as connected (A3).
            result.isWebPage = true
            let page = await readPage(snapshot.app)
            result.url = page?.url
            result.sensitiveFlows.formUnion(WebPageClassifier.flows(
                url: page?.url, title: snapshot.windowTitle ?? page?.title, snapshot: snapshot))
        }
        return result
    }

    /// True for `Cmd+V`, `AXPaste` actions, or clicks/presses targeting a "Colar"/"Paste" menu item.
    static func isPasteAction(_ action: Action, snapshot: AccessibilitySnapshot?) -> Bool {
        switch action {
        case let .press(combo):
            return combo.key == "v" && combo.modifiers.contains(.command)
        case let .performElementAction(elementID, name):
            if isPasteActionIdentifier(name) { return true }
            return isPasteControl(element(withID: elementID, in: snapshot))
        case let .click(.element(elementID), _, _):
            return isPasteControl(element(withID: elementID, in: snapshot))
        default:
            return false
        }
    }

    private static func element(withID id: ElementID, in snapshot: AccessibilitySnapshot?) -> ScreenElement? {
        snapshot?.elements.first { $0.id == id }
    }

    private static func isPasteActionIdentifier(_ actionName: String) -> Bool {
        let compact = actionName
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .lowercased()
            .filter { $0.isLetter || $0.isNumber || $0 == ":" }
        return pasteActionIdentifiers.contains(compact)
    }

    private static func isPasteControl(_ element: ScreenElement?) -> Bool {
        guard let element else { return false }
        if element.actions.contains(where: isPasteActionIdentifier) { return true }
        let rawRole = element.rawRole.lowercased()
        guard element.role == .menuItem || rawRole.contains("axmenuitem") || rawRole == "menuitem" else {
            return false
        }
        for candidate in [element.title, element.label] {
            guard let candidate else { continue }
            if pasteMenuLabels.contains(normalizeMenuLabel(candidate)) { return true }
        }
        return false
    }

    private static func normalizeMenuLabel(_ raw: String) -> String {
        var text = raw
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".…")))
        if let range = text.range(of: #"\s*\(?[⌘⌥⌃⇧]+[\p{L}\p{N}]+\)?$"#, options: .regularExpression) {
            text.removeSubrange(range)
        }
        return text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".…")))
    }

    /// Single classification hook backed by `VersaillesCore.ClipboardClassifier`.
    /// Shell-syntax markers stay local because they describe how a caller interprets the text.
    /// Raw text never leaves this function.
    static func assess(_ text: String) -> ClipboardAssessment {
        let classification = ClipboardClassifier.classify(text)
        let shellMarkers = ["$(", "`", "&&", "||", "|", ";", "> ", "sudo ", "curl ", "rm -"]
        return ClipboardAssessment(
            isEmpty: classification.isEmpty,
            textLength: classification.textLength,
            containsSecret: classification.containsSecret,
            containsSensitiveData: classification.containsSensitiveData,
            containsShellSyntax: shellMarkers.contains { text.contains($0) },
            containsPaymentOrIdentityData: classification.containsPaymentCard
                || PaymentAndIdentityData.containsBlockedValue(text))
    }
}
