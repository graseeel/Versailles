import CWinNative
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport
import WinSDK
@testable import VersaillesWindows

private final class MouseTestRouter: TurnRouter, @unchecked Sendable {
    let steps: [ActionStep]
    init(steps: [ActionStep]) { self.steps = steps }
    func warmUp() async {}
    func speculate(transcript: Transcript, context: RoutingContext) async -> PreparedRoute? { nil }
    func cancelSpeculation() async {}
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        .local(steps: steps)
    }
    func route(transcript: Transcript, context: RoutingContext, preparedRoute: PreparedRoute?) async throws -> TurnRoute {
        .local(steps: steps)
    }
}

private struct PopupUnderCursor {
    let window: HWND

    static func open(centeredAt point: Point) -> PopupUnderCursor? {
        let ready = DispatchSemaphore(value: 0)
        let box = OSAllocatedUnfairLock<HWND?>(initialState: nil)
        let className = "VersaillesMousePopup-\(UUID().uuidString)"
        Thread.detachNewThread {
            className.withWide { name in
                var kind = WNDCLASSW()
                kind.lpszClassName = name
                kind.hInstance = GetModuleHandleW(nil)
                kind.lpfnWndProc = { hwnd, message, wide, long in
                    if message == UINT(WM_DESTROY) { PostQuitMessage(0) }
                    return DefWindowProcW(hwnd, message, wide, long)
                }
                RegisterClassW(&kind)
                let hwnd = CreateWindowExW(
                    DWORD(WS_EX_TOPMOST) | DWORD(WS_EX_TOOLWINDOW) | DWORD(WS_EX_NOACTIVATE),
                    name,
                    nil,
                    DWORD(WS_POPUP) | DWORD(WS_VISIBLE),
                    Int32(point.x) - 40,
                    Int32(point.y) - 40,
                    80,
                    80,
                    nil,
                    nil,
                    GetModuleHandleW(nil),
                    nil
                )
                box.withLock { $0 = hwnd }
            }
            ready.signal()
            var message = MSG()
            while GetMessageW(&message, nil, 0, 0) {
                TranslateMessage(&message)
                DispatchMessageW(&message)
            }
            className.withWide { _ = UnregisterClassW($0, GetModuleHandleW(nil)) }
        }
        ready.wait()
        guard let hwnd = box.withLock({ $0 }) else { return nil }
        return PopupUnderCursor(window: hwnd)
    }

    func close() {
        PostMessageW(window, UINT(WM_CLOSE), 0, 0)
    }
}

@Suite("Windows mouse move interrupt")
struct WindowsMouseMoveInterruptTests {
    private static let tag = WindowsInputDriver.defaultAgentTag
    private static let move = UInt32(WM_MOUSEMOVE)
    private static let leftDown = UInt32(WM_LBUTTONDOWN)
    private static let injected = UInt32(LLMHF_INJECTED)
    private static let lowerInjected = UInt32(LLMHF_LOWER_IL_INJECTED)

    private func makeFilter(at point: (Int32, Int32)? = (200, 200)) -> versailles_win_mouse_filter {
        var filter = versailles_win_mouse_filter()
        filter.agent_tag = Self.tag
        if let point {
            filter.has_position = 1
            filter.anchor_x = point.0
            filter.anchor_y = point.1
            filter.last_x = point.0
            filter.last_y = point.1
        }
        return filter
    }

    private func makeAssembly() throws -> (WindowsSessionAssembly, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-mouse-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = ConfigurationStore(fileURL: dir.appendingPathComponent("providers.json"))
        let assembly = WindowsSessionAssembly(
            includeConsoleHostsAsOwn: false,
            secrets: InMemorySecretStore(),
            configurationStore: store,
            voicesFolder: folderWithNoVoices(),
            presence: { SessionPresence(observe: { _ in {} }, read: { .init(locked: false, onScreen: true) }) }
        )
        return (assembly, dir)
    }

