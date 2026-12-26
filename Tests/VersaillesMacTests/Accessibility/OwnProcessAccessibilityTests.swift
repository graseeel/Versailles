import AppKit
import ApplicationServices
import SwiftUI
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

// Versailles must never send an accessibility request to its own process: such a request is answered
// in-process on the calling thread, which ran AppKit/SwiftUI accessibility code off the main thread and
// froze the app in the onboarding "Teste final" (19/12/2026). In debug builds every guarded AX call on an
// own-process element fails an assertion, so the fake-environment tests below also crash if a refused
// path ever reaches AX.

private let ownPID = ProcessInfo.processInfo.processIdentifier
private let ownApp = AppRef(bundleID: "dev.versailles.testhost", name: "Versailles", pid: ownPID)
private let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 4_242)

private func environment(
    trusted: Bool = true,
    frontmost: AppRef? = ownApp,
    ownActive: Bool = true,
    windows: [OwnProcessAccessibility.WindowInfo] = []
) -> AccessibilityProcessEnvironment {
    AccessibilityProcessEnvironment(
        isProcessTrusted: { trusted },
        frontmostApplication: { frontmost },
        isOwnProcessActive: { ownActive },
        windows: { windows }
    )
}

private func reader(_ environment: AccessibilityProcessEnvironment) -> AXAccessibilityReader {
    AXAccessibilityReader(
        logSink: FakeLogSink(),
        nowNanoseconds: { DispatchTime.now().uptimeNanoseconds },
        environment: environment
    )
}

private let query = AccessibilityQuery(app: nil, maxElements: 80, maxDepth: 16, interactiveOnly: false, includeOffscreen: false)

// MARK: - Fake environment (no TCC, no window server)

@Test func frontmostApplicationNeverReturnsTheOwnProcess() async throws {
    #expect(try await reader(environment(frontmost: ownApp)).frontmostApplication() == nil)
    #expect(try await reader(environment(frontmost: nil, ownActive: true)).frontmostApplication() == nil)
    #expect(try await reader(environment(frontmost: mail, ownActive: false)).frontmostApplication() == mail)
}

@Test func snapshotOfTheOwnProcessIsEmptyAndNeedsNoAccessibilityRequest() async throws {
    // Untrusted: any AX traversal would fail with permissionDenied, so success proves none happened.
    let explicit = try await reader(environment(trusted: false)).snapshot(AccessibilityQuery(
        app: ownApp, maxElements: 80, maxDepth: 16, interactiveOnly: false, includeOffscreen: false))
    #expect(explicit.app == ownApp)
    #expect(explicit.elements.isEmpty)
    #expect(explicit.focusedElement == nil)
    #expect(explicit.windowTitle == nil)
    #expect(!explicit.truncated)

    let frontmostReader = reader(environment(trusted: true, frontmost: ownApp))
    let frontmost = try await frontmostReader.snapshot(query)
    #expect(frontmost.app.pid == ownPID)
    #expect(frontmost.elements.isEmpty)
    #expect(frontmostReader.snapshotPerformance().sampleCount == 0)
}

@Test func snapshotWithoutPermissionStillReportsPermissionDeniedForOtherApplications() async throws {
    await #expect(throws: VersaillesError.permissionDenied(.accessibility)) {
        _ = try await reader(environment(trusted: false, frontmost: mail, ownActive: false)).snapshot(query)
    }
}

@Test func hitTestOverAnOwnWindowReportsTheOwnSurfaceWithoutAccessibility() async throws {
    let window = OwnProcessAccessibility.WindowInfo(ownerPID: ownPID, frame: Rect(x: 100, y: 100, width: 400, height: 300), alpha: 1)
    // Untrusted: reaching the AX hit test would throw permissionDenied instead.
    let untrusted = try #require(try await reader(environment(trusted: false, windows: [window])).element(at: Point(x: 250, y: 200)))
    #expect(untrusted.app?.pid == ownPID)

    let reader = reader(environment(trusted: true, windows: [window]))
    let hit = try #require(try await reader.element(at: Point(x: 250, y: 200)))
    #expect(hit.app?.pid == ownPID)
    #expect(hit.rawRole == "AXWindow")
    #expect(hit.frame == window.frame)
    #expect(!hit.isEnabled)
    await #expect(throws: VersaillesError.elementNotFound(hit.id)) {
        try await reader.perform("AXPress", on: hit.id)
    }
}

