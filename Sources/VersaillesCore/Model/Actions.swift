import Foundation

/// A mouse button used by input primitives and high-level actions.
public enum MouseButton: String, CaseIterable, Hashable, Codable, Sendable {
    case left
    case right
    case middle
}

/// A keyboard modifier key.
public enum Modifier: String, CaseIterable, Hashable, Codable, Sendable {
    case command
    case option
    case control
    case shift
    case function
}

/// The canonical key names accepted in canonical action lines.
public enum KeyName: String, CaseIterable, Hashable, Codable, Sendable {
    case `return` = "return"
    case escape = "escape"
    case tab = "tab"
    case space = "space"
    case delete = "delete"
    case forwardDelete = "forward-delete"
    case home = "home"
    case end = "end"
    case pageUp = "page-up"
    case pageDown = "page-down"
    case up = "up"
    case down = "down"
    case left = "left"
    case right = "right"
    case f1 = "f1"
    case f2 = "f2"
    case f3 = "f3"
    case f4 = "f4"
    case f5 = "f5"
    case f6 = "f6"
    case f7 = "f7"
    case f8 = "f8"
    case f9 = "f9"
    case f10 = "f10"
    case f11 = "f11"
    case f12 = "f12"
    case f13 = "f13"
    case f14 = "f14"
    case f15 = "f15"
    case f16 = "f16"
    case f17 = "f17"
    case f18 = "f18"
    case f19 = "f19"
    case a = "a"
    case b = "b"
    case c = "c"
    case d = "d"
    case e = "e"
    case f = "f"
    case g = "g"
    case h = "h"
    case i = "i"
    case j = "j"
    case k = "k"
    case l = "l"
    case m = "m"
    case n = "n"
    case o = "o"
    case p = "p"
    case q = "q"
    case r = "r"
    case s = "s"
    case t = "t"
    case u = "u"
    case v = "v"
    case w = "w"
    case x = "x"
    case y = "y"
    case z = "z"
    case zero = "0"
    case one = "1"
    case two = "2"
    case three = "3"
    case four = "4"
    case five = "5"
    case six = "6"
    case seven = "7"
    case eight = "8"
    case nine = "9"
    case comma = "comma"
    case period = "period"
    case slash = "slash"
    case backslash = "backslash"
    case minus = "minus"
    case equal = "equal"
    case leftBracket = "left-bracket"
    case rightBracket = "right-bracket"
    case semicolon = "semicolon"
    case quote = "quote"
    case grave = "grave"
    /// The system's play/pause media key. It has no virtual key code: the Mac driver sends it as a system media
    /// event, and it takes no modifiers.
    case mediaPlayPause = "media-play-pause"
    /// The system's other media and sound keys, sent the same way.
    case mediaNext = "media-next"
    case mediaPrevious = "media-previous"
    case volumeUp = "volume-up"
    case volumeDown = "volume-down"
    case volumeMute = "volume-mute"

    /// A key of the system's own, not of the keyboard's layout: no virtual key code, no modifiers, and it types
    /// nothing anywhere.
    public var isSystemKey: Bool {
        switch self {
        case .mediaPlayPause, .mediaNext, .mediaPrevious, .volumeUp, .volumeDown, .volumeMute: true
        default: false
        }
    }
}

/// A keyboard key plus its active modifiers.
public struct KeyCombo: Hashable, Codable, Sendable {
    public var key: String
    public var modifiers: Set<Modifier>

    /// Creates a combo with a documented canonical key, normalizing letter case.
    /// Throws `VersaillesError.invalidInput` when the key is unknown.
    public init(key: String, modifiers: Set<Modifier> = []) throws {
        let normalizedKey = key.lowercased()
        guard KeyCombo.isValidKeyName(normalizedKey) else {
            throw VersaillesError.invalidInput("Unknown canonical key name: \(key)")
        }
        self.key = normalizedKey
        self.modifiers = modifiers
    }

