import VersaillesCore

/// The windows drawn over the window of an element, as the system's own list has them. Only those that take the mouse:
/// one that lets it through covers nothing.
public struct WindowCover: Sendable, Equatable {
    public struct Window: Sendable, Equatable {
        public var frame: Rect
        /// Who it belongs to; nil when the system does not say.
        public var app: AppRef?
        /// A dialog, a sheet or a panel that waits for an answer, or one that may be: nothing goes around it.
        public var asksForAnAnswer: Bool

        public init(frame: Rect, app: AppRef?, asksForAnAnswer: Bool = false) {
            (self.frame, self.app, self.asksForAnAnswer) = (frame, app, asksForAnAnswer)
        }
    }

    /// The window that holds the element.
    public var home: Rect
    /// The ones in front of it, front to back.
    public var windows: [Window]

    public init(home: Rect, windows: [Window]) {
        (self.home, self.windows) = (home, windows)
    }
}
