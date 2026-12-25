import Foundation

/// The predicted final contents of a text field or shell line used to prevent split-typing evasion.
///
/// Raw contents of secure fields must never be stored here.
public struct EffectiveInputState: Sendable, Hashable, Codable {
    public var text: String?
    public var isComplete: Bool

    public init(text: String?, isComplete: Bool) {
        self.text = text
        self.isComplete = isComplete
    }
}

/// A semantic flow in which an otherwise neutral target can have a sensitive effect.
public enum SensitiveFlow: String, Sendable, Hashable, Codable {
    case checkout
    case banking
    case messaging
    case deletion
    case installation
    case sharing
    case upload
    case browserPermission
    case accountAccess
    case authentication
    case sensitiveForm
    case securitySettings
    case dataLoss
    /// Not a risk: the application in front declares that it edits documents, so Return in its text is a new
    /// line. `TargetContext` keeps it apart as `editsDocuments`.
    case documentEditing
    /// Not a risk: the target is inside a notice, a balloon or a dialog, so "Fechar" there only dismisses it.
    /// `TargetContext` keeps it apart as `isInsideNotice`.
    case notice

    /// Not a risk: Return in the focused field sends nothing, because the application is the system's own or says that it
    /// edits documents, and it is no conversation. `TargetContext` keeps it as `returnSendsNothing`. Beside `.messaging`, the field is
    /// the text of an e-mail: a line break in it is still asked about, as what other people will read.
    case plainReturn

    /// The facts about the surface that travel with the flows and make nothing sensitive.
    static let surfaceFacts: Set<SensitiveFlow> = [.documentEditing, .notice, .plainReturn]
}

/// The trusted, already-resolved context of the target of an action.
public struct TargetContext: Sendable, Hashable, Codable {
    public var app: AppRef?
    public var windowTitle: String?
    public var url: URL?
    public var element: ScreenElement?
    public var effectiveInput: EffectiveInputState?
    public var sensitiveFlows: Set<SensitiveFlow>
    public var isSecureTextField: Bool
    public var isSystemSecurityDialog: Bool
    public var isOwnConfirmationUI: Bool
    public var isShellSurface: Bool
    public var isSystemSettingsSurface: Bool
    public var isPasswordManagerSurface: Bool
    /// True when the currently focused element in the snapshot/metadata is a secure field,
    /// even if the action's target is a different element (e.g., an Edit menu item or drag).
    public var isFocusedElementSecure: Bool
    /// Screen-space frame of the focused element when known (used to block drags originating inside a focused secure field).
    public var focusedElementFrame: Rect?
    /// True when the target is a web page: a known browser, or an app showing an `AXWebArea`, as the session
    /// enrichment observed it. What is typed there can leave the machine even when no page address was read
    ///.
    public var isWebPage: Bool
    /// The application declares that it edits documents (`SensitiveFlow.documentEditing`).
    public var editsDocuments: Bool
    /// The target is inside a notice, a balloon or a dialog (`SensitiveFlow.notice`).
    public var isInsideNotice: Bool
    /// Return in the focused field sends nothing (`SensitiveFlow.plainReturn`).
    public var returnSendsNothing: Bool
    /// This request opened or brought forward `app`, which is in front.
    public var wasOpenedByThisRequest = false
    /// The last Cmd+C of this same request was in `app`. The loop says so, never the model, and it is not encoded.
    public var wasCopiedFromByThisRequest = false
    /// A password manager or a terminal was in front a moment ago: what it showed may be on its way somewhere.
    public var followsSensitiveApplication = false
    /// The target is part of the page itself, not of the browser around it. Also when nobody could tell the two apart.
    public var isInsidePage = false
    /// What the dialog or the sheet around the target says, or the one open in front when the step is a key.
    public var dialogText: String?
    /// That dialog only tells something: it asks nothing, and "OK" is all there is to press.
    public var dialogOnlyTells = false
    /// The button that Return in the field in focus stands for, when that button does more than send (`ComposerNeighborhood`).
    public var returnButton: ScreenElement?
    /// The screen may be taking a payment: a field for a card, the card it charges, how it is paid. Only looked for around a button
    /// that subscribes to a plan (`SubscriptionButton`), and true when nobody looked or when part of the screen is missing.
    public var mayTakeAPayment = true
    /// The target is a link whose own address is another page (`PageLink`): pressing it goes there and sends nothing.
    public var opensAnotherPage = false
    /// What is around the target may make sending pay, erase or accept something (`SendingPlace`). True when nobody looked.
    public var mayDoMoreThanSend = true
    /// What the screen shows around the target. Text of the screen is in it, so it is not encoded.
    public var surroundings = StepSurroundings()
    /// The system whose keys and applications the rules go by: the one of this build, which is why it is not encoded either.
    public var system = HostSystem.current
    /// The key as it came, when the rules know what it does by another name (`naming`). What is said of the key, and by whom, is about this one.
    var pressed: KeyCombo?