    private func waitUntil(_ condition: @escaping @Sendable () async -> Bool) async -> Bool {
        for _ in 0..<250 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    // MARK: - Low-level mouse filter (hooks.cpp)

    @Test("real mouse movement past the deadzone triggers immediately, even as the first move")
    func firstRealMoveTriggersImmediately() {
        var filter = makeFilter(at: (200, 200))
        let kind = versailles_win_hooks_classify_mouse(&filter, Self.move, 220, 200, 0, 0, 5, 96)
        #expect(kind == 1)
    }

    @Test("deadzone keeps the same apparent logical distance at 100%, 150%, and 200% monitor scale")
    func deadzoneScalesWithMonitorDPI() {
        for (dpi, below, atThreshold) in [(UInt32(96), Int32(5), Int32(6)), (144, 8, 9), (192, 11, 12), (0, 5, 6)] {
            var belowFilter = makeFilter(at: (500, 500))
            #expect(
                versailles_win_hooks_classify_mouse(&belowFilter, Self.move, 500 + below, 500, 0, 0, 100, dpi) == -1,
                "dpi=\(dpi) should ignore \(below) px"
            )
            var triggerFilter = makeFilter(at: (500, 500))
            #expect(
                versailles_win_hooks_classify_mouse(&triggerFilter, Self.move, 500 + atThreshold, 500, 0, 0, 100, dpi) == 1,
                "dpi=\(dpi) should trigger at \(atThreshold) px"
            )
        }
        // At 200% scale, 6 physical px is only 3 logical px and must not stop work.
        var hidpi = makeFilter(at: (500, 500))
        #expect(versailles_win_hooks_classify_mouse(&hidpi, Self.move, 506, 500, 0, 0, 100, 192) == -1)
    }

    @Test("cached monitor DPI lookup picks the monitor containing the cursor or the nearest edge")
    func monitorDpiLookupMatchesCursorMonitorAndNearestEdge() {
        let monitors = [
            versailles_win_monitor_dpi(left: 0, top: 0, right: 1920, bottom: 1080, dpi: 96),
            versailles_win_monitor_dpi(left: 1920, top: 0, right: 5760, bottom: 2160, dpi: 192),
            versailles_win_monitor_dpi(left: -2560, top: 0, right: 0, bottom: 1440, dpi: 144),
        ]
        monitors.withUnsafeBufferPointer { buffer in
            #expect(versailles_win_hooks_dpi_at(buffer.baseAddress, buffer.count, 500, 500) == 96)
            #expect(versailles_win_hooks_dpi_at(buffer.baseAddress, buffer.count, 2500, 900) == 192)
            #expect(versailles_win_hooks_dpi_at(buffer.baseAddress, buffer.count, -100, 700) == 144)
            #expect(versailles_win_hooks_dpi_at(buffer.baseAddress, buffer.count, -2570, 700) == 144)
            #expect(versailles_win_hooks_dpi_at(buffer.baseAddress, buffer.count, 5770, 900) == 192)
        }
        #expect(versailles_win_hooks_dpi_at(nil, 0, 500, 500) == 96)
    }

    @Test("zero-displacement WM_MOUSEMOVE never triggers")
    func zeroDisplacementNeverTriggers() {
        var filter = makeFilter(at: (300, 300))
        for t in stride(from: Int64(0), through: 5_000, by: 100) {
            #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 300, 300, 0, 0, t, 96) == -1)
        }
    }

    @Test("optical mouse tremor of one or two pixels never triggers, even peak-to-peak")
    func opticalTremorNeverTriggers() {
        var filter = makeFilter(at: (500, 500))
        let jitter: [(Int32, Int32)] = [
            (501, 500), (500, 501), (501, 501), (502, 500), (500, 502),
            (502, 501), (502, 502), (500, 500), (499, 500), (498, 498),
            (502, 502), (499, 501), (501, 499), (500, 500),
        ]
        var now: Int64 = 100
        for (x, y) in jitter {
            #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, x, y, 0, 0, now, 96) == -1, "jitter (\(x), \(y))")
            now += 60
        }

        // Peak-to-peak across +-2 px starting from an extreme (-2, -2) -> (+2, +2): distance sqrt(32) = 5.66 px.
        var peakFilter = makeFilter(at: (498, 498))
        #expect(versailles_win_hooks_classify_mouse(&peakFilter, Self.move, 502, 502, 0, 0, 100, 96) == -1)
        #expect(versailles_win_hooks_classify_mouse(&peakFilter, Self.move, 498, 498, 0, 0, 200, 96) == -1)
    }

    @Test("the app's own movement never triggers, and subsequent zero-move or tremor at the new spot never triggers")
    func ownAppMoveUpdatesAnchorAndNeverTriggers() {
        var filter = makeFilter(at: (200, 200))
        // Agent moves cursor far away (both with LLMHF_INJECTED + agentTag, and with agentTag alone).
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 800, 500, Self.injected, Self.tag, 100, 96) == -1)
        // Windows sends a non-injected zero-displacement WM_MOUSEMOVE after a window opens under the cursor.
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 800, 500, 0, 0, 180, 96) == -1)
        // Optical mouse jitters 1-2 px at the new location.
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 801, 501, 0, 0, 260, 96) == -1)
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 802, 499, 0, 0, 340, 96) == -1)

        // Agent moves again with agentTag alone (without LLMHF_INJECTED) to verify dwExtraInfo itself filters.
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 120, 90, 0, Self.tag, 420, 96) == -1)
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 120, 90, 0, 0, 500, 96) == -1)
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 121, 91, 0, 0, 580, 96) == -1)

        // Injected moves from another process are also ignored and re-anchor.
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 600, 600, Self.lowerInjected, 0, 660, 96) == -1)
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 600, 600, 0, 0, 740, 96) == -1)
    }

    @Test("real user movement immediately after an agent move triggers without waiting for throttle")
    func realMoveRightAfterAgentMoveTriggersImmediately() {
        var filter = makeFilter(at: (200, 200))
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 700, 400, Self.injected, Self.tag, 100, 96) == -1)
        // Only 5 ms later, the person moves the mouse 15 px.
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 715, 400, 0, 0, 105, 96) == 1)
    }

    @Test("slow continuous real movement accumulating past the deadzone triggers")
    func slowContinuousRealMoveTriggers() {
        var filter = makeFilter(at: (400, 400))
        var triggeredAt: Int32?
        for step in Int32(1)...15 {
            let kind = versailles_win_hooks_classify_mouse(&filter, Self.move, 400 + step, 400, 0, 0, Int64(step) * 10, 96)
            if kind == 1 {
                triggeredAt = step
                break
            }
        }
        #expect(triggeredAt == 6)
    }

    @Test("sub-threshold tail movement before an idle pause does not combine with later optical tremor")
    func idlePauseReanchorsSubThresholdTail() {
        var filter = makeFilter(at: (300, 300))
        // Person stops moving with a 4 px sub-threshold tail.
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 304, 300, 0, 0, 100, 96) == -1)
        // 1 second later while the agent is acting, the optical mouse twitches 2 px in the same direction.
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 306, 300, 0, 0, 1_100, 96) == -1)
        // A real 10 px move from the resting spot still triggers immediately.
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 316, 300, 0, 0, 1_120, 96) == 1)
    }

    @Test("repeated continuous real moves are throttled to 40 ms intervals")
    func continuousMovesThrottleRepeatedEmissions() {
        var filter = makeFilter(at: (100, 100))
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 120, 100, 0, 0, 100, 96) == 1)
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 140, 100, 0, 0, 110, 96) == -1)
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 160, 100, 0, 0, 139, 96) == -1)
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 180, 100, 0, 0, 140, 96) == 1)
    }

    @Test("real mouse click returns 2 and updates the move anchor")
    func realClickUpdatesAnchor() {
        var filter = makeFilter(at: (100, 100))
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.leftDown, 450, 350, 0, 0, 100, 96) == 2)
        // Zero-displacement and 2 px jitter at click location do not emit a move.
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 450, 350, 0, 0, 110, 96) == -1)
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 452, 350, 0, 0, 120, 96) == -1)
        // Real move immediately after click still triggers.
        #expect(versailles_win_hooks_classify_mouse(&filter, Self.move, 465, 350, 0, 0, 125, 96) == 1)
    }

    // MARK: - WindowsSessionAssembly integration (headless)

    @Test("real mouse movement interrupts an active Windows session while tremor, zero-move, and own moves do not", .timeLimit(.minutes(1)))
    func sessionInterruptsOnRealMoveAndIgnoresNoise() async throws {
        let (assembly, dir) = try makeAssembly()
        defer { try? FileManager.default.removeItem(at: dir) }

        let waitStep = ActionStep(id: UUID(), action: .wait(milliseconds: 5_000), origin: .fastPath)
        let secondStep = ActionStep(id: UUID(), action: .wait(milliseconds: 50), origin: .fastPath)
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.router = MouseTestRouter(steps: [waitStep, secondStep])
        hooks.observer = NotepadInFront()
        hooks.silent = true
        assembly.use(hooks)

        let events = await assembly.eventBus.subscribe()
        let collected = OSAllocatedUnfairLock<[AgentEvent]>(initialState: [])
        let collector = Task {
            for await event in events {
                collected.withLock { $0.append(event) }
            }
        }
        defer { collector.cancel() }

        await assembly.start()
        defer { Task { await assembly.stop() } }

        let runTask = Task { await assembly.submitText("executa passo") }
        let acting = await waitUntil {
            collected.withLock { $0.contains { if case .stepProposed(waitStep) = $0 { true } else { false } } }
        }
        #expect(acting)

        var filter = makeFilter(at: (300, 300))
        func feed(_ x: Int32, _ y: Int32, flags: UInt32 = 0, extra: UInt = 0, at ms: Int64) {
            let kind = versailles_win_hooks_classify_mouse(&filter, Self.move, x, y, flags, extra, ms, 96)
            if kind >= 0 {
                assembly.input.hub.deliver(kind: Int(kind), x: Double(x), y: Double(y), timestampMs: ms)
            }
        }

        // Own app move, zero-displacement WM_MOUSEMOVE, and optical tremor must not interrupt.
        feed(700, 450, flags: Self.injected, extra: Self.tag, at: 100)
        feed(700, 450, at: 150)
        feed(701, 451, at: 200)
        feed(702, 449, at: 250)
        try? await Task.sleep(for: .milliseconds(80))
        #expect(await assembly.currentSession()?.state == .acting)

        // Real user move past the deadzone interrupts with .userMouse and prevents the second step.
        feed(720, 450, at: 300)
        await runTask.value

        let seen = collected.withLock { $0 }
        #expect(seen.contains(.interrupted(.userMouse)))
        #expect(!seen.contains { if case .stepProposed(secondStep) = $0 { true } else { false } })
    }
}