/// Fail-closed: any own window that contains the point wins, in any order and at any alpha.
@Test func ownWindowPolicyIsFailClosed() {
    let ownFrame = Rect(x: 0, y: 0, width: 200, height: 200)
    let own = OwnProcessAccessibility.WindowInfo(ownerPID: ownPID, frame: ownFrame, alpha: 1)
    let clickThroughOwn = OwnProcessAccessibility.WindowInfo(ownerPID: ownPID, frame: ownFrame, alpha: 0)
    let opaqueOther = OwnProcessAccessibility.WindowInfo(ownerPID: mail.pid, frame: ownFrame, alpha: 1)
    let transparentOther = OwnProcessAccessibility.WindowInfo(ownerPID: mail.pid, frame: ownFrame, alpha: 0)
    let inside = Point(x: 50, y: 50)

    #expect(OwnProcessAccessibility.ownWindow(at: inside, in: [own, opaqueOther]) == own)
    #expect(OwnProcessAccessibility.ownWindow(at: inside, in: [opaqueOther, own]) == own)
    #expect(OwnProcessAccessibility.ownWindow(at: inside, in: [transparentOther, own]) == own)
    #expect(OwnProcessAccessibility.ownWindow(at: inside, in: [opaqueOther, clickThroughOwn]) == clickThroughOwn)
    #expect(OwnProcessAccessibility.ownWindow(at: inside, in: [opaqueOther, transparentOther]) == nil)
    #expect(OwnProcessAccessibility.ownWindow(at: Point(x: 500, y: 500), in: [own]) == nil)
}

/// The fail-closed rule in the reader: an external window in front of the own one still yields the own
/// surface, without AX (untrusted, so a system-wide hit test would have thrown permissionDenied).
@Test func hitTestWithoutTargetNeverAsksAccessibilityWhenAnOwnWindowContainsThePoint() async throws {
    let frame = Rect(x: 100, y: 100, width: 400, height: 300)
    let windows = [
        OwnProcessAccessibility.WindowInfo(ownerPID: 1_210, frame: Rect(x: 0, y: 0, width: 2_240, height: 1_260), alpha: 1),
        OwnProcessAccessibility.WindowInfo(ownerPID: mail.pid, frame: frame, alpha: 1),
        OwnProcessAccessibility.WindowInfo(ownerPID: ownPID, frame: frame, alpha: 1),
    ]
    let hit = try #require(try await reader(environment(trusted: false, windows: windows)).element(at: Point(x: 250, y: 200)))
    #expect(hit.app?.pid == ownPID)
    #expect(hit.frame == frame)
}

/// With the target application known, the own app is answered from geometry without AX, and an
/// external app is asked directly: no own window can divert that request into this process.
@Test func hitTestInAnApplicationNeverAsksTheOwnProcess() async throws {
    let window = OwnProcessAccessibility.WindowInfo(ownerPID: ownPID, frame: Rect(x: 100, y: 100, width: 400, height: 300), alpha: 1)
    let untrusted = reader(environment(trusted: false, windows: [window]))

    let own = try #require(try await untrusted.element(at: Point(x: 250, y: 200), in: ownApp))
    #expect(own.app?.pid == ownPID)
    #expect(own.frame == window.frame)
    let ownElsewhere = try #require(try await untrusted.element(at: Point(x: 900, y: 900), in: ownApp))
    #expect(ownElsewhere.app?.pid == ownPID)
    #expect(ownElsewhere.frame == nil)

    // An external target skips the geometry: the request goes to that pid alone, so even over an own
    // window it reaches the AX hit test (here refused for lack of permission).
    await #expect(throws: VersaillesError.permissionDenied(.accessibility)) {
        _ = try await untrusted.element(at: Point(x: 250, y: 200), in: mail)
    }
    await #expect(throws: VersaillesError.invalidInput("Hit-test coordinates must be finite")) {
        _ = try await untrusted.element(at: Point(x: .nan, y: 0), in: mail)
    }
}

