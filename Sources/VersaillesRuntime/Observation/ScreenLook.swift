import VersaillesCore
import VersaillesPlatform

/// The first sign that an action did something: what ended the wait, for the log.
public enum ScreenChangeSign: String, Hashable, Sendable {
    /// Another application came to the front, or this one left it.
    case application
    /// A window or a sheet came, went, moved or took the place of the one before.
    case window
    case title
    case focus
    /// The page has another address, is loading, or gave its place to another.
    case page
    /// What was clicked was selected, switched, renamed or taken away.
    case target
}

/// A cheap look at the screen: the application in front, its window and the focus, and what a few elements say of
/// themselves. No tree is read and no text of a field is kept. Nil is always "not known", never "nothing there".
struct ScreenLook: Hashable, Sendable {
    struct Focus: Hashable, Sendable {
        var rawRole: String
        var subrole: String?
        var title: String?
        var frame: Rect?

        init(_ element: ScreenElement) {
            (rawRole, subrole, title, frame) = (element.rawRole, element.subrole, element.title, element.frame)
        }
    }

    var pid: Int32
    var windowTitle: String?
    var windowFrame: Rect?
    /// Nil where the system does not tell two windows apart.
    var windowIdentity: UInt64?
    var focus: Focus?
    var page: ElementSigns?
    var target: ElementSigns?

    /// What changed from this look to `later`. Only what both of them know counts: an application too busy to answer
    /// did not change for that.
    func sign(in later: ScreenLook) -> ScreenChangeSign? {
        if pid != later.pid { return .application }
        if Self.differ(page, later.page) { return .page }
        if Self.differ(windowTitle, later.windowTitle) { return .title }
        if Self.differ(windowFrame, later.windowFrame) { return .window }
        if Self.differ(target, later.target) { return .target }
        if Self.differ(focus, later.focus) { return .focus }
        return nil
    }

    /// Whether both are of the same window, which has not moved.
    func isSameWindow(as other: ScreenLook) -> Bool {
        pid == other.pid && windowIdentity == other.windowIdentity && windowTitle == other.windowTitle
            && windowFrame == other.windowFrame
    }

    private static func differ<Value: Equatable>(_ old: Value?, _ new: Value?) -> Bool {
        guard let old, let new else { return false }
        return old != new
    }

    private static func differ(_ old: ElementSigns?, _ new: ElementSigns?) -> Bool {
        guard let old, let new else { return false }
        return old.changed(to: new)
    }
}

/// How the screen was right before an action, for `Observer.firstChange(since:)`.
public struct ScreenWatch: Sendable {
    let before: ScreenLook
    /// The notifications heard until then.
    let heard: Int
    let signs: (@Sendable () async -> [ElementSigns?])?
}
