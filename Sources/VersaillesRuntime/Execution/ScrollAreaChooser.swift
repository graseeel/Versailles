import Foundation
import VersaillesCore
import VersaillesPlatform

/// What a scroll that names no target scrolls, and where the wheel goes.
struct ScrollChoice: Equatable, Sendable {
    /// The element scrolled: a scrollable area, or the front window (or its sheet) when none is readable.
    var area: ScreenElement
    /// The part of it that is visible: inside its window, its scrolled ancestors and one screen.
    var visible: Rect
    /// Where the wheel goes.
    var point: Point

    var anchor: ScrollAnchor {
        ScrollAnchor(rawRole: area.rawRole, title: area.title, label: area.label, pid: area.app?.pid, visible: visible)
    }
}

/// How an area chosen once is found again in a later reading. Ids are reading order, so they name nothing, and a
/// page's own frame moves as it scrolls: what stays is the part of the screen it shows.
struct ScrollAnchor: Equatable, Sendable {
    var rawRole: String
    var title: String?
    var label: String?
    var pid: Int32?
    var visible: Rect
}

/// Chooses the scrollable area of the front window for a scroll without a target, from the reading already made.
/// Pure: no accessibility request and no capture.
enum ScrollAreaChooser {
    /// The least share of its window a focused area has to fill to be taken for what the person is reading.
    static let reasonableShare = 0.15
    /// Under this share of the window's width, a list at the side is narrow.
    static let narrowShare = 0.35
    /// A text area shorter than this holds a line or two: it is a field, not a text to scroll.
    static let longTextHeight = 80.0

    private static let areaRawRoles: Set<String> = [
        "AXScrollArea", "AXWebArea", "AXTable", "AXOutline", "AXList", "AXTextArea",
    ]
    private static let modalSubroles: Set<String> = [
        "AXDialog", "AXSystemDialog", "AXApplicationDialog", "AXApplicationAlertDialog",
    ]

    private struct Candidate {
        var index: Int
        var visible: Rect
        var size: Double { visible.size.width * visible.size.height }
    }

    static func choose(
        in snapshot: AccessibilitySnapshot,
        surroundings: PointerSurroundings,
        lastClick: Point?,
        keeping: ScrollAnchor?
    ) -> ScrollChoice? {
        let elements = snapshot.elements
        var indexes = [ElementID: Int](minimumCapacity: elements.count)
        var window: Int?
        var sheet: Int?
        var areas: [Int] = []
        for index in elements.indices {
            let id = elements[index].id
            indexes[id] = index
            let rawRole = elements[index].rawRole
            if areaRawRoles.contains(rawRole) { areas.append(index) }
            if rawRole == "AXWindow", window == nil { window = index }
            // The last one read is the one on top.
            if rawRole == "AXSheet", elements[index].frame != nil { sheet = index }
        }

        /// The element and what holds it, nearest first. Bounded, so a broken parent chain cannot loop.
        func chain(_ start: Int) -> [Int] {
            var result = [start]
            var current = start
            while result.count <= 80, let parent = elements[current].parent, let next = indexes[parent] {
                result.append(next)
                current = next
            }
            return result
        }

        // A dialog that is not a sheet (a page's own) rules only when it holds the keyboard focus, as a modal one
        // does: a cookie notice or a chat bubble marked as a dialog must not take the scroll from the page.
        if sheet == nil, let id = snapshot.focusedElement, let focused = indexes[id] {
            sheet = chain(focused).first {
                elements[$0].frame != nil && elements[$0].subrole.map(modalSubroles.contains) == true
            }
        }

        /// The front surface: the sheet or dialog when there is one, else the window.
        let front = sheet ?? window

        func visiblePart(_ frame: Rect) -> Rect? {
            if surroundings.screens.isEmpty { return frame }
            var best: Rect?
            for screen in surroundings.screens {
                guard let part = frame.intersection(screen) else { continue }
                if part.size.width * part.size.height > (best.map { $0.size.width * $0.size.height } ?? 0) {
                    best = part
                }
            }
            return best
        }

        let frontVisible = front.flatMap { elements[$0].frame }.flatMap(visiblePart)

        /// Nil when `index` is not an area to scroll: a one-line text, something in a bar, behind the sheet, or
        /// with nothing of it on screen.
        func candidate(_ index: Int) -> Candidate? {
            guard var rect = elements[index].frame else { return nil }
            if elements[index].rawRole == "AXTextArea", rect.size.height < longTextHeight { return nil }
            let holders = chain(index)
            if let sheet, !holders.contains(sheet) { return nil }
            for holder in holders.dropFirst() {
                let rawRole = elements[holder].rawRole
                if rawRole == "AXToolbar" { return nil }
                // A tab strip is a bar; a tab group around a whole pane is not.
                if rawRole == "AXTabGroup", (elements[holder].frame?.size.height ?? .infinity) < longTextHeight {
                    return nil
                }
                // A document is as tall as all of it: what shows is what its scroll areas let through.
                if areaRawRoles.contains(rawRole), let outer = elements[holder].frame {
                    guard let clipped = rect.intersection(outer) else { return nil }
                    rect = clipped
                }
            }
            if let frontFrame = front.flatMap({ elements[$0].frame }) {
                guard let clipped = rect.intersection(frontFrame) else { return nil }
                rect = clipped
            }
            guard let visible = visiblePart(rect), visible.size.width >= 1, visible.size.height >= 1 else {
                return nil
            }
            return Candidate(index: index, visible: visible)
        }

        let candidates = areas.compactMap(candidate)
        /// The first of the largest: of a scroll area and the document filling it, the scroll area.
        var largest: Candidate?
        for next in candidates where next.size > (largest?.size ?? 0) * 1.001 {
            largest = next
        }

        func kept() -> Candidate? {
            guard let keeping else { return nil }
            return candidates.first { found in
                let element = elements[found.index]
                return element.rawRole == keeping.rawRole && element.title == keeping.title
                    && element.label == keeping.label && element.app?.pid == keeping.pid
                    && isSamePlace(found.visible, keeping.visible)
            }
        }

        func focusedArea() -> Candidate? {
            guard let id = snapshot.focusedElement, let focused = indexes[id] else { return nil }
            let holders = chain(focused)
            for (step, holder) in holders.enumerated() {
                guard var found = candidates.first(where: { $0.index == holder }) else { continue }
                // Of a scroll area and the document or list filling it, the scroll area, as among the largest.
                for outer in holders.dropFirst(step + 1) {
                    guard let next = candidates.first(where: { $0.index == outer }),
                          isSamePlace(next.visible, found.visible) else { break }
                    found = next
                }
                guard let frontVisible else { return found }
                let narrow = found.visible.size.width < frontVisible.size.width * narrowShare
                let share = found.size / max(1, frontVisible.size.width * frontVisible.size.height)
                if !narrow, share >= reasonableShare { return found }
                // Chosen by the person: the last click, or the pointer resting on it.
                if [lastClick, surroundings.pointer].contains(where: { $0.map(found.visible.contains) == true }) {
                    return found
                }
                // The only one: every other area is this same place.
                if candidates.allSatisfy({ isSamePlace($0.visible, found.visible) }) { return found }
            }
            return nil
        }

        let chosen: Candidate
        if let found = kept() ?? focusedArea() ?? largest {
            chosen = found
        } else if let front, let frontVisible {
            chosen = Candidate(index: front, visible: frontVisible)
        } else {
            return nil
        }
        return ScrollChoice(
            area: elements[chosen.index],
            visible: chosen.visible,
            point: point(in: chosen.visible, of: Set(chain(chosen.index)), elements: elements,
                         pointer: surroundings.pointer)
        )
    }

