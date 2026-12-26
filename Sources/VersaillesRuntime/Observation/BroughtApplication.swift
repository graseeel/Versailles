import VersaillesCore

/// An application a step opened or brought forward, for the reading after it.
public struct BroughtApplication: Hashable, Sendable {
    public var app: AppRef
    public var wasRunning: Bool
    /// The next step goes to whatever has the focus: what the window shows may still be coming.
    public var needsOnlyFocus: Bool

    public init(app: AppRef, wasRunning: Bool, needsOnlyFocus: Bool) {
        (self.app, self.wasRunning, self.needsOnlyFocus) = (app, wasRunning, needsOnlyFocus)
    }

    /// Nil when `action` opened nothing, or failed. The focus of one just started may still move: its window is waited for too.
    init?(by action: Action, result: ActionExecutionResult, next: AfterStep) {
        guard result.outcome == .success else { return nil }
        let goesToTheFocus = if case .readOnceReady = next { true } else { false }
        switch action {
        case let .activate(app):
            self.init(app: app, wasRunning: true, needsOnlyFocus: goesToTheFocus)
        case .openApplication:
            guard let app = result.openedApplication else { return nil }
            let wasRunning = result.openedApplicationWasRunning == true
            self.init(app: app, wasRunning: wasRunning, needsOnlyFocus: goesToTheFocus && wasRunning)
        default:
            return nil
        }
    }

    /// Whether `screen` may be all that a window just opened shows: read to the end, something to act on besides the window's
    /// own buttons and a video that floats over it, nothing loading, and no page, which may change without a word. An amount
    /// it opened with ("12 GB") is not growing: one that was not in the reading before, `earlier`, may be.
    static func mayBeWhole(_ screen: AccessibilitySnapshot, since earlier: AccessibilitySnapshot?) -> Bool {
        let before = earlier ?? screen
        return !screen.truncated && screen.pageFingerprint == nil && !screen.elements.contains { $0.rawRole == "AXWebArea" }
            && !WaitingAnswers.isLoading(screen, since: before)
            && !WaitingAnswers.isLoading(valuesUnderAName(screen), since: valuesUnderAName(before))
            && screen.elements.contains { element in
                element.role.isControl && element.isEnabled && ![.menuBar, .menu, .menuItem].contains(element.role)
                    && !PlayerOnScreen.windowButtonSubroles.contains(element.subrole ?? "")
                    && element.subrole != ScreenElement.floatingPlayerSubrole
            }
    }

    /// The texts that have a name, "Progresso", with their value alone, "20 %": `isLoading` looks no further than the name.
    private static func valuesUnderAName(_ screen: AccessibilitySnapshot) -> AccessibilitySnapshot {
        var values = screen
        values.elements = screen.elements.filter { $0.role == .staticText && ($0.title ?? $0.label) != nil }
        for index in values.elements.indices { (values.elements[index].title, values.elements[index].label) = (nil, nil) }
        return values
    }
}
