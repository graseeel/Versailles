import Foundation
import Testing
@testable import VersaillesMac

/// Field test, 21/12/2026: the agent test mode left Versailles itself in front when it opened, so every request
/// aimed at its own window and the gate refused it ("Não posso clicar na janela do próprio Versailles"). The mode
/// keeps the app that was in front before it opened and brings that app back before each request.
@Suite("Agent test: the app in front before the test")
@MainActor
struct AgentTestFrontApplicationTests {
    private static let own: pid_t = 100
    private static let editor = AgentTestFrontApplication.Running(pid: 200, bundleID: "dev.test.editor")
    private static let browser = AgentTestFrontApplication.Running(pid: 300, bundleID: "dev.test.browser")

    /// The front, as the system reports it; `activate` brings an app forward only when `obeys`, as a busy Mac may not.
    private final class System {
        var front: AgentTestFrontApplication.Running?
        var running: Set<pid_t> = [200, 300]
        var obeys = true
        var activations: [pid_t] = []
        var waits = 0
    }

    private func keeper(_ system: System) -> AgentTestFrontApplication {
        AgentTestFrontApplication(
            ownPID: Self.own,
            frontmost: { system.front },
            activate: { app in
                guard system.running.contains(app.pid) else { return false }
                system.activations.append(app.pid)
                if system.obeys { system.front = app }
                return true
            },
            pause: { _ in system.waits += 1 }
        )
    }

    @Test func itKeepsTheAppInFrontAtLaunchAndBringsItBackBeforeARequest() async {
        let system = System()
        system.front = Self.editor
        let front = keeper(system)
        front.recordNow()
        system.front = .init(pid: Self.own, bundleID: "dev.versailles")  // the test opened and took the front
        #expect(await front.restore() == .broughtToFront)
        #expect(system.activations == [Self.editor.pid])
        #expect(system.front == Self.editor)
    }

    @Test func versaillesItselfIsNeverTheAppToGiveTheFrontBackTo() async {
        let system = System()
        system.front = .init(pid: Self.own, bundleID: "dev.versailles")
        let front = keeper(system)
        front.recordNow()
        #expect(front.recorded == nil)
        #expect(await front.restore() == .nothingRecorded)
        #expect(system.activations.isEmpty)
    }

    @Test func anAppAlreadyInFrontIsLeftAlone() async {
        let system = System()
        system.front = Self.editor
        let front = keeper(system)
        front.recordNow()
        #expect(await front.restore() == .alreadyInFront)
        #expect(system.activations.isEmpty)
    }

    /// "Open one app and make something in it": the first part runs while the second is still being said.
    @Test func anAppTheRequestOpenedKeepsTheFront() async {
        let system = System()
        system.front = Self.editor
        let front = keeper(system)
        front.recordNow()
        system.front = .init(pid: Self.own, bundleID: "dev.versailles")
        #expect(await front.restore() == .broughtToFront)
        system.front = Self.browser
        #expect(await front.restore() == .anotherAppInFront)
        #expect(system.front == Self.browser)
        #expect(system.activations == [Self.editor.pid], "only the first time")
        #expect(system.waits == 0)
    }

    @Test func anAppThatQuitIsSaidAndNothingElseIsBroughtForward() async {
        let system = System()
        system.front = Self.editor
        let front = keeper(system)
        front.recordNow()
        system.running.remove(Self.editor.pid)
        system.front = .init(pid: Self.own, bundleID: "dev.versailles")
        #expect(await front.restore() == .gone)
        #expect(system.activations.isEmpty)
    }

    @Test func anAppThatDoesNotComeForwardEndsTheWaitWithoutAClock() async {
        let system = System()
        system.front = Self.editor
        let front = keeper(system)
        front.recordNow()
        system.front = .init(pid: Self.own, bundleID: "dev.versailles")
        system.obeys = false
        #expect(await front.restore() == .notInFront)
        #expect(system.waits == AgentTestFrontApplication.checks)
    }
}
