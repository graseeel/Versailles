import ApplicationServices
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesMac

// Each guard that keeps accessibility requests away from Versailles' own process, checked on its own
// (Saint-Simon, A4): every test below fails when its guard alone is removed, because the other layers are
// replaced by fakes or bypassed. No TCC, no window server, no Aqua. The mutation record is in
// `docs/arquitetura/notas-2/lenotre.md`, "Revisão e correções (Vauban)".

private let ownPID = ProcessInfo.processInfo.processIdentifier
private let ownApp = AppRef(bundleID: "dev.versailles.testhost", name: "Versailles", pid: ownPID)
private let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 4_242)
private let notes = AppRef(bundleID: "com.apple.Notes", name: "Notes", pid: 4_343)

/// Records the pids the change center tries to observe; never touches AX.
private final class RecordingObserver: AccessibilityApplicationObserving, @unchecked Sendable {
    private let pid: pid_t
    private let installed: MacLockedState<[pid_t]>

    init(pid: pid_t, installed: MacLockedState<[pid_t]>) {
        self.pid = pid
        self.installed = installed
    }

    var isInstalled: Bool { true }
    func install() { installed.withValue { $0.append(pid) } }
    func invalidate() {}
}

private func recordingCenter(
    installed: MacLockedState<[pid_t]>,
    runningApplications: @escaping @Sendable () async -> [AppRef],
    lifecycleEvents: @escaping @Sendable () -> AsyncStream<AccessibilityChangeCenter.ApplicationLifecycleEvent> = {
        AsyncStream { _ in }
    }
) -> AccessibilityChangeCenter {
    AccessibilityChangeCenter(
        logSink: FakeLogSink(),
        excludedProcessID: ownPID,
        runningApplications: runningApplications,
        applicationLifecycleEvents: lifecycleEvents,
        makeObserver: { app, _ in RecordingObserver(pid: app.pid, installed: installed) }
    )
}

/// Runs `body` with guard refusals recorded instead of failing the debug assertion.
private func recordingRefusals<T>(_ body: () throws -> T) rethrows -> (result: T, refusals: [String]) {
    let refusals = MacLockedState<[String]>([])
    let result = try OwnProcessAccessibility.$refusalObserver.withValue({ message in
        refusals.withValue { $0.append(message) }
    }, operation: body)
    return (result, refusals.read { $0 })
}

private func finishes(_ stream: AsyncStream<AccessibilityChange>, within timeout: Duration) async -> Bool {
    await withTaskGroup(of: Bool.self) { group in
        group.addTask {
            for await _ in stream {}
            return true
        }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return false
        }
        let first = await group.next() ?? false
        group.cancelAll()
        return first
    }
}

@Suite("Own-process accessibility guards, one at a time")
struct OwnProcessGuardTests {
    /// M5: `AXAccessibilityReader.changes(for:)` finishes the own-process stream itself, before any
    /// change center exists. Without it the center's own filters keep the stream open and silent.
    @Test func readerFinishesTheOwnProcessChangeStreamWithoutAChangeCenter() async {
        let reader = AXAccessibilityReader(
            logSink: FakeLogSink(),
            nowNanoseconds: { DispatchTime.now().uptimeNanoseconds },
            environment: AccessibilityProcessEnvironment(
                isProcessTrusted: { true },
                frontmostApplication: { mail },
                isOwnProcessActive: { false },
                windows: { [] }
            )
        )
        #expect(await finishes(reader.changes(for: ownApp), within: .seconds(2)))
        #expect(!reader.testingHasChangeCenter)
    }

    /// M6: the subscription filter of the change center. An explicit own-app subscription starts no
    /// refresh loop, so only this filter stands between the request and an observer for the own pid.
    @Test func changeCenterSubscriptionNeverInstallsAnObserverForTheOwnProcess() async {
        let installed = MacLockedState<[pid_t]>([])
        let center = recordingCenter(installed: installed, runningApplications: { [] })
        defer { center.stop() }
        let (stream, continuation) = AsyncStream<AccessibilityChange>.makeStream()
        _ = stream

        await center.addSubscriber(id: UUID(), app: ownApp, continuation: continuation)
        await center.addSubscriber(id: UUID(), app: mail, continuation: continuation)
        await center.testingDrainObserverRunLoop()

        #expect(installed.read { $0 } == [mail.pid])
    }

