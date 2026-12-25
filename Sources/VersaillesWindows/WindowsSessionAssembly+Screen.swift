import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import WinSDK

// The ports of the screen, of the applications and of the gate.
extension WindowsSessionAssembly {
    /// What the screen keeps from one session to the next. Under `stateLock`.
    struct ScreenState {
        var readingApplications: Task<Void, Never>?
    }

    func connectScreen(to dependencies: inout SessionCoordinator.Dependencies) {
        dependencies.gateContextEnrichmentProvider = SessionGateEnrichment(
            readAddress: { [accessibility] in await accessibility.address(of: $0) },
            readAgain: { [accessibility] in await StepReread.of($0, on: $1, with: accessibility) })
        dependencies.frontWaiter = WindowsFrontApplicationWaiter()
        dependencies.openApplications = WindowsOpenApplications()
        dependencies.newItemMenuProbe = WindowsNewItemMenuProbe()
        // To know that a copy worked before it is pasted.
        dependencies.clipboardChanges = { Int(GetClipboardSequenceNumber()) }
    }

    func connectScreen(to engine: inout TurnRouterEngine, over applications: any FastPathApplicationResolving) {
        // The planner is told which of the apps named in the request exist here and whether they are open.
        engine.citedApplications = CitedApplicationFinder(
            applications: applications, openBundleIDs: { WindowsApplicationController.openIdentities() })
        let menuCommand = WindowsMenuCommand()
        engine.menuCommand = menuCommand
        engine.tabSearch = TabSearch(
            menu: WindowsTabSearchMenu(menu: menuCommand, input: input),
            surface: WindowsTabSearchSurface(reader: accessibility, input: input),
            onReport: { report in WindowsTrace.log(report.logLine) })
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
            menuCommand: WindowsMenuCommand(),
            style: { ActionStyle.load() },
            logSink: StderrLogSink()
        )
    }

    func makeGate() -> SafetyStepGate {
        SafetyStepGate(
            ownProcessIdentity: agentIdentity(),
            preferencesStore: UserDefaultsConfirmationPreferencesStore(),
            diagnostics: { WindowsTrace.log($0) },
            readAround: { [accessibility] in await accessibility.surroundings(of: $0) }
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
            let task = Task { [weak self] in
                for await (event, point) in withPoint {
                    if let point, overlay?.isOwnPoint(point) == true { continue }
                    if event == .mouseClicked, let point, let self, !isOurWindow(at: point) {
                        stateLock.withLock { voiceState.clickedElsewhere }?()
                    }
                    // As on the Mac: the pill of "Ativar escuta" has no keyboard, and the key still goes to the app in front.
                    if case .escapePressed = event, let self, isConversing {
                        await endConversation(by: .escapeKey)
                        continue
                    }
                    continuation.yield(event)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The bar opened. A browser has its page to read only some time after it is asked: asked now, it is there by the time the
    /// person ends the phrase. So are the sites they went to since the last time.
    public func personCalled() {
        DispatchQueue.global(qos: .utility).async { _ = hiddenRects() }
        readApplications()
        historySites.refreshIfStale()
    }

    // MARK: - Applications

    /// Which programs there are, with the apps of the Store: over half a second, so it is done on the side. At the start, and
    /// again when a name is not found, for what was installed meanwhile: at most every 5 s, as on the Mac.
    func readApplications() {
        installedApplicationsMonitor.refresh()
        screenState.readingApplications = installedApplicationsMonitor.currentReading
    }

    private var welcomeIsOver: Bool {
        let folder = configurationStore.fileURL.deletingLastPathComponent()
        let welcome = OnboardingStateStore(fileURL: folder.appendingPathComponent(OnboardingStateStore.defaultURL.lastPathComponent))
        return (try? welcome.loadIfPresent())?.currentStep == .completed
    }

    /// The installed applications, with what only the system knows of them.
    func namedApplications() -> any FastPathApplicationResolving {
        // "abre o X": a short name that is no installed app opens the site the browsers' history knows by it.
        // The type is spelled out for the test of the ports, which reads this file as text.
        let sites: BrowserHistorySites = historySites
        // As on the Mac, nothing of the histories is read before the welcome, which has their switch, is over.
        if welcomeIsOver { sites.setupFinished() }
        return DefaultBrowserApplicationResolver(
            base: catalog, defaultBrowser: applications.defaultBrowser,
            knownSite: { sites.site(named: $0) }, firstKnownSitesArrived: { await sites.firstIndexArrived() },
            isRunning: WindowsApplicationController.isRunning,
            frontBundleID: { foregroundWindow()?.appRef.bundleID }, defaultMail: applications.defaultMail)
    }

    func makeFastPath(over applications: any FastPathApplicationResolving) -> FastPathEngine {
        var configuration = FastPathConfig.default
        configuration.systemFolders = WindowsApplicationController.systemFolders
        return FastPathEngine(config: configuration, appResolver: applications)
    }
}

/// Any window of this program, the bar and Settings too: a click there is in no other app.
private func isOurWindow(at point: Point) -> Bool {
    guard let window = WindowFromPoint(POINT(x: LONG(point.x), y: LONG(point.y))) else { return false }
    var owner: DWORD = 0
    GetWindowThreadProcessId(window, &owner)
    return owner == GetCurrentProcessId()
}
