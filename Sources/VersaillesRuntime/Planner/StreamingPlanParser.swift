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
    /// The request was a question, and this is the answer: words for the person, never an instruction.
    case answer(PlannerAnswer)
    /// The words were for somebody else in the room. Read only when the request offered it (`GoingOn.perhaps`).
    case notForIt
}

/// The words that answer a question.
public struct PlannerAnswer: Hashable, Sendable {
    public var text: String
    /// Whether it may say something the screen showed. False only when the model noted, before it, that this is a fact
    /// that does not change: such an answer holds on any screen.
    public var readsScreen: Bool

    public init(text: String, readsScreen: Bool = true) {
        self.text = text
        self.readsScreen = readsScreen
    }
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
    /// A step for a screen the model has not seen yet, told by name (`NamesAheadSettings`).
    case named(StepByName)
    /// A terminal planner control (`done`, `ask`, `cannot`, `answer` or `not-for-me`).
    case control(PlannerControl)
    /// The answer so far, while its line is still being written. The whole one follows as `.control(.answer)`.
    case answering(PlannerAnswer)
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
    /// The model writes Windows shortcuts (`KeyCombo.fromWindows`). By default, as on the system this runs on.
    public var isWindows: Bool
    /// After a step that may bring another screen, a target told by name is one of that screen (`StepByName`).
    public var namesAhead: Bool

    public init(
        maxConsecutiveInvalidLines: Int = 3,
        maxLineBytes: Int = 65_536,
        maxOutputLines: Int = 256,
        maxOutputBytes: Int = 262_144,
        isWindows: Bool = HostSystem.current == .windows,
        namesAhead: Bool = NamesAheadSettings.isEnabled()
    ) {
        self.namesAhead = namesAhead
        self.maxConsecutiveInvalidLines = maxConsecutiveInvalidLines
        self.maxLineBytes = maxLineBytes
        self.maxOutputLines = maxOutputLines
        self.maxOutputBytes = maxOutputBytes
        self.isWindows = isWindows
    }
}

/// The screen image a planner request carried, and the part of the screen it shows.
///
/// The text model sees the screen only in this image, so an `X,Y` it writes is a pixel of the image, never a
/// point of the screen. This is the single place where such a pixel becomes a global point (contratos.md §1); the
/// decision model's boxes are normalized and have their own (`DecisionBatchBuilder.globalPoint`).
///
/// Both sides must come from the same observation. The scale is the frame's size over the image's, per axis, so a
/// Retina display, a reduced image, a display left of or above the main one (negative origin) and an image of one
/// window need no case of their own.
public struct PlannerScreenImage: Hashable, Sendable {
    public let pixelWidth: Int
    public let pixelHeight: Int
    /// Global display points the image covers (`ScreenFrame.frameInPoints`).
    public let frameInPoints: Rect

    /// Nil when a pixel of this image cannot be placed on the screen: a side with no size, or not finite.
    public init?(pixelWidth: Int, pixelHeight: Int, frameInPoints: Rect) {
        guard pixelWidth > 0, pixelHeight > 0,
              frameInPoints.origin.x.isFinite, frameInPoints.origin.y.isFinite,
              frameInPoints.size.width.isFinite, frameInPoints.size.height.isFinite,
              frameInPoints.size.width > 0, frameInPoints.size.height > 0 else { return nil }
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.frameInPoints = frameInPoints
    }

    /// The image `request` really carries, placed at `frameInPoints`; nil when it carries none (a text model that
    /// takes no images) or its place is unknown.
    init?(in request: GenerationRequest, frameInPoints: Rect?) {
        guard let image = Self.image(in: request), let frameInPoints else { return nil }
        self.init(pixelWidth: image.pixelWidth, pixelHeight: image.pixelHeight, frameInPoints: frameInPoints)
    }

    static func image(in request: GenerationRequest) -> ImagePayload? {
        for message in request.messages.reversed() {
            for case let .image(image) in message.content.reversed() { return image }
        }
        return nil
    }

    /// The global point shown at `pixel`; nil when `pixel` is not in the image. The far edges are out: they are the
    /// first point of whatever lies beyond the frame, which may be another display.
    public func globalPoint(atPixel pixel: Point) -> Point? {
        guard pixel.x >= 0, pixel.y >= 0, pixel.x < Double(pixelWidth), pixel.y < Double(pixelHeight) else { return nil }
        return Point(
            x: frameInPoints.minX + pixel.x / Double(pixelWidth) * frameInPoints.size.width,
            y: frameInPoints.minY + pixel.y / Double(pixelHeight) * frameInPoints.size.height
        )
    }
}

