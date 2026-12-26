import CWinNative
import CWinUIA
import Foundation
import VersaillesCore
import VersaillesPlatform
import WinSDK

// What is asked of the application itself for one element of the last reading, right before a step. Each answer is whole or it is none.
extension WindowsAccessibilityReader {
    /// The most fields a page or a window may have.
    private static let mostFields = 100

    /// Whether `approved` still is what was approved: a page draws itself again all the time.
    private func isStillThere(_ approved: ScreenElement) -> Bool {
        guard approved.app.map({ !ownProcessIDs.contains($0.pid) }) == true, let live = liveElement(approved) else { return false }
        return ElementIdentity.mismatch(approved: approved, live: live, approvedValueIsRedacted: true) == nil
    }

    public func address(of approved: ScreenElement) async -> URL? {
        guard approved.role == .link, isStillThere(approved) else { return nil }
        return Self.string(from: versailles_uia_link_address(approved.id.rawValue)).flatMap(URL.init(string:))
    }

    public func selection(in approved: ScreenElement) async -> ElementSelection? {
        guard !WrittenFieldReading.isSecure(rawRole: approved.rawRole, subrole: approved.subrole), isStillThere(approved) else { return nil }
        switch approved.role {
        case .textField, .textArea, .comboBox:
            guard let words = writing(in: approved.id)?.words, !WrittenFieldReading.isMasked(words) else { return nil }
            // Only its beginning is ever shown.
            return .text(String(words.prefix(1_000)))
        case .list:
            guard let text = Self.string(from: versailles_uia_selected_items(approved.id.rawValue)),
                  let chosen = try? JSONDecoder().decode(ChosenItems.self, from: Data(text.utf8)) else { return nil }
            return .items(chosen.count, first: chosen.count == 0 ? nil : chosen.first.flatMap { name(ofItem: $0, in: approved.app) })
        default:
            return nil
        }
    }

    private struct ChosenItems: Decodable {
        var count: Int
        var first: String?
    }

    /// What a person reads first in an item of a list.
    private func name(ofItem id: String, in app: AppRef?) -> String? {
        guard let app, let text = Self.string(from: versailles_uia_snapshot_of_element(id, Int32(ListRowName.maximumDescendants) + 1, 6)),
              let item = Self.elements(ofReading: text, app: app).first, item.subrole != "AXSecureTextField" else { return nil }
        return item.title ?? item.label
    }

    public func textFields(around approved: ScreenElement) async -> [ScreenElement]? {
        guard let app = approved.app, isStillThere(approved),
              let text = Self.string(from: versailles_uia_text_fields(approved.id.rawValue, 4 * Int32(Self.mostFields))) else { return nil }
        // A page and a document to read are found with them.
        let fields = Self.elements(ofReading: text, app: app).filter { [.textField, .textArea, .comboBox].contains($0.role) }
        return fields.count < Self.mostFields ? fields : nil
    }

    public func surroundings(of approved: ScreenElement) async -> AccessibilitySnapshot? {
        guard let app = approved.app, isStillThere(approved),
              let tree = WindowsNeighborhoodTree(around: approved.id, app: app, for: longestLookAround) else { return nil }
        var walk = AccessibilityNeighborhoodWalk(control: approved.id.rawValue, in: tree)
        return walk.read(as: approved.id).map { AccessibilitySnapshot(app: app, windowTitle: nil, elements: $0, capturedAt: Date()) }
    }

    // MARK: - The cursor

    /// By the number `pin` gave the field, like `readWrittenField`.
    public func place(_ placement: TextPlacement, in element: ScreenElement) async throws -> TextSelection? {
        guard !WrittenFieldReading.isSecure(rawRole: element.rawRole, subrole: element.subrole) else { return nil }
        // A page tells where the cursor is only a moment after the field got the focus.
        let until = ContinuousClock.now + .milliseconds(300)
        var written = writing(in: element.id)
        while written == nil, ContinuousClock.now < until {
            try await Task.sleep(for: .milliseconds(20))
            written = writing(in: element.id)
        }
        guard let text = written?.lines.plain, !WrittenFieldReading.isMasked(text) else { return nil }
        return TextPlacing(
            value: text, selected: { self.writing(in: element.id)?.selected }, selectedText: { self.writing(in: element.id)?.words },
            select: { self.select($0, in: element.id) }).put(placement)
    }

