import Foundation
import VersaillesCore
import VersaillesPlatform

/// Why a settlement wait finished before the post-action accessibility snapshot.
public enum ObservationSettleEvidence: Hashable, Sendable {
    /// A post-action reduced-frame diff at or below the configured stable threshold.
    case frameDiff(changeRatio: Double)
    /// A post-action accessibility notification arrived.
    case accessibilityChange(kind: AccessibilityChange.Kind)
    /// The action's change was heard while it ran and is already in the tree: no need to wait out the ceiling.
    case heardDuringAction
    /// An application that announces its changes showed one and went quiet.
    case quietAfterChange
    /// After a change, two readings in a row said the same.
    case sameTwice
    /// The application just brought forward was in front with its window and focus, the same before and after the reading.
    case ready
    /// No settlement signal arrived before the configured ceiling.
    case timeout
    /// The calling task was cancelled while waiting.
    case cancelled
}

/// The observation operation represented by one measurement.
public enum ObservationMeasurementKind: String, Hashable, Sendable {
    case prefetch
    case current
    case reobserve
}

/// Timing and shape measurements for one observation, intended for `bench/LoopLatency`.
/// What the wait after an action heard and found, for the log: counts, yes or no and a bundle identifier, never
/// anything read from the screen.
public struct SettleDiagnostics: Hashable, Sendable {
    /// Accessibility notifications, and picture frames (all and changed ones), since right before the action when
    /// the observer was listening, else since the wait began.
    public var heard: Int
    public var frames: Int
    public var movedFrames: Int
    /// Whether the new tree differs from the one the action was planned on.
    public var changed: Bool?
    /// Whether the notifications of the app in front were registered then, and at the end of the wait.
    public var registeredBefore: Bool?
    public var registeredAfter: Bool?
    public var app: String?
    /// How long registering that app's notifications took, and how long the observation had been on.
    public var installMs: Int?
    public var since: Int?
    /// When the first and the last of those notifications arrived, in milliseconds from the end of the action
    /// (negative: while it ran), and their kinds, sorted.
    public var firstMs: Int? = nil
    public var lastMs: Int? = nil
    public var kinds: [String] = []
}

public struct ObservationMeasurement: Hashable, Sendable {
    public var kind: ObservationMeasurementKind
    public var generation: UInt64
    /// Monotonic start of the whole observation operation, including settlement when present.
    public var operationStartedAt: ContinuousClock.Instant
    /// Monotonic end of the operation after snapshot and metadata assembly.
    public var operationFinishedAt: ContinuousClock.Instant
    /// Monotonic start of the post-settle accessibility snapshot.
    public var snapshotStartedAt: ContinuousClock.Instant
    /// Monotonic end of the accessibility snapshot and metadata assembly.
    public var snapshotFinishedAt: ContinuousClock.Instant
    public var snapshotDuration: Duration
    public var settleDuration: Duration?
    public var settleEvidence: ObservationSettleEvidence?
    public var emittedElementCount: Int
    public var snapshotTruncated: Bool
    public var imageIncluded: Bool
    public var frameID: UInt64?
    public var reusedSnapshot: Bool
    /// Monotonic instant at which a cached observation was returned. The original operation instants
    /// remain unchanged so consumers can distinguish capture time from reuse time.
    public var reusedAt: ContinuousClock.Instant?
    /// The tree alone, and what was still waited for after it: the picture and the checks on it.
    public var treeDuration: Duration?
    public var pictureWait: Duration?
    /// Only for the read after an action.
    public var settleDiagnostics: SettleDiagnostics?