    private enum CodingKeys: String, CodingKey {
        case key
        case modifiers
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let key = try container.decode(String.self, forKey: .key)
        let modifiers = try container.decodeIfPresent(Set<Modifier>.self, forKey: .modifiers) ?? []
        guard KeyCombo.isValidKeyName(key) else {
            throw DecodingError.dataCorruptedError(
                forKey: .key,
                in: container,
                debugDescription: "Unknown canonical key name: \(key)"
            )
        }
        try self.init(key: key, modifiers: modifiers)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(key, forKey: .key)
        try container.encode(modifiers, forKey: .modifiers)
    }

    /// Returns whether a string is one of the documented canonical key names. The ones of `WindowsCommand` are only there.
    public static func isValidKeyName(_ key: String) -> Bool { isValidKeyName(key, on: .current) }

    static func isValidKeyName(_ key: String, on system: HostSystem) -> Bool {
        KeyName(rawValue: key.lowercased()) != nil || system == .windows && WindowsCommand(rawValue: key.lowercased()) != nil
    }

    /// A key named in the code.
    public init(_ key: KeyName, _ modifiers: Set<Modifier> = []) { (self.key, self.modifiers) = (key.rawValue, modifiers) }

    /// What Windows does by itself, by its name.
    public init(_ command: WindowsCommand) { (key, modifiers) = (command.rawValue, []) }

    /// The command of Windows that this names; nil for a key of the keyboard.
    public var windowsCommand: WindowsCommand? { modifiers.isEmpty ? WindowsCommand(rawValue: key) : nil }

    /// Whether it is a key of the system's own (`KeyName.isSystemKey`, `WindowsCommand`): it goes to the system, and types nothing anywhere.
    public var isSystemKey: Bool { modifiers.isEmpty && KeyName(rawValue: key)?.isSystemKey == true || windowsCommand != nil }
}

/// The target of a high-level action.
public enum ActionTarget: Hashable, Codable, Sendable {
    case element(ElementID)
    case point(Point)
    case focused
}

/// The way of a scroll said in a word: `scroll TARGET down`. The canonical line keeps the numbers, where a negative
/// `dy` goes down; a model asked for numbers had the sign wrong half of the time.
public enum ScrollWay: String, CaseIterable, Sendable {
    case down, up, top, bottom

    /// In points. The last two go farther than any page, and the wheel stops at its edge.
    public var dy: Double {
        switch self {
        case .down: -600
        case .up: 600
        case .top: 100_000
        case .bottom: -100_000
        }
    }

    /// The word for a scroll that goes only up or down; nil for any other.
    public init?(dx: Double, dy: Double) {
        guard dx == 0, dy != 0 else { return nil }
        self = abs(dy) >= Self.top.dy ? (dy > 0 ? .top : .bottom) : (dy > 0 ? .up : .down)
    }
}

/// A high-level user-interface action, codable and representable as one canonical line.
public enum Action: Hashable, Codable, Sendable {
    case click(target: ActionTarget, button: MouseButton, count: Int)
    case moveMouse(to: Point)
    case drag(from: Point, to: Point)
    case scroll(target: ActionTarget, dx: Double, dy: Double)
    case typeText(text: String, into: ActionTarget?)
    case press(KeyCombo)
    case openApplication(name: String)
    case openURL(URL)
    case activate(AppRef)
    case performElementAction(ElementID, name: String)
    case setValue(ElementID, value: String)
    case wait(milliseconds: Int)

