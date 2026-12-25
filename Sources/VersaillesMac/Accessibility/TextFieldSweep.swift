import ApplicationServices
import VersaillesCore
import VersaillesPlatform

/// Finds every text field of a page or of a window, in sight or not, to know whether something is written in one of them.
///
/// All or nothing: what did not answer in time may be the field with the text.
struct TextFieldSweep {
    private let attributes: AXAttributeReader
    private let app: AppRef?
    /// What was read already, and the pages that were asked: one part may be inside another.
    private var seen: Set<AccessibilityHandle> = [], searched: Set<AccessibilityHandle> = []

    /// More than any window has, and read in the time given.
    private static let maximumFields = 100
    private static let maximumNodes = 2_000

    private struct Unread: Error {}

    init(attributes: AXAttributeReader, app: AppRef?) {
        self.attributes = attributes
        self.app = app
    }

    mutating func fields(in parts: [AXUIElement]) -> [ScreenElement]? { try? walk(from: parts) }

    /// Level by level, and by its own search where there is a page.
    private mutating func walk(from parts: [AXUIElement]) throws -> [ScreenElement] {
        var level = parts, fields: [ScreenElement] = [], nodes = 0
        while !level.isEmpty {
            level.removeAll { !seen.insert(AccessibilityHandle($0)).inserted }
            nodes += level.count
            guard nodes <= Self.maximumNodes else { throw Unread() }
            var next: [AXUIElement] = []
            for (handle, answer) in zip(level, attributes.sweepElements(level)) {
                guard let values = try Self.values(answer) else { continue }
                if Self.isTextField(values.rawRole) {
                    fields.append(ScreenElement(draft: values.draft(depth: 0, actions: []), app: app))
                } else if values.rawRole == "AXWebArea", let found = try search(handle) {
                    fields += found
                } else {
                    next += inside(handle, values)
                }
            }
            level = next
        }
        return fields
    }

    /// The fields of a page and of the pages inside it; nil when it has no such search, and its tree is walked.
    private mutating func search(_ page: AXUIElement) throws -> [ScreenElement]? {
        guard searched.insert(AccessibilityHandle(page)).inserted else { return [] }
        let own = attributes.search(page, WebPageSearch(kind: .textFields, visibleOnly: false, limit: Self.maximumFields))
        guard var found = own.found else {
            if own.error == .cannotComplete { throw Unread() }
            return nil
        }
        guard let frames = attributes.search(page, WebPageSearch(kind: .frames, visibleOnly: false, limit: Self.maximumFields)).found
        else { throw Unread() }
        // Not every search goes into the frames.
        for frame in frames where searched.insert(AccessibilityHandle(frame)).inserted {
            guard let inner = attributes.search(frame, WebPageSearch(kind: .textFields, visibleOnly: false, limit: Self.maximumFields)).found
            else { throw Unread() }
            found += inner
        }
        guard found.count < Self.maximumFields, frames.count < Self.maximumFields else { throw Unread() }
        let wanted = found.filter { seen.insert(AccessibilityHandle($0)).inserted }
        return try attributes.pageElements(wanted, actions: .none, isPressed: { _ in false }).compactMap { answer in
            try Self.values(answer.element).map { ScreenElement(draft: $0.draft(depth: 0, actions: []), app: app) }
        }
    }

    /// Of a long list only what is in sight: a row out of it is an item of its own.
    private func inside(_ handle: AXUIElement, _ values: AXPageElementValues) -> [AXUIElement] {
        let all = values.children ?? []
        guard all.count > 50, let attribute = ["AXTable": "AXVisibleRows", "AXOutline": "AXVisibleRows", "AXList": "AXVisibleChildren"][values.rawRole]
        else { return all }
        return attributes.optionalElements(handle, attribute) ?? all
    }

    /// Nil for an element that left the screen meanwhile.
    private static func values(_ answer: AXAttributeReader.PageElement) throws -> AXPageElementValues? {
        switch answer {
        case let .read(values): values
        case .gone: nil
        case .unanswered: throw Unread()
        }
    }

    private static func isTextField(_ rawRole: String) -> Bool {
        [.textField, .textArea, .comboBox].contains(AccessibilityRoleMapper.role(rawRole: rawRole))
    }
}