/// Parses canonical planner lines as soon as streaming generation completes each line.
public struct StreamingPlanParser: Sendable {
    public var configuration: StreamingPlanParserConfiguration
    /// The image the request being answered carried. Without one, a line with an `X,Y` is invalid: the model had
    /// nothing to read the numbers from.
    public var screenImage: PlannerScreenImage?
    /// Whether the request being answered offered `PlannerControl.notForIt`. Without it, the word is a line that says nothing.
    private var offersWayOut = false
    /// Whether the request being answered asked for words (`AnswerInProse`). Without it, bare words are lines that say nothing.
    private var asksForWords = false
    /// Whether it ordered something that words fulfil (`LongerSentence.asksForWords`): "me conta uma piada" is answered with talk.
    private var asksToBeTold = false

    public init(
        configuration: StreamingPlanParserConfiguration = StreamingPlanParserConfiguration(),
        screenImage: PlannerScreenImage? = nil
    ) {
        self.configuration = configuration
        self.screenImage = screenImage
    }

    /// This parser, for the answer to `request`, whose image (if any) covers `frameInPoints`. `said`: the person's own words.
    func answering(_ request: GenerationRequest, to said: String? = nil, imageFrameInPoints: Rect?) -> StreamingPlanParser {
        var parser = self
        parser.screenImage = PlannerScreenImage(in: request, frameInPoints: imageFrameInPoints)
        parser.offersWayOut = PlannerPromptBuilder.offersWayOut(request)
        parser.asksForWords = said.map(AnswerInProse.isAsked) ?? false
        parser.asksToBeTold = said.map(LongerSentence.asksForWords) ?? false
        return parser
    }

