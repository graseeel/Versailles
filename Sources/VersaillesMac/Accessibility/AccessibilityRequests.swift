import ApplicationServices
import Foundation

/// The requests one reading makes to the application read. A seam, so that a reading can be tested against an
/// application that is not there.
struct AccessibilityRequests: Sendable {
    var attribute: @Sendable (AXUIElement, String) -> (value: CFTypeRef?, error: AXError)
    /// Several attributes of one element in one round trip, in the order asked.
    var attributes: @Sendable (AXUIElement, [String]) -> (values: [CFTypeRef]?, error: AXError)
    var actionNames: @Sendable (AXUIElement) -> [String]?
    /// What a web page answers to a search inside `page`, in reading order.
    var search: @Sendable (_ page: AXUIElement, WebPageSearch) -> (found: [AXUIElement]?, error: AXError)
    /// The only one that changes something: where the cursor of a field is.
    var setAttribute: @Sendable (AXUIElement, String, CFTypeRef) -> AXError = { AXUIElementSetAttributeValue($0, $1 as CFString, $2) }

    static let live = AccessibilityRequests(
        attribute: { element, name in
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
            return (error == .success ? value : nil, error)
        },
        attributes: { element, names in
            var values: CFArray?
            let error = AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &values)
            return (error == .success ? values as? [CFTypeRef] : nil, error)
        },
        actionNames: { element in
            var names: CFArray?
            guard AXUIElementCopyActionNames(element, &names) == .success else { return nil }
            return names as? [String]
        },
        search: { page, search in
            var found: CFTypeRef?
            let error = AXUIElementCopyParameterizedAttributeValue(
                page, WebPageSearch.attribute as CFString, search.parameters as CFDictionary, &found)
            return (error == .success ? found as? [AXUIElement] : nil, error)
        }
    )
}

/// The search Chromium and WebKit answer on a web page (`AXUIElementsForSearchPredicate`, the one VoiceOver uses): one
/// request returns the elements asked for, wherever they are in the page, in reading order. Windows and native
/// applications do not have it.
struct WebPageSearch: Hashable, Sendable {
    static let attribute = "AXUIElementsForSearchPredicate"

    enum Kind: String, Sendable {
        case everything = "AXAnyTypeSearchKey"
        case controls = "AXControlSearchKey"
        case links = "AXLinkSearchKey"
        case texts = "AXStaticTextSearchKey"
        case textFields = "AXTextFieldSearchKey"
        case frames = "AXFrameSearchKey"
    }

    var kind = Kind.everything
    var visibleOnly: Bool
    var limit: Int

    var parameters: [String: Any] {
        ["AXSearchKey": kind.rawValue, "AXDirection": "AXDirectionNext", "AXResultsLimit": limit,
         "AXImmediateDescendantsOnly": false, "AXVisibleOnly": visibleOnly]
    }
}

/// An element as a dictionary key: two references to the same element are equal.
struct AccessibilityHandle: Hashable {
    let element: AXUIElement

    init(_ element: AXUIElement) { self.element = element }

    static func == (one: Self, other: Self) -> Bool { CFEqual(one.element, other.element) }
    func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
}

/// How one reading went, for the log. Numbers and fixed words only, never anything from the screen.
struct AccessibilityReadingReport: Equatable, Sendable {
    enum Path: String, Sendable { case search, tree, controls }
    /// Why the tree was walked in a page's place, or what was left out.
    enum Reason: String, Sendable {
        case noPage, noSearch, searchFailed, searchEmpty, time, limit, unanswered, offscreen
        /// The page was missing and came when the browser was asked once more.
        case secondTry
    }

    var path = Path.tree
    var reason: Reason? = .noPage
    var nodes = 0
    /// Elements read from what a page shows.
    var visible = 0
    var requests = 0
    var milliseconds = 0
    var engineMilliseconds = 0
    var cut = false

    var line: String {
        "reading path=\(path.rawValue) nodes=\(nodes) visible=\(visible) ms=\(milliseconds) cut=\(cut ? "yes" : "no")"
            + " reason=\(reason?.rawValue ?? "none") requests=\(requests) engine=\(engineMilliseconds)"
    }
}
