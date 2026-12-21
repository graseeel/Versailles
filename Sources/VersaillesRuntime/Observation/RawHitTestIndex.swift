import Foundation
import VersaillesCore

/// Compact, value-free hit-test index built once from the raw unfiltered accessibility snapshot.
///
/// Storing only geometry and gate facts makes it structurally impossible for `hitTest(_:)` to leak
/// element values. Queries run in a single zero-allocation linear scan over elements with finite,
/// strictly positive frames, using the snapshot's global-point coordinates and `Rect.contains(_:)`
/// (inclusive bounds).
struct RawHitTestIndex: Sendable {
    private struct Entry: Sendable {
        let id: ElementID
        let frame: Rect
        let area: Double
        let depth: Int
        let owner: AppRef
        let isOwnVersaillesUI: Bool
        let isSecure: Bool
        let role: ElementRole
        let rawRole: String
        let subrole: String?
    }

    let generation: UInt64
    private let entries: [Entry]

    init(
        snapshot: AccessibilitySnapshot,
        generation: UInt64,
        valueClassification: ObservationValueClassification,
        ownProcessID: Int32?,
        ownBundleIdentifiers: Set<String>
    ) {
        self.generation = generation
        let elements = snapshot.elements
        let count = elements.count
        guard count > 0 else {
            self.entries = []
            return
        }

        var indexByID: [ElementID: Int] = [:]
        indexByID.reserveCapacity(count)
        for index in 0..<count {
            indexByID[elements[index].id] = index
        }

        var parentIndices = [Int](repeating: -1, count: count)
        for index in 0..<count {
            if let parentID = elements[index].parent, let parentIdx = indexByID[parentID] {
                parentIndices[index] = parentIdx
            }
        }

        // Memoized iterative parent-chain resolution (O(N) total, cycle-safe) for both effective
        // depth and inherited owner. Descendants of an own-Versailles node with `app == nil`
        // inherit the own-Versailles owner, matching `plannerFacingSnapshot` pruning semantics.
        var resolved = [UInt8](repeating: 0, count: count) // 0 = unvisited, 1 = visiting, 2 = done
        var effectiveDepths = [Int](repeating: 0, count: count)
        var effectiveOwners = [AppRef](repeating: snapshot.app, count: count)

        for start in 0..<count where resolved[start] == 0 {
            var path: [Int] = []
            var cursor = start
            while cursor >= 0 && resolved[cursor] == 0 {
                resolved[cursor] = 1
                path.append(cursor)
                cursor = parentIndices[cursor]
            }

            for index in path.reversed() {
                let element = elements[index]
                let parentIdx = parentIndices[index]
                let hasResolvedParent = parentIdx >= 0 && resolved[parentIdx] == 2

                let baseDepth = max(0, element.depth)
                if hasResolvedParent {
                    effectiveDepths[index] = max(baseDepth, effectiveDepths[parentIdx] + 1)
                } else {
                    effectiveDepths[index] = baseDepth
                }

                if let explicitOwner = element.app {
                    effectiveOwners[index] = explicitOwner
                } else if hasResolvedParent {
                    effectiveOwners[index] = effectiveOwners[parentIdx]
                } else {
                    effectiveOwners[index] = snapshot.app
                }

                resolved[index] = 2
            }
        }

        var built: [Entry] = []
        built.reserveCapacity(count)
        for index in 0..<count {
            let element = elements[index]
            guard let frame = element.frame, Self.isValidFrame(frame) else { continue }
            let owner = effectiveOwners[index]
            let isOwn = ObservationMetadataExtractor.isOwnVersailles(
                owner: owner,
                ownProcessID: ownProcessID,
                ownBundleIdentifiers: ownBundleIdentifiers
            )
            // Secure, not merely hidden: an unlabeled body keeps its value hidden but is no password field.
            let isSecure = valueClassification.secureElementIDs.contains(element.id)
            built.append(
                Entry(
                    id: element.id,
                    frame: frame,
                    area: frame.size.width * frame.size.height,
                    depth: effectiveDepths[index],
                    owner: owner,
                    isOwnVersaillesUI: isOwn,
                    isSecure: isSecure,
                    role: element.role,
                    rawRole: element.rawRole,
                    subrole: element.subrole
                )
            )
        }
        self.entries = built
    }

    /// Returns the innermost element under `point`, or `nil` when none matches.
    func hitTest(_ point: Point) -> ObservedHit? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        var best: Entry?
        for entry in entries {
            guard entry.frame.contains(point) else { continue }
            if let current = best {
                if Self.isBetter(entry, than: current) {
                    best = entry
                }
            } else {
                best = entry
            }
        }
        guard let hit = best else { return nil }
        return ObservedHit(
            id: hit.id,
            owner: hit.owner,
            isOwnVersaillesUI: hit.isOwnVersaillesUI,
            isSecure: hit.isSecure,
            role: hit.role,
            rawRole: hit.rawRole,
            subrole: hit.subrole,
            generation: generation
        )
    }

    private static func isValidFrame(_ frame: Rect) -> Bool {
        frame.origin.x.isFinite
            && frame.origin.y.isFinite
            && frame.size.width.isFinite
            && frame.size.height.isFinite
            && frame.size.width > 0
            && frame.size.height > 0
    }

    private static func isBetter(_ candidate: Entry, than current: Entry) -> Bool {
        if candidate.area != current.area {
            return candidate.area < current.area
        }
        if candidate.depth != current.depth {
            return candidate.depth > current.depth
        }
        if candidate.isOwnVersaillesUI != current.isOwnVersaillesUI {
            return candidate.isOwnVersaillesUI
        }
        if candidate.isSecure != current.isSecure {
            return candidate.isSecure
        }
        // Full tie: later element in snapshot order wins (matches overlay painter order).
        return true
    }
}
