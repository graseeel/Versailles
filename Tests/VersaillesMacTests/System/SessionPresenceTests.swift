#if canImport(AppKit)
import AppKit
#endif
import Foundation
import Testing
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

/// Portable rules of `SessionPresence`, shared between Mac and Windows.
@Suite("Session presence rules", .timeLimit(.minutes(2)))
@MainActor
struct SharedSessionPresenceTests {
    private final class ManualSleep: @unchecked Sendable {
        private let lock = NSLock()
        private var waiters: [CheckedContinuation<Void, Error>] = []

        var pending: Int { lock.withLock { waiters.count } }

        func sleep(for _: Duration) async throws {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { waiters.append(continuation) }
            }
        }

        func fireAll() {
            let current = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
                defer { waiters = [] }
                return waiters
            }
            for waiter in current { waiter.resume() }
        }

        deinit { fireAll() }
    }

    @MainActor
    private final class Harness {
        var facts = SessionPresence.Facts(locked: false, onScreen: true)
        let sleep = ManualSleep()
        private var sink: (@MainActor @Sendable (SessionPresence.Signal) -> Void)?
        private(set) var stopped = false

        lazy var presence = SessionPresence(
            observe: { [unowned self] deliver in
                self.sink = deliver
                self.stopped = false
                return { [weak self] in
                    self?.sink = nil
                    self?.stopped = true
                }
            },
            read: { [unowned self] in facts },
            settle: .seconds(1),
            sleep: { [sleep] in try await sleep.sleep(for: $0) }
        )

        func send(_ signal: SessionPresence.Signal) {
            sink?(signal)
        }
    }

    @Test func everyAbsenceStopsAndSettledReturnResumes() async {
        let harness = Harness()
        var changes: [Bool] = []
        harness.presence.start { changes.append($0) }
        #expect(harness.presence.isPresent)

        for (gone, back) in [
            (SessionPresence.Signal.willSleep, SessionPresence.Signal.didWake),
            (.displayOff, .displayOn),
            (.sessionResigned, .sessionActivated),
        ] {
            changes = []
            harness.send(gone)
            #expect(changes == [false])
            #expect(!harness.presence.isPresent)
            harness.send(back)
            #expect(!harness.presence.isPresent, "must wait settle window in case a lock follows")
            while harness.sleep.pending == 0 { await Task.yield() }
            harness.sleep.fireAll()
            while !harness.presence.isPresent { await Task.yield() }
            #expect(changes == [false, true])
        }
        harness.presence.stop()
        #expect(harness.stopped)
    }

    @Test func wakingUpLockedRemainsAbsentUntilUnlocked() async {
        let harness = Harness()
        harness.presence.start { _ in }
        harness.send(.willSleep)
        harness.facts.locked = true
        harness.send(.didWake)
        while harness.sleep.pending == 0 { await Task.yield() }
        harness.sleep.fireAll()
        while harness.presence.absences != [.locked] { await Task.yield() }
        #expect(harness.presence.absences == [.locked])
        #expect(!harness.presence.isPresent)

        harness.facts.locked = false
        harness.send(.screenUnlocked)
        #expect(harness.presence.isPresent)
        harness.presence.stop()
    }

    @Test func confirmPresentCatchesALockBeforeItsNotificationArrives() {
        let harness = Harness()
        var changes: [Bool] = []
        harness.presence.start { changes.append($0) }
        #expect(harness.presence.confirmPresent())

        harness.facts.locked = true
        #expect(!harness.presence.confirmPresent())
        #expect(harness.presence.absences == [.locked])
        #expect(changes == [false])
        harness.presence.stop()
    }

    #if canImport(AppKit)
    @Test func macNotificationsDrivePresenceAndStopUnregisters() async {
        let workspace = NotificationCenter()
        let distributed = NotificationCenter()
        let harness = Harness()
        let sleep = harness.sleep
        let presence = SessionPresence(
            workspace: workspace,
            distributed: distributed,
            read: { harness.facts },
            settle: .seconds(1),
            sleep: { [sleep] in try await sleep.sleep(for: $0) }
        )
        var changes: [Bool] = []
        presence.start { changes.append($0) }
        #expect(presence.isPresent)

        for (gone, back) in [
            (NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification),
            (NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification),
            (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification),
        ] {
            changes = []
            workspace.post(name: gone, object: nil)
            #expect(changes == [false], "before the notification returns: the Mac may be going to sleep")
            workspace.post(name: back, object: nil)
            #expect(!presence.isPresent, "not yet: the lock may be announced right after")
            while sleep.pending == 0 { await Task.yield() }
            sleep.fireAll()
            while !presence.isPresent { await Task.yield() }
            #expect(changes == [false, true])
        }

        changes = []
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        harness.facts.locked = true
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        while sleep.pending == 0 { await Task.yield() }
        sleep.fireAll()
        while presence.absences != [.locked] { await Task.yield() }
        #expect(presence.absences == [.locked])
        distributed.post(name: SessionPresence.screenUnlocked, object: nil)
        #expect(presence.isPresent)

        changes = []
        distributed.post(name: SessionPresence.screenLocked, object: nil)
        #expect(changes == [false] && presence.absences == [.locked])
        distributed.post(name: SessionPresence.screenUnlocked, object: nil)
        #expect(changes == [false, true] && presence.isPresent)
        presence.stop()

        changes = []
        harness.facts = .init(locked: true, onScreen: false)
        presence.start { changes.append($0) }
        #expect(presence.absences == [.locked, .otherUser])
        presence.stop()
        #expect(!presence.isObserving)
        for name in [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ] {
            workspace.post(name: name, object: nil)
        }
        distributed.post(name: SessionPresence.screenLocked, object: nil)
        #expect(presence.absences.isEmpty && changes.isEmpty)
    }
    #endif
}