    public func selectedRange(in element: ScreenElement, holding value: String) async -> Range<Int>? {
        guard !WrittenFieldReading.isSecure(rawRole: element.rawRole, subrole: element.subrole), let writing = writing(in: element.id),
              let selected = writing.selected else { return nil }
        return TextPlacing.selection(selected, holding: value) { writing.words }
    }

    private func select(_ range: Range<Int>, in id: ElementID) -> Bool {
        guard let wanted = writing(in: id)?.lines.inProgram(range),
              versailles_uia_select_text(id.rawValue, Int32(wanted.lowerBound), Int32(wanted.upperBound)) == 0 else { return false }
        // A page takes it only a moment later.
        let until = ContinuousClock.now + .milliseconds(300)
        while writing(in: id)?.selected != range, ContinuousClock.now < until { Thread.sleep(forTimeInterval: 0.01) }
        return true
    }

    /// What a field holds and what is selected in it.
    private struct Writing {
        var lines: ProgramLines
        var selected: Range<Int>?
        var words: String
    }

    private struct WritingJSON: Decodable {
        var text: String
        var selected: String
        var start: Int
        var end: Int
    }

    private func writing(in id: ElementID) -> Writing? {
        guard let text = Self.string(from: versailles_uia_writing(id.rawValue)),
              let told = try? JSONDecoder().decode(WritingJSON.self, from: Data(text.utf8)) else { return nil }
        let lines = ProgramLines(told.text)
        return Writing(lines: lines, selected: lines.inPlain(told.start..<told.end), words: ProgramLines.plain(told.selected))
    }

    // MARK: - What is over what

    public func windowCover(over element: ScreenElement) async -> WindowCover? {
        guard let app = element.app, !ownProcessIDs.contains(app.pid) else { return nil }
        let window = UInt(versailles_uia_window_of(element.id.rawValue))
        return window == 0 ? nil : cover { $0.handle == window }
    }

    public func windowCover(overFrontWindowOf app: AppRef) async -> WindowCover? {
        guard !ownProcessIDs.contains(app.pid), let home = WindowsOnScreen().front(of: app.pid) else { return nil }
        return cover { $0.handle == home.handle }
    }

    private func cover(over isHome: (TopLevelWindow) -> Bool) -> WindowCover? {
        // Our own pill lets the click through.
        versailles_win_ui_let_input_through()
        let windows = WindowsOnScreen().all
        guard let home = windows.first(where: isHome) else { return nil }
        return WindowChoice.cover(over: home, in: windows, mouseTarget: windowTakingTheMouse) { window in
            ownProcessIDs.contains(window.pid) ? nil : processAppRef(pid: window.pid, fallbackName: window.title)
        }
    }

    public func isAnotherControl(at point: Point, inside element: ScreenElement) async -> Bool {
        guard let hit = try? await self.element(at: point), hit.app?.pid == element.app?.pid else { return true }
        guard hit.id != element.id else { return false }
        guard let text = Self.string(from: versailles_uia_holders(hit.id.rawValue)), let app = element.app else { return true }
        let chain = Self.elements(ofReading: text, app: app)
        return chain.isEmpty || AccessibilityAncestry.isOfAnotherControl(
            0, inside: chain.firstIndex { $0.id == element.id } ?? chain.count,
            parent: { $0 + 1 < chain.count ? $0 + 1 : nil }, isSame: ==, isControl: { chain[$0].role.isControl })
    }
}