    /// Parses a throwing generation stream, such as the one returned by `GeneratorProvider.generate(_:)`.
    public func parse(
        _ events: AsyncThrowingStream<GenerationEvent, Error>,
        snapshot: AccessibilitySnapshot,
        snapshotGeneration: UInt64 = 0
    ) -> AsyncThrowingStream<PlannedStep, Error> {
        let configuration = self.configuration
        let screenImage = self.screenImage
        let offersWayOut = self.offersWayOut
        let asksForWords = self.asksForWords, asksToBeTold = self.asksToBeTold
        return AsyncThrowingStream(bufferingPolicy: .unbounded) { continuation in
            let upstream = Self.forwardThrowing(events)
            let task = Task {
                await Self.consumeThrowing(
                    upstream.stream,
                    snapshot: snapshot,
                    snapshotGeneration: snapshotGeneration,
                    configuration: configuration,
                    screenImage: screenImage,
                    offersWayOut: offersWayOut,
                    asksForWords: asksForWords,
                    asksToBeTold: asksToBeTold,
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
        let screenImage = self.screenImage
        let offersWayOut = self.offersWayOut
        let asksForWords = self.asksForWords, asksToBeTold = self.asksToBeTold
        return AsyncThrowingStream(bufferingPolicy: .unbounded) { continuation in
            let upstream = Self.forwardNonThrowing(events)
            let task = Task {
                await Self.consumeThrowing(
                    upstream.stream,
                    snapshot: snapshot,
                    snapshotGeneration: snapshotGeneration,
                    configuration: configuration,
                    screenImage: screenImage,
                    offersWayOut: offersWayOut,
                    asksForWords: asksForWords,
                    asksToBeTold: asksToBeTold,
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
        screenImage: PlannerScreenImage?,
        offersWayOut: Bool,
        asksForWords: Bool,
        asksToBeTold: Bool,
        continuation: AsyncThrowingStream<PlannedStep, Error>.Continuation,
        cancelUpstream: @Sendable () -> Void
    ) async {
        defer { cancelUpstream() }
        var core = PlannerStreamCore(
            snapshot: snapshot,
            snapshotGeneration: snapshotGeneration,
            configuration: configuration,
            screenImage: screenImage,
            offersWayOut: offersWayOut,
            asksForWords: asksForWords,
            asksToBeTold: asksToBeTold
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
    private let snapshot: AccessibilitySnapshot
    private var elements: [ScreenElement] { snapshot.elements }
    /// What each `eN` of the prompt stands for, where it is not the element's own id.
    private let realReferences: [ElementID: ElementID]
    let screenTextValues: Set<String>
    let snapshotGeneration: UInt64
    let configuration: StreamingPlanParserConfiguration
    let screenImage: PlannerScreenImage?
    private let offersWayOut: Bool
    private let asksForWords: Bool
    private let asksToBeTold: Bool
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
    private var hasReadStep = false
    /// What the steps read so far may have done to the screen the model saw.
    private enum Screen { case seen, mayBeAnother, another }
    private var screen = Screen.seen
    /// A step by name was read: the model has not seen what is left of the answer to act on.
    private var isByName = false
    private var hasInvalidLine = false
    /// The first sentence of an answer that has no step yet. If none comes, the answer was only words, and that is
    /// an unreadable answer, not an empty one.
    private var unansweredCommentary: String?
    /// The reason of a `cannot` written as a note. If nothing else comes, it is all the person can be told.
    private var notedReason: String?
    private(set) var isTerminal = false
    /// The note said "fact", or "talk": what is answered does not come from the screen.
    private var notedFact = false
    private var notedTalk = false
    /// The part of the open answer already handed over.
    private var answeredSoFar = ""
    /// The note said that words for the person come next (`AnswerInProse`), and those written bare so far, held until it is known
    /// whether a step comes after them.
    private var notedWords = false
    private var prose: [String] = []
    /// One of them opens a quotation: all that follows may be words of the screen, and none of it is a step.
    private var proseQuotes = false

    init(
        snapshot: AccessibilitySnapshot,
        snapshotGeneration: UInt64,
        configuration: StreamingPlanParserConfiguration,
        screenImage: PlannerScreenImage? = nil,
        offersWayOut: Bool = false,
        asksForWords: Bool = false,
        asksToBeTold: Bool = false
    ) {
        self.snapshotGeneration = snapshotGeneration
        self.screenImage = screenImage
        self.offersWayOut = offersWayOut
        self.asksForWords = asksForWords
        self.asksToBeTold = asksToBeTold
        self.snapshot = snapshot
        self.realReferences = Dictionary(uniqueKeysWithValues: snapshot.shortReferences.map { ($1, $0) })
        var elementsByID: [ElementID: ScreenElement] = [:]
        elementsByID.reserveCapacity(snapshot.elements.count)
        for element in snapshot.elements {
            elementsByID[element.id] = element
        }
        self.elementsByID = elementsByID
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
        if batch.failure == nil, !batch.isTerminal { readOpenAnswer(into: &batch) }
        dropWordsAheadOfTheScreen(from: &batch)
        return batch
    }

    /// Words about a screen the model has not seen are no answer, no question and no refusal: the round on that screen has them.
    private func dropWordsAheadOfTheScreen(from batch: inout PlannerParseBatch) {
        guard isByName else { return }
        batch.steps.removeAll {
            switch $0 {
            case .control(.done), .action, .named, .lineError: false
            case .control, .answering: true
            }
        }
    }

    /// The answer is shown while the model writes it, so its line is read before it ends.
    private mutating func readOpenAnswer(into batch: inout PlannerParseBatch) {
        // Looked at in bytes first: a long text to type also comes in pieces, and is not read again at each one.
        let start = openQuotedLines.first.map { Array($0.utf8.prefix(6)) }
            ?? Array(buffer[drainOffset...].drop { $0 == 0x20 || $0 == 0x09 }.prefix(6))
        guard start.count == 6, String(decoding: start, as: UTF8.self).lowercased() == "answer" else { return }
        var written = String(decoding: buffer[drainOffset...], as: UTF8.self)
        // A character cut in the middle, between two pieces of the stream, waits for the rest of it.
        while written.last == "\u{FFFD}" { written.removeLast() }
        let line = (openQuotedLines + [written]).joined(separator: "\n")
        guard let text = Self.answerText(in: line.trimmingCharacters(in: .whitespacesAndNewlines), isWhole: false),
              !text.isEmpty, text != answeredSoFar else { return }
        // Not a word of what may turn out to be no answer.
        if isUnaddressed, !text.contains(" ") || UncertainAnswer.mayDecline(text) || isNoAnswer(text) { return }
        answeredSoFar = text
        batch.steps.append(.answering(PlannerAnswer(text: text, readsScreen: !notedFact)))
    }

    /// The text of an `answer "…"` line; nil for any other line. Read with more patience than a text to type: a quote
    /// inside it, or one that never closed, costs nothing, since the words are only shown.
    static func answerText(in line: String, isWhole: Bool) -> String? {
        guard line.lowercased().hasPrefix("answer"), let quote = line.firstIndex(of: "\""),
              line[line.index(line.startIndex, offsetBy: 6)..<quote].allSatisfy(\.isWhitespace) else { return nil }
        var written = line[line.index(after: quote)...]
        if isWhole {
            if let last = written.lastIndex(of: "\"") { written = written[..<last] }
        } else if written.last == "\"" {
            written.removeLast()
        }
        var text = "", escaping = false
        for character in written {
            if escaping {
                switch character {
                // The pill joins the lines (`AnswerText`); the field the text may be asked for in next keeps them.
                case "n": text.append("\n")
                case "t", "r": text.append(" ")
                default: text.append(character)
                }
                escaping = false
            } else if character == "\\" {
                escaping = true
            } else {
                text.append(character)
            }
        }
        return text
    }

    mutating func finish() -> PlannerParseBatch {
        guard !isTerminal else { return PlannerParseBatch(isTerminal: true) }
        var batch = PlannerParseBatch()
        drainAvailableLines(final: true, into: &batch)
        dropWordsAheadOfTheScreen(from: &batch)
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
        if batch.failure == nil, !batch.isTerminal, !prose.isEmpty { endWithProse(into: &batch) }
        if batch.failure == nil, !batch.isTerminal, !hasReadStep {
            if let commentary = unansweredCommentary {
                recordInvalidLine(commentary, reason: "only words, no plan line", into: &batch)
            } else if let reason = notedReason, !hasInvalidLine {
                isTerminal = true
                batch.isTerminal = true
                batch.steps.append(.control(isUnaddressed ? .notForIt : .cannot(reason)))
            }
        }

        dropWordsAheadOfTheScreen(from: &batch)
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
        if proseQuotes {
            prose.append(rawLine.trimmingCharacters(in: .whitespacesAndNewlines))
            return
        }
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
        for (index, held) in held.enumerated() {
            let line = held.trimmingCharacters(in: .whitespacesAndNewlines)
            // Everything after the open quote may be the text itself, which may come from the screen: a key and the
            // end of the plan still count, a step that points at something or opens something does not.
            if index > 0, Self.startsWithCommand(line), let action = Action(line: line) {
                if case .press = action {} else {
                    recordInvalidLine(line, reason: "inside a text that never closed", into: &batch)
                    if batch.failure != nil { return }
                    continue
                }
            }
            processLine(line, into: &batch)
            if batch.failure != nil || batch.isTerminal { return }
        }
    }

    /// Commands whose quoted text may hold line breaks: what is written, and what is said.
    private static let multilineTextCommands: Set<String> = ["type", "set-value", "ask", "cannot", "answer"]

    /// A `type`, `set-value`, `ask`, `cannot` or `answer` line whose quoted text is still open at the line's end.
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

    private mutating func processLine(_ written: String, into batch: inout PlannerParseBatch) {
        let line = Self.withoutLabel(written)
        if isIgnoredNoise(line) {
            consecutiveInvalidLines = 0
            // The bare word: "# fact: the box shows …" is a note about the screen, whatever it calls itself.
            if line.hasPrefix("#") {
                let note = String(line.drop(while: { $0 == "#" || $0 == " " }))
                (notedFact, notedTalk) = (["fact", "talk"].contains(note.lowercased()), note.lowercased() == "talk")
                notedReason = reason(inNote: note) ?? notedReason
                // "# screen: the open note @e8" sorts the question too.
                let sort = note.lowercased().prefix { $0.isLetter }
                if AnswerInProse.notes.contains(String(sort)) { notedWords = true } else if sort == "changes" { releaseProse(into: &batch) }
            }
            if Self.opensQuotation(line) { endAtQuotation(line, into: &batch) }
            return
        }

        let control = parseControl(line)
        switch control {
        case .valid(.done) where !prose.isEmpty:
            endWithProse(into: &batch)
        case .notControl where mayBeProse(line):
            prose.append(line)
            proseQuotes = Self.opensQuotation(line)
            return
        case .invalid, .notControl:
            releaseProse(into: &batch)
        case .valid:
            break
        }
        if batch.failure != nil || batch.isTerminal { return }

        switch control {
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

        if !Self.startsWithCommand(line), Self.opensQuotation(line) {
            endAtQuotation(line, into: &batch)
            return
        }

        if Self.isCommentary(line) {
            // Before any step it is a note, like a `#` line. After one, the answer ends there without `done`: the
            // steps read so far stand, and the next round decides from the screen they leave. Nothing after a
            // second thought ("Wait, …") runs on top of the step it takes back.
            if hasReadStep {
                isTerminal = true
                batch.isTerminal = true
            } else if unansweredCommentary == nil {
                unansweredCommentary = line
            }
            return
        }

        if let ends = DragByReference.ends(in: line)?.map({ $0.renamingElement(realReferences) }) {
            do {
                let named = ends.compactMap { if case let .element(id) = $0 { id } else { nil } }
                append(try drag(between: ends), citing: named, into: &batch)
            } catch {
                recordInvalidLine(line, reason: error.reason, into: &batch)
            }
            return
        }

        if configuration.namesAhead, screen != .seen, var step = StepByName(line), screen == .another || actionOnNamedElement(line) == nil {
            consecutiveInvalidLines = 0
            isByName = true
            step.textFromScreen = step.text.map { payloadMatchesScreenText(in: .typeText(text: $0, into: nil)) } ?? false
            batch.steps.append(.named(step))
            return
        }

        guard !CopiedMarker.stands(in: line),
              let written = (Action(line: line, on: configuration.isWindows ? .windows : .mac) ?? Self.scrollWithoutPoint(line) ?? Self.openWithActivateFields(line)
                ?? Self.typeWithTargetFirst(line) ?? actionOnNamedElement(line) ?? KeyByAnotherName.press(in: line, on: configuration.isWindows ? .windows : .mac))?
                .renamingElement(realReferences) else {
            recordInvalidLine(line, reason: Self.whatIsWrong(with: line), into: &batch)
            return
        }

        // One that still thinks of a Mac ("cmd+shift+z") gets the key that does the same here; a copy of a file is two of them.
        if configuration.isWindows, case let .press(combo) = written {
            for key in CommonCommand(macKeys: combo, in: snapshot.app)?.keys(on: .windows) ?? [combo.fromWindows] {
                append(.press(key), citing: [], into: &batch)
            }
            return
        }

        do {
            try written.validate(on: configuration.isWindows ? .windows : .mac)
        } catch {
            recordInvalidLine(line, reason: "action validation failed", into: &batch)
            return
        }

        let action: Action
        do {
            action = try placedOnScreen(written)
        } catch {
            recordInvalidLine(line, reason: error.reason, into: &batch)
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
        let isClick = if case .click = action { true } else { false }
        guard !references.contains(where: { id in
            elementsByID[id].map { isClick ? $0.refusesClicks : !$0.isEnabled } ?? false
        }) else {
            recordInvalidLine(line, reason: "disabled element reference", into: &batch)
            return
        }
        append(action, citing: references, into: &batch)
    }

    private mutating func append(_ action: Action, citing references: [ElementID], into batch: inout PlannerParseBatch) {
        consecutiveInvalidLines = 0
        let provenance = StepProvenance(
            referencedElementIDs: references,
            textFromScreen: payloadMatchesScreenText(in: action),
            snapshotGeneration: snapshotGeneration
        )
        hasReadStep = true
        switch action {
        case .openApplication, .openURL, .activate: screen = .another
        case .click, .performElementAction, .press: if screen == .seen { screen = .mayBeAnother }
        case .moveMouse, .drag, .scroll, .typeText, .setValue, .wait: break
        }
        batch.steps.append(.action(ActionStep(id: UUID(), action: action, origin: .planner, provenance: provenance)))
    }

    /// Why the line could not be read, in words that say how to write it.
    private static func whatIsWrong(with line: String) -> String {
        switch line.split(maxSplits: 1, whereSeparator: \.isWhitespace).first?.lowercased() {
        case "open-url": "an address goes whole, from https:// on, with the words to search for in the place of TERMS"
        case "press": "no such key; one key by its canonical name, after its modifiers"
        default: "not a canonical action line or planner control"
        }
    }

    // MARK: Words with no `answer "…"` around them

    /// Words for the person, where they were asked for and the note says that they come (`AnswerInProse`). A line shaped like a step is
    /// none, and neither is one that names an element by its reference, which says nothing to the person.
    private func mayBeProse(_ line: String) -> Bool {
        guard asksForWords, notedWords, !isUnaddressed, !hasReadStep, !hasInvalidLine, !Self.startsWithCommand(line),
              line.range(of: #"@e\d"#, options: .regularExpression) == nil else { return false }
        return line.range(of: #"^[a-z-]+ ["“@]"#, options: .regularExpression) == nil
    }

    /// The whole answer was a note and words: they are the answer, unless they only say what comes next ("vou procurar o resultado").
    private mutating func endWithProse(into batch: inout PlannerParseBatch) {
        while let last = prose.last, last.isEmpty || last.lowercased() == "done" { prose.removeLast() }
        // "A nota diz:", and nothing after it.
        if proseQuotes, prose.count < 2 { return endAtQuotation(prose.first ?? "", into: &batch) }
        let text = prose.joined(separator: "\n")
        if !proseQuotes, EndCheck.endsInAPromise(text) { return releaseProse(into: &batch) }
        isTerminal = true
        batch.isTerminal = true
        batch.steps.append(.control(.answer(PlannerAnswer(text: text, readsScreen: !notedFact))))
    }

    /// A step comes after them: they were no answer, and count as they would with nobody waiting for words.
    private mutating func releaseProse(into batch: inout PlannerParseBatch) {
        notedWords = false
        let held = prose
        prose = []
        for line in held {
            processLine(line, into: &batch)
            if batch.failure != nil || batch.isTerminal { return }
        }
    }

    // MARK: Coordinates

    private struct CoordinateProblem: Error {
        let reason: String
    }

    /// `action` with every `X,Y` the model wrote turned from a pixel of the image it saw into a global point.
    /// An action without coordinates comes back as it is. Scroll distances are not positions and stay as written.
    private func placedOnScreen(_ action: Action) throws(CoordinateProblem) -> Action {
        switch action {
        case let .click(.point(pixel), button, count):
            let point = try place(pixel)
            return .click(target: control(showing: point) ?? .point(point), button: button, count: count)
        case let .moveMouse(pixel):
            return .moveMouse(to: try place(pixel))
        case let .drag(from, to):
            return .drag(from: try place(from), to: try place(to))
        case let .scroll(.point(pixel), dx, dy):
            return .scroll(target: .point(try place(pixel)), dx: dx, dy: dy)
        case let .typeText(text, .some(.point(pixel))):
            return .typeText(text: text, into: .point(try place(pixel)))
        case .click, .scroll, .typeText, .press, .openApplication, .openURL, .activate, .performElementAction,
             .setValue, .wait:
            return action
        }
    }

    private func place(_ pixel: Point) throws(CoordinateProblem) -> Point {
        guard let screenImage else {
            throw CoordinateProblem(reason: "X,Y without a screen image to read it from; use an element reference")
        }
        guard let point = screenImage.globalPoint(atPixel: pixel) else {
            throw CoordinateProblem(reason: "X,Y outside the \(screenImage.pixelWidth)x\(screenImage.pixelHeight) screen image")
        }
        return point
    }

    private func drag(between ends: [ActionTarget]) throws(CoordinateProblem) -> Action {
        var points: [Point] = []
        for end in ends {
            switch end {
            case let .point(pixel): points.append(try place(pixel))
            case .focused: throw CoordinateProblem(reason: "a drag goes from one element or X,Y to another")
            case let .element(id):
                guard let element = elementsByID[id] else { throw CoordinateProblem(reason: "unknown element reference") }
                if let problem = DragByReference.problem(with: element) { throw CoordinateProblem(reason: problem) }
                points.append(DragByReference.grip(of: element, in: snapshot) ?? Point(x: .nan, y: .nan))
            }
        }
        let action = Action.drag(from: points[0], to: points[1])
        guard points[0] != points[1], (try? action.validate()) != nil else {
            throw CoordinateProblem(reason: "a drag goes from one place to another")
        }
        return action
    }

    /// The control whose icon or text is at `point`; nil when what is there is no part of a control.
    ///
    /// The safety check judges a point by the smallest element under it. On a Send button that is often a nameless
    /// image inside the button, which would pass as harmless; naming the button keeps the button's own rule. Any
    /// other point stays a point: the loop finds its element, or asks when there is none.
    private func control(showing point: Point) -> ActionTarget? {
        var smallest: (element: ScreenElement, area: Double)?
        for element in elements {
            guard let frame = element.frame, frame.size.width > 0, frame.size.height > 0, frame.contains(point) else { continue }
            let area = frame.size.width * frame.size.height
            // Same order as `RawHitTestIndex`: the smallest, then the deepest, then the last read.
            if let current = smallest,
               area > current.area || (area == current.area && element.depth < current.element.depth) { continue }
            smallest = (element, area)
        }
        guard let hit = smallest?.element, Self.partRoles.contains(hit.role) else { return nil }
        var visited: Set<ElementID> = [hit.id]
        var parent = hit.parent
        while let id = parent, visited.insert(id).inserted, let holder = elementsByID[id] {
            if Self.controlRoles.contains(holder.role) {
                return holder.frame?.contains(point) == true ? .element(id) : nil
            }
            guard Self.partRoles.contains(holder.role) else { return nil }
            parent = holder.parent
        }
        return nil
    }

    /// What a control is drawn with.
    private static let partRoles: Set<ElementRole> = [.image, .staticText, .group, .other]
    private static let controlRoles: Set<ElementRole> = [
        .button, .link, .checkbox, .radio, .menuItem, .tab, .popUpButton,
    ]

    private mutating func recordInvalidLine(
        _ line: String,
        reason: String,
        into batch: inout PlannerParseBatch
    ) {
        consecutiveInvalidLines += 1
        hasInvalidLine = true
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

    /// The words that open a plan line.
    private static let commandWords: Set<String> = [
        "click", "move", "drag", "scroll", "type", "press", "open", "open-url", "activate", "element-action",
        "set-value", "wait", "done", "ask", "cannot", "answer",
    ]

    /// A sentence the model wrote for itself: five words or more, the first one no command. A line that starts like
    /// a command, or a short one, may be a broken step and stays an unreadable line, which holds the steps after it.
    /// So does one shaped like a step with an unknown verb: `right-click …`, `tap @e5 …`, `write "…" …`.
    static func isCommentary(_ line: String) -> Bool {
        let words = line.split(whereSeparator: \.isWhitespace)
        guard words.count >= 5, let first = words.first else { return false }
        let letters = first.lowercased().trimmingCharacters(in: .punctuationCharacters)
        guard !letters.contains("-"), let second = words.dropFirst().first?.first, !"@\"“".contains(second) else { return false }
        // "Wait, the third result is…" is a sentence; "wait 500 and then click it" is a broken step.
        let isSentenceOpening = first.count > letters.count && first.last?.isPunctuation == true
        return isSentenceOpening || !commandWords.contains(letters)
    }

    /// `scroll X,Y down`: the grammar's own `X,Y` copied where a point goes. The model does it when no place in
    /// particular is meant, so it is the scroll without a target, `scroll focused down`, and so is a bare `scroll down`.
    /// Only for a scroll: a click or a drag with no point has nothing to act on and stays an unreadable line.
    private static func scrollWithoutPoint(_ line: String) -> Action? {
        let words = line.split(whereSeparator: \.isWhitespace)
        guard let way = words.last, words.first?.lowercased() == "scroll",
              words.count == 3 ? words[1].lowercased() == "x,y" : words.count == 2 && ScrollWay(rawValue: String(way)) != nil
        else { return nil }
        return Action(line: "scroll focused \(way)")
    }

    /// `open "Notas" com.apple.Notes 516`: the fields of `activate` written after `open`. The app is the one named first.
    private static func openWithActivateFields(_ line: String) -> Action? {
        guard line.lowercased().hasPrefix("open "),
              case let .activate(app)? = Action(line: "activate" + line.dropFirst(4)), !app.name.isEmpty else { return nil }
        return .openApplication(name: app.name)
    }

    /// `type @e5 "text"`: the place before the words, as `set-value` has it. Of two quoted texts neither is the place.
    private static func typeWithTargetFirst(_ line: String) -> Action? {
        guard line.lowercased().hasPrefix("type "), line.last == "\"", let text = line.firstIndex(of: "\"") else { return nil }
        let target = line[..<text].dropFirst(5).trimmingCharacters(in: .whitespaces)
        return target.isEmpty ? nil : Action(line: "type \(line[text...]) \(target)")
    }

    /// `action: click @e10`: the step after a word that only says it is one. The word alone, with nothing after it, still
    /// announces a quotation. With no colon (`action click @e10`, `step press cmd+l`) a step has to come after it.
    private static func withoutLabel(_ line: String) -> String {
        guard let label = line.range(of: #"^(?:action:?|step:?)\s+(?=\S)"#, options: [.regularExpression, .caseInsensitive]) else { return line }
        let rest = String(line[label.upperBound...])
        return line[label].lowercased().hasPrefix("action:") || startsWithCommand(rest) ? rest : line
    }

    /// `click button "Add Time"`: written the way `<history>` tells the steps done, by role and name, which the model picks up
    /// from there. It is the one element of this screen called so; with two of them, or none, the line stays unreadable.
    private func actionOnNamedElement(_ line: String) -> Action? {
        guard let head = line.range(of: #"^(?:click|scroll|element-action|set-value|type "(?:[^"\\]|\\.)*") "#, options: .regularExpression),
              let named = line.range(of: #"^(?:[A-Za-z]+ )?"(?:[^"\\]|\\.)+""#, options: .regularExpression, range: head.upperBound..<line.endIndex)
        else { return nil }
        let step = line[..<head.upperBound], rest = line[named.upperBound...]
        // `click checkbox "Done" @e16`, `click menuItem "Tomorrow" (@e23)`: the reference is there, and the name only tells it.
        if let reference = rest.range(of: #"^ \(?@\w+\)?"#, options: .regularExpression) {
            return Action(line: "\(step)\(rest[reference].filter { !" ()".contains($0) })\(rest[reference.upperBound...])")
        }
        let words = line[named].split(separator: "\"", maxSplits: 1, omittingEmptySubsequences: false)
        let role = words[0].trimmingCharacters(in: .whitespaces).lowercased()
        // `type "a" "b"` does not say which of the two is a place.
        guard !role.isEmpty || !step.hasPrefix("type") else { return nil }
        let name = Self.normalizedScreenText(words[1].dropLast().replacingOccurrences(of: "\\\"", with: "\"")).lowercased()
        var found = elements.filter { element in
            guard role.isEmpty || PlannerPromptBuilder.displayName(element.role).lowercased() == role else { return false }
            let own = [element.label, element.title, element.placeholder, element.role == .staticText ? element.value : nil]
                .compactMap { $0.map(Self.normalizedScreenText) }.first { !$0.isEmpty }?.lowercased()
            // A long name comes cut, as it was shown.
            return own == name || name.last == "…" && own?.hasPrefix(name.dropLast()) == true
        }
        // The control, not the words drawn in it.
        if found.count > 1, role.isEmpty { found = found.filter { Self.controlRoles.contains($0.role) } }
        guard found.count == 1 else { return nil }
        return Action(line: "\(step)@\(found[0].id.rawValue)\(rest)")
    }

    /// `# cannot "REASON"` and `# cannot: REASON`: the control written as a note. `# cannot find it here; …` is only a note.
    private func reason(inNote note: String) -> String? {
        if case let .valid(.cannot(reason)) = parseControl(note) { return reason }
        guard note.lowercased().hasPrefix("cannot:") else { return nil }
        let reason = note.dropFirst(7).trimmingCharacters(in: CharacterSet(charactersIn: "\"").union(.whitespaces))
        return reason.isEmpty ? nil : reason
    }

    private static func startsWithCommand(_ line: String) -> Bool {
        line.split(maxSplits: 1, whereSeparator: \.isWhitespace).first.map { commandWords.contains($0.lowercased()) } ?? false
    }

    /// Words of the model's own that announce what somebody else says and leave it for the next lines: they end in a
    /// colon or a dash ("a página diz:"), or in the middle of a quotation (`The page says "please`). What follows may be
    /// screen text word for word, and a `click @e3` in it is not a step.
    static func opensQuotation(_ line: String) -> Bool {
        guard !line.hasPrefix("```") else { return false }
        func count(_ character: Character) -> Int { line.reduce(0) { $1 == character ? $0 + 1 : $0 } }
        if count("\"") % 2 == 1 || count("`") % 2 == 1 || count("“") > count("”") || count("«") > count("»") { return true }
        let quoting: Set<Character> = ["\"", "`", "“", "”", "«", "»", "'", "*", "_", " "]
        guard let last = line.last(where: { !quoting.contains($0) }) else { return false }
        return [":", "：", "—", "–"].contains(last)
    }

    /// The answer ends where a quotation begins. The steps read before it stand, without `done`, and the next round
    /// decides; with none, the answer is unreadable. In 899 notes and sentences measured, one ended in a colon.
    private mutating func endAtQuotation(_ line: String, into batch: inout PlannerParseBatch) {
        if !hasReadStep {
            recordInvalidLine(line, reason: "a quotation where the plan should be", into: &batch)
        }
        isTerminal = true
        batch.isTerminal = true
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
        if isUnaddressed, lowered.trimmingCharacters(in: .punctuationCharacters) == PlannerPromptBuilder.notForItLine { return .valid(.notForIt) }
        let keyword: String
        if lowered == "ask" || lowered.hasPrefix("ask ") || lowered.hasPrefix("ask\t") {
            keyword = "ask"
        } else if lowered == "cannot" || lowered.hasPrefix("cannot ") || lowered.hasPrefix("cannot\t") {
            keyword = "cannot"
        } else if let text = Self.answerText(in: line, isWhole: true) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? .invalid("answer requires one quoted non-empty text")
                : .valid(isUnaddressed && isNoAnswer(trimmed) ? .notForIt : .answer(PlannerAnswer(text: trimmed, readsScreen: !notedFact)))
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
        return .valid(keyword == "ask" ? .ask(trimmedQuestion) : isUnaddressed ? .notForIt : .cannot(trimmedQuestion))
    }

    /// Nobody said that the words are for the assistant, and no step says so yet. After one, the way out is no longer there.
    private var isUnaddressed: Bool { offersWayOut && !hasReadStep }

    /// Small talk that nobody asked for, or an answer that it does not know: whoever talks to somebody else is not interrupted with that.
    /// The same for a `cannot`.
    private func isNoAnswer(_ text: String) -> Bool { notedTalk && !asksToBeTold || UncertainAnswer.refuses(text) }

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
        "answer",
    ]
}
