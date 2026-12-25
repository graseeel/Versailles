#if canImport(AppKit)
import AppKit
#endif
import Foundation
import VersaillesCore
import VersaillesRuntime

/// What an application says about itself in its `Info.plist`.
public struct ApplicationDeclaration: Sendable, Hashable {
    /// `LSApplicationCategoryType`.
    public var category: String?
    /// It declares a document type it edits (`CFBundleDocumentTypes`, role Editor).
    public var editsDocuments: Bool
    /// It is one of the system's own programs, known the hard way: on Windows, in the Windows folder and signed by
    /// Microsoft. Never by name alone.
    public var isSystemProgram: Bool

    public init(category: String?, editsDocuments: Bool = false, isSystemProgram: Bool = false) {
        self.category = category
        self.editsDocuments = editsDocuments
        self.isSystemProgram = isSystemProgram
    }

    init(info: [String: Any]) {
        let types = info["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        self.init(category: info["LSApplicationCategoryType"] as? String,
                  editsDocuments: types.contains { $0["CFBundleTypeRole"] as? String == "Editor" })
    }

    /// It works on what the person keeps (notes, files, photos) and sells, installs and calls nothing.
    var worksOnOwnThings: Bool {
        ["productivity", "photography", "graphics-design"].contains { category == "public.app-category." + $0 }
    }

    var isSocial: Bool { category == "public.app-category.social-networking" }

    #if canImport(AppKit)
    /// The declaration of the installed application, or nil when it is not found.
    @Sendable
    public static func installed(_ app: AppRef) async -> ApplicationDeclaration? {
        guard let id = app.bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
            return nil
        }
        return Bundle(url: url)?.infoDictionary.map(ApplicationDeclaration.init(info:))
    }
    #endif
}

/// Session-scoped safety facts that the observer does not collect. Absent facts stay `nil`, and the gate treats
/// them conservatively.
///
/// - Clipboard: read only for paste actions (`Cmd+V`, `AXPaste`, or "Colar"/"Paste" menu items),
///   classified in memory and never retained.
/// - Conversations: an application of the list below, or one that declares itself a social network, marks as
///   `.messaging` a step that writes in its text box or clicks what may be its Send button. An application that
///   declares that it edits documents says so (`.documentEditing`).
/// - Return: `.messaging` when the field has its own button to send, `.checkout` in a form that pays, `.plainReturn` in an
///   application known to edit documents, and nothing when the reading does not tell. The system's own mail has both `.messaging`
///   and `.plainReturn`: what is written there goes to people, and Return only breaks its lines.
/// - Links: the address of the one link a step presses, when its name says that it sends (`PageLink`).
/// - Notices: a control inside a sheet, a popover or a dialog is marked `.notice`.
/// - Web pages: in a browser, the page URL is read from the accessibility tree (`AXWebArea`/`AXURL`,
///   address bar as fallback) once per gated step, and the page is classified generically
///   (checkout, banking, messaging) from its address, title and field labels.
/// - Injection score and effective input are not produced by the composition yet.
///   A guessed effective input would weaken `reconstructedInput`, so it is left out.
public struct SessionGateEnrichment: StepGateContextEnrichmentProvider {
    public typealias ClipboardReader = @Sendable () async -> String?

    /// Reads the page in front of a browser. Returns `nil` when the address is not exposed.
    public typealias PageReader = @Sendable (AppRef) async -> WebPageFacts?

    /// Reads what an application declares about itself. Returns `nil` when it is not found.
    public typealias DeclarationReader = @Sendable (AppRef) async -> ApplicationDeclaration?

    /// Reads the address of one link, now. Returns `nil` when it says none.
    public typealias AddressReader = @Sendable (ScreenElement) async -> URL?

    /// Asks the application what the reading of the screen does not say of a step (`StepReread`).
    public typealias AgainReader = @Sendable (Action, AccessibilitySnapshot) async -> StepReread?

    private let readClipboard: ClipboardReader
    private let readPage: PageReader
    private let readDeclaration: DeclarationReader
    private let readAddress: AddressReader
    private let readAgain: AgainReader
    /// Whose system programs the declaration tells apart: Apple's own there, Windows' own here.
    private let system: HostSystem

