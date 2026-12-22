import Foundation
import VersaillesCore
import VersaillesProviders

/// A planner control line. Controls are planner protocol messages, not `Action` cases.
public enum PlannerControl: Hashable, Sendable {
    /// The model finished the current plan.
    case done
    /// The model needs the user to answer one question before planning can continue.
    case ask(String)
    /// The request cannot be done on this computer; the reason is shown to the person as is.
    case cannot(String)
}

/// A recoverable error produced for one invalid planner output line.
public struct PlannerLineError: Hashable, Sendable {
    /// Physical line number in the generated text, counting ignored lines too.
    public var lineNumber: Int
    /// Why the line could not become a planned step.
    public var reason: String
    /// Short structural preview of the offending line, without copying its contents.
    public var linePreview: String

    public init(lineNumber: Int, reason: String, linePreview: String) {
        self.lineNumber = lineNumber
        self.reason = reason
        self.linePreview = linePreview
    }
}

/// One output item produced by the streaming planner parser.
public enum PlannedStep: Hashable, Sendable {
    /// A valid canonical action, always originated by the planner and carrying snapshot
    /// provenance in `ActionStep.provenance`.
    case action(ActionStep)
    /// A terminal planner control (`done`, `ask` or `cannot`).
    case control(PlannerControl)
    /// A single invalid line. Consecutive line errors can still abort the stream.
    case lineError(PlannerLineError)

    /// The snapshot provenance attached to an action step; controls and line errors have none.
    public var provenance: StepProvenance? {
        guard case let .action(step) = self else { return nil }
        return step.provenance
    }

    /// Convenience projection of the observation generation used by freshness validation.
    public var snapshotGeneration: UInt64? {
        provenance?.snapshotGeneration
    }
}

/// Limits and tolerance knobs for streaming plan parsing.
public struct StreamingPlanParserConfiguration: Hashable, Sendable {
    /// Number of consecutive invalid lines tolerated before the stream aborts.
    public var maxConsecutiveInvalidLines: Int
    /// Maximum UTF-8 bytes buffered for one physical line.
    public var maxLineBytes: Int
    /// Maximum physical output lines accepted in one planner generation.
    public var maxOutputLines: Int
    /// Maximum UTF-8 bytes accepted in one planner generation, including line delimiters.
    public var maxOutputBytes: Int

    public init(
        maxConsecutiveInvalidLines: Int = 3,
        maxLineBytes: Int = 65_536,
        maxOutputLines: Int = 256,
        maxOutputBytes: Int = 262_144
    ) {
        self.maxConsecutiveInvalidLines = maxConsecutiveInvalidLines
        self.maxLineBytes = maxLineBytes
        self.maxOutputLines = maxOutputLines
        self.maxOutputBytes = maxOutputBytes
    }
}

/// Parses canonical planner lines as soon as streaming generation completes each line.
public struct StreamingPlanParser: Sendable {
    public var configuration: StreamingPlanParserConfiguration

    public init(configuration: StreamingPlanParserConfiguration = StreamingPlanParserConfiguration()) {
        self.configuration = configuration
    }