    /// Parses one canonical action line, returning nil for invalid input. `system`: the one whose keys it may name (`WindowsCommand`).
    public init?(line: String, on system: HostSystem = .current) {
        guard let tokens = ActionLineCodec.tokenize(line), let command = tokens.first?.text else { return nil }

        let parsed: Action?
        switch command {
        case "click":
            parsed = ActionLineCodec.parseClick(tokens)
        case "move":
            guard tokens.count == 2, let point = ActionLineCodec.parsePoint(tokens[1]) else { return nil }
            parsed = .moveMouse(to: point)
        case "drag":
            guard tokens.count == 3,
                  let from = ActionLineCodec.parsePoint(tokens[1]),
                  let to = ActionLineCodec.parsePoint(tokens[2]) else { return nil }
            parsed = .drag(from: from, to: to)
        case "scroll":
            guard tokens.count == 3,
                  let target = ActionLineCodec.parseTarget(tokens[1]),
                  let delta = ScrollWay(rawValue: tokens[2].text).map({ Point(x: 0, y: $0.dy) })
                      ?? ActionLineCodec.parsePoint(tokens[2]) else { return nil }
            parsed = .scroll(target: target, dx: delta.x, dy: delta.y)
        case "type":
            guard tokens.count == 2 || tokens.count == 3 else { return nil }
            var target: ActionTarget?
            if tokens.count == 3 {
                guard let parsedTarget = ActionLineCodec.parseTarget(tokens[2]) else { return nil }
                target = parsedTarget
            }
            parsed = .typeText(text: tokens[1].text, into: target)
        case "press":
            guard tokens.count == 2, let combo = ActionLineCodec.parseKeyCombo(tokens[1], on: system) else { return nil }
            parsed = .press(combo)
        case "open":
            guard tokens.count == 2 else { return nil }
            parsed = .openApplication(name: tokens[1].text)
        case "open-url":
            guard tokens.count == 2,
                  let url = URL(string: tokens[1].text),
                  url.scheme != nil else { return nil }
            parsed = .openURL(url)
        case "activate":
            guard tokens.count == 4, let pid = Int32(tokens[3].text) else { return nil }
            let bundleToken = tokens[2]
            let bundleID = bundleToken.text == "-" && !bundleToken.wasQuoted ? nil : bundleToken.text
            parsed = .activate(AppRef(bundleID: bundleID, name: tokens[1].text, pid: pid))
        case "element-action":
            guard tokens.count == 3, let element = ActionLineCodec.parseElement(tokens[1]) else { return nil }
            parsed = .performElementAction(element, name: tokens[2].text)
        case "set-value":
            guard tokens.count == 3, let element = ActionLineCodec.parseElement(tokens[1]) else { return nil }
            parsed = .setValue(element, value: tokens[2].text)
        case "wait":
            guard tokens.count == 2, let milliseconds = Int(tokens[1].text), milliseconds >= 0 else { return nil }
            parsed = .wait(milliseconds: milliseconds)
        default:
            return nil
        }

        guard let parsed else { return nil }
        do {
            try parsed.validate(on: system)
            self = parsed
        } catch {
            return nil
        }
    }

    /// Returns why this action is outside the canonical line domain, or nil when it can serialize.
    ///
    /// The enum cases are public, so semantically invalid values can be constructed. Validation is
    /// explicit and recoverable: callers can inspect this message, call `validate()`, or use the
    /// throwing `line` getter without risking process termination on planner input.
    public var canonicalValidationIssue: String? {
        canonicalValidationIssue(on: .current)
    }

    /// Returns why this action is outside the canonical line domain on `system`, or nil when it can serialize there.
    public func canonicalValidationIssue(on system: HostSystem) -> String? {
        switch self {
        case let .click(target, _, count):
            if count < 1 { return "click count must be at least 1" }
            return Self.targetValidationIssue(target)
        case let .moveMouse(to):
            return Self.pointValidationIssue(to, label: "move point")
        case let .drag(from, to):
            return Self.pointValidationIssue(from, label: "drag start") ?? Self.pointValidationIssue(to, label: "drag end")
        case let .scroll(target, dx, dy):
            if let issue = Self.targetValidationIssue(target) { return issue }
            if !dx.isFinite || !dy.isFinite { return "scroll deltas must be finite" }
            return nil
        case let .press(combo):
            if !KeyCombo.isValidKeyName(combo.key, on: system) { return "key is not a documented canonical key name" }
            if combo.key != combo.key.lowercased() { return "key must be normalized to lowercase" }
            if KeyName(rawValue: combo.key)?.isSystemKey == true
                || system == .windows && WindowsCommand(rawValue: combo.key) != nil, !combo.modifiers.isEmpty {
                return "a media key takes no modifiers"
            }
            return nil
        case let .typeText(_, target):
            guard let target else { return nil }
            return Self.targetValidationIssue(target)
        case let .openURL(url):
            if url.scheme == nil { return "open-url requires an absolute URL with a scheme" }
            return nil
        case let .wait(milliseconds):
            if milliseconds < 0 { return "wait duration must be nonnegative" }
            return nil
        case .openApplication, .activate, .performElementAction, .setValue:
            return nil
        }
    }

