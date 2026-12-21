import Foundation
import Testing

/// Where the Mac tests run.
///
/// The GitHub macOS runner has an Aqua session and Accessibility, but not a real desktop: there, building real
/// events took over 7 s, the frontmost app had no elements, and a real click blew its time limit. So every test
/// that posts or taps real events (`CGEvent`), reads or acts through real accessibility (the own process's
/// included), opens a real window or panel, launches a real app or captures the screen runs only on a real
/// desktop. A test that only builds an event, a window that is never shown, or a fake environment runs everywhere.
enum TestEnvironment {
    /// False on CI (`CI` or `GITHUB_ACTIONS` defined), unless `VERSAILLES_REAL_DESKTOP_TESTS=1` asks for them.
    static let realDesktop = isRealDesktop(ProcessInfo.processInfo.environment)

    /// The comment of every `.enabled(if: TestEnvironment.realDesktop, …)`.
    static let realDesktopOnly: Comment =
        "Needs the real desktop (events, accessibility, windows); off on CI unless VERSAILLES_REAL_DESKTOP_TESTS=1."

    /// Running on CI (`CI` or `GITHUB_ACTIONS` defined).
    static let onCI = isCI(ProcessInfo.processInfo.environment)

    /// Ceiling of a wait for a test signal. Only a ceiling: the wait ends as soon as the signal comes. A CI machine
    /// can stall for seconds, so the ceiling there is higher; the checks after the wait do not change.
    static let signalWaitLimit: Duration = onCI ? .seconds(60) : .seconds(5)

    static func isCI(_ environment: [String: String]) -> Bool {
        environment["CI"] != nil || environment["GITHUB_ACTIONS"] != nil
    }

    static func isRealDesktop(_ environment: [String: String]) -> Bool {
        environment["VERSAILLES_REAL_DESKTOP_TESTS"] == "1" || !isCI(environment)
    }
}

@Suite("Test environment")
struct TestEnvironmentTests {
    @Test func ciTurnsTheRealDesktopTestsOffUnlessAskedFor() {
        #expect(TestEnvironment.isRealDesktop([:]))
        #expect(!TestEnvironment.isRealDesktop(["CI": "true"]))
        #expect(!TestEnvironment.isRealDesktop(["GITHUB_ACTIONS": "true"]))
        #expect(!TestEnvironment.isRealDesktop(["CI": ""]))
        #expect(TestEnvironment.isRealDesktop(["CI": "true", "VERSAILLES_REAL_DESKTOP_TESTS": "1"]))
        #expect(!TestEnvironment.isRealDesktop(["GITHUB_ACTIONS": "true", "VERSAILLES_REAL_DESKTOP_TESTS": "0"]))
    }

    @Test func theSignalCeilingIsHigherOnCI() {
        #expect(TestEnvironment.signalWaitLimit == (TestEnvironment.onCI ? .seconds(60) : .seconds(5)))
    }
}
