import Foundation

/// How a recorded action can be undone, if at all.
///
/// Any previous field value needed for `restoreValue` is stored strictly in memory inside
/// `ActionJournal` (wrapped in `Secret`) and never appears in `UndoStrategy`, `JournalEntry`,
/// `description`, `dump`, or JSON encoding.
public enum UndoStrategy: Hashable, Codable, Sendable {
    /// Restores an element's value captured before `setValue`.
    case restoreValue(ElementID)
    /// Undoes text entry using a keyboard shortcut (typically `cmd+z`).
    case pressUndoShortcut(KeyCombo)
    /// Marks actions that cannot be undone automatically.
    case none(reason: String)

    /// Whether this strategy describes an actionable undo step.
    public var isUndoable: Bool {
        if case .none = self { return false }
        return true
    }
}

/// One in-memory audit record of an executed action step.
///
/// User-provided text from `typeText` and `setValue` (as well as any `previousValue` for undo)
/// is never stored on `JournalEntry`, so `Codable`, `description`, `debugDescription`, and `dump`
/// only expose action kind, target, and character length.
public struct JournalEntry: Identifiable, Hashable, Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var id: UUID
    public var stepID: UUID
    public var origin: ActionOrigin
    public var risk: RiskLevel?
    /// Safe single-line description of the action without user text payloads.
    public var redactedLine: String?
    /// Where the step was taken, for the rounds that come after it. The journal never fills it nor encodes it: the loop
    /// adds it to the copies it hands to the planner.
    public var scene: StepScene?
    public var outcome: ActionOutcome
    /// Whether the action's side effect was already applied (even if cancelled or failed afterward).
    public var effectApplied: Bool
    public var duration: Duration
    public var recordedAt: Date
    public var interruptSource: InterruptSource?
    public var undoStrategy: UndoStrategy
    public var undone: Bool
    /// How the action reached the screen (accessibility, keys or the real mouse); nil when it touched none
    /// (waiting, opening an app) or when the caller did not say.
    public var inputLevel: InputLevel?
    /// Application identity returned by the controller; omitted from coded and printed summaries.
    public var openedApplication: AppRef?

    private enum CodingKeys: String, CodingKey {
        case id, stepID, origin, risk, redactedLine, outcome, effectApplied
        case duration, recordedAt, interruptSource, undoStrategy, undone, inputLevel
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        stepID = try container.decode(UUID.self, forKey: .stepID)
        origin = try container.decode(ActionOrigin.self, forKey: .origin)
        risk = try container.decodeIfPresent(RiskLevel.self, forKey: .risk)
        redactedLine = try container.decodeIfPresent(String.self, forKey: .redactedLine)
        outcome = try container.decode(ActionOutcome.self, forKey: .outcome)
        effectApplied = try container.decode(Bool.self, forKey: .effectApplied)
        duration = try container.decode(Duration.self, forKey: .duration)
        recordedAt = try container.decode(Date.self, forKey: .recordedAt)
        interruptSource = try container.decodeIfPresent(InterruptSource.self, forKey: .interruptSource)
        undoStrategy = try container.decode(UndoStrategy.self, forKey: .undoStrategy)
        undone = try container.decode(Bool.self, forKey: .undone)
        inputLevel = try container.decodeIfPresent(InputLevel.self, forKey: .inputLevel)
        openedApplication = nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(stepID, forKey: .stepID)
        try container.encode(origin, forKey: .origin)
        try container.encodeIfPresent(risk, forKey: .risk)
        try container.encodeIfPresent(redactedLine, forKey: .redactedLine)
        try container.encode(outcome, forKey: .outcome)
        try container.encode(effectApplied, forKey: .effectApplied)
        try container.encode(duration, forKey: .duration)
        try container.encode(recordedAt, forKey: .recordedAt)
        try container.encodeIfPresent(interruptSource, forKey: .interruptSource)
        try container.encode(undoStrategy, forKey: .undoStrategy)
        try container.encode(undone, forKey: .undone)
        try container.encodeIfPresent(inputLevel, forKey: .inputLevel)
    }

    /// Convenience indicating whether this entry currently supports undo.
    public var isUndoable: Bool {
        undoStrategy.isUndoable && !undone
    }

    /// True when the action's effect had already been applied before cancellation arrived.
    public var interruptedAfterApply: Bool {
        outcome == .cancelled && effectApplied
    }

    /// A safe single-line summary without raw typed, set, or restored user text.
    public var redactedSummary: String {
        let actionLabel = redactedLine ?? "<non-canonical-action>"
        let outcomeLabel: String
        switch outcome {
        case .success:
            outcomeLabel = "success"
        case let .failed(reason):
            let safeReason = Redactor.redact(reason)
            outcomeLabel = effectApplied ? "applied-then-failed(\(safeReason))" : "failed(\(safeReason))"
        case let .skipped(reason):
            outcomeLabel = "skipped(\(Redactor.redact(reason)))"
        case .cancelled:
            if effectApplied {
                outcomeLabel = interruptSource
                    .map { "interrupted after apply(\($0.rawValue))" }
                    ?? "interrupted after apply"
            } else {
                outcomeLabel = interruptSource.map { "cancelled(\($0.rawValue))" } ?? "cancelled"
            }
        }
        let undoLabel = undone ? "undone" : (undoStrategy.isUndoable ? "undoable" : "not-undoable")
        return "\(actionLabel) -> \(outcomeLabel) [\(undoLabel)]"
    }

    public var description: String { redactedSummary }
    public var debugDescription: String { redactedSummary }
    public var customMirror: Mirror {
        Mirror(self, children: [
            "id": id,
            "stepID": stepID,
            "origin": origin,
            "risk": risk as Any,
            "redactedLine": redactedLine as Any,
            "outcome": outcome,
            "effectApplied": effectApplied,
            "duration": duration,
            "recordedAt": recordedAt,
            "interruptSource": interruptSource as Any,
            "undoStrategy": undoStrategy,
            "undone": undone,
            "inputLevel": inputLevel as Any,
        ])
    }

    public init(
        id: UUID = UUID(),
        stepID: UUID = UUID(),
        origin: ActionOrigin = .planner,
        risk: RiskLevel? = nil,
        redactedLine: String? = nil,
        outcome: ActionOutcome,
        effectApplied: Bool? = nil,
        duration: Duration,
        recordedAt: Date = Date(),
        interruptSource: InterruptSource? = nil,
        undoStrategy: UndoStrategy,
        undone: Bool = false,
        inputLevel: InputLevel? = nil,
        openedApplication: AppRef? = nil,
        scene: StepScene? = nil
    ) {
        self.id = id
        self.scene = scene
        self.stepID = stepID
        self.origin = origin
        self.risk = risk
        self.redactedLine = redactedLine
        self.outcome = outcome
        self.effectApplied = effectApplied ?? (outcome == .success)
        self.duration = duration
        self.recordedAt = recordedAt
        self.interruptSource = interruptSource
        self.undoStrategy = undoStrategy
        self.undone = undone
        self.inputLevel = inputLevel
        self.openedApplication = openedApplication
    }
}

