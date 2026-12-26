import Foundation
import VersaillesCore

/// When a step told by name (`StepByName`) may be looked for on the screen that came. The model wrote it before that screen was there, so
/// it must be the one it expected: changed by the step before it, of the application or the page that step opened, whole, at rest, and with
/// no question open over it. Anything else is for the model to see first, as it always was.
enum NamesAhead {
    static func mayLook(on now: AccessibilitySnapshot, after last: RepeatedStepGuard.Worked?, leaving before: AccessibilitySnapshot?, opened: AppRef?) -> Bool {
        guard let last, last.changedScreen, !now.truncated, !now.elements.contains(where: DialogText.isDialog),
              !WaitingAnswers.isLoading(now, since: before) else { return false }
        switch last.action {
        case .openApplication, .activate: return opened?.pid == now.app.pid
        case let .openURL(url): return KnownApplications.isBrowser(now.app.bundleID) && SeenDone.isPage(url, on: now)
        default: return before?.app.pid == now.app.pid
        }
    }
}
