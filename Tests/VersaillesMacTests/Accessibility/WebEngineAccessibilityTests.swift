import ApplicationServices
import Foundation
import os
import Testing
import VersaillesCore
@testable import VersaillesMac

/// Hulot (21/12/2026): the tree of Chromium and Electron apps is switched on once per process, before it is
/// read. Every test runs on a fake environment: no attribute reaches a real application.
@Suite("Chromium and Electron tree activation (Hulot)")
struct WebEngineAccessibilityTests {
    /// A scripted world: which apps are Chromium, what each attribute answers, how the tree grows.
    private final class World: Sendable {
        struct State {
            var startTimes: [pid_t: UInt64] = [:]
            var chromium: Set<pid_t> = []
            var answers: [String: AXError] = [:]
            var sets: [(pid_t, String)] = []
            var sleeps: [Duration] = []
            /// Tree sizes returned one after the other; the last one repeats.
            var sizes: [Int] = [3]
            var sizeReads = 0
            var showsPage = false
        }

        let state = OSAllocatedUnfairLock(initialState: State())

        var environment: WebEngineAccessibility.Environment {
            WebEngineAccessibility.Environment(
                processStart: { pid in self.state.withLock { $0.startTimes[pid] } },
                bundleURL: { pid in URL(fileURLWithPath: "/Applications/\(pid).app") },
                engine: { url in
                    let pid = pid_t(url.deletingPathExtension().lastPathComponent) ?? 0
                    return self.state.withLock { $0.chromium.contains(pid) } ? .chromium : .other
                },
                setTrue: { pid, attribute in
                    self.state.withLock { value in
                        value.sets.append((pid, attribute))
                        return value.answers[attribute] ?? .attributeUnsupported
                    }
                },
                treeSize: { _ in
                    self.state.withLock { value in
                        defer { value.sizeReads += 1 }
                        return value.sizes[min(value.sizeReads, value.sizes.count - 1)]
                    }
                },
                sleep: { duration in self.state.withLock { $0.sleeps.append(duration) } },
                showsPage: { _ in self.state.withLock { $0.showsPage } }
            )
        }

        var setAttributes: [String] { state.withLock { $0.sets.map(\.1) } }
        var sleeps: [Duration] { state.withLock { $0.sleeps } }
    }

    private func app(_ pid: pid_t) -> AppRef { AppRef(bundleID: "test.\(pid)", name: "App \(pid)", pid: pid) }

    @Test func aChromiumAppGetsManualAccessibilityOnceAndWaitsForItsTreeToGrow() async {
        let world = World()
        world.state.withLock {
            $0.chromium = [10]
            $0.startTimes = [10: 1_000]
            $0.answers = [WebEngineAccessibility.manualAttribute: .success]
            $0.sizes = [3, 3, 120, 180, 180]
        }
        let engines = WebEngineAccessibility(environment: world.environment)

        #expect(await engines.prepare(app(10)) == .justEnabled(attribute: "AXManualAccessibility"))
        // Before (3), then 3, 120, 180, 180: it stops as soon as the tree stops growing.
        #expect(world.sleeps == Array(repeating: .milliseconds(50), count: 4))
        #expect(await engines.prepare(app(10)) == .unchanged)
        #expect(world.setAttributes == ["AXManualAccessibility"])
        #expect(engines.activation(for: 10) == .enabled(attribute: "AXManualAccessibility"))
    }

    /// Its tree was switched on before Versailles started: it has nothing left to grow, and used to cost the whole limit.
    @Test func aTreeAlreadyThereIsNotWaitedFor() async {
        let world = World()
        world.state.withLock {
            $0.chromium = [10]
            $0.startTimes = [10: 1_000]
            $0.answers = [WebEngineAccessibility.manualAttribute: .success]
            $0.sizes = [200]
            $0.showsPage = true
        }
        let engines = WebEngineAccessibility(environment: world.environment)
        #expect(await engines.prepare(app(10)) == .unchanged)
        #expect(world.sleeps.isEmpty)
        #expect(world.state.withLock { $0.sizeReads } == 0)
        #expect(engines.activation(for: 10) == .enabled(attribute: "AXManualAccessibility"))
    }

    @Test func theWaitNeverPassesItsLimit() async {
        let world = World()
        world.state.withLock {
            $0.chromium = [10]
            $0.answers = [WebEngineAccessibility.manualAttribute: .success]
            $0.sizes = [3]
        }
        let engines = WebEngineAccessibility(environment: world.environment)
        _ = await engines.prepare(app(10))
        #expect(world.sleeps.reduce(.zero, +) == WebEngineAccessibility.settleLimit)
    }

    @Test func enhancedUserInterfaceIsTheFallbackForChromium() async {
        let world = World()
        world.state.withLock {
            $0.chromium = [11]
            $0.answers = [WebEngineAccessibility.enhancedAttribute: .success]
        }
        let engines = WebEngineAccessibility(environment: world.environment)

        #expect(await engines.prepare(app(11)) == .justEnabled(attribute: "AXEnhancedUserInterface"))
        #expect(world.setAttributes == ["AXManualAccessibility", "AXEnhancedUserInterface"])
    }

    @Test func anAppThatRefusesBothIsNotAskedAgain() async {
        let world = World()
        world.state.withLock { $0.chromium = [12] }
        let engines = WebEngineAccessibility(environment: world.environment)

        #expect(await engines.prepare(app(12)) == .unchanged)
        #expect(await engines.prepare(app(12)) == .unchanged)
        #expect(world.setAttributes.count == 2)
        #expect(world.sleeps.isEmpty)
        #expect(engines.activation(for: 12) == .refused)
    }