/// What a step acted on and what came of it, as the screen of that moment told it. An `@eN` means nothing once the
/// screen changed, so without this the next round cannot tell what was already done. The names are screen text: they
/// are data, and whoever sends them anywhere redacts them first.
public struct StepScene: Hashable, Sendable {
    /// Role and name of the element, e.g. `link` and `Invoices`; nil when the step named none, or a secure one.
    public var targetRole: ElementRole?
    public var targetName: String?
    /// What the step typed. Never set for a secure field.
    public var typedText: String?
    public var windowTitle: String?
    public var effect: Effect?
    /// The element is in a dialog, a sheet or a popover.
    public var isInDialog = false
    /// Where the element was, to tell the same control on the next screen when its name changes with its state.
    public var targetFrame: Rect?

    /// What the screen read after the step said of it.
    public enum Effect: Hashable, Sendable {
        case screenChanged
        /// The same screen, after a step that may take a moment to show.
        case notYet
        /// The same screen, after a step that shows at once.
        case noEffect
    }

    public init(
        targetRole: ElementRole? = nil, targetName: String? = nil, typedText: String? = nil,
        windowTitle: String? = nil, effect: Effect? = nil
    ) {
        self.targetRole = targetRole
        self.targetName = targetName
        self.typedText = typedText
        self.windowTitle = windowTitle
        self.effect = effect
    }
}