    /// Return in the text of this application only breaks the line: one of the system's own applications (its
    /// conversations are known and carry the `.messaging` flow), or one that declares that it edits documents.
    /// Any other may be a conversation.
    var returnIsANewLine: Bool {
        !isWebPage && (editsDocuments || app?.bundleID?.lowercased().hasPrefix("com.apple.") == true)
    }

    public init(
        app: AppRef? = nil,
        windowTitle: String? = nil,
        url: URL? = nil,
        element: ScreenElement? = nil,
        effectiveInput: EffectiveInputState? = nil,
        sensitiveFlows: Set<SensitiveFlow> = [],
        isSecureTextField: Bool = false,
        isSystemSecurityDialog: Bool = false,
        isOwnConfirmationUI: Bool = false,
        isShellSurface: Bool = false,
        isSystemSettingsSurface: Bool = false,
        isPasswordManagerSurface: Bool = false,
        isFocusedElementSecure: Bool = false,
        focusedElementFrame: Rect? = nil,
        isWebPage: Bool = false
    ) {
        self.isWebPage = isWebPage
        self.app = app
        self.windowTitle = windowTitle
        self.url = url
        self.element = element
        self.effectiveInput = effectiveInput
        self.sensitiveFlows = sensitiveFlows.subtracting(SensitiveFlow.surfaceFacts)
        self.editsDocuments = sensitiveFlows.contains(.documentEditing)
        self.isInsideNotice = sensitiveFlows.contains(.notice)
        self.returnSendsNothing = sensitiveFlows.contains(.plainReturn)
        self.isSecureTextField = isSecureTextField
        self.isSystemSecurityDialog = isSystemSecurityDialog
        self.isOwnConfirmationUI = isOwnConfirmationUI
        self.isShellSurface = isShellSurface
        self.isSystemSettingsSurface = isSystemSettingsSurface
        self.isPasswordManagerSurface = isPasswordManagerSurface
        self.isFocusedElementSecure = isFocusedElementSecure
        self.focusedElementFrame = focusedElementFrame
    }

