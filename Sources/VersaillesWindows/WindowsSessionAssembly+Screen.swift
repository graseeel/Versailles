import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// Event-driven wait for an application the turn opened to come to the front.
/// Polls the Win32 foreground window; no fixed sleeps beyond the 50 ms tick.
public struct WindowsFrontApplicationWaiter: FrontApplicationWaiting {
    public init() {}

    public func waitUntilFront(_ app: AppRef, timeout: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while true {
            if foregroundWindowSummary()?.pid == app.pid { return true }
            if clock.now >= deadline || Task.isCancelled { return false }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }
}

// The ports of the screen, of the applications and of the gate.
extension WindowsSessionAssembly {
    /// What the screen keeps from one session to the next. Under `stateLock`.
    struct ScreenState {
        var readingApplications: Task<Void, Never>?
        var lastReading: ContinuousClock.Instant?
    }

    func connectScreen(to dependencies: inout SessionCoordinator.Dependencies) {
        // PORT: `SessionGateEnrichment(readAddress:readAgain:)`, over the reader's `address(of:)`, `selection(in:)` and `textFields(around:)`.
        dependencies.gateContextEnrichmentProvider = SessionGateEnrichment()
        dependencies.frontWaiter = WindowsFrontApplicationWaiter()
        // PORT: `openApplications`, the ones that are open, the one used last first, for a new item that the one in front does not make.
        // PORT: `newItemMenuProbe`, whether Ctrl+N makes a note, a document or a window in an application.
        // PORT: `clipboardChanges` (GetClipboardSequenceNumber), to know that a copy worked before it is pasted.
    }

    func connectScreen(to engine: inout TurnRouterEngine, over applications: any FastPathApplicationResolving) {
        // The planner is told which of the apps named in the request exist here and whether they are open.
        engine.citedApplications = CitedApplicationFinder(
            applications: applications, openBundleIDs: { WindowsApplicationController.openIdentities() })
        // PORT: `menuCommand` (here and in `makeExecutor`), which presses an item of the menu of an application: delete, undo, a player's controls.
        // PORT: `tabSearch`, the browser's own search, for one whose tabs cannot be read.
    }

    func makeExecutor() -> ActionExecutor {
        ActionExecutor(
            input: input,
            applications: applications,
            accessibility: accessibility,
            eventBus: eventBus,
            configuration: ActionExecutorConfiguration(interruptOnMouseMove: false),
            applicationResolver: catalog,
            textInserter: textInserter,
            pointerGuide: pointerGuide,
            style: { ActionStyle.load() },
            logSink: StderrLogSink()
        )
    }

    func makeGate() -> SafetyStepGate {
        // PORT: `readAround`, over the reader's `surroundings(of:)`.
        SafetyStepGate(
            ownProcessIdentity: agentIdentity(),
            preferencesStore: UserDefaultsConfirmationPreferencesStore()
        )
    }

    func agentIdentity() -> AgentProcessIdentity {
        var names: Set<String> = ["Versailles", "versailles", "versailles-win", "VersaillesWinApp"]
        if includeConsoleHostsAsOwn {
            names.formUnion(["WindowsTerminal", "Windows Terminal", "conhost", "OpenConsole",
                             "pwsh", "powershell", "cmd", "Command Prompt"])
        }
        return AgentProcessIdentity(
            pids: accessibility.ownProcessIDs,
            bundleIDPrefixes: ["dev.versailles"],
            processNames: names.sorted()
        )
    }

    /// Real user input for the interrupt detector, minus clicks that land on
    /// our own overlay windows (pill, confirmation card, invocation bar).
    func filteredActivity() -> AsyncStream<UserInputEvent> {
        let withPoint = input.userActivityWithPoint
        let overlay = self.uiOverlay
        return AsyncStream { continuation in
            let task = Task {
                for await (event, point) in withPoint {
                    if let point, overlay?.isOwnPoint(point) == true { continue }
                    continuation.yield(event)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The bar opened. A browser has its page to read only some time after it is asked: asked now, it is there by the time the
    /// person ends the phrase.
    public func personCalled() {
        DispatchQueue.global(qos: .utility).async { _ = hiddenRects() }
    }

    // MARK: - Applications

    /// Which programs there are, with the apps of the Store: over half a second, so it is done on the side. At the start, and
    /// again when a name is not found, for what was installed meanwhile: at most every 5 s, as on the Mac.
    func readApplications() {
        stateLock.withLock {
            if let last = screenState.lastReading, .now - last < .seconds(5) { return }
            screenState.lastReading = .now
            screenState.readingApplications = Task.detached(priority: .utility) { [catalog, applications] in
                catalog.replaceApps(applications.readAgain())
            }
        }
    }

    /// The installed applications, with what only the system knows of them.
    func namedApplications() -> any FastPathApplicationResolving {
        // "abre o X": a short name that is no installed app opens the site the browsers' history knows by it.
        let sites = BrowserHistorySites.shared
        sites.setupFinished()
        // PORT: `defaultMail`, the program that opens `mailto:`, where a new e-mail is written; and `frontBundleID`.
        return DefaultBrowserApplicationResolver(
            base: catalog, defaultBrowser: WindowsApplicationController.defaultBrowser,
            knownSite: { sites.site(named: $0) }, firstKnownSitesArrived: { await sites.firstIndexArrived() },
            isRunning: WindowsApplicationController.isRunning)
    }

    func makeFastPath(over applications: any FastPathApplicationResolving) -> FastPathEngine {
        var configuration = FastPathConfig.default
        configuration.systemFolders = WindowsApplicationController.systemFolders
        return FastPathEngine(config: configuration, appResolver: applications)
    }
}