/// Bounded in-memory journal of executed actions with privacy-preserving undo tracking.
public actor ActionJournal {
    public static let defaultMaxEntries = 500
    public static let defaultMaxBytes = 1_048_576
    public static let defaultMaxPreviousValueBytes = 4_096

    public let maxEntries: Int
    public let maxBytes: Int
    public let maxPreviousValueBytes: Int

    private var storage: [JournalEntry] = []
    private var entryBytesByID: [UUID: Int] = [:]
    private var totalRetainedBytes = 0
    /// Non-Codable, dump-safe in-memory store for `setValue` undo payloads.
    private var undoPayloads: [UUID: Secret] = [:]

    /// Creates an empty in-memory journal bounded by both entry count and retained byte size.
    public init(
        maxEntries: Int = ActionJournal.defaultMaxEntries,
        maxBytes: Int = ActionJournal.defaultMaxBytes,
        maxPreviousValueBytes: Int = ActionJournal.defaultMaxPreviousValueBytes
    ) {
        self.maxEntries = max(1, maxEntries)
        self.maxBytes = max(1, maxBytes)
        self.maxPreviousValueBytes = max(0, maxPreviousValueBytes)
    }

    /// Records one executed step with its sanitized description, outcome, duration and optional undo payload.
    @discardableResult
    public func record(
        step: ActionStep,
        outcome: ActionOutcome,
        duration: Duration,
        recordedAt: Date = Date(),
        interruptSource: InterruptSource? = nil,
        previousValue: String? = nil,
        effectApplied: Bool? = nil,
        inputLevel: InputLevel? = nil,
        openedApplication: AppRef? = nil
    ) -> JournalEntry {
        let didApply = effectApplied ?? (outcome == .success)
        let strategy = Self.determineUndoStrategy(
            for: step.action,
            outcome: outcome,
            effectApplied: didApply,
            previousValue: previousValue,
            maxPreviousValueBytes: maxPreviousValueBytes
        )
        let entryID = UUID()
        let entry = JournalEntry(
            id: entryID,
            stepID: step.id,
            origin: step.origin,
            risk: step.risk,
            redactedLine: Self.sanitizedActionLine(for: step.action),
            outcome: outcome,
            effectApplied: didApply,
            duration: duration,
            recordedAt: recordedAt,
            interruptSource: interruptSource,
            undoStrategy: strategy,
            undone: false,
            inputLevel: inputLevel,
            openedApplication: openedApplication
        )

        var payloadByteCount = 0
        if case .restoreValue = strategy, let previousValue {
            undoPayloads[entryID] = Secret(previousValue)
            payloadByteCount = previousValue.utf8.count
        }

        let estimated = Self.estimateBytes(for: entry, payloadBytes: payloadByteCount)
        storage.append(entry)
        entryBytesByID[entryID] = estimated
        totalRetainedBytes += estimated

        evictIfNeeded()
        return entry
    }

    /// Returns all retained entries in chronological order.
    public func entries() -> [JournalEntry] {
        storage
    }

    /// Returns the number of entries currently stored.
    public func count() -> Int {
        storage.count
    }

    /// Returns the estimated total number of bytes retained by this journal.
    public func retainedBytes() -> Int {
        totalRetainedBytes
    }

    /// Returns the most recently recorded entry, if any.
    public func last() -> JournalEntry? {
        storage.last
    }

    /// Returns the most recent entry that is still undoable.
    public func lastUndoable() -> JournalEntry? {
        storage.last(where: { $0.isUndoable })
    }

    /// Returns the undo action for a specific entry without modifying its state.
    public func undoAction(for entryID: UUID) -> Action? {
        guard let entry = storage.first(where: { $0.id == entryID }), !entry.undone else {
            return nil
        }
        return resolveUndoAction(for: entry)
    }

    /// Marks the most recent undoable entry as undone and returns it alongside its undo `Action`.
    public func popUndo() -> (entry: JournalEntry, action: Action)? {
        while let index = storage.lastIndex(where: { $0.isUndoable }) {
            let entry = storage[index]
            storage[index].undone = true
            let releasedPayload = undoPayloads.removeValue(forKey: entry.id)
            if let releasedPayload {
                releasePayloadBytes(releasedPayload.reveal().utf8.count, for: entry.id)
            }
            if let action = resolveUndoAction(for: entry, overridePayload: releasedPayload) {
                return (storage[index], action)
            }
        }
        return nil
    }

    /// Marks a specific entry as undone and releases any in-memory undo payload.
    @discardableResult
    public func markUndone(_ entryID: UUID) -> Bool {
        guard let index = storage.firstIndex(where: { $0.id == entryID }),
              !storage[index].undone else {
            return false
        }
        storage[index].undone = true
        if let releasedPayload = undoPayloads.removeValue(forKey: entryID) {
            releasePayloadBytes(releasedPayload.reveal().utf8.count, for: entryID)
        }
        return true
    }

    /// Removes all recorded entries and in-memory undo payloads.
    public func clear() {
        storage.removeAll()
        entryBytesByID.removeAll()
        undoPayloads.removeAll()
        totalRetainedBytes = 0
    }

    /// Produces a safe action line that never includes user text from `typeText` or `setValue`.
    public static func sanitizedActionLine(for action: Action) -> String? {
        switch action {
        case let .typeText(text, target):
            let suffix = target.map { " \(formatTarget($0))" } ?? ""
            return "type (\(text.count) chars)\(suffix)"

        case let .setValue(elementID, value):
            return "set-value @\(elementID.rawValue) (\(value.count) chars)"

        default:
            return (try? action.line).map { Redactor.redact($0) }
        }
    }

    /// Computes the undo strategy for an action and outcome without any I/O.
    public static func determineUndoStrategy(
        for action: Action,
        outcome: ActionOutcome,
        effectApplied: Bool? = nil,
        previousValue: String?,
        maxPreviousValueBytes: Int = ActionJournal.defaultMaxPreviousValueBytes
    ) -> UndoStrategy {
        let didApply = effectApplied ?? (outcome == .success)
        guard didApply else {
            return .none(reason: "action did not apply")
        }

        switch action {
        case let .setValue(elementID, _):
            guard let previousValue else {
                return .none(reason: "previous value unavailable")
            }
            guard previousValue.utf8.count <= max(0, maxPreviousValueBytes) else {
                return .none(reason: "previous value exceeds \(max(0, maxPreviousValueBytes)) byte limit")
            }
            return .restoreValue(elementID)

        case let .typeText(text, _):
            guard !text.isEmpty else {
                return .none(reason: "empty text has nothing to undo")
            }
            guard let undoCombo = try? KeyCombo(key: "z", modifiers: [.command]) else {
                return .none(reason: "undo shortcut unavailable")
            }
            return .pressUndoShortcut(undoCombo)

        case .click:
            return .none(reason: "click is not automatically undoable")
        case .moveMouse:
            return .none(reason: "moveMouse is not automatically undoable")
        case .drag:
            return .none(reason: "drag is not automatically undoable")
        case .scroll:
            return .none(reason: "scroll is not automatically undoable")
        case .press:
            return .none(reason: "press is not automatically undoable")
        case .openApplication:
            return .none(reason: "openApplication is not automatically undoable")
        case .openURL:
            return .none(reason: "openURL is not automatically undoable")
        case .activate:
            return .none(reason: "activate is not automatically undoable")
        case .performElementAction:
            return .none(reason: "performElementAction is not automatically undoable")
        case .wait:
            return .none(reason: "wait has no side effects to undo")
        }
    }

    private func resolveUndoAction(for entry: JournalEntry, overridePayload: Secret? = nil) -> Action? {
        switch entry.undoStrategy {
        case let .restoreValue(elementID):
            guard let secret = overridePayload ?? undoPayloads[entry.id] else { return nil }
            return .setValue(elementID, value: secret.reveal())
        case let .pressUndoShortcut(combo):
            return .press(combo)
        case .none:
            return nil
        }
    }

    private func releasePayloadBytes(_ bytes: Int, for entryID: UUID) {
        guard bytes > 0, let current = entryBytesByID[entryID] else { return }
        let removed = min(current, bytes)
        entryBytesByID[entryID] = current - removed
        totalRetainedBytes = max(0, totalRetainedBytes - removed)
    }

    private func evictIfNeeded() {
        while !storage.isEmpty && (storage.count > maxEntries || totalRetainedBytes > maxBytes) {
            let removed = storage.removeFirst()
            undoPayloads.removeValue(forKey: removed.id)
            if let removedBytes = entryBytesByID.removeValue(forKey: removed.id) {
                totalRetainedBytes = max(0, totalRetainedBytes - removedBytes)
            }
        }
    }

    private static func formatTarget(_ target: ActionTarget) -> String {
        switch target {
        case let .element(id):
            return "@\(id.rawValue)"
        case let .point(point):
            return "\(formatCoordinate(point.x)),\(formatCoordinate(point.y))"
        case .focused:
            return "focused"
        }
    }

    private static func formatCoordinate(_ value: Double) -> String {
        if value.isFinite && value.rounded() == value {
            return String(Int(value))
        }
        return String(value)
    }

    private static func estimateBytes(for entry: JournalEntry, payloadBytes: Int) -> Int {
        var bytes = 128 // fixed metadata overhead (UUIDs, dates, flags, enums)
        bytes += entry.redactedLine?.utf8.count ?? 0
        bytes += entry.origin.rawValue.utf8.count
        switch entry.outcome {
        case .success, .cancelled:
            break
        case let .failed(reason), let .skipped(reason):
            bytes += reason.utf8.count
        }
        if let interrupt = entry.interruptSource {
            bytes += interrupt.rawValue.utf8.count
        }
        switch entry.undoStrategy {
        case let .restoreValue(elementID):
            bytes += elementID.rawValue.utf8.count
        case let .pressUndoShortcut(combo):
            bytes += combo.key.utf8.count + combo.modifiers.count * 8
        case let .none(reason):
            bytes += reason.utf8.count
        }
        bytes += payloadBytes
        return bytes
    }
}