    private enum CodingKeys: String, CodingKey {
        case app, windowTitle, url, element, effectiveInput, sensitiveFlows
        case isSecureTextField, isSystemSecurityDialog, isOwnConfirmationUI
        case isShellSurface, isSystemSettingsSurface, isPasswordManagerSurface
        case isFocusedElementSecure, focusedElementFrame, isWebPage, editsDocuments, isInsideNotice, returnSendsNothing
        case wasOpenedByThisRequest, followsSensitiveApplication, dialogText, isInsidePage, mayTakeAPayment, opensAnotherPage, mayDoMoreThanSend
        case returnButton, dialogOnlyTells
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.app = try container.decodeIfPresent(AppRef.self, forKey: .app)
        self.windowTitle = try container.decodeIfPresent(String.self, forKey: .windowTitle)
        self.url = try container.decodeIfPresent(URL.self, forKey: .url)
        self.element = try container.decodeIfPresent(ScreenElement.self, forKey: .element)
        self.effectiveInput = try container.decodeIfPresent(EffectiveInputState.self, forKey: .effectiveInput)
        self.sensitiveFlows = try container.decodeIfPresent(Set<SensitiveFlow>.self, forKey: .sensitiveFlows) ?? []
        self.isSecureTextField = try container.decodeIfPresent(Bool.self, forKey: .isSecureTextField) ?? false
        self.isSystemSecurityDialog = try container.decodeIfPresent(Bool.self, forKey: .isSystemSecurityDialog) ?? false
        self.isOwnConfirmationUI = try container.decodeIfPresent(Bool.self, forKey: .isOwnConfirmationUI) ?? false
        self.isShellSurface = try container.decodeIfPresent(Bool.self, forKey: .isShellSurface) ?? false
        self.isSystemSettingsSurface = try container.decodeIfPresent(Bool.self, forKey: .isSystemSettingsSurface) ?? false
        self.isPasswordManagerSurface = try container.decodeIfPresent(Bool.self, forKey: .isPasswordManagerSurface) ?? false
        self.isFocusedElementSecure = try container.decodeIfPresent(Bool.self, forKey: .isFocusedElementSecure) ?? false
        self.focusedElementFrame = try container.decodeIfPresent(Rect.self, forKey: .focusedElementFrame)
        self.isWebPage = try container.decodeIfPresent(Bool.self, forKey: .isWebPage) ?? false
        self.editsDocuments = try container.decodeIfPresent(Bool.self, forKey: .editsDocuments) ?? false
        self.isInsideNotice = try container.decodeIfPresent(Bool.self, forKey: .isInsideNotice) ?? false
        self.returnSendsNothing = try container.decodeIfPresent(Bool.self, forKey: .returnSendsNothing) ?? false
        self.wasOpenedByThisRequest = try container.decodeIfPresent(Bool.self, forKey: .wasOpenedByThisRequest) ?? false
        self.followsSensitiveApplication = try container.decodeIfPresent(Bool.self, forKey: .followsSensitiveApplication) ?? false
        self.isInsidePage = try container.decodeIfPresent(Bool.self, forKey: .isInsidePage) ?? false
        self.dialogText = try container.decodeIfPresent(String.self, forKey: .dialogText)
        self.mayTakeAPayment = try container.decodeIfPresent(Bool.self, forKey: .mayTakeAPayment) ?? true
        self.opensAnotherPage = try container.decodeIfPresent(Bool.self, forKey: .opensAnotherPage) ?? false
        self.mayDoMoreThanSend = try container.decodeIfPresent(Bool.self, forKey: .mayDoMoreThanSend) ?? true
        self.returnButton = try container.decodeIfPresent(ScreenElement.self, forKey: .returnButton)
        self.dialogOnlyTells = try container.decodeIfPresent(Bool.self, forKey: .dialogOnlyTells) ?? false
    }
}

/// A classification-only view of the clipboard; it never carries raw clipboard contents.
public struct ClipboardAssessment: Sendable, Hashable, Codable {
    public var isEmpty: Bool
    public var textLength: Int?
    public var containsSecret: Bool
    public var containsSensitiveData: Bool
    public var containsShellSyntax: Bool
    /// The clipboard holds a card number, a security code, a card expiry or a CPF
    /// (`PaymentAndIdentityData.containsBlockedValue`): pasting it is blocked forever.
    public var containsPaymentOrIdentityData: Bool
    /// The text has a line break, which some conversations take for the key that sends. True when nobody looked.
    public var hasLineBreak: Bool