    public init(
        kind: ObservationMeasurementKind,
        generation: UInt64,
        operationStartedAt: ContinuousClock.Instant,
        operationFinishedAt: ContinuousClock.Instant,
        snapshotStartedAt: ContinuousClock.Instant,
        snapshotFinishedAt: ContinuousClock.Instant,
        snapshotDuration: Duration,
        settleDuration: Duration? = nil,
        settleEvidence: ObservationSettleEvidence? = nil,
        emittedElementCount: Int,
        snapshotTruncated: Bool,
        imageIncluded: Bool,
        frameID: UInt64? = nil,
        reusedSnapshot: Bool = false,
        reusedAt: ContinuousClock.Instant? = nil
    ) {
        self.kind = kind
        self.generation = generation
        self.operationStartedAt = operationStartedAt
        self.operationFinishedAt = operationFinishedAt
        self.snapshotStartedAt = snapshotStartedAt
        self.snapshotFinishedAt = snapshotFinishedAt
        self.snapshotDuration = snapshotDuration
        self.settleDuration = settleDuration
        self.settleEvidence = settleEvidence
        self.emittedElementCount = emittedElementCount
        self.snapshotTruncated = snapshotTruncated
        self.imageIncluded = imageIncluded
        self.frameID = frameID
        self.reusedSnapshot = reusedSnapshot
        self.reusedAt = reusedAt
    }
}

/// Minimal raw facts about the element holding accessibility focus.
///
/// `type` and `press` actions without an explicit target resolve against this element, so the gate
/// needs its owner and role evidence even when the element was pruned from the planner-facing tree.
public struct ObservedFocusedElement: Hashable, Sendable {
    public var id: ElementID
    public var owner: AppRef?
    public var rawRole: String?
    public var subrole: String?
    /// Secure-field hint derived from raw role/subrole and conservative localized labels.
    public var isSecure: Bool

    public init(
        id: ElementID,
        owner: AppRef? = nil,
        rawRole: String? = nil,
        subrole: String? = nil,
        isSecure: Bool = false
    ) {
        self.id = id
        self.owner = owner
        self.rawRole = rawRole
        self.subrole = subrole
        self.isSecure = isSecure
    }
}

/// Raw ownership and security facts collected with one accessibility snapshot.
///
/// The semantic flags are intentionally diagnostic. The safety gate derives its decisions from the
/// raw application, role and owner facts transported here; it does not delegate authority to these hints.
public struct ObservationMetadata: Hashable, Sendable {
    /// The frontmost application reported by the platform reader, falling back to the snapshot app.
    public var focusedApp: AppRef?
    /// Minimal raw facts for the element holding accessibility focus.
    public var focusedElement: ObservedFocusedElement?
    /// Best known owning application for each element. The concrete AX tree belongs to `snapshot.app`,
    /// so an element without a more specific owner inherits that factual root owner.
    public var elementOwners: [ElementID: AppRef]
    /// Elements with password evidence: secure role/subrole, a secret signal on the element, its
    /// ancestors or siblings, a mask-only hint or value, or an unknown/custom editable role. A subset
    /// of `hiddenValueElementIDs`: an editable field hidden only for lacking a label is not here.
    /// This is a conservative hint for the gate in addition to raw roles.
    public var secureElementIDs: Set<ElementID>
    /// Elements whose `value` was replaced with `<hidden len=N>` in the planner-facing snapshot
    /// (secure fields, secret-labeled fields, unlabeled/emoji-only editable fields, and unknown roles).
    public var hiddenValueElementIDs: Set<ElementID>
    /// Whether the focused element is in `secureElementIDs`.
    public var focusedElementIsSecure: Bool
    /// Elements owned by this Versailles process or by a configured Versailles bundle identity.
    /// This is diagnostic only; the gate performs its own identity classification.
    public var ownVersaillesElementIDs: Set<ElementID>
    /// Whether this observation carries text read from the screen, or an image from which a vision
    /// model can read screen text. Recording taint remains the coordinator/composition's job and only
    /// happens if that content enters the instruction channel.
    public var containsScreenReadText: Bool
    /// Audit source for screen text when one is honestly known. Currently nil because the contracts
    /// have no generic screen provenance case and application-based guesses would be false precision.
    public var screenTextSource: ExternalContentSource?

