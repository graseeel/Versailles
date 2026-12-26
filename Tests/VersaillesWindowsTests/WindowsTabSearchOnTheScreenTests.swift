import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import WinSDK
@testable import VersaillesWindows

extension WindowsPillTests {
    /// Pages of this computer, in tabs of a real browser with a profile of its own: their titles are read, and the browser's own search
    /// goes from one to the other, not to one that was closed nor to one of two that answer alike.
    @Test(.enabled(if: WindowsTestDesktop.hasScreen, "there is no desktop to touch"), .timeLimit(.minutes(2)),
          arguments: [#"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"#, #"C:\Program Files\Google\Chrome\Application\chrome.exe"#]
              .filter { FileManager.default.fileExists(atPath: $0) })
    func theTabsOfABrowserAreReadAndSearched(browser: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tabs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let titles = ["Clube do Livro", "Receitas da Ana", "Lista de compras", "Viagem de carro", "Viagem de trem"]
        let pages = titles.indices.map { folder.appendingPathComponent("\($0).html") }
        for (title, page) in zip(titles, pages) {
            try Data("<!doctype html><title>\(title)</title><div role=tablist><button role=tab>Aba da pagina</button></div>".utf8).write(to: page)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: browser)
        process.arguments = ["--user-data-dir=\(folder.appendingPathComponent("profile").path)", "--no-first-run", "--no-default-browser-check", "--lang=en-US",
                             "--disable-background-networking", "--disable-component-update", "--disable-sync"]
            + pages.map(\.absoluteString)
        try process.run()
        let pid = process.processIdentifier
        defer {
            for window in applicationWindows() where window.pid == pid { PostMessageW(window.handle, UINT(WM_CLOSE), 0, 0) }
            for _ in 0..<150 where process.isRunning { Sleep(20) }
            if process.isRunning { process.terminate() }
            for _ in 0..<50 where FileManager.default.fileExists(atPath: folder.path) {
                try? FileManager.default.removeItem(at: folder)
                Sleep(100)
            }
        }
        let reader = WindowsAccessibilityReader(), tabs = WindowsOpenTabs(reader: reader)
        let input = WindowsInputDriver(), surface = WindowsTabSearchSurface(reader: reader, input: input)
        for _ in 0..<150 where largestVisibleWindow(pid: pid) == nil { try await Task.sleep(for: .milliseconds(100)) }
        let window = try #require(largestVisibleWindow(pid: pid)), app = window.appRef
        try #require(await WindowsApplicationController.bringForward(window.handle))

        var read: [String] = []
        func areAllRead() -> Bool { titles.allSatisfy { title in read.contains { $0.contains(title) } } }
        for _ in 0..<150 where !areAllRead() {
            read = await tabs.openTabs(of: app, within: .seconds(1))
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(areAllRead(), "\(read)")
        #expect(!read.contains { $0.contains("Aba da pagina") }, "\(read)")

        // A window that just opened gives the keys to none of its pages.
        let middle = Point(x: window.frame.origin.x + window.frame.size.width / 2, y: window.frame.origin.y + window.frame.size.height / 2)
        try await input.execute(.click(button: .left, at: middle, count: 1))
        for _ in 0..<40 where await surface.focus(in: app)?.isInPage != true { try await Task.sleep(for: .milliseconds(50)) }

        /// Whether the section of the open tabs is open in the browser's list, as the person finds it: only Edge has it closed.
        func sectionIsOpen() async throws -> Bool? {
            guard await surface.isInFront(app) else { return nil }
            try await input.execute(.press(KeyCombo(key: "a", modifiers: [.command, .shift])))
            var elements: [WindowsTabSearchSurface.Holder] = []
            for _ in 0..<60 where !elements.contains(where: { $0.role == "Button" }) {
                try await Task.sleep(for: .milliseconds(50))
                elements = await surface.listed(in: app)
            }
            for _ in 0..<40 {
                guard await surface.focus(in: app)?.isInPage != true, await surface.isInFront(app) else { break }
                try await input.execute(.press(KeyCombo(key: "escape", modifiers: [])))
                try await Task.sleep(for: .milliseconds(100))
            }
            let header = elements.first { $0.role == "Button" }
            return header.map { header in elements.contains { $0.role == "List" && $0.name == header.name } }
        }
        func asks(_ name: String, _ end: TabSearchReport.End, shows title: String) async throws {
            var search = TabSearch(menu: WindowsTabSearchMenu(input: input), surface: surface)
            search.system = .windows
            let report = try await search.run(name: TabStrip.words(name), query: name, closing: false, in: app)
            let shown = await surface.windowTitle(of: app) ?? "-", focus = await surface.focus(in: app)
            #expect(report.end == end, "\(name): \(report.logLine)")
            #expect(shown.hasPrefix(title), "\(name): \(shown)")
            #expect(focus?.isInPage == true, "\(name): the keys are not in the page: \(String(describing: focus))")
        }
        let isEdge = browser.contains("msedge")
        if isEdge { #expect(try await sectionIsOpen() == false) }

        try await asks("receitas", .switched, shows: "Receitas da Ana")
        if isEdge { #expect(try await sectionIsOpen() == false, "after a change of tab") }
        try await asks("compras", .switched, shows: "Lista de compras")
        try await asks("lista de compras", .alreadyInFront, shows: "Lista de compras")
        try await asks("viagem", .ambiguous, shows: "Lista de compras")
        if isEdge { #expect(try await sectionIsOpen() == false, "after a search that chose nothing") }
        try await asks("viagem de trem", .switched, shows: "Viagem de trem")

        try #require(await surface.isInFront(app))
        try await input.execute(.press(KeyCombo(key: "w", modifiers: [.command])))
        for _ in 0..<50 where await surface.windowTitle(of: app)?.contains("trem") == true { try await Task.sleep(for: .milliseconds(100)) }
        let left = try #require(await surface.windowTitle(of: app))
        try await asks("trem", .notFound, shows: left)
        if isEdge { #expect(try await sectionIsOpen() == false, "after a tab that was closed") }
    }
}

private enum WindowsTestDesktop {
    static let hasScreen: Bool = {
        var session: DWORD = 0
        guard ProcessIdToSessionId(GetCurrentProcessId(), &session), session != 0,
              let desktop = OpenInputDesktop(0, false, DWORD(DESKTOP_READOBJECTS)) else { return false }
        return CloseDesktop(desktop)
    }()
}