    private static func distance(_ offset: Point) -> Double { offset.x * offset.x + offset.y * offset.y }

    private static func isSamePlace(_ one: Rect, _ other: Rect) -> Bool {
        abs(one.center.x - other.center.x) <= 48 && abs(one.center.y - other.center.y) <= 48
            && abs(one.size.width - other.size.width) <= other.size.width / 4
            && abs(one.size.height - other.size.height) <= other.size.height / 4
    }

    /// The pointer where it already is, when that is a good place; else the free place nearest the middle.
    private static func point(
        in visible: Rect, of holders: Set<Int>, elements: [ScreenElement], pointer: Point?
    ) -> Point {
        let size = visible.size.width * visible.size.height
        var obstacles: [Rect] = []
        for index in elements.indices where !holders.contains(index) {
            // Only what takes the wheel for itself; a field or a slider always, another area only when it is
            // smaller than the chosen one (the document filling it is the area itself).
            let always: Bool
            switch elements[index].rawRole {
            case "AXTextField", "AXSecureTextField", "AXSearchField", "AXComboBox", "AXSlider", "AXIncrementor",
                 "AXMap", "AXToolbar":
                always = true
            case "AXScrollArea", "AXWebArea", "AXTable", "AXOutline", "AXList", "AXTextArea":
                always = false
            default:
                continue
            }
            guard let frame = elements[index].frame, let part = frame.intersection(visible),
                  always || part.size.width * part.size.height < size * 0.9 else { continue }
            obstacles.append(part)
        }
        func isFree(_ point: Point) -> Bool { !obstacles.contains { $0.contains(point) } }

        if let pointer, visible.contains(pointer), isFree(pointer) { return pointer }
        let middle = visible.center
        if isFree(middle) { return middle }
        // Tenths of the area, nearest the middle first.
        let steps = [0.0, -0.1, 0.1, -0.2, 0.2, -0.3, 0.3, -0.4, 0.4, -0.45, 0.45]
        var offsets: [Point] = []
        for x in steps {
            for y in steps { offsets.append(Point(x: x, y: y)) }
        }
        offsets.sort { distance($0) < distance($1) }
        for offset in offsets {
            let next = Point(
                x: middle.x + offset.x * visible.size.width, y: middle.y + offset.y * visible.size.height
            )
            if isFree(next) { return next }
        }
        return middle
    }
}