// MARK: - On-screen tests (real desktop, real WH_MOUSE_LL hook, real SendInput)

extension WindowsPillTests {
    private static let hasDesktop: Bool = {
        var session: DWORD = 0
        guard ProcessIdToSessionId(GetCurrentProcessId(), &session), session != 0,
              let desktop = OpenInputDesktop(0, false, DWORD(DESKTOP_READOBJECTS)) else { return false }
        return CloseDesktop(desktop)
    }()

    @Test("live WH_MOUSE_LL hook ignores the agent's own moves and windows opening under the cursor",
          .enabled(if: hasDesktop, "there is no desktop to touch"),
          .timeLimit(.minutes(1)))
    func liveHookIgnoresOwnMovesAndWindowUnderCursor() async throws {
        var saved = POINT()
        GetCursorPos(&saved)
        defer { SetCursorPos(saved.x, saved.y) }

        let driver = WindowsInputDriver()
        let heard = OSAllocatedUnfairLock<[UserInputEvent]>(initialState: [])
        let stream = driver.userActivity
        let listener = Task {
            for await event in stream {
                heard.withLock { $0.append(event) }
            }
        }
        defer { listener.cancel() }

        for _ in 0..<50 where !driver.hub.hookState.includesMouse {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(driver.hub.hookState.includesMouse)

        for target in [Point(x: 260, y: 260), Point(x: 480, y: 340), Point(x: 640, y: 400)] {
            try await driver.execute(.moveMouse(to: target))
            try? await Task.sleep(for: .milliseconds(60))
        }
        let popup = PopupUnderCursor.open(centeredAt: Point(x: 640, y: 400))
        defer { popup?.close() }
        try? await Task.sleep(for: .milliseconds(150))

        #expect(heard.withLock { $0 }.isEmpty, "own moves and window appearance emitted \(heard.withLock { $0 })")
    }

    private func makeOnScreenAssembly(
        host: WindowsUIHost,
        steps: [ActionStep]
    ) throws -> (assembly: WindowsSessionAssembly, dir: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-screen-mouse-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = ConfigurationStore(fileURL: dir.appendingPathComponent("providers.json"))
        let assembly = WindowsSessionAssembly(
            uiHost: host,
            includeConsoleHostsAsOwn: false,
            secrets: InMemorySecretStore(),
            configurationStore: store,
            voicesFolder: folderWithNoVoices()
        )
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.router = MouseTestRouter(steps: steps)
        hooks.observer = NotepadInFront()
        hooks.silent = true
        assembly.use(hooks)
        return (assembly, dir)
    }

    @Test("a multi-step request finishes on screen when nobody moves the mouse",
          .enabled(if: hasDesktop, "there is no desktop to touch"),
          .timeLimit(.minutes(1)))
    func multiStepRequestFinishesOnScreenWhenMouseStaysStill() async throws {
        var saved = POINT()
        GetCursorPos(&saved)
        defer { SetCursorPos(saved.x, saved.y) }

        let host = WindowsUIHost(languages: ["pt-BR"])
        defer { host.stop() }
        let p1 = Point(x: 280, y: 280), p2 = Point(x: 460, y: 340), p3 = Point(x: 620, y: 390)
        let steps = [
            ActionStep(id: UUID(), action: .moveMouse(to: p1), origin: .fastPath),
            ActionStep(id: UUID(), action: .wait(milliseconds: 120), origin: .fastPath),
            ActionStep(id: UUID(), action: .moveMouse(to: p2), origin: .fastPath),
            ActionStep(id: UUID(), action: .wait(milliseconds: 120), origin: .fastPath),
            ActionStep(id: UUID(), action: .moveMouse(to: p3), origin: .fastPath),
        ]
        let (assembly, dir) = try makeOnScreenAssembly(host: host, steps: steps)
        defer { try? FileManager.default.removeItem(at: dir) }

        let events = await assembly.eventBus.subscribe()
        let collected = OSAllocatedUnfairLock<[AgentEvent]>(initialState: [])
        let popupHolder = OSAllocatedUnfairLock<PopupUnderCursor?>(initialState: nil)
        let collector = Task {
            for await event in events {
                collected.withLock { $0.append(event) }
                if case .stepFinished(steps[0], .success) = event {
                    let popup = PopupUnderCursor.open(centeredAt: p1)
                    popupHolder.withLock { $0 = popup }
                }
            }
        }
        defer {
            collector.cancel()
            popupHolder.withLock { $0 }?.close()
        }

        await assembly.start()
        defer { Task { await assembly.stop() } }

        await assembly.submitText("move em tres passos")
        popupHolder.withLock { $0 }?.close()
        popupHolder.withLock { $0 = nil }

        let run = collected.withLock { $0 }
        let succeeded = run.filter { if case .stepFinished(_, .success) = $0 { true } else { false } }
        let interrupted = run.filter { if case .interrupted = $0 { true } else { false } }
        #expect(succeeded.count == steps.count, "expected \(steps.count) steps to finish, got \(succeeded.count), interrupted=\(interrupted)")
        #expect(interrupted.isEmpty)
        var after = POINT()
        GetCursorPos(&after)
        #expect(abs(Double(after.x) - p3.x) <= 2 && abs(Double(after.y) - p3.y) <= 2)
    }

    @Test("a multi-step request stops on screen when the mouse moves",
          .enabled(if: hasDesktop, "there is no desktop to touch"),
          .timeLimit(.minutes(1)))
    func multiStepRequestStopsOnScreenWhenMouseMoves() async throws {
        var saved = POINT()
        GetCursorPos(&saved)
        defer { SetCursorPos(saved.x, saved.y) }

        let host = WindowsUIHost(languages: ["pt-BR"])
        defer { host.stop() }
        let p1 = Point(x: 280, y: 280), p3 = Point(x: 620, y: 390)
        let stepA = ActionStep(id: UUID(), action: .moveMouse(to: p1), origin: .fastPath)
        let stepB = ActionStep(id: UUID(), action: .wait(milliseconds: 5_000), origin: .fastPath)
        let stepC = ActionStep(id: UUID(), action: .moveMouse(to: p3), origin: .fastPath)
        let (assembly, dir) = try makeOnScreenAssembly(host: host, steps: [stepA, stepB, stepC])
        defer { try? FileManager.default.removeItem(at: dir) }

        let events = await assembly.eventBus.subscribe()
        let collected = OSAllocatedUnfairLock<[AgentEvent]>(initialState: [])
        let collector = Task {
            for await event in events {
                collected.withLock { $0.append(event) }
            }
        }
        defer { collector.cancel() }

        await assembly.start()
        defer { Task { await assembly.stop() } }

        let stopTask = Task { await assembly.submitText("executa passos") }
        var stepBStarted = false
        for _ in 0..<250 {
            if collected.withLock({ $0.contains { if case .stepProposed(stepB) = $0 { true } else { false } } }) {
                stepBStarted = true
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(stepBStarted)

        var filter = versailles_win_mouse_filter()
        filter.agent_tag = WindowsInputDriver.defaultAgentTag
        filter.has_position = 1
        filter.anchor_x = Int32(p1.x)
        filter.anchor_y = Int32(p1.y)
        filter.last_x = Int32(p1.x)
        filter.last_y = Int32(p1.y)
        let movedX = Int32(p1.x) + 30
        let movedY = Int32(p1.y)
        let kind = versailles_win_hooks_classify_mouse(&filter, UInt32(WM_MOUSEMOVE), movedX, movedY, 0, 0, 500, 96)
        #expect(kind == 1)
        SetCursorPos(movedX, movedY)
        assembly.input.hub.deliver(kind: Int(kind), x: Double(movedX), y: Double(movedY), timestampMs: 500)

        await stopTask.value
        let run = collected.withLock { $0 }
        #expect(run.contains(.interrupted(.userMouse)))
        #expect(!run.contains { if case .stepProposed(stepC) = $0 { true } else { false } })
    }
}