    public init(
        isEmpty: Bool,
        textLength: Int? = nil,
        containsSecret: Bool = false,
        containsSensitiveData: Bool = false,
        containsShellSyntax: Bool = false,
        containsPaymentOrIdentityData: Bool = false,
        hasLineBreak: Bool = true
    ) {
        self.hasLineBreak = hasLineBreak
        self.containsPaymentOrIdentityData = containsPaymentOrIdentityData
        self.isEmpty = isEmpty
        self.textLength = textLength
        self.containsSecret = containsSecret
        self.containsSensitiveData = containsSensitiveData
        self.containsShellSyntax = containsShellSyntax
    }

    private enum CodingKeys: String, CodingKey {
        case isEmpty, textLength, containsSecret, containsSensitiveData, containsShellSyntax
        case containsPaymentOrIdentityData, hasLineBreak
    }

    /// Reads an assessment written before `containsPaymentOrIdentityData` existed as "no such data".
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEmpty = try container.decode(Bool.self, forKey: .isEmpty)
        self.textLength = try container.decodeIfPresent(Int.self, forKey: .textLength)
        self.containsSecret = try container.decode(Bool.self, forKey: .containsSecret)
        self.containsSensitiveData = try container.decode(Bool.self, forKey: .containsSensitiveData)
        self.containsShellSyntax = try container.decode(Bool.self, forKey: .containsShellSyntax)
        self.containsPaymentOrIdentityData =
            try container.decodeIfPresent(Bool.self, forKey: .containsPaymentOrIdentityData) ?? false
        self.hasLineBreak = try container.decodeIfPresent(Bool.self, forKey: .hasLineBreak) ?? true
    }
}

/// All inputs the deterministic gate needs, already resolved by trusted caller code.
public struct SafetyContext: Sendable, Hashable, Codable {
    public var target: TargetContext
    public var clipboard: ClipboardAssessment?
    public var injectionProbability: Double?
    public var now: Date
    /// The language the person asked in (`Transcript.locale`): a question back is asked in it, not in the
    /// machine's. Nil: the machine's languages, as before.
    public var locale: String?

    public init(
        target: TargetContext,
        clipboard: ClipboardAssessment? = nil,
        injectionProbability: Double? = nil,
        now: Date,
        locale: String? = nil
    ) {
        self.target = target
        self.clipboard = clipboard
        self.injectionProbability = injectionProbability
        self.now = now
        self.locale = locale
    }
}

/// Versioned knobs of the deterministic safety policy.
public struct SafetyPolicy: Sendable, Hashable, Codable {
    public var confirmationTimeout: Duration
    public var injectionLogThreshold: Double
    public var injectionTaintThreshold: Double
    public var injectionHardThreshold: Double
    public var allowSessionRemember: Bool
    public var readOnlyShellAllowlist: Set<String>

    public init(
        confirmationTimeout: Duration,
        injectionLogThreshold: Double,
        injectionTaintThreshold: Double,
        injectionHardThreshold: Double,
        allowSessionRemember: Bool,
        readOnlyShellAllowlist: Set<String>
    ) {
        self.confirmationTimeout = confirmationTimeout
        self.injectionLogThreshold = injectionLogThreshold
        self.injectionTaintThreshold = injectionTaintThreshold
        self.injectionHardThreshold = injectionHardThreshold
        self.allowSessionRemember = allowSessionRemember
        self.readOnlyShellAllowlist = readOnlyShellAllowlist
    }

    /// The conservative defaults defined by the safety policy.
    public static let `default` = SafetyPolicy(
        confirmationTimeout: .seconds(15),
        injectionLogThreshold: 0.30,
        injectionTaintThreshold: 0.50,
        injectionHardThreshold: 0.72,
        allowSessionRemember: false,
        readOnlyShellAllowlist: ["ls", "pwd", "date", "uptime", "cal", "df", "sw_vers", "whoami", "echo", "wc", "which"]
    )
}

extension Duration {
    /// A floating-point approximation used only for date arithmetic in confirmations.
    var safetyTimeInterval: TimeInterval {
        let components = self.components
        return TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1_000_000_000_000_000_000
    }
}