/// A6: Versailles in front is `.ownProcess`, not "unknown", so the observer can keep the own app as the
/// focused app.
@Test func frontmostResolutionTellsTheOwnProcessApartFromUnknown() async throws {
    #expect(try await reader(environment(frontmost: ownApp)).frontmostResolution() == .ownProcess(ownApp))
    #expect(try await reader(environment(frontmost: nil, ownActive: true)).frontmostResolution().application?.pid == ownPID)
    #expect(try await reader(environment(frontmost: mail, ownActive: false)).frontmostResolution() == .external(mail))
}

/// Review item A1: the Dock keeps a full-screen, click-through window (layer 20, alpha 1) in front of
/// every normal-level window. A system-wide AX hit test passes through it and lands in our window, so the
/// policy must report the own window whatever lies in front of it (fail-closed, no z-order).
@Test func ownWindowPolicyIgnoresClickThroughWindowsInFront() {
    let screen = Rect(x: 0, y: 0, width: 2240, height: 1260)
    let dock = OwnProcessAccessibility.WindowInfo(ownerPID: 1_210, frame: screen, alpha: 1)
    let own = OwnProcessAccessibility.WindowInfo(ownerPID: ownPID, frame: Rect(x: 20, y: 60, width: 360, height: 252), alpha: 1)
    let below = OwnProcessAccessibility.WindowInfo(ownerPID: mail.pid, frame: Rect(x: 8, y: 218, width: 360, height: 180), alpha: 1)

    #expect(OwnProcessAccessibility.ownWindow(at: Point(x: 140, y: 242), in: [dock, own, below]) == own)
}

@Test func changeStreamNeverObservesTheOwnProcess() async {
    var received = 0
    for await _ in reader(environment()).changes(for: ownApp) { received += 1 }
    #expect(received == 0)
    #expect(AccessibilityChangeCenter.observableApplications([ownApp, mail], excluding: ownPID) == [mail])
}

/// The onboarding demo with Versailles in front: the text turn observes the screen, opens Calculator and
/// completes, while the reader never traverses any process (and never the own one).
@Test @MainActor func onboardingDemoTurnSendsNoAccessibilityRequestToTheOwnProcess() async throws {
    let reader = reader(environment(trusted: true, frontmost: ownApp))
    let apps = FakeApplicationController()
    let assembly = SessionAssembly(screen: FakeScreenSource(), accessibility: reader, input: FakeInputDriver(),
        applications: apps, microphone: FakeAudioInput(), speakers: FakeAudioOutput(),
        overlay: FakeOverlay(defaultConfirmationResponse: false), confirmationPreferences: InMemoryConfirmationPreferencesStore(),
        mediaPlayback: FakeMediaPlayback())
    let session = try assembly.makeSession(router: await RoutingServices(registry: ProviderRegistry()).makeRouter(),
        speech: FakeSpeechToText(), synthesis: FakeTextToSpeech(), silent: true, events: EventBus())
    await session.start()

    #expect(await assembly.runCalculator(using: session, command: "abre a Calculadora"))
    #expect(apps.recordedOpenedApplications() == ["com.apple.calculator"])
    #expect(reader.snapshotPerformance().sampleCount == 0)
    let observation = try #require(try await assembly.screenObserver?.currentDetailedObservation())
    #expect(observation.update.snapshot.app.pid == ownPID)
    #expect(observation.update.snapshot.elements.isEmpty)
    await session.stop()
}

// MARK: - Aqua (VersaillesTestHost): real windows, real in-process AX

private let inAqua: Bool = {
    let manager = Process()
    let output = Pipe()
    manager.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    manager.arguments = ["managername"]
    manager.standardOutput = output
    do { try manager.run() } catch { return false }
    manager.waitUntilExit()
    let name = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return manager.terminationStatus == 0 && name.trimmingCharacters(in: .whitespacesAndNewlines) == "Aqua"
}()

/// Counts accessibility callbacks AppKit makes into this view, and how many arrived off the main thread.
private final class AccessibilityThreadProbeView: NSView {
    private struct Counts { var total = 0; var offMain = 0 }
    private let counts = MacLockedState(Counts())