    /// Whether this action belongs to the domain that can round-trip as a canonical line.
    public var isCanonicallySerializable: Bool {
        isCanonicallySerializable(on: .current)
    }

    /// Whether this action belongs to the domain that can round-trip as a canonical line on `system`.
    public func isCanonicallySerializable(on system: HostSystem) -> Bool {
        canonicalValidationIssue(on: system) == nil
    }

    /// Validates that this action belongs to the canonical line domain on `system`.
    public func validate(on system: HostSystem = .current) throws {
        if let issue = canonicalValidationIssue(on: system) {
            throw VersaillesError.invalidInput("Action is outside the canonical line domain: \(issue)")
        }
    }

    private static func targetValidationIssue(_ target: ActionTarget) -> String? {
        guard case let .point(point) = target else { return nil }
        return pointValidationIssue(point, label: "target point")
    }

    private static func pointValidationIssue(_ point: Point, label: String) -> String? {
        point.x.isFinite && point.y.isFinite ? nil : "\(label) must have finite coordinates"
    }

    /// The canonical one-line representation of this action.
    ///
    /// Throws `VersaillesError.invalidInput` when `canonicalValidationIssue` is non-nil, so invalid
    /// planner, JSON or MCP input is recoverable instead of terminating the process.
    public var line: String {
        get throws {
            try line(on: .current)
        }
    }

    /// The canonical one-line representation of this action on `system`.
    public func line(on system: HostSystem) throws -> String {
        try validate(on: system)
        switch self {
        case let .click(target, button, count):
            var parts = ["click", ActionLineCodec.targetLine(target)]
            if button != .left { parts.append(button.rawValue) }
            if count != 1 { parts.append("x\(count)") }
            return parts.joined(separator: " ")
        case let .moveMouse(to):
            return "move \(ActionLineCodec.pointLine(to))"
        case let .drag(from, to):
            return "drag \(ActionLineCodec.pointLine(from)) \(ActionLineCodec.pointLine(to))"
        case let .scroll(target, dx, dy):
            return "scroll \(ActionLineCodec.targetLine(target)) \(ActionLineCodec.pointLine(Point(x: dx, y: dy)))"
        case let .typeText(text, target):
            var parts = ["type", ActionLineCodec.quote(text)]
            if let target { parts.append(ActionLineCodec.targetLine(target)) }
            return parts.joined(separator: " ")
        case let .press(combo):
            return "press \(ActionLineCodec.keyComboLine(combo))"
        case let .openApplication(name):
            return "open \(ActionLineCodec.quote(name))"
        case let .openURL(url):
            return "open-url \(url.absoluteString)"
        case let .activate(app):
            let bundleField = app.bundleID.map(ActionLineCodec.bundleIDLine) ?? "-"
            return "activate \(ActionLineCodec.quote(app.name)) \(bundleField) \(app.pid)"
        case let .performElementAction(element, name):
            return "element-action \(ActionLineCodec.elementLine(element)) \(ActionLineCodec.quote(name))"
        case let .setValue(element, value):
            return "set-value \(ActionLineCodec.elementLine(element)) \(ActionLineCodec.quote(value))"
        case let .wait(milliseconds):
            return "wait \(milliseconds)"
        }
    }

    public init(from decoder: any Decoder) throws {
        let action = try ActionWireFormat(from: decoder).action
        if let issue = action.canonicalValidationIssue {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Action is outside the canonical line domain: \(issue)"
                )
            )
        }
        self = action
    }

    public func encode(to encoder: any Encoder) throws {
        try ActionWireFormat(action: self).encode(to: encoder)
    }
}

