import CWinUIA
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesWindows

@Suite("WindowsAccessibilityReader own-process detection")
struct WindowsAccessibilityOwnProcessTests {
    @Test("console-hosted reader includes the current pid among own processes")
    func consoleHosted() {
        let reader = WindowsAccessibilityReader(includeConsoleHostsAsOwn: true)
        #expect(reader.ownProcessIDs.contains(ProcessInfo.processInfo.processIdentifier))
    }

    @Test("desktop reader treats only the current pid as its own UI")
    func desktopOnly() {
        let reader = WindowsAccessibilityReader(includeConsoleHostsAsOwn: false)
        #expect(reader.ownProcessIDs == [ProcessInfo.processInfo.processIdentifier])
    }
}

@Suite("WindowsAccessibilityReader streams and pinning")
struct WindowsAccessibilityStreamTests {
    /// The rows of the lists of older programs have no identity of their own.
    @Test func whatHasNoIdentityIsKnownByItsPlace() {
        #expect(versailles_uia_is_descendant_of("42,1", "42,1/5") == 1)
        #expect(versailles_uia_is_descendant_of("42,1/5", "42,1/5/0") == 1)
        #expect(versailles_uia_is_descendant_of("42,1", "42,15/5") == 0)
        #expect(versailles_uia_is_descendant_of("42,1/5", "42,1/55") == 0)
    }

    @Test("changes(for:) on an own-process app finishes immediately", .timeLimit(.minutes(1)))
    func ownAppChangesFinish() async {
        let reader = WindowsAccessibilityReader(includeConsoleHostsAsOwn: false)
        let app = AppRef(bundleID: nil, name: "self", pid: ProcessInfo.processInfo.processIdentifier)
        var received = 0
        for await _ in reader.changes(for: app) {
            received += 1
        }
        #expect(received == 0)
    }

    @Test("pin on a vanished runtime id throws ApprovedElementError.vanished")
    func pinVanished() async {
        let reader = WindowsAccessibilityReader()
        let element = ScreenElement(
            id: ElementID(rawValue: "999999,888888,777777"),
            role: .button,
            rawRole: "button"
        )
        do {
            _ = try await reader.pin(element)
            Issue.record("expected ApprovedElementError.vanished")
        } catch let error as ApprovedElementError {
            guard case .vanished(let id) = error else {
                Issue.record("expected .vanished, got \(error)")
                return
            }
            #expect(id == element.id)
        } catch {
            Issue.record("expected ApprovedElementError, got \(error)")
        }
    }
}