    nonisolated var offMainCalls: Int { counts.read { $0.offMain } }
    nonisolated var totalCalls: Int { counts.read { $0.total } }

    private nonisolated func record() {
        let onMain = pthread_main_np() != 0
        counts.withValue { value in
            value.total += 1
            if !onMain { value.offMain += 1 }
        }
    }

    nonisolated override func isAccessibilityElement() -> Bool { record(); return true }
    nonisolated override func accessibilityRole() -> NSAccessibility.Role? { record(); return .button }
    nonisolated override func accessibilityLabel() -> String? { record(); return "Versailles AX probe" }
}

private struct ProbeRepresentable: NSViewRepresentable {
    let probe: AccessibilityThreadProbeView
    func makeNSView(context: Context) -> AccessibilityThreadProbeView { probe }
    func updateNSView(_ nsView: AccessibilityThreadProbeView, context: Context) {}
}

@MainActor private final class ProbeTicker: ObservableObject {
    @Published var count = 0
    var onRender: ((Int) -> Void)?
}

/// Mirrors the onboarding window: SwiftUI in an NSHostingView, an accessibility focus binding that
/// changes on every update (the frozen thread was in `AccessibilityFocusState.Box.update`).
private struct ProbeContent: View {
    let probe: AccessibilityThreadProbeView
    @ObservedObject var ticker: ProbeTicker
    @AccessibilityFocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 12) {
            Text("Teste final \(ticker.count)")
            Button("Testar") {}.accessibilityFocused($focused)
            ProbeRepresentable(probe: probe).frame(width: 160, height: 60)
        }
        .padding(24)
        .onChange(of: ticker.count) { _, value in
            focused.toggle()
            ticker.onRender?(value)
        }
    }
}

@MainActor
private struct ProbeWindow {
    let window: NSWindow
    let probe = AccessibilityThreadProbeView()
    let ticker = ProbeTicker()

    init(swiftUI: Bool) {
        let title = "Versailles AX probe \(UUID().uuidString)"
        if swiftUI {
            window = NSWindow(contentViewController: NSHostingController(rootView: ProbeContent(probe: probe, ticker: ticker)))
            window.setContentSize(NSSize(width: 360, height: 220))
        } else {
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 220),
                              styleMask: [.titled], backing: .buffered, defer: false)
            probe.frame = NSRect(x: 40, y: 40, width: 160, height: 60)
            window.contentView?.addSubview(probe)
        }
        window.title = title
        window.isReleasedWhenClosed = false
        window.center()
        window.orderFrontRegardless()
        window.displayIfNeeded()
    }

    /// The probe's center in AX coordinates (global points, origin at the top-left of the primary display).
    var probeCenter: Point? {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return nil }
        let rect = window.convertToScreen(probe.convert(probe.bounds, to: nil))
        return Point(x: rect.midX, y: primaryHeight - rect.midY)
    }

    /// Drives one SwiftUI update with an accessibility-focus change and waits for it on the main thread.
    func mainThreadUpdateCompletes(within timeout: Duration = .seconds(2)) async -> Bool {
        let target = ticker.count + 1
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            var resumed = false
            ticker.onRender = { value in
                guard value == target, !resumed else { return }
                resumed = true
                continuation.resume(returning: true)
            }
            ticker.count = target
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: false)
            }
        }
    }

    /// Moves the window where the window server lists no other window that is smaller than the whole
    /// display, so a stray alert or another app (AB-02: a UserNotificationCenter alert sits at the screen
    /// center on the test Mac) never covers the probe. Full-display windows, like the Dock's click-through
    /// layer, are kept: they are exactly the case the geometry policy must survive.
    func moveToFreeArea() throws {
        let screen = try #require(NSScreen.screens.first)
        let primaryHeight = screen.frame.height
        let display = Rect(x: screen.frame.minX, y: 0, width: screen.frame.width, height: primaryHeight)
        let others = (OwnProcessAccessibility.onScreenWindowsFrontToBack() ?? []).filter { other in
            other.ownerPID != ownPID
                && !(other.frame.minX <= display.minX && other.frame.minY <= display.minY
                    && other.frame.maxX >= display.maxX && other.frame.maxY >= display.maxY)
        }
        let visible = screen.visibleFrame
        let size = window.frame.size
        let step = 40.0
        var top = visible.maxY
        while top - size.height >= visible.minY {
            var left = visible.minX
            while left + size.width <= visible.maxX {
                let candidate = Rect(x: left, y: primaryHeight - top, width: size.width, height: size.height)
                if others.allSatisfy({ $0.frame.intersection(candidate) == nil }) {
                    window.setFrameTopLeftPoint(NSPoint(x: left, y: top))
                    window.orderFrontRegardless()
                    window.displayIfNeeded()
                    return
                }
                left += step
            }
            top -= step
        }
        // The person's windows cover the whole desktop: there is nowhere to try this. Nothing is wrong with the code.
        try Test.cancel("No free screen area for the AX probe window: move a window out of the way to run this.")
    }

    func close() {
        window.orderOut(nil)
        window.close()
    }
}