    public init(
        focusedApp: AppRef? = nil,
        focusedElement: ObservedFocusedElement? = nil,
        elementOwners: [ElementID: AppRef] = [:],
        secureElementIDs: Set<ElementID> = [],
        hiddenValueElementIDs: Set<ElementID> = [],
        focusedElementIsSecure: Bool = false,
        ownVersaillesElementIDs: Set<ElementID> = [],
        containsScreenReadText: Bool = false,
        screenTextSource: ExternalContentSource? = nil
    ) {
        self.focusedApp = focusedApp
        self.focusedElement = focusedElement
        self.elementOwners = elementOwners
        self.secureElementIDs = secureElementIDs
        self.hiddenValueElementIDs = hiddenValueElementIDs
        self.focusedElementIsSecure = focusedElementIsSecure
        self.ownVersaillesElementIDs = ownVersaillesElementIDs
        self.containsScreenReadText = containsScreenReadText
        self.screenTextSource = screenTextSource
    }
}

/// The detailed observation returned by `ScreenObserver` alongside the portable coordinator port update.
public struct ScreenObservation: Sendable {
    public var update: ObservationUpdate
    public var generation: UInt64
    public var metadata: ObservationMetadata
    public var measurement: ObservationMeasurement
    /// Global-point frame of the exact `ScreenFrame` that supplied `update.image`, or `nil` when
    /// no image is attached. Stays paired with `update.image` so callers can convert normalized
    /// vision boxes to global points without risking a frame mismatch.
    public var imageFrameInPoints: Rect?

    public init(
        update: ObservationUpdate,
        generation: UInt64,
        metadata: ObservationMetadata,
        measurement: ObservationMeasurement,
        imageFrameInPoints: Rect? = nil
    ) {
        self.update = update
        self.generation = generation
        self.metadata = metadata
        self.measurement = measurement
        self.imageFrameInPoints = imageFrameInPoints
    }
}

/// Minimal raw facts about the innermost element under a global screen point.
///
/// Resolved against the unfiltered raw snapshot of the most recent published observation so the
/// safety gate can evaluate `.point` actions and `.drag` endpoints even when own Versailles UI or
/// system dialogs were removed from the planner-facing snapshot.
///
/// By contract, `ObservedHit` never exposes `value`; it carries only facts needed by the gate.
public struct ObservedHit: Hashable, Sendable {
    /// Element identifier within `generation`.
    public var id: ElementID
    /// Factual owning application (`element.app`, inheriting ancestor owner, else `snapshot.app`).
    public var owner: AppRef
    /// Whether `owner` matches this Versailles process or configured Versailles bundle identifiers.
    public var isOwnVersaillesUI: Bool
    /// Whether `ObservationValuePolicy` classifies the element as secure (a password-like field; an
    /// unlabeled editable whose value is only hidden is not secure).
    public var isSecure: Bool
    /// Normalized accessibility role.
    public var role: ElementRole
    /// Raw platform accessibility role (e.g., `"AXButton"`, `"AXSecureTextField"`).
    public var rawRole: String
    /// Raw platform accessibility subrole, when present.
    public var subrole: String?
    /// Published snapshot generation from which this hit was resolved.
    public var generation: UInt64

    public init(
        id: ElementID,
        owner: AppRef,
        isOwnVersaillesUI: Bool,
        isSecure: Bool,
        role: ElementRole,
        rawRole: String,
        subrole: String? = nil,
        generation: UInt64
    ) {
        self.id = id
        self.owner = owner
        self.isOwnVersaillesUI = isOwnVersaillesUI
        self.isSecure = isSecure
        self.role = role
        self.rawRole = rawRole
        self.subrole = subrole
        self.generation = generation
    }
}

/// What the wait after an action finds before it is over.
public enum EarlyReading: Sendable {
    /// The screen right after the action. It may still change, and nothing may act on it.
    case screen(ScreenObservation)
    /// Something announced a change after that reading: it no longer counts.
    case changed
}

/// An observer that can hand out the screen while it still waits for it to settle.
public protocol EarlyReadingObserver: DetailedObserver {
    /// `reobserveDetailed(after:)`, with at most one `.screen` and one `.changed` on the way. `early` must not block.
    func reobserveDetailed(
        after action: Action, early: @escaping @Sendable (EarlyReading) -> Void
    ) async throws -> ScreenObservation
}

