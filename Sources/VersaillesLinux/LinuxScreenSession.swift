import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

// What the session is given of the screen, of the programs and of the hands on them.
extension WindowsSessionAssembly {
    func connectScreen(to dependencies: inout SessionCoordinator.Dependencies) {
        dependencies.gateContextEnrichmentProvider = SessionGateEnrichment(
            readAddress: { [accessibility] in await accessibility.address(of: $0) },
            readAgain: { [accessibility] in await StepReread.of($0, on: $1, with: accessibility) })
        dependencies.frontWaiter = LinuxFrontApplicationWaiter()
        dependencies.newItemMenuProbe = LinuxNewItemProbe()
        dependencies.openApplications = LinuxOpenApplications()
        dependencies.clipboardChanges = { GnomeShell().copies() }
        dependencies.mediaPlayback = LinuxMedia()
    }

    func connectScreen(to engine: inout TurnRouterEngine, over applications: any FastPathApplicationResolving) {
        // The planner is told which of the apps named in the request exist here and whether they are open.
        engine.citedApplications = CitedApplicationFinder(
            applications: applications, openBundleIDs: { LinuxApplicationController.openIdentities() })
        engine.menuCommand = LinuxWindowCommand()
    }

    func makeExecutor() -> ActionExecutor {
        ActionExecutor(
            input: input,
            applications: applications,
            accessibility: accessibility,
            eventBus: eventBus,
            configuration: ActionExecutorConfiguration(interruptOnMouseMove: false),
            applicationResolver: CatalogAndFolders(catalog: catalog),
            textInserter: textInserter,
            pointerGuide: pointerGuide,
            pointerTrail: pointerTrail,
            style: { ActionStyle.load() },
            logSink: StderrLogSink()
        )
    }

    /// Which programs there are, with the apps of the Store: over half a second, so it is done on the side. At the start, and
    /// again when a name is not found, for what was installed meanwhile: at most every 5 s, as on the Mac.
    func readApplications() {
        stateLock.withLock {
            if let last = lastReading, .now - last < .seconds(5) { return }
            lastReading = .now
            readingApplications = Task.detached(priority: .utility) { [catalog, applications] in
                catalog.replaceApps(applications.readAgain())
            }
        }
    }

    /// The installed applications, with what only the system knows of them.
    var resolver: DefaultBrowserApplicationResolver {
        let sites = BrowserHistorySites.shared
        return DefaultBrowserApplicationResolver(
            base: catalog, defaultBrowser: WindowsApplicationController.defaultBrowser,
            knownSite: { sites.site(named: $0) }, firstKnownSitesArrived: { await sites.firstIndexArrived() },
            isRunning: WindowsApplicationController.isRunning,
            frontBundleID: WindowsApplicationController.frontBundleID, defaultMail: WindowsApplicationController.defaultMail)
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
}