/// The window that a click at `point` would reach.
private func windowTakingTheMouse(at point: Point) -> UInt? {
    guard let hit = WindowFromPoint(POINT(x: LONG(point.x), y: LONG(point.y))), let root = GetAncestor(hit, UINT(GA_ROOT)) else { return nil }
    return UInt(bitPattern: handleValue(root))
}

/// A text as a program of Windows has it, and as the rest of the app counts it: the end of a line, which is two letters in some programs
/// and another one in others, is always one.
struct ProgramLines {
    let plain: String
    /// Where each unit of `plain`, and its end, is in the text of the program.
    private let places: [Int]

    init(_ text: String) {
        let units = Array(text.utf16)
        var plain: [UInt16] = [], places: [Int] = []
        plain.reserveCapacity(units.count)
        places.reserveCapacity(units.count + 1)
        for (place, unit) in units.enumerated() {
            if unit == 0x0A, place > 0, units[place - 1] == 0x0D { continue }
            plain.append(unit == 0x0D ? 0x0A : unit)
            places.append(place)
        }
        self.plain = String(decoding: plain, as: UTF16.self)
        self.places = places + [units.count]
    }

    static func plain(_ text: String) -> String { text.utf8.contains(0x0D) ? ProgramLines(text).plain : text }

    func inProgram(_ range: Range<Int>) -> Range<Int>? {
        places.indices.contains(range.lowerBound) && places.indices.contains(range.upperBound) ? places[range.lowerBound]..<places[range.upperBound] : nil
    }

    /// Nil when an end is in the middle of the end of a line.
    func inPlain(_ range: Range<Int>) -> Range<Int>? {
        guard let start = index(of: range.lowerBound), let end = index(of: range.upperBound) else { return nil }
        return start..<end
    }

    private func index(of place: Int) -> Int? {
        var low = 0, high = places.count
        while low < high {
            let middle = (low + high) / 2
            if places[middle] < place { low = middle + 1 } else { high = middle }
        }
        return low < places.count && places[low] == place ? low : nil
    }
}

/// The tree of a program, for `AccessibilityNeighborhoodWalk`.
private final class WindowsNeighborhoodTree: NeighborhoodTree {
    private let app: AppRef
    private let until: ContinuousClock.Instant
    /// What holds the control, by its number.
    private var holders: [String: (element: ScreenElement, parent: String?)] = [:]
    private var known: [String: (element: ScreenElement, isHidden: Bool)] = [:]

    init?(around control: ElementID, app: AppRef, for limit: Duration) {
        self.app = app
        until = .now + limit
        guard let chain = read(versailles_uia_holders(control.rawValue)) else { return nil }
        for (index, holder) in chain.enumerated() {
            holders[holder.id.rawValue] = (holder, index + 1 < chain.count ? chain[index + 1].id.rawValue : nil)
        }
    }

    func climb(_ node: String) -> (element: ScreenElement, parent: String?)? { holders[node] }

    func children(of node: String) -> [String]? {
        guard ContinuousClock.now < until, let children = read(versailles_uia_inside(node)) else { return nil }
        return children.map(\.id.rawValue)
    }

    func read(_ nodes: [String]) -> [NeighborhoodAnswer<String>] {
        nodes.map { node in known[node].map { known in .read(known.element) { self.children(of: node) } } ?? .unanswered }
    }

    func isInSight(_ node: String, _ element: ScreenElement) -> Bool {
        guard known[node]?.isHidden != true, let size = element.frame?.size else { return false }
        return size.width > 0 && size.height > 0
    }

    private func read(_ json: UnsafeMutablePointer<CChar>?) -> [ScreenElement]? {
        guard let text = WindowsAccessibilityReader.string(from: json),
              let read = WindowsAccessibilityReader.elementsInSight(ofReading: text, app: app) else { return nil }
        for (element, isHidden) in read { known[element.id.rawValue] = (element, isHidden) }
        return read.map(\.element)
    }
}