/// Generation-aware observer surface for the coordinator and composition layer.
///
/// This protocol is the stable integration point for transporting `(ElementID, generation)`
/// validation, raw hit-testing and raw gate facts without requiring consumers to know the concrete
/// `ScreenObserver` type. Implementations may still expose only the base `Observer` port;
/// consumers of this richer surface should treat it as optional until the composition contract is
/// updated.
public protocol DetailedObserver: Observer {
    /// Returns the latest published snapshot generation. Zero means no snapshot has completed yet.
    func currentGeneration() async -> UInt64
    /// Validates all element references in an action against the current generation and snapshot.
    ///
    /// Fails closed: a missing/zero generation, an invalidated generation (including during the
    /// settle window), or any generation mismatch throws `ScreenObserverError.staleElementReference`.
    func validateElementReferences(in action: Action, generation referenceGeneration: UInt64) async throws
    /// Hit-tests `point` (global screen coordinates, in points, inclusive bounds) against the
    /// unfiltered raw snapshot of the most recent published observation, including own Versailles UI
    /// and system dialogs.
    ///
    /// Returns the innermost matching element's gate facts without ever exposing `value`, or `nil`
    /// when no observation exists yet, `point` is non-finite, or no element with a valid positive
    /// frame contains `point`.
    ///
    /// Integration contract for the coordinator: call before evaluating the safety gate for actions
    /// targeting `.point` and for both endpoints (`from` and `to`) of `.drag`.
    func hitTest(_ point: Point) async -> ObservedHit?
    /// Returns the portable update plus generation, raw metadata and timing measurements.
    func currentDetailedObservation() async throws -> ScreenObservation
    /// Invalidates the current generation, waits for settlement and returns a detailed observation.
    func reobserveDetailed(after action: Action) async throws -> ScreenObservation
    /// The same; without the picture when nothing says a model will look at this screen. The next `currentObservation`
    /// then reads the screen again, with it.
    func reobserveDetailed(after action: Action, picture: Bool) async throws -> ScreenObservation
    /// The same, after an application was opened or brought forward: the wait also ends once it is ready, that is in front
    /// with its window and a focus, and still so after the reading; for a step on what the window shows, once that has
    /// stopped changing too. An application with no window yet, or that changes it, keeps the whole wait.
    func reobserveDetailed(after action: Action, picture: Bool, bringing brought: BroughtApplication) async throws -> ScreenObservation
    /// Emits measurements intended for the latency bench.
    func measurementEvents() async -> AsyncStream<ObservationMeasurement>
}

extension DetailedObserver {
    public func reobserveDetailed(after action: Action, picture: Bool) async throws -> ScreenObservation {
        try await reobserveDetailed(after: action)
    }

    public func reobserveDetailed(
        after action: Action, picture: Bool, bringing brought: BroughtApplication
    ) async throws -> ScreenObservation {
        try await reobserveDetailed(after: action, picture: picture)
    }
}

/// Recoverable errors produced by generation-aware element validation.
public enum ScreenObserverError: Error, Hashable, Sendable {
    /// The caller used an element reference captured in an older snapshot generation.
    case staleElementReference(element: ElementID, referenceGeneration: UInt64, currentGeneration: UInt64)
}

extension ScreenObserverError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .staleElementReference(element, referenceGeneration, currentGeneration):
            return "Element reference \(element.rawValue) belongs to stale observation generation \(referenceGeneration); current generation is \(currentGeneration)"
        }
    }
}

/// Pure metadata extraction helpers shared by the observer and its tests.
enum ObservationMetadataExtractor {
    /// `focusedApp` nil means unknown; Versailles in front must use `make(snapshot:frontmost:...)`.
    static func make(
        snapshot: AccessibilitySnapshot,
        focusedApp: AppRef?,
        image: ImagePayload?,
        ownProcessID: Int32?,
        ownBundleIdentifiers: Set<String>,
        valueClassification: ObservationValueClassification? = nil
    ) -> ObservationMetadata {
        make(
            snapshot: snapshot,
            frontmost: focusedApp.map(FrontmostResolution.external) ?? .unknown,
            image: image,
            ownProcessID: ownProcessID,
            ownBundleIdentifiers: ownBundleIdentifiers,
            valueClassification: valueClassification
        )
    }

