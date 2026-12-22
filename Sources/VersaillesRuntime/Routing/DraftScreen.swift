import Foundation
import VersaillesCore
import VersaillesPlatform

/// Whether what a draft was planned on is still in front, some words later.
///
/// The app and the window title are not enough: a site names every order "Pedidos", and a dialog opens without touching
/// the title. When something changed, a draft holds only if what was written there still is; in doubt it does not, which
/// costs one new call.
enum DraftScreen {
    /// The page as a whole, for any step: the same address, dialogs and texts. A list says nothing yet, a new message
    /// changes it; `holds` looks at it for the steps that need it.
    static func isStillInFront(_ planned: AccessibilitySnapshot, now: AccessibilitySnapshot) -> Bool {
        ScreenDocument(snapshot: planned) == ScreenDocument(snapshot: now)
            && !now.isAnotherPage(than: planned)
            && sameOverlays(planned, now)
            && stillSays(planned, now, listsToo: false)
    }

    /// Whether a step with this target may run on `now`, the first screen after the words ended. One of several alike is
    /// told by its item (`TargetIdentity`). One alone, or no target (a key, a text for the focus), belongs to the whole
    /// page: the row that names the customer counts too.
    static func holds(
        for target: ScreenElement?, _ planned: AccessibilitySnapshot, now: AccessibilitySnapshot
    ) -> Bool {
        if let target, TargetIdentity.isRepeated(target, on: planned) {
            return PlannerRoundPolicy.sameElement(as: target, on: planned, in: now) != nil
        }
        return stillSays(planned, now, listsToo: true)
    }

    /// The same dialogs, sheets and windows: one that opened covers the targets and answers Return; one that closed
    /// leaves the keys meant for it to what is under it.
    static func sameOverlays(_ planned: AccessibilitySnapshot, _ now: AccessibilitySnapshot) -> Bool {
        overlays(planned) == overlays(now)
    }

    private static let overlayRoles: Set<String> = ["AXSheet", "AXDialog", "AXWindow", "AXDrawer", "AXPopover"]
    private static let overlaySubroles: Set<String> = [
        "AXDialog", "AXSystemDialog", "AXFloatingWindow", "AXSystemFloatingWindow",
        "AXApplicationDialog", "AXApplicationAlertDialog",
    ]

    private static func overlays(_ snapshot: AccessibilitySnapshot) -> [String] {
        snapshot.elements.filter {
            $0.role == .window || overlayRoles.contains($0.rawRole) || overlaySubroles.contains($0.subrole ?? "")
        }.map { [$0.rawRole, $0.subrole ?? "", $0.title ?? "", $0.label ?? ""].joined(separator: "\u{1F}") }.sorted()
    }

    /// Every text of the planned screen is still there, wherever it is now; there may be more. What a clock counts is not
    /// compared. A text the reader hid could be anyone's, unless the address says it is the same page.
    private static func stillSays(_ planned: AccessibilitySnapshot, _ now: AccessibilitySnapshot, listsToo: Bool) -> Bool {
        if planned.elements == now.elements { return true }
        let before = texts(planned, listsToo: listsToo)
        if planned.pageFingerprint == nil || now.pageFingerprint == nil, before.contains(where: TargetIdentity.isHidden) {
            return false
        }
        var left = Dictionary(texts(now, listsToo: true).map { ($0, 1) }, uniquingKeysWith: +)
        return before.allSatisfy { text in
            guard let count = left[text], count > 0 else { return false }
            left[text] = count - 1
            return true
        }
    }

    private static func texts(_ snapshot: AccessibilitySnapshot, listsToo: Bool) -> [String] {
        // The reader lists an element after what holds it.
        var inList: Set<ElementID> = []
        var texts: [String] = []
        for element in snapshot.elements {
            let isInList = element.parent.map(inList.contains) ?? false
            if isInList || [.list, .row, .cell].contains(element.role) { inList.insert(element.id) }
            guard listsToo || !isInList else { continue }
            switch element.role {
            case .staticText, .link, .image, .group, .other, .row, .cell:
                texts += [element.title, element.label, element.value].compactMap { TargetIdentity.clean($0) }.map(withoutClocks)
            default:
                // The name of a button is what it does, and what a field holds is being written.
                break
            }
        }
        return texts
    }

    /// "0:42", "Ends in 12 s", "Saved 1 min ago", "40%": what counts by itself. A bare number is not one: it may be what
    /// names the page.
    static func withoutClocks(_ text: String) -> String {
        guard text.utf8.contains(where: { (48...57).contains($0) }) else { return text }
        return text.replacing(clock, with: "#")
    }

    private nonisolated(unsafe) static let clock =
        /\b\d+(?::\d{2})+\b|\b\d+(?:[.,]\d+)?\s?(?:%|(?:ms|s|seg|segs|segundos?|sec|secs|seconds?|m|min|mins|minutos?|minutes?|h|hrs?|horas?|hours?|d|dias?|days?)\b)/
        .ignoresCase()
}
