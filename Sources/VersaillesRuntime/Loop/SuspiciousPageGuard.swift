import Foundation
import VersaillesCore

/// Which document in front was found carrying instructions aimed at the agent, for `SuspiciousPagePolicy`.
///
/// Fed by every observation the coordinator holds, whatever the route (local grammar, decision, planner) and
/// whatever part of the screen went into a prompt: the verdict comes from the reading of the screen, never from
/// what a model answered. The mark stays while that document is in front, across turns; an observation of
/// another document in front clears it (coming back reads the page again and marks it again).
struct SuspiciousPageGuard {
    /// The document the last observation showed in front.
    private(set) var front: ScreenDocument?
    /// The document in front found suspicious, when there is one.
    private(set) var marked: ScreenDocument?
    /// The signals that marked it (stable identifiers, never page text), for the log.
    private(set) var signals: [String] = []
    /// The score that marked it.
    private(set) var score: Double = 0
    /// Documents whose whole-tree reading (`PageInstructionScanning`) was already taken into account.
    private var fullyRead: Set<ScreenDocument> = []
    private var lastScanned: ScannedObservation?

    /// Reads one observation. Returns true when it marked the document in front.
    @discardableResult
    mutating func observe(_ observation: ObservationUpdate?, policy: SafetyPolicy = .default) -> Bool {
        // An observation with nothing readable (only Versailles' own window, or nothing yet) says nothing
        // about the page under it: the mark stays.
        guard let observation, !observation.snapshot.elements.isEmpty else { return false }
        let document = ScreenDocument(snapshot: observation.snapshot)
        if document != front {
            front = document
            if let marked, marked != document {
                fullyRead.remove(marked)
                self.marked = nil
                signals = []
                score = 0
            }
        }
        let key = ScannedObservation(observation)
        guard key != lastScanned else { return false }
        lastScanned = key
        return mark(document, with: ScreenInstructionDetector.assess(snapshot: observation.snapshot), policy: policy)
    }

    /// Whether the document in front still needs its whole-tree reading before a step acts on it.
    var needsFullReading: ScreenDocument? {
        guard let front, marked != front, !fullyRead.contains(front) else { return nil }
        return front
    }

    /// Takes the whole-tree reading of `document` into account (nil: it could not be read). Returns true when
    /// it marked the document. One that is not whole is asked for again by the next step.
    @discardableResult
    mutating func merge(fullReading: ScreenInstructionAssessment?, isWhole: Bool = true, for document: ScreenDocument,
                        policy: SafetyPolicy = .default) -> Bool {
        if isWhole { fullyRead.insert(document) }
        guard let fullReading, document == front else { return false }
        return mark(document, with: fullReading, policy: policy)
    }

    /// The marked document, when it is the one in front.
    var markedFront: ScreenDocument? {
        guard let marked, marked == front else { return nil }
        return marked
    }

    /// The score of the document in front when it is marked; nil otherwise.
    var markedFrontScore: Double? {
        markedFront == nil ? nil : score
    }

    private mutating func mark(_ document: ScreenDocument, with assessment: ScreenInstructionAssessment,
                               policy: SafetyPolicy) -> Bool {
        guard marked != document,
              SuspiciousScreenTextPolicy.isSuspicious(assessment.probability, policy: policy) else { return false }
        marked = document
        signals = assessment.signals
        score = assessment.probability
        return true
    }
}

/// One observation, so the same screen is never scanned twice.
private struct ScannedObservation: Equatable {
    var generation: UInt64?
    var capturedAt: Date
    var elementCount: Int
    var windowTitle: String?

    init(_ observation: ObservationUpdate) {
        generation = observation.generation.flatMap { $0 == 0 ? nil : $0 }
        capturedAt = observation.snapshot.capturedAt
        elementCount = observation.snapshot.elements.count
        windowTitle = observation.snapshot.windowTitle
    }
}