private enum ActionWireFormat: Codable {
    case click(target: ActionTarget, button: MouseButton, count: Int)
    case moveMouse(to: Point)
    case drag(from: Point, to: Point)
    case scroll(target: ActionTarget, dx: Double, dy: Double)
    case typeText(text: String, into: ActionTarget?)
    case press(KeyCombo)
    case openApplication(name: String)
    case openURL(URL)
    case activate(AppRef)
    case performElementAction(ElementID, name: String)
    case setValue(ElementID, value: String)
    case wait(milliseconds: Int)

    init(action: Action) {
        switch action {
        case let .click(target, button, count):
            self = .click(target: target, button: button, count: count)
        case let .moveMouse(to):
            self = .moveMouse(to: to)
        case let .drag(from, to):
            self = .drag(from: from, to: to)
        case let .scroll(target, dx, dy):
            self = .scroll(target: target, dx: dx, dy: dy)
        case let .typeText(text, into):
            self = .typeText(text: text, into: into)
        case let .press(combo):
            self = .press(combo)
        case let .openApplication(name):
            self = .openApplication(name: name)
        case let .openURL(url):
            self = .openURL(url)
        case let .activate(app):
            self = .activate(app)
        case let .performElementAction(element, name):
            self = .performElementAction(element, name: name)
        case let .setValue(element, value):
            self = .setValue(element, value: value)
        case let .wait(milliseconds):
            self = .wait(milliseconds: milliseconds)
        }
    }

    var action: Action {
        switch self {
        case let .click(target, button, count):
            return .click(target: target, button: button, count: count)
        case let .moveMouse(to):
            return .moveMouse(to: to)
        case let .drag(from, to):
            return .drag(from: from, to: to)
        case let .scroll(target, dx, dy):
            return .scroll(target: target, dx: dx, dy: dy)
        case let .typeText(text, into):
            return .typeText(text: text, into: into)
        case let .press(combo):
            return .press(combo)
        case let .openApplication(name):
            return .openApplication(name: name)
        case let .openURL(url):
            return .openURL(url)
        case let .activate(app):
            return .activate(app)
        case let .performElementAction(element, name):
            return .performElementAction(element, name: name)
        case let .setValue(element, value):
            return .setValue(element, value: value)
        case let .wait(milliseconds):
            return .wait(milliseconds: milliseconds)
        }
    }
}

/// The risk classification of an action step.
public enum RiskLevel: Int, CaseIterable, Hashable, Codable, Sendable, Comparable {
    case none = 0
    case low = 1
    case medium = 2
    case high = 3
    case blocked = 4