    @Test func aNativeAppIsLeftAloneAndRemembered() async {
        let world = World()
        let engines = WebEngineAccessibility(environment: world.environment)

        #expect(await engines.prepare(app(20)) == .unchanged)
        #expect(await engines.prepare(app(20)) == .unchanged)
        #expect(world.setAttributes.isEmpty)
        #expect(engines.activation(for: 20) == .notNeeded)
    }

    @Test func aNewProcessReusingThePidIsAskedAgain() async {
        let world = World()
        world.state.withLock {
            $0.chromium = [10]
            $0.startTimes = [10: 1_000]
            $0.answers = [WebEngineAccessibility.manualAttribute: .success]
        }
        let engines = WebEngineAccessibility(environment: world.environment)
        _ = await engines.prepare(app(10))
        world.state.withLock { $0.startTimes[10] = 2_000 }

        #expect(await engines.prepare(app(10)) == .justEnabled(attribute: "AXManualAccessibility"))
        #expect(world.setAttributes == ["AXManualAccessibility", "AXManualAccessibility"])
    }

    @Test func aSparseTreeGetsOneManualTryAndNeverEnhanced() async {
        let world = World()
        world.state.withLock { $0.answers = [WebEngineAccessibility.manualAttribute: .success, WebEngineAccessibility.enhancedAttribute: .success] }
        let engines = WebEngineAccessibility(environment: world.environment)
        _ = await engines.prepare(app(30))

        #expect(await engines.retryIfSparse(app(30), elementCount: 2, hasWindow: true))
        #expect(!(await engines.retryIfSparse(app(30), elementCount: 2, hasWindow: true)))
        #expect(world.setAttributes == ["AXManualAccessibility"])
    }

    @Test func aFullTreeOrNoWindowIsNoReasonToTry() async {
        let world = World()
        world.state.withLock { $0.answers = [WebEngineAccessibility.manualAttribute: .success] }
        let engines = WebEngineAccessibility(environment: world.environment)

        #expect(!(await engines.retryIfSparse(app(31), elementCount: 40, hasWindow: true)))
        #expect(!(await engines.retryIfSparse(app(31), elementCount: 0, hasWindow: false)))
        #expect(world.setAttributes.isEmpty)
    }

    @Test func aRefusedSparseTryIsNotRepeated() async {
        let world = World()
        let engines = WebEngineAccessibility(environment: world.environment)

        #expect(!(await engines.retryIfSparse(app(32), elementCount: 1, hasWindow: true)))
        #expect(!(await engines.retryIfSparse(app(32), elementCount: 1, hasWindow: true)))
        #expect(world.setAttributes == ["AXManualAccessibility"])
    }

    @Test func theCacheForgetsTheOldestProcesses() async {
        let world = World()
        let engines = WebEngineAccessibility(environment: world.environment)
        for pid in 1...pid_t(WebEngineAccessibility.cacheLimit + 1) { _ = await engines.prepare(app(pid)) }
        #expect(engines.activation(for: 1) == nil)
        #expect(engines.activation(for: pid_t(WebEngineAccessibility.cacheLimit + 1)) == .notNeeded)
    }

    // MARK: Detection from the bundle

    private func bundle(_ layout: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("hulot-engine-\(UUID().uuidString)/Test.app", isDirectory: true)
        for path in layout {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("Contents/Frameworks/\(path)", isDirectory: true),
                withIntermediateDirectories: true
            )
        }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Contents/MacOS"),
                                                withIntermediateDirectories: true)
        return root
    }

    @Test func electronIsRecognisedByItsFramework() throws {
        let url = try bundle(["Electron Framework.framework", "Slack Helper (Renderer).app"])
        #expect(WebEngineAccessibility.engine(ofBundleAt: url) == .chromium)
    }

    @Test func cefIsRecognisedByItsFramework() throws {
        let url = try bundle(["Chromium Embedded Framework.framework"])
        #expect(WebEngineAccessibility.engine(ofBundleAt: url) == .chromium)
    }

    @Test func aChromiumBrowserIsRecognisedByTheRendererHelperInsideItsFramework() throws {
        let url = try bundle(["Brave Browser Framework.framework/Versions/A/Helpers/Brave Browser Helper (Renderer).app"])
        let current = url.appendingPathComponent("Contents/Frameworks/Brave Browser Framework.framework/Versions/Current")
        try FileManager.default.createSymbolicLink(atPath: current.path, withDestinationPath: "A")
        #expect(WebEngineAccessibility.engine(ofBundleAt: url) == .chromium)
    }

    @Test func aNativeAppWithFrameworksIsNot() throws {
        let url = try bundle(["Sparkle.framework/Versions/A/Resources", "Chart.framework"])
        #expect(WebEngineAccessibility.engine(ofBundleAt: url) == .other)
        #expect(WebEngineAccessibility.engine(ofBundleAt: URL(fileURLWithPath: "/nonexistent/X.app")) == .other)
    }

    @Test func theInstalledAppsAreToldApartWhenPresent() {
        let chrome = URL(fileURLWithPath: "/Applications/Google Chrome.app")
        if FileManager.default.fileExists(atPath: chrome.path) {
            #expect(WebEngineAccessibility.engine(ofBundleAt: chrome) == .chromium)
        }
        let safari = URL(fileURLWithPath: "/Applications/Safari.app")
        if FileManager.default.fileExists(atPath: safari.path) {
            #expect(WebEngineAccessibility.engine(ofBundleAt: safari) == .other)
        }
    }

    @Test func theStartTimeOfThisProcessIsRead() {
        let start = WebEngineAccessibility.processStartMicroseconds(getpid())
        #expect(start != nil)
        #expect(start.map { $0 > 1_600_000_000_000_000 } == true)
    }
}
