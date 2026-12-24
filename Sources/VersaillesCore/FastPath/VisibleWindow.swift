import Foundation

/// What the person can see of the window in front: its tree also holds what is scrolled out of sight.
struct VisibleWindow {
    /// Without the floating window of a video, which is over the one in front and no part of it.
    let elements: [ScreenElement]
    private let byID: [ElementID: ScreenElement]
    private let frame: Rect?

    init(_ screen: AccessibilitySnapshot) {
        elements = screen.elements.filter { $0.subrole != ScreenElement.floatingPlayerSubrole }
        byID = Dictionary(elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        frame = elements.first { $0.rawRole == "AXWindow" }?.frame
    }

    /// What `element` is inside of, the nearest first.
    func holders(of element: ScreenElement) -> [ScreenElement] {
        var holders: [ScreenElement] = []
        var next = element.parent
        while let holder = next.flatMap({ byID[$0] }), holders.count < byID.count {
            holders.append(holder)
            next = holder.parent
        }
        return holders
    }

    /// Whether some of `element` is inside the window and all that scrolls around it. One with no known place is not seen.
    func shows(_ element: ScreenElement) -> Bool {
        guard var seen = element.frame, seen.size.width > 0, seen.size.height > 0 else { return false }
        let holders = holders(of: element), over = holders.firstIndex { Self.drawnOverTheWindow.contains($0.rawRole) }
        var frames = holders[..<(over ?? holders.endIndex)].filter { Self.clipping.contains($0.rawRole) }.map(\.frame)
        if over == nil { frames.append(frame) }
        for case let frame? in frames where frame.size.width > 0 && frame.size.height > 0 {
            guard let part = seen.intersection(frame) else { return false }
            seen = part
        }
        return true
    }

    private static let clipping: Set<String> = ["AXScrollArea", "AXWebArea", "AXWindow"]
    /// These go past the edges of the window that holds them.
    private static let drawnOverTheWindow: Set<String> = ["AXPopover", "AXSheet"]
}