    public static func < (lhs: RiskLevel, rhs: RiskLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// The origin of a proposed action step.
public enum ActionOrigin: String, CaseIterable, Hashable, Codable, Sendable {
    case user
    case planner
    case fastPath
    case untrusted
}

/// Evidence carried by a step about the screen observation that produced it.
///
/// The producer of a step (the streaming planner, the local fast path, or the decision
/// router) fills this in whenever the step was derived from an accessibility snapshot, for
/// every origin. The loop coordinator uses it to validate `(ElementID, snapshotGeneration)`
/// pairs against the current observation before the safety gate runs, and derives the
/// gate's taint provenance (referenced elements and screen-derived text) from it. A nil
/// provenance means the producer had no snapshot evidence to attach; it is not proof that
/// the step is free of screen influence.
public struct StepProvenance: Hashable, Codable, Sendable {
    /// Element references the step cites, sorted by raw value and without duplicates.
    public var referencedElementIDs: [ElementID]
    /// True when the textual payload of `typeText`/`setValue` matches text read from the
    /// screen snapshot, a possible prompt-injection signal for the safety gate.
    public var textFromScreen: Bool
    /// Generation of the snapshot used as evidence for this step. Zero means the producer
    /// was generation-unaware and the coordinator cannot freshness-check the references.
    public var snapshotGeneration: UInt64

    public init(
        referencedElementIDs: [ElementID] = [],
        textFromScreen: Bool = false,
        snapshotGeneration: UInt64 = 0
    ) {
        var seen = Set<ElementID>()
        let unique = referencedElementIDs.filter { seen.insert($0).inserted }
        self.referencedElementIDs = unique.sorted { $0.rawValue < $1.rawValue }
        self.textFromScreen = textFromScreen
        self.snapshotGeneration = snapshotGeneration
    }
}

/// One proposed or executed action with provenance and optional risk metadata.
public struct ActionStep: Hashable, Codable, Sendable {
    public var id: UUID
    public var action: Action
    public var rationale: String?
    public var risk: RiskLevel?
    public var origin: ActionOrigin
    /// Snapshot evidence for this step, when the producer derived it from an observation.
    /// Optional and defaulting to nil so JSON written before this field existed still decodes.
    public var provenance: StepProvenance?
    /// For a `set-value` on a multi-line field that already has text: whether the person's own request asked
    /// to replace or erase that text. Set by the loop from the request, never decoded: a planner or a stored
    /// journal cannot grant it. Without it the executor keeps the existing text (`ExistingTextProtection`).
    public var userAskedToReplaceText: Bool = false
    /// For typing into a one-line field the person named: the new text takes the place of what the field holds. Set by the
    /// router from the person's own words, never decoded, as above.
    public var replacesFieldText: Bool = false
    /// The local grammar read a request about the media in the person's words ("tela cheia", "avança 10 segundos") and found
    /// the player's own control for it. Set by the router, never decoded, as above: a model cannot grant it.
    public var movesThePlayer: Bool = false
    /// The press only opens where a comment is written: the person asked to comment, and the local grammar found the button. Set by
    /// the router, never decoded, as above; the gate takes it back when the screen shows something the press could send.
    public var opensAReply: Bool = false
    /// The person has just said yes to this same act, and this step finishes it: "Repostar" in the menu that the approved press
    /// opened. Set by the loop, never decoded, as above.
    public var finishesWhatWasApproved: Bool = false
    /// For typing: where the text goes in the field, when that is not simply where the cursor is. Set by the loop, never decoded,
    /// as above: a model cannot name a text to be replaced.
    public var textPlacement: TextPlacement?
    /// For typing with a `textPlacement`: the text may start on a new line, since the Return key there does nothing else
    /// (`RiskClassifier.returnOnlyBreaksTheLine`). Without it a space keeps the text apart from what is there. In a change of the person's
    /// own text (`TextPlacement.instead`) it is about each of its line breaks: without it they never go out as Return, but as
    /// Shift-Return, and only into a text that has some. Set by the loop, never decoded, as above.
    public var mayBreakTheLine: Bool = false
    /// What other people will see may be about another item than the one asked for: the page was read halfway, or a model chose somebody
    /// else's. The gate asks first. Set by the router and by the loop, never decoded, as above. It only adds a question.
    public var mayBeAnotherItem: Bool = false
    /// All that this step takes out of the field is text the assistant wrote there itself, and the field was seen to hold it still. Set by
    /// the loop, never decoded, as above: without it the gate takes what goes for the person's.
    public var takesOnlyItsOwnText: Bool = false
    /// The words name another text than the one the assistant wrote there: "traduz a lista", of a poem. Set by the loop, never decoded, as
    /// above. It only adds a question.
    public var isOfAnotherText: Bool = false
    /// The item this step deletes, to be looked at again right before it goes: another one there, or another one chosen, and nothing is sent.
    /// Set by the loop, never decoded, as above. It only refuses.
    public var deletedItem: AskedDeletion.Item?

    /// What this step takes out of a field, and what it puts in its place: a whole text of the assistant's, or the one stretch that changes
    /// in a text of the person's (`TextChange.difference`). Nil when it takes nothing away, as when a correction found nothing wrong.
    public var replacement: (old: String, new: String)? {
        guard case let .typeText(text, _) = action else { return nil }
        switch textPlacement {
        case let .replacing(old, _):
            return old.trimmingCharacters(in: .whitespacesAndNewlines) == text ? nil : (old, text)
        case let .instead(old, _):
            guard let change = TextChange.difference(from: old, to: text), !change.range.isEmpty else { return nil }
            return (String(decoding: Array(TextPlacement.withoutBlanks(old).utf16)[change.range], as: UTF16.self), Self.withoutReturns(change.text))
        case .ownLine, .after, .unlessThere, .beside, .atTop, .atEnd, .afterSelected, .apart, .cursor, nil:
            return nil
        }
    }

    /// The action as it goes out, for whoever counts or tells what is typed and pressed. Of a change in the person's own text only the one
    /// stretch that is another is typed, and none of its line breaks is a Return that could send it (`mayBreakTheLine`): each is a space here.
    public var typed: Action {
        guard case let .typeText(text, into) = action, case let .instead(old, _)? = textPlacement else { return action }
        return .typeText(text: Self.withoutReturns(TextChange.difference(from: old, to: text)?.text ?? text), into: into)
    }

    private static func withoutReturns(_ text: String) -> String { String(text.map { $0.isNewline ? " " : $0 }) }

    /// The text this step takes out of a field.
    public var replacedText: String? { replacement?.old }

    private enum CodingKeys: String, CodingKey {
        case id, action, rationale, risk, origin, provenance
    }

    public init(
        id: UUID,
        action: Action,
        rationale: String? = nil,
        risk: RiskLevel? = nil,
        origin: ActionOrigin,
        provenance: StepProvenance? = nil
    ) {
        self.id = id
        self.action = action
        self.rationale = rationale
        self.risk = risk
        self.origin = origin
        self.provenance = provenance
    }
}

/// The terminal outcome of an action step.
public enum ActionOutcome: Hashable, Codable, Sendable {
    case success
    case failed(reason: String)
    case skipped(reason: String)
    case cancelled
}

private struct ActionLineToken: Equatable {
    var text: String
    var wasQuoted: Bool
}

private enum ActionLineCodec {
    private static let modifierOrder: [Modifier] = [.control, .option, .shift, .command, .function]

    static func tokenize(_ line: String) -> [ActionLineToken]? {
        var tokens: [ActionLineToken] = []
        var current = ""
        var inQuotes = false
        var escaping = false
        var tokenStarted = false
        var tokenWasQuoted = false
        var justClosedQuote = false

        for character in line {
            if escaping {
                switch character {
                case "n": current.append("\n")
                case "t": current.append("\t")
                case "r": current.append("\r")
                case "\\": current.append("\\")
                case "\"": current.append("\"")
                default: return nil
                }
                escaping = false
                continue
            }

            if inQuotes {
                if character == "\\" {
                    escaping = true
                } else if character == "\"" {
                    inQuotes = false
                    justClosedQuote = true
                } else {
                    current.append(character)
                }
                continue
            }

            if character.isWhitespace {
                if tokenStarted {
                    tokens.append(ActionLineToken(text: current, wasQuoted: tokenWasQuoted))
                    current = ""
                    tokenStarted = false
                    tokenWasQuoted = false
                    justClosedQuote = false
                }
                continue
            }

            if justClosedQuote { return nil }

            if character == "\"" {
                guard current.isEmpty else { return nil }
                inQuotes = true
                tokenStarted = true
                tokenWasQuoted = true
            } else {
                current.append(character)
                tokenStarted = true
            }
        }

        if escaping || inQuotes { return nil }
        if tokenStarted {
            tokens.append(ActionLineToken(text: current, wasQuoted: tokenWasQuoted))
        }
        return tokens
    }

    static func quote(_ string: String) -> String {
        var result = "\""
        for character in string {
            switch character {
            case "\\": result += "\\\\"
            case "\"": result += "\\\""
            case "\n": result += "\\n"
            case "\t": result += "\\t"
            case "\r": result += "\\r"
            default: result.append(character)
            }
        }
        result += "\""
        return result
    }

    static func parseClick(_ tokens: [ActionLineToken]) -> Action? {
        guard tokens.count >= 2 && tokens.count <= 4,
              let target = parseTarget(tokens[1]) else { return nil }
        var button = MouseButton.left
        var count = 1
        var sawButton = false
        var sawCount = false

        for token in tokens.dropFirst(2).map(\.text) {
            if let parsedButton = MouseButton(rawValue: token) {
                guard !sawButton else { return nil }
                sawButton = true
                button = parsedButton
            } else if token.hasPrefix("x"), let parsedCount = Int(token.dropFirst()), parsedCount > 0 {
                guard !sawCount else { return nil }
                sawCount = true
                count = parsedCount
            } else {
                return nil
            }
        }
        return .click(target: target, button: button, count: count)
    }

    static func parseTarget(_ token: ActionLineToken) -> ActionTarget? {
        if token.text == "focused" { return .focused }
        if let element = parseElement(token) { return .element(element) }
        if let point = parsePoint(token) { return .point(point) }
        return nil
    }

    static func parseElement(_ token: ActionLineToken) -> ElementID? {
        guard token.text.hasPrefix("@") else { return nil }
        let rawValue = String(token.text.dropFirst())
        guard !rawValue.isEmpty || token.wasQuoted else { return nil }
        return ElementID(rawValue: rawValue)
    }

    static func parsePoint(_ token: ActionLineToken) -> Point? {
        let parts = token.text.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let x = Double(parts[0]),
              let y = Double(parts[1]),
              x.isFinite,
              y.isFinite else { return nil }
        return Point(x: x, y: y)
    }

    static func parseKeyCombo(_ token: ActionLineToken, on system: HostSystem) -> KeyCombo? {
        let parts = token.text.split(separator: "+", omittingEmptySubsequences: false).map { String($0).lowercased() }
        guard let key = parts.last, !key.isEmpty, KeyCombo.isValidKeyName(key, on: system) else { return nil }
        var modifiers: Set<Modifier> = []

        for part in parts.dropLast() {
            let modifier: Modifier?
            switch part {
            case "cmd", "command": modifier = .command
            case "ctrl", "control": modifier = .control
            case "opt", "option", "alt": modifier = .option
            case "shift": modifier = .shift
            case "fn", "function": modifier = .function
            default: modifier = nil
            }
            guard let modifier, !modifiers.contains(modifier) else { return nil }
            modifiers.insert(modifier)
        }
        if let command = WindowsCommand(rawValue: key) { return modifiers.isEmpty ? KeyCombo(command) : nil }
        return try? KeyCombo(key: key, modifiers: modifiers)
    }

    static func targetLine(_ target: ActionTarget) -> String {
        switch target {
        case let .element(element): return elementLine(element)
        case let .point(point): return pointLine(point)
        case .focused: return "focused"
        }
    }

    static func elementLine(_ element: ElementID) -> String {
        if element.rawValue.isEmpty { return quote("@") }
        return atomicTokenLine("@\(element.rawValue)")
    }

    static func bundleIDLine(_ bundleID: String) -> String {
        if bundleID == "-" { return quote(bundleID) }
        return atomicTokenLine(bundleID)
    }

    private static func atomicTokenLine(_ token: String) -> String {
        let needsQuotes = token.isEmpty || token.contains { character in
            character.isWhitespace || character == "\"" || character == "\\"
        }
        return needsQuotes ? quote(token) : token
    }

    static func pointLine(_ point: Point) -> String {
        "\(formatDouble(point.x)),\(formatDouble(point.y))"
    }

    static func keyComboLine(_ combo: KeyCombo) -> String {
        let prefixes = modifierOrder.compactMap { modifier -> String? in
            guard combo.modifiers.contains(modifier) else { return nil }
            switch modifier {
            case .command: return "cmd"
            case .option: return "opt"
            case .control: return "ctrl"
            case .shift: return "shift"
            case .function: return "fn"
            }
        }
        return (prefixes + [combo.key]).joined(separator: "+")
    }

    static func formatDouble(_ value: Double) -> String {
        if value == 0 { return "0" }
        if value.rounded() == value && abs(value) < 1_000_000_000_000_000 {
            return String(Int64(value))
        }
        return String(value)
    }
}