    public init(
        readClipboard: @escaping ClipboardReader = SessionGateEnrichment.generalPasteboardText,
        readPage: @escaping PageReader = WebPageReader.read,
        readDeclaration: @escaping DeclarationReader = ApplicationDeclaration.installed,
        readAddress: @escaping AddressReader = { _ in nil },
        readAgain: @escaping AgainReader = { _, _ in nil },
        system: HostSystem = .current
    ) {
        self.readAgain = readAgain
        self.readClipboard = readClipboard
        self.readPage = readPage
        self.readDeclaration = readDeclaration
        self.readAddress = readAddress
        self.system = system
    }

    #if canImport(AppKit)
    @MainActor
    public static func generalPasteboardText() -> String? {
        NSPasteboard.general.string(forType: .string)
    }
    #endif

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
        var step = step
        // A text sent to what is no text field is preceded by a click there, and what is read is what a click needs to know.
        if case let .typeText(_, .element(id)?) = step.action, let element = Self.element(withID: id, in: snapshot),
           let click = KeyOnAButton.clickBeforeTyping(step.action, on: element) {
            step.action = click
        }
        var result = StepGateContextEnrichment()
        if Self.isPasteAction(step.action, snapshot: snapshot) {
            // An unreadable clipboard stays nil: the gate then asks for confirmation.
            result.clipboard = await readClipboard().map(Self.assess)
        }
        guard let snapshot else { return result }
        result.again = await readAgain(step.action, snapshot)
        // A wait touches nothing: the window alone is asked about.
        if case .wait = step.action { result.showsMoney = MoneyOnScreen.isShown(in: snapshot.elements, title: snapshot.windowTitle) }
        let isWebPage = WebPageReader.isBrowser(snapshot.app, snapshot: snapshot)
        var isConversationApp = snapshot.app.bundleID.map(Self.messagingBundles.contains) ?? false
        var mayBeConversation = false
        if !isConversationApp, !isWebPage, declarationMatters(snapshot.app) {
            let declared = await readDeclaration(snapshot.app)
            // One of the system's own programs (in the Windows folder and signed by Microsoft there) is known not
            // to be a conversation, whatever its name might declare.
            if declared?.isSystemProgram == true {
                isConversationApp = false
                mayBeConversation = false
            } else {
                isConversationApp = declared?.isSocial == true
                mayBeConversation = declared?.editsDocuments != true
            }
            if !isConversationApp, !mayBeConversation { result.sensitiveFlows.insert(.documentEditing) }
        }
        if case .click(.point, _, _) = step.action, !isConversationApp, !isWebPage, !declarationMatters(snapshot.app),
           await readDeclaration(snapshot.app)?.worksOnOwnThings == true {
            // One of the system's own: the category tells Notes and the Finder from a store, an installer and a call.
            result.sensitiveFlows.insert(.documentEditing)
        }
        if isConversationApp || mayBeConversation {
            let target = ConversationTarget(step.action, in: snapshot)
            // With no text box in the reading of a conversation, any click may be the one that sends.
            let isBlind = !snapshot.elements.contains(where: WebPageClassifier.isTextInput) && target.isAControl
            if target.isInAConversation(
                writesToPeople: { isConversationApp && !ComposerNeighborhood.isSearchField($0) },
                unknown: isConversationApp) || (isConversationApp && isBlind) {
                result.sensitiveFlows.insert(.messaging)
            }
        }
        if Self.isInsideNotice(step.action, snapshot: snapshot) { result.sensitiveFlows.insert(.notice) }
        if isWebPage {
            // Said even when the address cannot be read: the gate treats the page's fields as connected (A3).
            result.isWebPage = true
            let page = await readPage(snapshot.app)
            result.url = page?.url
            let title = snapshot.windowTitle ?? page?.title
            let flows = WebPageClassifier.flows(url: page?.url, title: title, snapshot: snapshot, step: step)
            result.sensitiveFlows.formUnion(flows)
            // A word in the title or the address is enough to ask about, and not to forget what was said before.
            if flows.contains(.checkout), !WebPageClassifier.showsAPayment(url: page?.url, snapshot: snapshot) {
                result.hintedFlows.insert(.checkout)
            }
            if flows.contains(.checkout), WebPageClassifier.isOnlyAHeadline(url: page?.url, title: title, snapshot: snapshot) {
                result.headlineFlows.insert(.checkout)
            }
            if let link = Self.pressed(step.action, in: snapshot), PageLink.saysItSends(link) {
                result.linkAddress = await readAddress(link)
            }
        }
        // An e-mail goes to people, and in its text Return only breaks the line. Of the system's own that write to people, the one that
        // says it is made for work and not for talking is no chat. Another developer's may say so of a chat.
        if isConversationApp, !isWebPage, !declarationMatters(snapshot.app), result.sensitiveFlows.contains(.messaging),
           ConversationTarget(step.action, in: snapshot).fieldThatGetsReturn != nil, await readDeclaration(snapshot.app)?.worksOnOwnThings == true {
            result.sensitiveFlows.insert(.plainReturn)
        }
        // Return sends in a conversation, or when the field has its own button to send; in a form of a screen that sells,
        // it is the button that pays. With none of them in sight nothing is known, and the gate asks (`classifyReturn`).
        if !result.sensitiveFlows.contains(.messaging),
           let field = ConversationTarget(step.action, in: snapshot).fieldThatGetsReturn,
           !ComposerNeighborhood.isSearchField(field) {
            // The system's own applications and the ones that say they edit documents are known not to send.
            let isKnown = !isWebPage && (result.sensitiveFlows.contains(.documentEditing) || !declarationMatters(snapshot.app))
            if isKnown {
                result.sensitiveFlows.insert(.plainReturn)
            } else if ComposerNeighborhood.hasSendButton(for: field, in: snapshot) {
                result.sensitiveFlows.insert(.messaging)
            } else if field.role != .textArea, ComposerNeighborhood.hasPayButton(in: snapshot) {
                result.sensitiveFlows.insert(.checkout)
            }
        }
        return result
    }

    /// The system's own applications are known: their conversations are in the list. Browsers show pages, judged
    /// by the page. On Windows the declaration is always read for a program of the Windows folder: only the
    /// signature decides whether it is the system's own, never the path alone.
    private func declarationMatters(_ app: AppRef) -> Bool {
        guard let id = app.bundleID?.lowercased() else { return false }
        if KnownApplications.isBrowser(id) { return false }
        return system == .windows || !id.hasPrefix("com.apple.")
    }

    /// The element a step clicks or presses. Return follows the link in focus.
    private static func pressed(_ action: Action, in snapshot: AccessibilitySnapshot) -> ScreenElement? {
        switch action {
        case let .press(combo) where combo.key == "return": snapshot.elements.first { snapshot.focusedElement == nil ? $0.isFocused : $0.id == snapshot.focusedElement }
        case let .click(.element(id), _, _): element(withID: id, in: snapshot)
        case let .performElementAction(id, name) where name == "AXPress": element(withID: id, in: snapshot)
        default: nil
        }
    }

    /// Whether the clicked element is inside a sheet, a popover or a dialog.
    static func isInsideNotice(_ action: Action, snapshot: AccessibilitySnapshot) -> Bool {
        let id: ElementID
        switch action {
        case let .click(.element(target), _, _), let .performElementAction(target, _): id = target
        default: return false
        }
        var current = element(withID: id, in: snapshot)
        for _ in 0..<snapshot.elements.count {
            guard let parent = current?.parent, let next = element(withID: parent, in: snapshot) else { return false }
            if ["AXSheet", "AXPopover"].contains(next.rawRole)
                || ["AXDialog", "AXSystemDialog", "AXApplicationAlert", "AXApplicationAlertDialog", "AXApplicationDialog"]
                .contains(next.subrole ?? "") {
                return true
            }
            current = next
        }
        return false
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
                || PaymentAndIdentityData.containsBlockedValue(text),
            hasLineBreak: text.contains(where: \.isNewline))
    }
}