    /// Parses a throwing generation stream, such as the one returned by `GeneratorProvider.generate(_:)`.
    public func parse(
        _ events: AsyncThrowingStream<GenerationEvent, Error>,
        snapshot: AccessibilitySnapshot,
        snapshotGeneration: UInt64 = 0
    ) -> AsyncThrowingStream<PlannedStep, Error> {
        let configuration = self.configuration
        return AsyncThrowingStream(bufferingPolicy: .unbounded) { continuation in
            let upstream = Self.forwardThrowing(events)
            let task = Task {
                await Self.consumeThrowing(
                    upstream.stream,
                    snapshot: snapshot,
                    snapshotGeneration: snapshotGeneration,
                    configuration: configuration,
                    continuation: continuation,
                    cancelUpstream: upstream.cancel
                )
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    /// Parses a non-throwing generation stream. Parser-level fatal errors can still be thrown by the output stream.
    public func parse(
        _ events: AsyncStream<GenerationEvent>,
        snapshot: AccessibilitySnapshot,
        snapshotGeneration: UInt64 = 0
    ) -> AsyncThrowingStream<PlannedStep, Error> {
        let configuration = self.configuration
        return AsyncThrowingStream(bufferingPolicy: .unbounded) { continuation in
            let upstream = Self.forwardNonThrowing(events)
            let task = Task {
                await Self.consumeThrowing(
                    upstream.stream,
                    snapshot: snapshot,
                    snapshotGeneration: snapshotGeneration,
                    configuration: configuration,
                    continuation: continuation,
                    cancelUpstream: upstream.cancel
                )
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private static func forwardThrowing(
        _ events: AsyncThrowingStream<GenerationEvent, Error>
    ) -> (stream: AsyncThrowingStream<GenerationEvent, Error>, cancel: @Sendable () -> Void) {
        let (stream, continuation) = AsyncThrowingStream<GenerationEvent, Error>.makeStream(bufferingPolicy: .unbounded)
        let forwarder = Task {
            do {
                for try await event in events {
                    if Task.isCancelled { break }
                    continuation.yield(event)
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        return (stream, { forwarder.cancel() })
    }

    private static func forwardNonThrowing(
        _ events: AsyncStream<GenerationEvent>
    ) -> (stream: AsyncThrowingStream<GenerationEvent, Error>, cancel: @Sendable () -> Void) {
        let (stream, continuation) = AsyncThrowingStream<GenerationEvent, Error>.makeStream(bufferingPolicy: .unbounded)
        let forwarder = Task {
            for await event in events {
                if Task.isCancelled { break }
                continuation.yield(event)
            }
            continuation.finish()
        }
        return (stream, { forwarder.cancel() })
    }

    private static func consumeThrowing(
        _ events: AsyncThrowingStream<GenerationEvent, Error>,
        snapshot: AccessibilitySnapshot,
        snapshotGeneration: UInt64,
        configuration: StreamingPlanParserConfiguration,
        continuation: AsyncThrowingStream<PlannedStep, Error>.Continuation,
        cancelUpstream: @Sendable () -> Void
    ) async {
        defer { cancelUpstream() }
        var core = PlannerStreamCore(
            snapshot: snapshot,
            snapshotGeneration: snapshotGeneration,
            configuration: configuration
        )
        do {
            var stopAfterFinishedEvent = false
            eventLoop: for try await event in events {
                if Task.isCancelled { break eventLoop }

                let batch: PlannerParseBatch
                switch event {
                case let .textDelta(delta):
                    batch = core.append(delta)
                case .finished:
                    batch = core.finish()
                    stopAfterFinishedEvent = true
                }

                yield(batch, to: continuation)
                if let failure = batch.failure {
                    throw failure
                }
                if batch.isTerminal || stopAfterFinishedEvent {
                    break eventLoop
                }
            }

            if !Task.isCancelled && !core.isTerminal && !stopAfterFinishedEvent {
                let finalBatch = core.finish()
                yield(finalBatch, to: continuation)
                if let failure = finalBatch.failure {
                    throw failure
                }
            }
            continuation.finish()
        } catch {
            continuation.finish(throwing: error)
        }
    }

    private static func yield(
        _ batch: PlannerParseBatch,
        to continuation: AsyncThrowingStream<PlannedStep, Error>.Continuation
    ) {
        for step in batch.steps {
            if Task.isCancelled { return }
            continuation.yield(step)
        }
    }
}

struct PlannerParseBatch {
    var steps: [PlannedStep] = []
    var failure: Error?
    var isTerminal = false
}

struct PlannerStreamCore {
    let elementsByID: [ElementID: ScreenElement]
    let screenTextValues: Set<String>
    /// Whether what had the keyboard when the screen was read is a text field.
    private let focusIsTextField: Bool
    private static let textFieldRoles: Set<ElementRole> = [.textField, .textArea, .comboBox]
    /// An earlier step of this answer opened something, so what has the keyboard is no longer the snapshot's.
    private var focusHasMoved = false
    let snapshotGeneration: UInt64
    let configuration: StreamingPlanParserConfiguration
    private var buffer: [UInt8] = []
    private var drainOffset = 0
    private var scanOffset = 0
    private var totalOutputBytes = 0
    private var checkedInitialBOM = false
    private var lineNumber = 0
    private var consecutiveInvalidLines = 0
    /// Physical lines of a quoted text the model broke with raw line breaks (`type "first paragraph`, ``,
    /// `second paragraph"`), held until the quote closes. The field log (5.0 and 5.1, 21/12/2026) had a
    /// ~1,800-character text come back as `[invalid,invalid,invalid,invalid,done]`: nothing was typed, and
    /// the round that wrote it was paid for nothing.
    private var openQuotedLines: [String] = []
    private var openQuotedBytes = 0
    private(set) var isTerminal = false

    init(
        snapshot: AccessibilitySnapshot,
        snapshotGeneration: UInt64,
        configuration: StreamingPlanParserConfiguration
    ) {
        self.snapshotGeneration = snapshotGeneration
        var elementsByID: [ElementID: ScreenElement] = [:]
        elementsByID.reserveCapacity(snapshot.elements.count)
        for element in snapshot.elements {
            elementsByID[element.id] = element
        }
        self.elementsByID = elementsByID
        let focusedRole = snapshot.focusedElement.flatMap { elementsByID[$0]?.role }
        self.focusIsTextField = focusedRole.map(Self.textFieldRoles.contains) ?? false
        var screenTexts = Set<String>()
        if let windowTitle = snapshot.windowTitle {
            screenTexts.insert(Self.normalizedScreenText(windowTitle))
        }
        for element in snapshot.elements {
            for text in [element.title, element.label, element.value, element.placeholder] {
                if let text {
                    screenTexts.insert(Self.normalizedScreenText(text))
                }
            }
        }
        screenTexts.remove("")
        self.screenTextValues = screenTexts
        self.configuration = configuration
    }

    mutating func append(_ text: String) -> PlannerParseBatch {
        guard !isTerminal else { return PlannerParseBatch(isTerminal: true) }
        var batch = PlannerParseBatch()
        var bytes = Array(text.utf8)

        if !checkedInitialBOM {
            guard !bytes.isEmpty else { return batch }
            checkedInitialBOM = true
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
                bytes.removeFirst(3)
            }
        }

        buffer.append(contentsOf: bytes)
        drainAvailableLines(final: false, into: &batch)
        return batch
    }

    mutating func finish() -> PlannerParseBatch {
        guard !isTerminal else { return PlannerParseBatch(isTerminal: true) }
        var batch = PlannerParseBatch()
        drainAvailableLines(final: true, into: &batch)
        guard batch.failure == nil, !batch.isTerminal else { return batch }

        if drainOffset < buffer.count {
            let lineBytes = buffer[drainOffset..<buffer.count]
            scanOffset = buffer.count
            drainOffset = buffer.count
            lineNumber += 1
            if lineNumber > max(1, configuration.maxOutputLines) {
                batch.failure = VersaillesError.invalidInput(
                    "Planner output exceeded the \(max(1, configuration.maxOutputLines)) line limit"
                )
                return batch
            }
            if lineBytes.count > max(1, configuration.maxLineBytes) {
                batch.failure = VersaillesError.invalidInput(
                    "Planner output line \(lineNumber) exceeds the \(max(1, configuration.maxLineBytes)) byte limit"
                )
                return batch
            }
            process(String(decoding: lineBytes, as: UTF8.self), into: &batch)
        }
        // The answer ended with the quote still open: it was no broken text after all. Each held line is read
        // on its own, exactly as before the lines were held, so a `done` or a key after a stray quote still counts.
        if batch.failure == nil, !batch.isTerminal, !openQuotedLines.isEmpty {
            releaseOpenQuotedLines(into: &batch)
        }

        buffer.removeAll(keepingCapacity: false)
        drainOffset = 0
        scanOffset = 0
        return batch
    }

    private mutating func drainAvailableLines(final: Bool, into batch: inout PlannerParseBatch) {
        let lineByteLimit = max(1, configuration.maxLineBytes)
        let outputByteLimit = max(1, configuration.maxOutputBytes)
        let outputLineLimit = max(1, configuration.maxOutputLines)

        while scanOffset < buffer.count {
            if Task.isCancelled { return }
            let byte = buffer[scanOffset]
            guard byte == 0x0A || byte == 0x0D else {
                scanOffset += 1
                totalOutputBytes += 1
                if scanOffset - drainOffset > lineByteLimit {
                    batch.failure = VersaillesError.invalidInput(
                        "Planner output line \(lineNumber + 1) exceeds the \(lineByteLimit) byte limit"
                    )
                    return
                }
                if totalOutputBytes > outputByteLimit {
                    batch.failure = VersaillesError.invalidInput(
                        "Planner output exceeded the \(outputByteLimit) byte limit"
                    )
                    return
                }
                continue
            }

            if byte == 0x0D, scanOffset + 1 == buffer.count, !final {
                break
            }

            let lineEnd = scanOffset
            var nextOffset = scanOffset + 1
            var delimiterBytes = 1
            if byte == 0x0D, nextOffset < buffer.count, buffer[nextOffset] == 0x0A {
                nextOffset += 1
                delimiterBytes = 2
            }

            let lineBytes = buffer[drainOffset..<lineEnd]
            scanOffset = nextOffset
            drainOffset = nextOffset
            totalOutputBytes += delimiterBytes
            if totalOutputBytes > outputByteLimit {
                batch.failure = VersaillesError.invalidInput(
                    "Planner output exceeded the \(outputByteLimit) byte limit"
                )
                return
            }

            lineNumber += 1
            if lineNumber > outputLineLimit {
                batch.failure = VersaillesError.invalidInput(
                    "Planner output exceeded the \(outputLineLimit) line limit"
                )
                return
            }
            process(String(decoding: lineBytes, as: UTF8.self), into: &batch)
            if batch.failure != nil || batch.isTerminal {
                return
            }
        }

        compactBufferIfUseful()
    }

    private mutating func compactBufferIfUseful() {
        guard drainOffset >= 4_096, drainOffset >= buffer.count / 2 else { return }
        buffer.removeFirst(drainOffset)
        scanOffset -= drainOffset
        drainOffset = 0
    }

    private mutating func process(_ rawLine: String, into batch: inout PlannerParseBatch) {
        if !openQuotedLines.isEmpty {
            openQuotedLines.append(rawLine)
            openQuotedBytes += rawLine.utf8.count + 1
            let joined = openQuotedLines.joined(separator: "\n")
            if Self.endsInsideQuotedText(joined) {
                // Same bound as one physical line: past it, the held lines are read one by one as before.
                if openQuotedBytes > max(1, configuration.maxLineBytes) {
                    releaseOpenQuotedLines(into: &batch)
                }
                return
            }
            openQuotedLines.removeAll()
            openQuotedBytes = 0
            processLine(joined.trimmingCharacters(in: .whitespacesAndNewlines), into: &batch)
            return
        }
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.opensQuotedTextAcrossLines(line) {
            openQuotedLines = [line]
            openQuotedBytes = line.utf8.count
            return
        }
        processLine(line, into: &batch)
    }

    /// Reads the held lines one by one, as if they had never been held.
    private mutating func releaseOpenQuotedLines(into batch: inout PlannerParseBatch) {
        let held = openQuotedLines
        openQuotedLines.removeAll()
        openQuotedBytes = 0
        for line in held {
            processLine(line.trimmingCharacters(in: .whitespacesAndNewlines), into: &batch)
            if batch.failure != nil || batch.isTerminal { return }
        }
    }

    /// Commands whose quoted text may hold line breaks: what is written, and what is said.
    private static let multilineTextCommands: Set<String> = ["type", "set-value", "ask", "cannot"]

    /// A `type`, `set-value`, `ask` or `cannot` line whose quoted text is still open at the line's end.
    static func opensQuotedTextAcrossLines(_ line: String) -> Bool {
        guard let command = line.split(maxSplits: 1, whereSeparator: \.isWhitespace).first,
              multilineTextCommands.contains(command.lowercased()) else {
            return false
        }
        return endsInsideQuotedText(line)
    }

    /// Whether a quote opened in `text` is still open at its end (escapes as in the action grammar).
    static func endsInsideQuotedText(_ text: String) -> Bool {
        var inQuotes = false
        var escaping = false
        for character in text {
            if escaping {
                escaping = false
            } else if inQuotes, character == "\\" {
                escaping = true
            } else if character == "\"" {
                inQuotes.toggle()
            }
        }
        return inQuotes || escaping
    }

    private mutating func processLine(_ line: String, into batch: inout PlannerParseBatch) {
        if isIgnoredNoise(line) {
            consecutiveInvalidLines = 0
            return
        }

        switch parseControl(line) {
        case let .valid(control):
            consecutiveInvalidLines = 0
            isTerminal = true
            batch.isTerminal = true
            batch.steps.append(.control(control))
            return
        case let .invalid(reason):
            recordInvalidLine(line, reason: reason, into: &batch)
            return
        case .notControl:
            break
        }

        guard let action = Action(line: line) else {
            recordInvalidLine(line, reason: "not a canonical action line or planner control", into: &batch)
            return
        }

        do {
            try action.validate()
        } catch {
            recordInvalidLine(line, reason: "action validation failed", into: &batch)
            return
        }

        let references = elementReferences(in: action)
        let missing = references.filter { elementsByID[$0] == nil }
        guard missing.isEmpty else {
            let reason = missing.count == 1
                ? "unknown element reference"
                : "unknown element references: \(missing.count)"
            recordInvalidLine(line, reason: reason, into: &batch)
            return
        }
        guard !references.contains(where: { elementsByID[$0]?.isEnabled == false }) else {
            recordInvalidLine(line, reason: "disabled element reference", into: &batch)
            return
        }

        consecutiveInvalidLines = 0
        let provenance = StepProvenance(
            referencedElementIDs: references,
            textFromScreen: payloadMatchesScreenText(in: action),
            snapshotGeneration: snapshotGeneration
        )
        for part in keyByKey(action) ?? [action] {
            let actionStep = ActionStep(id: UUID(), action: part, origin: .planner, provenance: provenance)
            batch.steps.append(.action(actionStep))
        }
        switch action {
        case .openApplication, .activate, .openURL:
            focusHasMoved = true
        default:
            break
        }
    }

    /// A sum typed where there is no text field, as one step per key; `nil` for any other step.
    ///
    /// The executor sends a text as one keyboard event, and a control that is not a text field takes only its
    /// first character: Calculator showed 4 for "47*12=", and the whole result with one event per key
    /// (measured 21/12/2026). Only digits and arithmetic signs are split, so no other text reaches the safety
    /// check in pieces.
    private func keyByKey(_ action: Action) -> [Action]? {
        guard case let .typeText(text, target) = action else { return nil }
        switch target {
        case .none, .focused:
            guard focusHasMoved || !focusIsTextField else { return nil }
        case let .element(id):
            guard let role = elementsByID[id]?.role, !Self.textFieldRoles.contains(role) else { return nil }
        case .point:
            return nil
        }
        let keys: [Character] = text.filter { !$0.isWhitespace }.map {
            switch $0 {
            case "×": "*"
            case "÷": "/"
            case "−": "-"
            default: $0
            }
        }
        guard (2...32).contains(keys.count),
              keys.allSatisfy({ "0123456789+-*/=().,%".contains($0) }),
              keys.contains(where: { "0123456789".contains($0) }),
              keys.contains(where: { "+*/=".contains($0) })
        else { return nil }
        // A named element gets the first key, which leaves the keyboard there for the others.
        return keys.enumerated().map { .typeText(text: String($1), into: $0 == 0 ? target : nil) }
    }

    private mutating func recordInvalidLine(
        _ line: String,
        reason: String,
        into batch: inout PlannerParseBatch
    ) {
        consecutiveInvalidLines += 1
        batch.steps.append(.lineError(PlannerLineError(
            lineNumber: lineNumber,
            reason: reason,
            linePreview: preview(line)
        )))

        let tolerated = max(0, configuration.maxConsecutiveInvalidLines)
        if consecutiveInvalidLines > tolerated {
            batch.failure = VersaillesError.invalidInput(
                "Planner output exceeded \(tolerated) consecutive invalid lines"
            )
        }
    }

    private func isIgnoredNoise(_ line: String) -> Bool {
        line.isEmpty || line.hasPrefix("```") || line.hasPrefix("#") || line.hasPrefix("//")
    }

    private enum ControlParseResult {
        case valid(PlannerControl)
        case invalid(String)
        case notControl
    }

    private func parseControl(_ line: String) -> ControlParseResult {
        let lowered = line.lowercased()
        if lowered == "done" {
            return .valid(.done)
        }
        let keyword: String
        if lowered == "ask" || lowered.hasPrefix("ask ") || lowered.hasPrefix("ask\t") {
            keyword = "ask"
        } else if lowered == "cannot" || lowered.hasPrefix("cannot ") || lowered.hasPrefix("cannot\t") {
            keyword = "cannot"
        } else {
            return .notControl
        }

        var index = line.index(line.startIndex, offsetBy: keyword.count)
        guard index < line.endIndex, line[index].isWhitespace else {
            return .invalid("\(keyword) requires one quoted non-empty text")
        }
        while index < line.endIndex, line[index].isWhitespace {
            index = line.index(after: index)
        }
        guard index < line.endIndex, line[index] == "\"" else {
            return .invalid("\(keyword) requires one quoted non-empty text")
        }
        index = line.index(after: index)

        var question = ""
        var closed = false
        while index < line.endIndex {
            let character = line[index]
            if character == "\"" {
                closed = true
                index = line.index(after: index)
                break
            }
            if character == "\\" {
                index = line.index(after: index)
                guard index < line.endIndex else {
                    return .invalid("\(keyword) has an unfinished escape")
                }
                switch line[index] {
                case "n": question.append("\n")
                case "t": question.append("\t")
                case "r": question.append("\r")
                case "\\": question.append("\\")
                case "\"": question.append("\"")
                default:
                    return .invalid("\(keyword) has an unsupported escape")
                }
                index = line.index(after: index)
            } else {
                question.append(character)
                index = line.index(after: index)
            }
        }

        guard closed else {
            return .invalid("\(keyword) has an unterminated quoted text")
        }
        while index < line.endIndex, line[index].isWhitespace {
            index = line.index(after: index)
        }
        let trimmedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard index == line.endIndex, !trimmedQuestion.isEmpty else {
            return .invalid("\(keyword) requires exactly one quoted non-empty text")
        }
        return .valid(keyword == "ask" ? .ask(trimmedQuestion) : .cannot(trimmedQuestion))
    }

    private func elementReferences(in action: Action) -> [ElementID] {
        func targetElement(_ target: ActionTarget) -> ElementID? {
            guard case let .element(elementID) = target else { return nil }
            return elementID
        }

        let unordered: [ElementID]
        switch action {
        case let .click(target, _, _):
            unordered = targetElement(target).map { [$0] } ?? []
        case let .scroll(target, _, _):
            unordered = targetElement(target).map { [$0] } ?? []
        case let .typeText(_, target):
            if let target, let element = targetElement(target) {
                unordered = [element]
            } else {
                unordered = []
            }
        case let .performElementAction(elementID, _):
            unordered = [elementID]
        case let .setValue(elementID, _):
            unordered = [elementID]
        case .moveMouse, .drag, .press, .openApplication, .openURL, .activate, .wait:
            unordered = []
        }

        var seen = Set<ElementID>()
        return unordered.filter { seen.insert($0).inserted }
    }

    private func payloadMatchesScreenText(in action: Action) -> Bool {
        let payload: String?
        switch action {
        case let .typeText(text, _):
            payload = text
        case let .setValue(_, value):
            payload = value
        default:
            payload = nil
        }
        guard let payload else { return false }
        let normalized = Self.normalizedScreenText(payload)
        return !normalized.isEmpty && screenTextValues.contains(normalized)
    }

    private static func normalizedScreenText(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func preview(_ line: String) -> String {
        let firstToken = line.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? "<empty>"
        let command = Self.previewableCommands.contains(firstToken) ? firstToken : "<unrecognized>"
        return "\(command) (\(line.utf8.count) bytes)"
    }

    private static let previewableCommands: Set<String> = [
        "click",
        "move",
        "drag",
        "scroll",
        "type",
        "press",
        "open",
        "open-url",
        "activate",
        "element-action",
        "set-value",
        "wait",
        "done",
        "ask",
        "cannot",
    ]
}
