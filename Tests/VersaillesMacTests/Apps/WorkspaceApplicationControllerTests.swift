import Foundation
import Testing
import VersaillesCore
import VersaillesMac

@Suite("WorkspaceApplicationController")
struct WorkspaceApplicationControllerTests {
    @Test func recognizesBundleIdentifiers() {
        #expect(ApplicationResolutionHelper.looksLikeBundleID("com.apple.Safari"))
        #expect(ApplicationResolutionHelper.looksLikeBundleID("dev.versailles.testhost"))
        #expect(!ApplicationResolutionHelper.looksLikeBundleID("Safari"))
        #expect(!ApplicationResolutionHelper.looksLikeBundleID("/Applications/Safari.app"))
        #expect(!ApplicationResolutionHelper.looksLikeBundleID("My App"))
        #expect(!ApplicationResolutionHelper.looksLikeBundleID(""))
    }

    @Test func validatesURLSchemeBeforeOpening() throws {
        let valid = try #require(URL(string: "https://example.com"))
        try ApplicationResolutionHelper.validateURL(valid)

        let invalid = try #require(URL(string: "example.com/no-scheme"))
        do {
            try ApplicationResolutionHelper.validateURL(invalid)
            Issue.record("Expected invalidInput for URL without scheme")
        } catch let error as VersaillesError {
            guard case .invalidInput = error else {
                Issue.record("Expected invalidInput, got \(error)")
                return
            }
        } catch {
            Issue.record("Expected VersaillesError.invalidInput, got \(error)")
        }
    }

    @Test func sortsApplicationsDeterministicallyByNameThenPID() {
        let apps = [
            AppRef(bundleID: "b", name: "Safari", pid: 20),
            AppRef(bundleID: "a", name: "finder", pid: 10),
            AppRef(bundleID: "c", name: "Safari", pid: 5),
        ]
        let sorted = ApplicationResolutionHelper.sortedApps(apps)
        #expect(sorted.map(\.pid) == [10, 5, 20])
    }

    @Test func openRejectsEmptyAndUnknownApplicationNames() async {
        let controller = WorkspaceApplicationController()

        do {
            _ = try await controller.open(application: "   ")
            Issue.record("Expected invalidInput for blank app name")
        } catch let error as VersaillesError {
            guard case .invalidInput = error else {
                Issue.record("Expected invalidInput, got \(error)")
                return
            }
        } catch {
            Issue.record("Expected VersaillesError.invalidInput, got \(error)")
        }

        do {
            _ = try await controller.open(application: "dev.versailles.definitely-nonexistent-app")
            Issue.record("Expected invalidInput for unknown app")
        } catch let error as VersaillesError {
            guard case .invalidInput = error else {
                Issue.record("Expected invalidInput, got \(error)")
                return
            }
        } catch {
            Issue.record("Expected VersaillesError.invalidInput, got \(error)")
        }
    }

    @Test func activateRejectsMissingPIDAndUnknownApp() async {
        let controller = WorkspaceApplicationController()
        let missing = AppRef(bundleID: "dev.versailles.missing", name: "MissingApp", pid: 999_999)

        do {
            try await controller.activate(missing)
            Issue.record("Expected invalidInput for non-running app")
        } catch let error as VersaillesError {
            guard case .invalidInput = error else {
                Issue.record("Expected invalidInput, got \(error)")
                return
            }
        } catch {
            Issue.record("Expected VersaillesError.invalidInput, got \(error)")
        }
    }

    @Test func runningApplicationsReturnsSortedNonEmptyOrValidList() async throws {
        let controller = WorkspaceApplicationController()
        let running = try await controller.runningApplications()
        let sorted = ApplicationResolutionHelper.sortedApps(running)
        #expect(running == sorted)
        #expect(running.allSatisfy { $0.pid > 0 })
    }

    @Test func verifiesPIDIdentityMatchesBundleOrName() {
        let withBundle = AppRef(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 123)
        #expect(
            ApplicationResolutionHelper.verifyPIDIdentity(
                expected: withBundle,
                actualBundleID: "com.apple.TextEdit",
                actualName: "TextEdit"
            ) == .match
        )
        guard case .mismatch = ApplicationResolutionHelper.verifyPIDIdentity(
            expected: withBundle,
            actualBundleID: "com.apple.Calculator",
            actualName: "Calculator"
        ) else {
            Issue.record("Expected mismatch when PID belongs to another bundle")
            return
        }

        let withoutBundle = AppRef(bundleID: nil, name: "TextEdit", pid: 123)
        #expect(
            ApplicationResolutionHelper.verifyPIDIdentity(
                expected: withoutBundle,
                actualBundleID: "com.apple.TextEdit",
                actualName: "textedit"
            ) == .match
        )
        guard case .mismatch = ApplicationResolutionHelper.verifyPIDIdentity(
            expected: withoutBundle,
            actualBundleID: "com.apple.Calculator",
            actualName: "Calculator"
        ) else {
            Issue.record("Expected mismatch when PID name differs")
            return
        }
    }

    /// Launches a real app (`TemporaryApp`).
    @Test(.enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly))
    func activateRejectsRecycledPIDBelongingToDifferentBundle() async throws {
        // The pid of an app this test launched, never one of the person's: should the identity check break, no
        // app of theirs comes forward.
        let app = try TemporaryApp(name: "Lunaber")
        defer { app.remove() }
        let victim = try await app.launch()
        let controller = WorkspaceApplicationController(searchRoots: [])
        let staleRef = AppRef(
            bundleID: "dev.versailles.definitely-different-bundle",
            name: "DifferentApp",
            pid: victim.processIdentifier
        )
        do {
            try await controller.activate(staleRef)
            Issue.record("Expected invalidInput for recycled PID")
        } catch let error as VersaillesError {
            guard case let .invalidInput(message) = error else {
                Issue.record("Expected invalidInput, got \(error)")
                return
            }
            #expect(message.localizedCaseInsensitiveContains("recycled") || message.contains("\(victim.processIdentifier)"))
        } catch {
            Issue.record("Expected VersaillesError.invalidInput, got \(error)")
        }
    }
}
