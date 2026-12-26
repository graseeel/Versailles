import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
import WinSDK
@testable import VersaillesWindows

/// `WindowsPortsTests` reads what the code connects, which may be in a function that nobody calls any more: here is what a session has.
@Suite("Ports of a Windows session")
struct WindowsSessionPortsTests {
    /// The first `Wanted` inside `value`.
    private func find<Wanted>(_ wanted: Wanted.Type, in value: Any, depth: Int = 4) -> Wanted? {
        if let value = value as? Wanted { return value }
        guard depth > 0 else { return nil }
        for child in Mirror(reflecting: value).children where child.label?.hasPrefix("$") != true {
            if let found = find(wanted, in: child.value, depth: depth - 1) { return found }
        }
        return nil
    }

    @Test func aSessionHasWhatTheCodeConnects() async throws {
        let bench = try await SessionBench([.jev(), .anthropic()])
        // What hears "para" is connected only where there is a voice model, and whether this computer has one is not the test's.
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.stopRecognizer = WindowsOnDeviceParakeetProvider(inference: HearsOnly(text: ""))
        bench.assembly.use(hooks)
        let session = await bench.assembly.makeSession()
        let dependencies = try #require(find(SessionCoordinator.Dependencies.self, in: session))
        let engine = try #require(find(TurnRouterEngine.self, in: dependencies.router))
        let voice = try #require(find(VoicePipeline.Dependencies.self, in: dependencies.voice))
        let survey = try await PortSurvey(root: (0..<3).reduce(URL(fileURLWithPath: #filePath)) { path, _ in path.deletingLastPathComponent() })
        let parts: [(String, Any)] = [("SessionCoordinator.Dependencies", dependencies), ("TurnRouterEngine", engine), ("ActionExecutor", dependencies.executor),
                                      ("SafetyStepGate", dependencies.gate), ("VoicePipeline.Dependencies", voice)]
        for (type, value) in parts {
            var seen = 0
            for child in Mirror(reflecting: value).children {
                let port = "\(type).\(child.label ?? "")", inside = Mirror(reflecting: child.value)
                // Off unless somebody of the team turns it on, or given only to the session that judges words in doubt (as on Mac `AppComposition.swift:849`).
                guard survey.ports[port]?.onWindows != nil,
                      port != "TurnRouterEngine.jevOnly",
                      port != "SessionCoordinator.Dependencies.mayTakeWordsInDoubt" else { continue }
                seen += 1
                #expect(inside.displayStyle != .optional || !inside.children.isEmpty, "The code connects \(port), and a session does not have it")
            }
            #expect(seen > 0, "\(type)")
        }
        let judged = await bench.assembly.makeJudgedSession(events: EventBus()) { true }
        let judgedDependencies = try #require(find(SessionCoordinator.Dependencies.self, in: judged.coordinator))
        #expect(judgedDependencies.mayTakeWordsInDoubt != nil)
    }

    /// The gate reads around the element it judges, and says why in the log: over the reader that is here.
    @Test func theGateReadsAround() async throws {
        let bench = try await SessionBench([.jev(), .anthropic()]), session = await bench.assembly.makeSession()
        let dependencies = try #require(find(SessionCoordinator.Dependencies.self, in: session))
        for label in ["diagnostics", "readAround"] {
            let port = try #require(Mirror(reflecting: dependencies.gate).children.first { $0.label == label }, "\(label)")
            #expect(!Mirror(reflecting: port.value).children.isEmpty, "the gate has \(label)")
        }
    }

    /// The default browser and mail of the person, and the app in front: what the resolver of a session knows.
    @Test func theDefaultBrowserMailAndFrontApp() async throws {
        let bench = try await SessionBench([.jev(), .anthropic()])
        let resolver = try #require(bench.router.engine.fastPath.appResolver)
        if let browser = bench.assembly.applications.defaultBrowser() {
            #expect(resolver.defaultBrowser()?.bundleID == browser.bundleID, "the browser the person chose")
            #expect(KnownApplications.isBrowser(resolver.defaultBrowser()?.bundleID))
        }
        if let mail = bench.assembly.applications.defaultMail() {
            #expect(resolver.defaultMailApplication()?.bundleID == mail.bundleID, "the mail the person chose")
        }
        if let front = foregroundWindow()?.appRef.bundleID {
            #expect(resolver.frontBundleID() == front, "the app in front")
        }
    }

    /// The rest of the conversation knows the default browser and mail that the router knows, and not only the catalog of apps.
    @Test func theSessionKnowsWhatTheRouterKnows() async throws {
        let bench = try await SessionBench([.jev(), .anthropic()]), session = await bench.assembly.makeSession()
        let own = try #require(Mirror(reflecting: session).children.first { $0.label == "applicationResolver" })
        let resolver = try #require(find(DefaultBrowserApplicationResolver.self, in: own.value, depth: 2),
                                      "the session's own resolver is the router's kind")
        let routerResolver = try #require(bench.router.engine.fastPath.appResolver)
        if let browser = routerResolver.defaultBrowser() {
            #expect(resolver.defaultBrowser()?.bundleID == browser.bundleID, "the same default browser")
        }
        if let mail = routerResolver.defaultMailApplication() {
            #expect(resolver.defaultMailApplication()?.bundleID == mail.bundleID, "the same default mail")
        }
    }

    /// The observer knows this program and its own process: its windows are the assistant's own on this computer too.
    @Test func theObserverKnowsItsOwnWindows() async throws {
        let bench = try await SessionBench([.jev(), .anthropic()])
        #expect(await bench.assembly.detailedObserver.currentGeneration() == 0, "no screen read yet")
        let configuration = try #require(find(ScreenObserverConfiguration.self, in: bench.assembly.screenObserver))
        #expect(configuration.ownProcessID == ProcessInfo.processInfo.processIdentifier)
        let ownBundle = try #require(processAppRef(pid: ProcessInfo.processInfo.processIdentifier).bundleID)
        #expect(configuration.ownBundleIdentifiers.contains(ownBundle))
    }

    /// The applications that are open, one per program, the app in front among them: for a new item that the one in front does not make.
    @Test func theOpenApplicationsOfASession() async throws {
        let bench = try await SessionBench([.jev(), .anthropic()]), session = await bench.assembly.makeSession()
        let dependencies = try #require(find(SessionCoordinator.Dependencies.self, in: session))
        let listing = try #require(dependencies.openApplications)
        let apps = await listing.openApplications()
        #expect(!apps.isEmpty, "there is a window open on this computer")
        #expect(Set(apps.map(\.pid)).count == apps.map(\.pid).count, "one entry per program")
        if let front = foregroundWindow() {
            #expect(apps.contains { $0.pid == front.pid }, "the app in front is open")
        }
    }

    /// That the clipboard changed: the count of a copy, read from Windows at the moment it is asked.
    @Test func theClipboardChangesOfASession() async throws {
        let bench = try await SessionBench([.jev(), .anthropic()]), session = await bench.assembly.makeSession()
        let dependencies = try #require(find(SessionCoordinator.Dependencies.self, in: session))
        let changes = try #require(dependencies.clipboardChanges)
        let before = GetClipboardSequenceNumber(), value = changes(), after = GetClipboardSequenceNumber()
        #expect(value == Int(before) || value == Int(after), "the count Windows has now")
    }

    /// Rewrite and go on, and revise a text there already: the router of a session has both, with the text model of the session.
    @Test func rewritingAndRevisingATextThereAlready() async throws {
        let bench = try await SessionBench([.jev(), .anthropic()])
        let text = "um texto inventado para o teste"
        #expect(bench.router.directTextStream(instruction: "deixa mais curto", rewriting: text, goingOn: false, locale: "pt-BR") != nil)
        #expect(bench.router.directTextStream(instruction: "continua daqui", rewriting: text, goingOn: true, locale: "pt-BR") != nil)
        #expect(bench.router.directTextStream(instruction: "corrige só o final", revising: text, isAgain: false, locale: "pt-BR") != nil)
        #expect(bench.router.directTextStream(instruction: "corrige de novo", revising: text, isAgain: true, locale: "pt-BR") != nil)
    }

    /// What a failure report has to go on: the kind of what stopped a request and the verb of each action, never the words. With the
    /// privacy option off, nothing at all.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func theRecordSaysWhyARequestStoppedAndNothingThatWasSaid(isKept: Bool) async throws {
        let bench = try await SessionBench([.jev(), .anthropic()]), suite = "versailles-win-tests-\(UUID().uuidString)"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        // A record and an option of its own: the ones of this computer are everybody's.
        let settings = try #require(UserDefaults(suiteName: suite)), told = Locked<[String]>([])
        defer {
            settings.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        settings.set(isKept, forKey: FailureLogStore.defaultsKey)
        let trace = WindowsTrace.open(in: folder, suite: suite)
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.log = { line in
            trace.append(line)
            told.update { $0.append(line) }
        }
        bench.assembly.use(hooks)
        await bench.assembly.ensureSession()
        let step = ActionStep(id: UUID(), action: .typeText(text: "frase inventada", into: nil), origin: .planner)
        await bench.assembly.eventBus.publish(.stepFinished(step, .failed(reason: "no window")))
        await bench.assembly.eventBus.publish(.failure(.http(status: 503, bodyPreview: "corpo inventado")))
        while !told.value.contains("session failure kind=http-503"), !Task.isCancelled { try await Task.sleep(for: .milliseconds(20)) }
        trace.flush()
        let file = folder.appendingPathComponent(TraceLogFile.activeFilename)
        if isKept {
            let written = try String(contentsOf: file, encoding: .utf8)
            #expect(written.contains("step failed action=type origin=planner reason=no window"))
            #expect(written.contains("session failure kind=http-503"))
            #expect(!written.contains("frase inventada") && !written.contains("corpo inventado"))
        } else {
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
        await bench.assembly.stop()
    }
}
