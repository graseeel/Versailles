import AppKit
import VersaillesCore

/// The system's default web browser, as Launch Services knows it: the app that opens an https address.
enum DefaultBrowser {
    @Sendable static func current() -> FastPathApplication? {
        guard let probe = URL(string: "https://example.com"),
              let appURL = NSWorkspace.shared.urlForApplication(toOpen: probe),
              let bundle = Bundle(url: appURL),
              let bundleID = bundle.bundleIdentifier else { return nil }
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? appURL.deletingPathExtension().lastPathComponent
        return FastPathApplication(displayName: name, bundleID: bundleID)
    }
}

/// Whether an app is running, by its bundle identifier.
enum RunningApplication {
    @Sendable static func isRunning(bundleID: String) -> Bool? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains { !$0.isTerminated }
    }
}