/// Whether `stream` finishes within `timeout`; never hangs the test when it does not.
private func streamFinishes(_ stream: AsyncStream<AccessibilityChange>, within timeout: Duration) async -> Bool {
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

/// Walks one of this process' windows from a background thread, the way the pre-fix reader did. Only that one:
/// other suites leave windows open in this process, and SwiftUI traps when its views run off the main thread.
private func walkOwnWindowOffMainThread(titled title: String, maxDepth: Int) async -> Int {
    await Task.detached {
        var visited = 0
        func walk(_ element: AXUIElement, depth: Int) {
            visited += 1
            var role: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(element, "AXRole" as CFString, &role)
            guard depth < maxDepth else { return }
            var children: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, "AXChildren" as CFString, &children) == .success,
                  let list = children as? [AXUIElement] else { return }
            for child in list { walk(child, depth: depth + 1) }
        }
        let application = AXUIElementCreateApplication(getpid())
        _ = AXUIElementSetMessagingTimeout(application, 0.5)
        var windows: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(application, "AXWindows" as CFString, &windows)
        guard error == .success, let list = windows as? [AXUIElement] else { return visited }
        for window in list {
            var found: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(window, "AXTitle" as CFString, &found)
            if found as? String == title { walk(window, depth: 0) }
        }
        return visited
    }.value
}

/// AppKit serves accessibility only after `finishLaunching()` (which `NSApplication.run()` calls in the
/// app) and for a regular or accessory process, as Versailles is (`main.swift` sets `.accessory`). The
/// SwiftPM test helper never launches AppKit and starts `.prohibited`, so AX to it answers
/// `notImplemented` (-25208). Each test adopts the app's policy and restores it; launching happens once.
@MainActor private var appKitLaunchedForAccessibility = false

@MainActor
private func withVersaillesActivationPolicy<T>(_ body: () async throws -> T) async rethrows -> T {
    let application = NSApplication.shared
    let previous = application.activationPolicy()
    application.setActivationPolicy(.accessory)
    if !appKitLaunchedForAccessibility {
        appKitLaunchedForAccessibility = true
        application.finishLaunching()
    }
    defer { application.setActivationPolicy(previous) }
    return try await body()
}

@Suite(.serialized, .tags(.requiresAqua), .timeLimit(.minutes(5)), .enabled(if: inAqua, "Run via VersaillesTestHost in Aqua."),
       .enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly))
@MainActor
struct OwnProcessAccessibilityAquaTests {
    init() {
        _ = NSApplication.shared
    }

    /// Characterizes the hazard the fix avoids: an AX request to the own process is answered on the
    /// calling thread, not on the main thread, and no Accessibility permission is needed for it. Uses a
    /// plain AppKit window so the characterization itself never enters SwiftUI off the main thread.
    @Test func inProcessAccessibilityRequestRunsAppKitOnTheCallingThread() async throws {
        try await withVersaillesActivationPolicy {
            let probe = ProbeWindow(swiftUI: false)
            let bystander = ProbeWindow(swiftUI: false)
            defer {
                probe.close()
                bystander.close()
            }
            try await Task.sleep(for: .milliseconds(200))

            let visited = await walkOwnWindowOffMainThread(titled: probe.window.title, maxDepth: 4)

            #expect(visited > 0)
            #expect(probe.probe.offMainCalls > 0, "AppKit answered the own-process AX request off the main thread")
            #expect(bystander.probe.offMainCalls == 0, "the walk stays in its own window")
        }
    }