    /// The focused application is the one in front, Versailles included: when the reader reports
    /// `.ownProcess`, the own app is the focused app even if the snapshot is of an external app, so the
    /// gate's own-UI rule (`isOwnConfirmationUI`, `.selfApproval`) holds. The observer passes an answer
    /// at least as new as the snapshot in that case. Only an unknown answer falls back to the snapshot.
    static func make(
        snapshot: AccessibilitySnapshot,
        frontmost: FrontmostResolution,
        image: ImagePayload?,
        ownProcessID: Int32?,
        ownBundleIdentifiers: Set<String>,
        valueClassification: ObservationValueClassification? = nil
    ) -> ObservationMetadata {
        let classification = valueClassification ?? ObservationValuePolicy.classify(snapshot)
        var elementOwners: [ElementID: AppRef] = [:]
        var ownVersaillesElementIDs: Set<ElementID> = []

        for element in snapshot.elements {
            let owner = element.app ?? snapshot.app
            elementOwners[element.id] = owner
            if isOwnVersailles(owner: owner, ownProcessID: ownProcessID, ownBundleIdentifiers: ownBundleIdentifiers) {
                ownVersaillesElementIDs.insert(element.id)
            }
        }

        // Hiding a value (privacy) and treating a field as secure (the gate blocks typing and keys)
        // are separate decisions. Secure is a subset of hidden: an editable field hidden only because
        // it has no textual label (a new note body) is not secure; secret role/label/context, mask-only
        // hints and unknown roles are.
        let hiddenValueElementIDs = classification.hiddenElementIDs
        let secureElementIDs = classification.secureElementIDs

        let focusedID = snapshot.focusedElement ?? snapshot.elements.first(where: { $0.isFocused })?.id
        let focusedModel = focusedID.flatMap { id in snapshot.elements.first(where: { $0.id == id }) }
        let focusedElementIsSecure = focusedID.map { secureElementIDs.contains($0) } ?? false
        let focusedElement = focusedID.map { id in
            ObservedFocusedElement(
                id: id,
                owner: focusedModel.flatMap { $0.app } ?? snapshot.app,
                rawRole: focusedModel?.rawRole,
                subrole: focusedModel?.subrole,
                isSecure: focusedElementIsSecure
            )
        }
        return ObservationMetadata(
            focusedApp: frontmost.application ?? snapshot.app,
            focusedElement: focusedElement,
            elementOwners: elementOwners,
            secureElementIDs: secureElementIDs,
            hiddenValueElementIDs: hiddenValueElementIDs,
            focusedElementIsSecure: focusedElementIsSecure,
            ownVersaillesElementIDs: ownVersaillesElementIDs,
            containsScreenReadText: containsScreenReadText(snapshot: snapshot) || image != nil,
            screenTextSource: nil
        )
    }

    static func isSecureElement(_ element: ScreenElement) -> Bool {
        ObservationValuePolicy.isSecureSingleElement(element)
    }

    static func containsScreenReadText(snapshot: AccessibilitySnapshot) -> Bool {
        if hasText(snapshot.windowTitle) { return true }
        return snapshot.elements.contains { element in
            [element.title, element.label, element.value, element.placeholder, element.help].contains(where: hasText)
        }
    }

    static func isOwnVersailles(
        owner: AppRef,
        ownProcessID: Int32?,
        ownBundleIdentifiers: Set<String>
    ) -> Bool {
        if let ownProcessID, owner.pid == ownProcessID { return true }
        if let bundleID = owner.bundleID, ownBundleIdentifiers.contains(bundleID) { return true }
        return false
    }

    private static func hasText(_ text: String?) -> Bool {
        guard let text else { return false }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
