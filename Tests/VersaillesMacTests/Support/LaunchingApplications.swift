import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport

/// Applications that come to the front with a window as they open, as real ones do. After opening one that was not
/// running, the executor looks for its window for up to 3 s: with a screen that never shows it, that time runs out.
struct LaunchingApplications: ApplicationController {
    /// Records what is opened.
    let base: FakeApplicationController
    let screen: FakeAccessibilityReader

    func open(application: String) async throws -> AppRef {
        let app = try await base.open(application: application)
        let window = ScreenElement(id: ElementID(rawValue: "window"), role: .window, rawRole: "AXWindow",
                                   frame: Rect(x: 0, y: 0, width: 230, height: 400), isFocused: true, app: app)
        var opened = AccessibilitySnapshot(app: app, elements: [window], capturedAt: Date())
        opened.focusedElement = window.id
        screen.setSnapshots([opened], frontmost: app)
        return app
    }

    func open(url: URL) async throws { try await base.open(url: url) }
    func open(url: URL, with application: AppRef) async throws { try await base.open(url: url, with: application) }
    func activate(_ app: AppRef) async throws { try await base.activate(app) }
    func runningApplications() async throws -> [AppRef] { try await base.runningApplications() }
}