    /// M7: the filter of the lifecycle refresh. The subscription sees only Mail; the refresh then sees the own
    /// process ahead of Notes, so when Notes is installed the own pid would already have been.
    @Test func changeCenterRefreshNeverInstallsAnObserverForTheOwnProcess() async throws {
        let installed = MacLockedState<[pid_t]>([])
        let calls = MacLockedState(0)
        let events = AsyncStream<AccessibilityChangeCenter.ApplicationLifecycleEvent>.makeStream()
        let center = recordingCenter(installed: installed, runningApplications: {
            let call = calls.withValue { value -> Int in
                value += 1
                return value
            }
            return call == 1 ? [mail] : [ownApp, notes]
        }, lifecycleEvents: { events.stream })
        defer { center.stop() }
        let (stream, continuation) = AsyncStream<AccessibilityChange>.makeStream()
        _ = stream

        await center.addSubscriber(id: UUID(), app: nil, continuation: continuation)
        events.continuation.yield(.terminated)
        let deadline = ContinuousClock.now + .seconds(5)
        while !installed.read({ $0.contains(notes.pid) }), ContinuousClock.now < deadline {
            await center.testingDrainObserverRunLoop()
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(installed.read { $0 } == [mail.pid, notes.pid])
    }

    /// Without a lifecycle event the all-applications observer never looks at the process list
    /// again: no polling. A launch event installs the new application's observer.
    @Test func changeCenterRescansOnlyWhenAnApplicationLifecycleEventArrives() async throws {
        let installed = MacLockedState<[pid_t]>([])
        let calls = MacLockedState(0)
        let events = AsyncStream<AccessibilityChangeCenter.ApplicationLifecycleEvent>.makeStream()
        let center = recordingCenter(installed: installed, runningApplications: {
            let call = calls.withValue { value -> Int in
                value += 1
                return value
            }
            // Calls 1 and 2 are the subscription and its closing rescan; Notes appears afterwards.
            return call <= 2 ? [mail] : [mail, notes]
        }, lifecycleEvents: { events.stream })
        defer { center.stop() }
        let (stream, continuation) = AsyncStream<AccessibilityChange>.makeStream()
        _ = stream

        await center.addSubscriber(id: UUID(), app: nil, continuation: continuation)
        try await Task.sleep(for: .seconds(4))
        await center.testingDrainObserverRunLoop()
        // The old poll would have rescanned (and installed Notes) within 3 s.
        #expect(!installed.read { $0.contains(notes.pid) })

        events.continuation.yield(.launched)
        let deadline = ContinuousClock.now + .seconds(5)
        while !installed.read({ $0.contains(notes.pid) }), ContinuousClock.now < deadline {
            await center.testingDrainObserverRunLoop()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(installed.read { $0.contains(notes.pid) })
    }

    /// M8: `AccessibilityObservedApplication.install()` refuses the own pid before `AXObserverCreate`.
    /// The center is bypassed: the observer is built and installed directly.
    @Test func observerInstallRefusesTheOwnProcess() {
        let center = AccessibilityChangeCenter(logSink: FakeLogSink())
        defer { center.stop() }
        let observer = AccessibilityObservedApplication(pid: ownPID, app: ownApp, center: center)

        let (_, refusals) = recordingRefusals { observer.install() }

        #expect(refusals == ["Accessibility observer requested for Versailles' own process"])
        #expect(!observer.isInstalled)
    }

    /// M9: `permitsRequest` itself. Creating an application element and reading its pid send nothing.
    @Test func permitsRequestRefusesOnlyTheOwnProcess() {
        let (own, ownRefusals) = recordingRefusals {
            OwnProcessAccessibility.permitsRequest(to: AXUIElementCreateApplication(ownPID), operation: "probe")
        }
        #expect(!own)
        #expect(ownRefusals == ["Accessibility request to Versailles' own process refused: probe"])

        let (external, externalRefusals) = recordingRefusals {
            OwnProcessAccessibility.permitsRequest(to: AXUIElementCreateApplication(mail.pid), operation: "probe")
        }
        #expect(external)
        #expect(externalRefusals.isEmpty)
    }

    /// M9 at the call sites: every AX read of the attribute reader, and the change center's role lookup,
    /// refuses an own-process element through `permitsRequest`, with its own operation name.
    @Test func attributeReadsRefuseTheOwnProcessAtEveryCallSite() {
        let element = AXUIElementCreateApplication(ownPID)
        let attributes = AXAttributeReader(messagingTimeout: 0.05)

        let (copied, copyRefusals) = recordingRefusals { attributes.copyAttributeResult(element, "AXRole") }
        #expect(copied.value == nil)
        #expect(copied.error == .cannotComplete)
        #expect(copyRefusals == ["Accessibility request to Versailles' own process refused: read AXRole"])

        let (actions, actionRefusals) = recordingRefusals { attributes.actionNames(element) }
        #expect(actions.isEmpty)
        #expect(actionRefusals == ["Accessibility request to Versailles' own process refused: read action names"])

        let (draft, draftRefusals) = recordingRefusals { attributes.copyDraftAttributeValues(element) }
        #expect(draft == nil)
        #expect(draftRefusals == ["Accessibility request to Versailles' own process refused: read element attributes"])

        let (role, roleRefusals) = recordingRefusals { AccessibilityChangeCenter.role(of: element) }
        #expect(role == nil)
        #expect(roleRefusals == ["Accessibility request to Versailles' own process refused: read AXRole of a destroyed element"])
    }
}
