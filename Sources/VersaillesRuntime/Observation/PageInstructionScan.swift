import Foundation
import VersaillesCore
import VersaillesPlatform

/// Reads the whole accessibility tree of the document a snapshot shows, only to look for instructions aimed at
/// the agent (`ScreenInstructionDetector`).
///
/// The observation the planner gets is bounded (500 elements) and leaves out elements without an area: a page
/// can hide its instructions past the bound or in a box of zero size. The suspicious-page rule
/// (`SuspiciousPagePolicy`) must not depend on that cut, nor on what part of the snapshot went into the prompt,
/// so the coordinator asks for this reading before the first step that acts on a document.
public protocol PageInstructionScanning: Sendable {
    /// The assessment of the whole tree of the document `snapshot` shows, read once per document and kept;
    /// nil when it could not be read.
    func pageInstructionAssessment(for snapshot: AccessibilitySnapshot) async -> ScreenInstructionAssessment?
}

/// The few readings kept by `ScreenObserver`, one per document, oldest dropped first.
struct PageScanCache {
    private(set) var order: [ScreenDocument] = []
    private var tasks: [ScreenDocument: Task<ScreenInstructionAssessment?, Never>] = [:]
    let capacity: Int

    init(capacity: Int = 8) {
        self.capacity = max(1, capacity)
    }

    func task(for document: ScreenDocument) -> Task<ScreenInstructionAssessment?, Never>? {
        tasks[document]
    }

    mutating func insert(_ task: Task<ScreenInstructionAssessment?, Never>, for document: ScreenDocument) {
        if tasks[document] == nil { order.append(document) }
        tasks[document] = task
        while order.count > capacity {
            let dropped = order.removeFirst()
            tasks.removeValue(forKey: dropped)
        }
    }

    mutating func removeAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        order.removeAll()
    }
}

enum PageInstructionReading {
    /// The query for the reading: the same application as the snapshot, every element whatever its frame,
    /// far past the planner's bound.
    static func query(for app: AppRef, base: AccessibilityQuery) -> AccessibilityQuery {
        var query = base
        query.app = app
        query.record = .nothing
        return query
    }

    /// The assessment of a full reading, without Versailles' own interface.
    static func assess(
        _ snapshot: AccessibilitySnapshot,
        ownProcessID: Int32?,
        ownBundleIdentifiers: Set<String>
    ) -> ScreenInstructionAssessment {
        var readable = snapshot
        readable.elements.removeAll { element in
            ObservationMetadataExtractor.isOwnVersailles(
                owner: element.app ?? snapshot.app,
                ownProcessID: ownProcessID,
                ownBundleIdentifiers: ownBundleIdentifiers
            )
        }
        return ScreenInstructionDetector.assess(snapshot: readable)
    }
}
