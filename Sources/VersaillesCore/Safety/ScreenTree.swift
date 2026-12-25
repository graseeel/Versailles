import Foundation

/// Who holds whom on a screen that was read: by the parent each element names or, when that one was left out of the reading, by
/// the order and the depth.
public struct ScreenTree: Sendable {
    public let elements: [ScreenElement]
    private let places: [ElementID: Int]
    private let holders: [Int?]

    public init(_ snapshot: AccessibilitySnapshot) {
        let elements = snapshot.elements
        let places = Dictionary(elements.indices.map { (elements[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
        var open: [Int] = []
        self.elements = elements
        self.places = places
        holders = elements.indices.map { index in
            while let last = open.last, elements[last].depth >= elements[index].depth { open.removeLast() }
            defer { open.append(index) }
            let holder = elements[index].parent.flatMap { places[$0] } ?? open.last
            // Every element comes after what holds it; one that says otherwise says nothing.
            return holder.flatMap { $0 < index ? $0 : nil }
        }
    }

    /// What holds `element`, from the nearest to the window.
    public func holders(of element: ScreenElement) -> [ScreenElement] {
        var chain: [ScreenElement] = [], next = places[element.id].flatMap { holders[$0] }
        while let holder = next {
            chain.append(elements[holder])
            next = holders[holder]
        }
        return chain
    }

    /// Everything inside `holder`, in reading order, without it.
    public func inside(_ holder: ScreenElement) -> [ScreenElement] {
        guard let place = places[holder.id] else { return [] }
        var isInside = Array(repeating: false, count: elements.count)
        isInside[place] = true
        for index in elements.indices.dropFirst(place + 1) where holders[index].map({ isInside[$0] }) == true { isInside[index] = true }
        return elements.indices.dropFirst(place + 1).filter { isInside[$0] }.map { elements[$0] }
    }

    /// The page `element` is in, whole: not the frame of a page that is inside another one. Nil in a window of an application.
    public func page(of element: ScreenElement) -> ScreenElement? { holders(of: element).last(where: Self.isPage) }

    /// The part of `page` inside what scrolls and the window: some browsers give the page its whole length.
    public func visibleArea(of page: ScreenElement) -> Rect? {
        holders(of: page).filter { ["AXScrollArea", "AXWindow"].contains($0.rawRole) }.compactMap(\.frame)
            .filter { $0.size.width > 0 && $0.size.height > 0 }
            .reduce(page.frame) { area, frame in area?.intersection(frame) }
    }

    public static func isPage(_ element: ScreenElement) -> Bool { element.rawRole == "AXWebArea" }

    /// A sheet, a popover or a dialog, of the system or drawn by a page. A notice that asks nothing is none.
    public static func isDialog(_ element: ScreenElement) -> Bool {
        ["AXSheet", "AXPopover"].contains(element.rawRole)
            || ["AXDialog", "AXSystemDialog", "AXApplicationDialog", "AXApplicationAlertDialog"].contains(element.subrole ?? "")
    }
}
