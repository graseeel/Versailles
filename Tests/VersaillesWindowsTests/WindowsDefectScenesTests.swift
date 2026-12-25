import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport
import WinSDK
@testable import VersaillesWindows

/// Whether there is a desktop to touch: a service has none, and neither has a computer that is locked.
private enum DefectScreen {
    static let hasScreen: Bool = {
        var session: DWORD = 0
        guard ProcessIdToSessionId(GetCurrentProcessId(), &session), session != 0,
              let desktop = OpenInputDesktop(0, false, DWORD(DESKTOP_READOBJECTS)) else { return false }
        return CloseDesktop(desktop)
    }()
}

/// Scenes for the defects a person feels (D5, D6, D7): a real Edge or Explorer, local pages and invented files, driven as the app drives them.
extension WindowsPillTests {
    private var defectDriver: WindowsInputDriver { WindowsInputDriver() }
    private var defectApps: WindowsApplicationController { WindowsApplicationController() }

    private func defectPage(_ folder: URL, _ name: String, title: String, body: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try "<!doctype html><html><head><title>\(title)</title></head><body>\(body)</body></html>"
            .write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func defectSnapshot(_ bench: SessionBench, offscreen: Bool = false) async throws -> AccessibilitySnapshot {
        try await bench.assembly.accessibility.snapshot(AccessibilityQuery(
            maxElements: 3_000, maxDepth: 32, interactiveOnly: false, includeOffscreen: offscreen, maxShownInPage: 2_000))
    }

    /// It is there in a few milliseconds, and in seconds on a computer that builds something else meanwhile.
    private func defectSettles(_ isDone: () async -> Bool) async -> Bool {
        for _ in 0..<120 {
            if await isDone() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    private func defectNavigate(_ bench: SessionBench, to url: URL, title: String) async throws {
        try await defectDriver.execute(.press(KeyCombo(key: "l", modifiers: [.command])))
        try await defectDriver.execute(.typeText(url.absoluteString))
        try await defectDriver.execute(.press(KeyCombo(key: "return", modifiers: [])))
        let arrived = await defectSettles {
            (try? await defectSnapshot(bench))?.windowTitle?.contains(title) == true
        }
        print("DEFECTNAV \(title): arrived=\(arrived)")
        fflush(stdout)
        #expect(arrived, "the page \(title) did not come up")
    }

    private func defectTabs(_ snapshot: AccessibilitySnapshot) -> [ScreenElement] {
        snapshot.elements.filter { $0.role == .tab }
    }

    private func defectDescribeTabs(_ snapshot: AccessibilitySnapshot) -> String {
        defectTabs(snapshot).map { tab in
            "title=\(tab.title ?? "-") label=\(tab.label ?? "-") selected=\(tab.isSelected) value=\(tab.value ?? "-") frame=\(String(describing: tab.frame)) actions=\(tab.actions)"
        }.joined(separator: " | ")
    }

    private func defectEdgeWindows() -> [WindowInfo] {
        applicationWindows().filter { executableStem(ofPath: processExecutablePath(pid: $0.pid) ?? "").lowercased() == "msedge" }
    }

    private func defectCloseNew(_ before: Set<Int>, matching stem: String) {
        for window in applicationWindows()
        where !before.contains(handleValue(window.handle))
            && executableStem(ofPath: processExecutablePath(pid: window.pid) ?? "").lowercased() == stem {
            PostMessageW(window.handle, UINT(WM_CLOSE), 0, 0)
        }
    }

    /// The real router, gate, executor, observer and ports of the screen of the app, and nobody really asked a model.
    private func defectDependencies(_ bench: SessionBench) -> SessionCoordinator.Dependencies {
        var dependencies = SessionCoordinator.Dependencies(
            router: bench.router,
            gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()),
            executor: bench.assembly.makeExecutor(),
            observer: bench.assembly.screenObserver,
            voice: VoicePipeline(dependencies: .init(audioInput: FakeAudioInput(), speechToText: FakeSpeechToText(), textToSpeech: FakeTextToSpeech(), audioOutput: FakeAudioOutput())),
            overlay: FakeOverlay(), journal: ActionJournal(), eventBus: EventBus())
        bench.assembly.connectScreen(to: &dependencies)
        return dependencies
    }

    private func defectSession(_ bench: SessionBench) async -> SessionCoordinator {
        let session = SessionCoordinator(dependencies: defectDependencies(bench),
            configuration: .init(silentMode: true), applicationResolver: bench.assembly.namedApplications())
        await session.start(monitorVoice: false)
        return session
    }

    private func defectSay(_ session: SessionCoordinator, _ text: String) async {
        let now = Date()
        await session.runTurn(transcript: Transcript(
            id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
            providerID: FastPathEngine.typedProviderID))
    }

    /// D5: "vai pra aba do X" with two tabs of the same name, none of them in front.
    @Test(.enabled(if: DefectScreen.hasScreen, "there is no desktop to touch"))
    func goingToADuplicatedTabName() async throws {
        _ = defectApps.readAgain()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-defect-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pageA = try defectPage(folder, "a.html", title: "TesteDup", body: "<p>MARCAA</p>")
        let pageB = try defectPage(folder, "b.html", title: "TesteDup", body: "<p>MARCAB</p>")
        let pageC = try defectPage(folder, "c.html", title: "OutraPagina", body: "<p>MARCAC</p>")
        let before = Set(defectEdgeWindows().map { handleValue($0.handle) })
        defer { defectCloseNew(before, matching: "msedge") }

        let bench = try await SessionBench([.jev(), .anthropic()])
        _ = try await defectApps.open(application: "Microsoft Edge")
        try await defectNavigate(bench, to: pageA, title: "TesteDup")
        try await defectDriver.execute(.press(KeyCombo(key: "t", modifiers: [.command])))
        try await defectNavigate(bench, to: pageB, title: "TesteDup")
        try await defectDriver.execute(.press(KeyCombo(key: "t", modifiers: [.command])))
        try await defectNavigate(bench, to: pageC, title: "OutraPagina")

        let beforeTabs = try await defectSnapshot(bench)
        print("DEFECTTAB before: \(defectDescribeTabs(beforeTabs))")
        fflush(stdout)

        let session = await defectSession(bench)
        defer { Task { await session.stop() } }
        await defectSay(session, "vai pra aba do TesteDup")

        let arrived = await defectSettles {
            let now = (try? await defectSnapshot(bench))
            return now?.windowTitle?.contains("TesteDup") == true
                && defectTabs(now ?? beforeTabs).contains { $0.isSelected && (($0.title ?? $0.label ?? "").contains("TesteDup")) }
        }
        let afterTabs = (try? await defectSnapshot(bench)) ?? beforeTabs
        print("DEFECTTAB after: arrived=\(arrived) window=\(afterTabs.windowTitle ?? "-") tabs: \(defectDescribeTabs(afterTabs))")
        fflush(stdout)
        #expect(arrived, "a duplicated-name tab did not come to the front")
    }

    /// D5: "vai pro fim da página" with the keyboard focus on a browser button, not on the page.
    @Test(.enabled(if: DefectScreen.hasScreen, "there is no desktop to touch"))
    func endOfPageWithFocusOnTheBrowserButton() async throws {
        _ = defectApps.readAgain()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-defect-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = try defectPage(folder, "longa.html", title: "PaginaLonga",
                                  body: "<p>MARCAINICIO</p><div style=\"height:6000px\"></div><p>MARCADOFIMDAPAGINA</p>")
        let before = Set(defectEdgeWindows().map { handleValue($0.handle) })
        defer { defectCloseNew(before, matching: "msedge") }

        let bench = try await SessionBench([.jev(), .anthropic()])
        _ = try await defectApps.open(application: "Microsoft Edge")
        try await defectNavigate(bench, to: page, title: "PaginaLonga")

        let start = try await defectSnapshot(bench)
        let button = start.elements.first { $0.role == .button && (($0.label ?? "") + ($0.title ?? "")).localizedCaseInsensitiveContains("refresh") || ($0.label ?? "").contains("Atualizar") }
        print("DEFECTEND button=\(String(describing: button.map { "\($0.label ?? "-")/\($0.title ?? "-") actions=\($0.actions)" })) focused=\(String(describing: start.focusedElement))")
        fflush(stdout)
        if let button { try? await bench.assembly.accessibility.perform("AXFocus", on: button.id) }
        let focused = try await defectSnapshot(bench)
        let focusedName = focused.focusedElement.flatMap { id in focused.elements.first { $0.id == id } }.map { "\($0.role) \($0.label ?? $0.title ?? "-")" } ?? "none"
        print("DEFECTEND focused after AXFocus: \(focusedName)")
        fflush(stdout)

        let session = await defectSession(bench)
        defer { Task { await session.stop() } }
        await defectSay(session, "vai pro fim da página")

        let arrived = await defectSettles {
            let now = (try? await defectSnapshot(bench))
            return now?.elements.contains { (($0.value ?? "") + ($0.label ?? "") + ($0.title ?? "")).contains("MARCADOFIMDAPAGINA") } == true
        }
        print("DEFECTEND arrived=\(arrived)")
        fflush(stdout)
        #expect(arrived, "the end of the page did not come into view")
    }

    /// D6: a result link almost out of sight is clicked as an element, after being brought into view.
    @Test(.enabled(if: DefectScreen.hasScreen, "there is no desktop to touch"))
    func firstResultLinkAlmostOffScreen() async throws {
        _ = defectApps.readAgain()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-defect-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = try defectPage(folder, "alvo.html", title: "PaginaAlvo", body: "<p>MARCAALVO</p>")
        let index = try defectPage(folder, "index.html", title: "PaginaLinks",
                                   body: "<p style=\"position:absolute;top:calc(100vh - 8px)\"><a href=\"\(target.absoluteString)\">ResultadoUm</a></p><div style=\"height:2000px\"></div>")
        let before = Set(defectEdgeWindows().map { handleValue($0.handle) })
        defer { defectCloseNew(before, matching: "msedge") }

        let bench = try await SessionBench([.jev(), .anthropic()])
        _ = try await defectApps.open(application: "Microsoft Edge")
        try await defectNavigate(bench, to: index, title: "PaginaLinks")

        let visible = try await defectSnapshot(bench)
        let all = try await defectSnapshot(bench, offscreen: true)
        func links(_ snapshot: AccessibilitySnapshot) -> [ScreenElement] {
            snapshot.elements.filter { $0.role == .link }
        }
        print("DEFECTLINK visible=\(links(visible).map { "\($0.label ?? "-")/\($0.title ?? "-")/\($0.value ?? "-") frame=\(String(describing: $0.frame)) actions=\($0.actions)" })")
        print("DEFECTLINK all=\(links(all).map { "\($0.label ?? "-")/\($0.title ?? "-")/\($0.value ?? "-") frame=\(String(describing: $0.frame)) actions=\($0.actions)" })")
        fflush(stdout)

        func isResult(_ link: ScreenElement) -> Bool {
            ((link.label ?? "") + (link.title ?? "") + (link.value ?? "")).contains("ResultadoUm")
        }
        let visibleLink = links(visible).first { isResult($0) }
        #expect(visibleLink != nil, "a link almost out of sight is not in the reading")
        let link = try #require(visibleLink ?? links(all).first { isResult($0) })

        var scrolled = false
        do { try await bench.assembly.accessibility.perform("AXScrollToVisible", on: link.id); scrolled = true } catch {}
        let afterScroll = try await defectSnapshot(bench)
        let moved = links(afterScroll).first { isResult($0) }
        let windowFrame = afterScroll.elements.first { $0.rawRole == "AXWindow" }?.frame
        print("DEFECTLINK scroll: ok=\(scrolled) movedFrame=\(String(describing: moved?.frame)) window=\(String(describing: windowFrame))")
        fflush(stdout)
        #expect(scrolled && moved?.frame != nil && windowFrame.map { ($0.minY...$0.maxY).contains(moved!.frame!.minY) && moved!.frame!.maxY <= $0.maxY + 2 } == true,
                "bringing the first result into view did not bring it inside the window")
        let current = try #require(moved)
        let step = ActionStep(id: UUID(), action: .click(target: .element(current.id), button: .left, count: 1), origin: .fastPath)
        let outcome = await bench.assembly.makeExecutor().execute(step, approvedTarget: current)
        let arrived = await defectSettles {
            (try? await defectSnapshot(bench))?.windowTitle?.contains("PaginaAlvo") == true
        }
        print("DEFECTLINK outcome=\(outcome) arrived=\(arrived)")
        fflush(stdout)
        #expect(arrived, "clicking the first result did not open it")
    }

    /// T61: before a link that says it sends, the gate is told where the link really goes. A link that only opens a page is not asked about.
    @Test(.enabled(if: DefectScreen.hasScreen, "there is no desktop to touch"))
    func theGateIsToldWhereALinkThatSendsGoes() async throws {
        _ = defectApps.readAgain()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-defect-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = try defectPage(folder, "links.html", title: "PaginaDeEnvio", body: """
            <p><a href="https://exemplo.invalid/posts/12/publish">Post</a></p><p><a href="https://exemplo.invalid/noticias">Notícias</a></p>
            """)
        let before = Set(defectEdgeWindows().map { handleValue($0.handle) })
        defer { defectCloseNew(before, matching: "msedge") }

        let bench = try await SessionBench([.jev(), .anthropic()])
        _ = try await defectApps.open(application: "Microsoft Edge")
        try await defectNavigate(bench, to: page, title: "PaginaDeEnvio")

        let gate = try #require(defectDependencies(bench).gateContextEnrichmentProvider)
        for (name, address) in [("Post", "https://exemplo.invalid/posts/12/publish"), ("Notícias", nil)] {
            var found: (link: ElementID, screen: AccessibilitySnapshot)?
            _ = await defectSettles {
                guard let screen = try? await defectSnapshot(bench),
                      let link = screen.elements.first(where: { $0.role == .link && [$0.title, $0.label].contains(name) }) else { return false }
                found = (link.id, screen)
                return true
            }
            let (link, screen) = try #require(found, "\(name) is not in the reading")
            let step = ActionStep(id: UUID(), action: .performElementAction(link, name: "AXPress"), origin: .planner)
            #expect(await gate.enrichment(for: step, snapshot: screen).linkAddress?.absoluteString == address, "\(name)")
        }
    }

    /// T54: a browser makes no notes. Asked over one, the note is made in an application that does, and the browser opens no window for it.
    @Test(.enabled(if: DefectScreen.hasScreen, "there is no desktop to touch"))
    func aNoteAskedOverABrowserIsNotMadeInIt() async throws {
        _ = defectApps.readAgain()
        func notepadIsInFront() -> Bool {
            foregroundWindow().map { executableStem(ofPath: processExecutablePath(pid: $0.pid) ?? "").lowercased() == "notepad" } == true
        }
        let before = Set(applicationWindows().map { handleValue($0.handle) })
        defer {
            defectCloseNew(before, matching: "msedge")
            defectCloseNew(before, matching: "notepad")
        }
        let bench = try await SessionBench([.jev(), .anthropic()])
        _ = try await defectApps.open(application: "Microsoft Edge")
        #expect(await defectSettles { foregroundWindow().map { KnownApplications.isBrowser($0.appRef.bundleID) } == true })
        let browsers = Set(defectEdgeWindows().map { handleValue($0.handle) })

        let session = await defectSession(bench)
        defer { Task { await session.stop() } }
        await defectSay(session, "cria uma nota")

        #expect(await defectSettles { notepadIsInFront() }, "in front: \(foregroundWindow()?.title ?? "-")")
        #expect(Set(defectEdgeWindows().map { handleValue($0.handle) }) == browsers, "the browser opened a window")
    }

    /// D7: clicking a file by name in Explorer selects it; it does not open it.
    @Test(.enabled(if: DefectScreen.hasScreen, "there is no desktop to touch"))
    func deletingAFileByNameSelectsIt() async throws {
        _ = defectApps.readAgain()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-defect-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("teste-apagar-um.txt")
        try "texto inventado para o teste".write(to: file, atomically: true, encoding: .utf8)
        try "outro texto inventado".write(to: folder.appendingPathComponent("outra-nota.txt"), atomically: true, encoding: .utf8)
        func explorerWindows() -> [WindowInfo] {
            applicationWindows().filter { executableStem(ofPath: processExecutablePath(pid: $0.pid) ?? "").lowercased() == "explorer" }
        }
        func notepadWindows() -> [WindowInfo] {
            applicationWindows().filter { executableStem(ofPath: processExecutablePath(pid: $0.pid) ?? "").lowercased() == "notepad" }
        }
        let beforeExplorer = Set(explorerWindows().map { handleValue($0.handle) })
        let beforeNotepad = Set(notepadWindows().map { handleValue($0.handle) })
        defer {
            defectCloseNew(beforeExplorer, matching: "explorer")
            defectCloseNew(beforeNotepad, matching: "notepad")
            try? FileManager.default.removeItem(at: folder)
        }

        let bench = try await SessionBench([.jev(), .anthropic()])
        _ = try await defectApps.open(application: "File Explorer")
        try await defectDriver.execute(.press(KeyCombo(key: "l", modifiers: [.command])))
        try await defectDriver.execute(.typeText(folder.path))
        try await defectDriver.execute(.press(KeyCombo(key: "return", modifiers: [])))
        let listed = await defectSettles {
            let now = (try? await defectSnapshot(bench))
            return now?.elements.contains { (($0.label ?? "") + ($0.title ?? "")).contains("teste-apagar-um") } == true
        }
        print("DEFECTDEL listed=\(listed)")
        fflush(stdout)
        #expect(listed, "the test folder did not come up in Explorer")

        let start = try await defectSnapshot(bench)
        let rows = start.elements.filter { $0.role == .row || $0.role == .cell }
        print("DEFECTDEL rows=\(rows.map { "\($0.label ?? $0.title ?? "-") role=\($0.role) selected=\($0.isSelected) actions=\($0.actions) frame=\(String(describing: $0.frame))" })")
        fflush(stdout)
        // The deletion gate on Windows is another front's; here the item by name is settled in the list, as the person said it.
        let thing = AskedDeletion.thing(in: "apaga o arquivo teste-apagar-um.txt")
        let found = thing.flatMap { ItemLists(start).only(named: $0.name, inPart: !$0.isUnnamed) }
        print("DEFECTDEL only found=\(found != nil) thingName=\(String(describing: thing?.name))")
        fflush(stdout)
        #expect(found != nil, "the file by name was not found in the list")
        let row = try #require(rows.first { (($0.label ?? "") + ($0.title ?? "")).contains("teste-apagar-um") })

        let step = ActionStep(id: UUID(), action: .click(target: .element(row.id), button: .left, count: 1), origin: .fastPath)
        let outcome = await bench.assembly.makeExecutor().execute(step, approvedTarget: row)
        let stillExplorer = foregroundWindow().map { executableStem(ofPath: processExecutablePath(pid: $0.pid) ?? "").lowercased() == "explorer" } ?? false
        let selected = await defectSettles {
            let now = (try? await defectSnapshot(bench))
            return now?.elements.contains { $0.role == .row && $0.isSelected && (($0.label ?? "") + ($0.title ?? "")).contains("teste-apagar-um") } == true
        }
        let openedNew = notepadWindows().contains { !beforeNotepad.contains(handleValue($0.handle)) }
        print("DEFECTDEL outcome=\(outcome) stillExplorer=\(stillExplorer) selected=\(selected) openedNotepad=\(openedNew) front=\(foregroundWindowSummary().map { "\($0.pid)" } ?? "-")")
        fflush(stdout)
        #expect(stillExplorer && selected && !openedNew, "the click opened the file instead of selecting it")
    }
}
