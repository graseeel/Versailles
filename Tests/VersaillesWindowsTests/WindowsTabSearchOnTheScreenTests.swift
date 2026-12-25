import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import WinSDK
@testable import VersaillesWindows

extension WindowsPillTests {
    /// Two pages of this computer, in tabs of a real browser with a profile of its own: their titles are read, and the browser's own
    /// search goes from one to the other, not to one that was closed.
    @Test(.enabled(if: WindowsTestDesktop.hasScreen, "there is no desktop to touch"), .timeLimit(.minutes(2)))
    func theTabsOfABrowserAreReadAndSearched() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tabs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let titles = ["Receitas da Ana", "Lista de compras", "Clube do Livro"]
        let pages = titles.indices.map { folder.appendingPathComponent("\($0).html") }
        for (title, page) in zip(titles, pages) {
            try Data("<!doctype html><title>\(title)</title><div role=tablist><button role=tab>Aba da pagina</button></div>".utf8).write(to: page)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: #"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"#)
        process.arguments = ["--user-data-dir=\(folder.appendingPathComponent("profile").path)", "--no-first-run", "--no-default-browser-check"]
            + [pages[2], pages[0], pages[1]].map(\.absoluteString)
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
        let window = try #require(largestVisibleWindow(pid: pid)), edge = window.appRef
        try #require(await WindowsApplicationController.bringForward(window.handle))

        var read: [String] = []
        func areAllRead() -> Bool { titles.allSatisfy { title in read.contains { $0.contains(title) } } }
        for _ in 0..<150 where !areAllRead() {
            read = await tabs.openTabs(of: edge, within: .seconds(1))
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(areAllRead(), "\(read)")
        #expect(!read.contains { $0.contains("Aba da pagina") }, "\(read)")

        func goes(to title: String, _ name: [String]) async throws {
            let before = await surface.windowTitle(of: edge) ?? "-"
            let report = try await TabSearch(menu: WindowsTabSearchMenu(input: input), surface: surface)
                .run(name: name, query: name.joined(separator: " "), closing: false, in: edge)
            let shown = await surface.windowTitle(of: edge) ?? "-"
            #expect(report.end == .switched && report.matched == 1, "\(report.logLine) from=\(before)")
            #expect(shown.contains(title), "\(shown)")
        }
        // A window that just opened gives the keys to none of its pages.
        let middle = Point(x: window.frame.origin.x + window.frame.size.width / 2, y: window.frame.origin.y + window.frame.size.height / 2)
        try await input.execute(.click(button: .left, at: middle, count: 1))
        for _ in 0..<40 where await surface.focus(in: edge)?.isInPage != true { try await Task.sleep(for: .milliseconds(50)) }

        try await goes(to: "Receitas da Ana", ["receitas"])
        try await goes(to: "Lista de compras", ["compras"])

        try #require(await surface.isInFront(edge))
        try await input.execute(.press(KeyCombo(key: "w", modifiers: [.command])))
        for _ in 0..<50 where await surface.windowTitle(of: edge)?.contains("compras") == true { try await Task.sleep(for: .milliseconds(100)) }
        let closed = try await TabSearch(menu: WindowsTabSearchMenu(input: input), surface: surface)
            .run(name: ["compras"], query: "compras", closing: false, in: edge)
        #expect(closed.end == .notFound, "\(closed.logLine)")
        #expect(await surface.windowTitle(of: edge)?.contains("compras") == false)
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