    /// Regression for the frozen "Teste final": with the onboarding-like SwiftUI window in front, the
    /// reader's snapshot and hit test on the own process must not call into AppKit accessibility off the
    /// main thread, and the main thread must keep completing SwiftUI accessibility-focus updates.
    @Test func readerNeverEntersOwnWindowsOffTheMainThread() async throws {
        try await withVersaillesActivationPolicy {
            let probe = ProbeWindow(swiftUI: true)
            defer { probe.close() }
            try probe.moveToFreeArea()
            try await Task.sleep(for: .milliseconds(300))
            #expect(await probe.mainThreadUpdateCompletes())
            let center = try #require(probe.probeCenter)
            let windows = try #require(OwnProcessAccessibility.onScreenWindowsFrontToBack())
            #expect(OwnProcessAccessibility.ownWindow(at: center, in: windows) != nil,
                    "the window server geometry must recognize the probe window")
            let ownApplication = AppRef(runningApplication: NSRunningApplication.current)

            let reader = AXAccessibilityReader(logSink: FakeLogSink())
            let snapshot = try await reader.snapshot(AccessibilityQuery(
                app: ownApplication, maxElements: 200, maxDepth: 32, interactiveOnly: false, includeOffscreen: true))
            let offMainAfterSnapshot = probe.probe.offMainCalls
            let hit = try await reader.element(at: center)
            let offMainAfterHitTest = probe.probe.offMainCalls
            let changesFinished = await streamFinishes(reader.changes(for: ownApplication), within: .seconds(60))

            #expect(snapshot.app.pid == ownPID)
            #expect(snapshot.elements.isEmpty)
            #expect(offMainAfterSnapshot == 0, "snapshot entered the own window off the main thread")
            #expect(hit?.app?.pid == ownPID)
            #expect(offMainAfterHitTest == offMainAfterSnapshot, "hit test entered the own window off the main thread")
            #expect(changesFinished, "the change stream must not observe the own process")
            #expect(probe.probe.offMainCalls == 0)
            #expect(await probe.mainThreadUpdateCompletes(), "a SwiftUI accessibility-focus update no longer completes")
        }
    }

    /// Review item A1, from an Aqua experiment: a plain normal-level window in a free area still has
    /// the Dock's full-screen click-through window (layer 20, alpha 1) in front of it. The geometry must
    /// recognize the own window from the real window-server list, and the reader's hit test must answer
    /// with the own surface without sending AX into this process.
    @Test func hitTestBehindTheDockClickThroughWindowNeverReachesTheOwnProcess() async throws {
        try await withVersaillesActivationPolicy {
            let probe = ProbeWindow(swiftUI: false)
            defer { probe.close() }
            try probe.moveToFreeArea()
            try await Task.sleep(for: .milliseconds(300))
            let center = try #require(probe.probeCenter)
            let windows = try #require(OwnProcessAccessibility.onScreenWindowsFrontToBack())
            let inFront = windows.prefix { $0.ownerPID != ownPID }.filter { $0.frame.contains(center) }
            print("OwnProcessAccessibility: \(inFront.count) external window(s) in front of the probe at \(center): "
                + inFront.map { "pid \($0.ownerPID) \($0.frame) alpha \($0.alpha)" }.joined(separator: "; "))

            let own = try #require(OwnProcessAccessibility.ownWindow(at: center, in: windows),
                                   "the geometry policy missed an own normal-level window")
            #expect(own.ownerPID == ownPID)

            let before = probe.probe.offMainCalls
            let hit = try await AXAccessibilityReader(logSink: FakeLogSink()).element(at: center)
            #expect(hit?.app?.pid == ownPID)
            #expect(hit?.rawRole == "AXWindow")
            #expect(probe.probe.offMainCalls == before, "the hit test entered the own window off the main thread")
        }
    }
}
