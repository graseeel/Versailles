import CWinUIA
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import WinSDK
@testable import VersaillesWindows

/// Closed until it is opened, and open from then on.
private final class Gate: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    func open() { semaphore.signal() }
    @discardableResult func wait(seconds: Double = .infinity) -> Bool {
        guard semaphore.wait(timeout: seconds.isFinite ? .now() + seconds : .distantFuture) == .success else { return false }
        semaphore.signal()
        return true
    }
}

/// A window that, like a browser's, has its page only after it was asked for a while. Out of the screen.
private final class SlowPage: @unchecked Sendable {
    /// One look at an empty window takes three.
    nonisolated(unsafe) private static var questionsToGo = 0
    /// What was asked is remembered by program, and they are all of this one: one at a time, each from nothing.
    private static let turn = DispatchSemaphore(value: 1)
    private(set) var window: HWND?

    init(questions: Int = 45, patience: UInt32 = 0) {
        Self.turn.wait()
        Self.questionsToGo = questions
        versailles_uia_forget_pages(patience)
        let ready = DispatchSemaphore(value: 0)
        Thread.detachNewThread { [self] in
            LoadLibraryW(wideString("Msftedit.dll"))
            wideString("Chrome_WidgetWin_test").withUnsafeBufferPointer { name in
                var kind = WNDCLASSW()
                kind.lpszClassName = name.baseAddress
                kind.hInstance = GetModuleHandleW(nil)
                kind.lpfnWndProc = { window, message, wide, long in
                    if message == UINT(WM_GETOBJECT) {
                        SlowPage.questionsToGo -= 1
                        if SlowPage.questionsToGo == 0 { PostMessageW(window, UINT(WM_APP), 0, 0) }
                    } else if message == UINT(WM_APP) {
                        // Windows tells a rich text of many lines as a document.
                        let page = CreateWindowExW(0, wideString("RICHEDIT50W"), nil, DWORD(WS_CHILD | WS_VISIBLE | ES_MULTILINE), 0, 0, 100, 100,
                                                   window, nil, GetModuleHandleW(nil), nil)
                        _ = CreateWindowExW(0, wideString("BUTTON"), nil, DWORD(WS_CHILD | WS_VISIBLE), 0, 0, 20, 20,
                                            page, nil, GetModuleHandleW(nil), nil)
                    } else if message == UINT(WM_DESTROY) {
                        PostQuitMessage(0)
                    }
                    return DefWindowProcW(window, message, wide, long)
                }
                RegisterClassW(&kind)
                window = CreateWindowExW(DWORD(WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW), name.baseAddress, nil, DWORD(WS_POPUP) | DWORD(WS_VISIBLE),
                                         -9000, -9000, 100, 100, nil, nil, GetModuleHandleW(nil), nil)
            }
            ready.signal()
            var message = MSG()
            while GetMessageW(&message, nil, 0, 0) { DispatchMessageW(&message) }
        }
        ready.wait()
    }

    func showItsPage() { SendMessageW(window, UINT(WM_APP), 0, 0) }

    func close() {
        PostMessageW(window, UINT(WM_CLOSE), 0, 0)
        versailles_uia_forget_pages(0)
        Self.turn.signal()
    }
}

@Suite("WindowsAccessibilityReader own-process detection")
struct WindowsAccessibilityOwnProcessTests {
    @Test("console-hosted reader includes the current pid among own processes")
    func consoleHosted() {
        let reader = WindowsAccessibilityReader(includeConsoleHostsAsOwn: true)
        #expect(reader.ownProcessIDs.contains(ProcessInfo.processInfo.processIdentifier))
    }

    @Test("desktop reader treats only the current pid as its own UI")
    func desktopOnly() {
        let reader = WindowsAccessibilityReader(includeConsoleHostsAsOwn: false)
        #expect(reader.ownProcessIDs == [ProcessInfo.processInfo.processIdentifier])
    }
}

@Suite("WindowsAccessibilityReader streams and pinning")
struct WindowsAccessibilityStreamTests {
    /// Its first reading found a window with no page, and its first picture showed the password fields.
    @Test func aBrowserIsWaitedForUntilItShowsItsPage() throws {
        let browser = SlowPage()
        defer { browser.close() }
        let window = try #require(browser.window)
        // A look at the window alone waits for nothing: it is made many times while a change is awaited.
        versailles_uia_free(versailles_uia_snapshot_for_window(UInt(bitPattern: window), 2, 0, 0, 0, 0))
        #expect(FindWindowExW(window, nil, wideString("RICHEDIT50W"), nil) == nil)
        let text = try #require(versailles_uia_snapshot_for_window(UInt(bitPattern: window), 50, 0, 8, 0, 1))
        defer { versailles_uia_free(text) }
        #expect(String(cString: text).contains("Document"))
    }

    /// It answered that there were no password fields, and the picture went out with one that showed what was typed.
    @Test func aPageThatIsStillToComeIsCoveredWithNoFurtherWait() throws {
        let browser = SlowPage(questions: .max)
        defer { browser.close() }
        let window = try #require(browser.window), whole = try #require(wholeWindowRect(window))
        #expect(passwordRects(of: window) == [whole])
        let clock = ContinuousClock(), start = clock.now
        #expect(passwordRects(of: window) == [whole], "it may still come")
        #expect(clock.now - start < .milliseconds(1_500), "the wait of two seconds is made once")
        browser.showItsPage()
        #expect(passwordRects(of: window) == [], "it came, and has no password field")
    }

    /// Some programs are made with a browser and never tell of a page: covered for ever, nothing could be done in them.
    @Test func aProgramThatNeverHasAPageIsNotCoveredForEver() throws {
        let program = SlowPage(questions: .max, patience: 1)
        defer { program.close() }
        #expect(passwordRects(of: try #require(program.window)) == [])
    }

    /// The rows of the lists of older programs have no identity of their own.
    @Test func whatHasNoIdentityIsKnownByItsPlace() {
        #expect(versailles_uia_is_descendant_of("42,1", "42,1/5") == 1)
        #expect(versailles_uia_is_descendant_of("42,1/5", "42,1/5/0") == 1)
        #expect(versailles_uia_is_descendant_of("42,1", "42,15/5") == 0)
        #expect(versailles_uia_is_descendant_of("42,1/5", "42,1/55") == 0)
    }

    @Test("changes(for:) on an own-process app finishes immediately", .timeLimit(.minutes(1)))
    func ownAppChangesFinish() async {
        let reader = WindowsAccessibilityReader(includeConsoleHostsAsOwn: false)
        let app = AppRef(bundleID: nil, name: "self", pid: ProcessInfo.processInfo.processIdentifier)
        var received = 0
        for await _ in reader.changes(for: app) {
            received += 1
        }
        #expect(received == 0)
    }

    /// A change on its way wakes the very task being cancelled, so each would wait for the other, and with them whoever reads
    /// the screen: the shortcut never listened again.
    @Test(.timeLimit(.minutes(1))) func whoStopsListeningDoesNotWaitForTheChangeOnItsWay() async throws {
        let window = try #require("STATIC".withCString(encodedAs: UTF16.self) {
            CreateWindowExW(0, $0, nil, 0, 0, 0, 1, 1, nil, nil, GetModuleHandleW(nil), nil)
        })
        defer { DestroyWindow(window) }
        let app = AppRef(bundleID: nil, name: "teste", pid: ProcessInfo.processInfo.processIdentifier)
        let change = Gate(), stopped = Gate(), told = Gate()
        let changes = AsyncStream<AccessibilityChange> { continuation in
            let box = ChangeEventBox(continuation: continuation, isOwnWindow: { _ in
                told.open()
                change.wait()
                return false
            }, scopedApp: app)
            continuation.onTermination = { _ in box.terminate() }
            box.start(targetPid: app.pid)
        }
        let listening = Task { for await _ in changes {} }
        NotifyWinEvent(DWORD(EVENT_OBJECT_VALUECHANGE), window, -4 /* OBJID_CLIENT */, 0)
        #expect(told.wait(seconds: 10), "Windows tells the change")
        Thread.detachNewThread {
            listening.cancel()
            stopped.open()
        }
        #expect(stopped.wait(seconds: 5), "the change is still on its way")
        change.open()
        #expect(stopped.wait(seconds: 5), "and it arrived")
        await listening.value
    }

    @Test("pin on a vanished runtime id throws ApprovedElementError.vanished")
    func pinVanished() async {
        let reader = WindowsAccessibilityReader()
        let element = ScreenElement(
            id: ElementID(rawValue: "999999,888888,777777"),
            role: .button,
            rawRole: "button"
        )
        do {
            _ = try await reader.pin(element)
            Issue.record("expected ApprovedElementError.vanished")
        } catch let error as ApprovedElementError {
            guard case .vanished(let id) = error else {
                Issue.record("expected .vanished, got \(error)")
                return
            }
            #expect(id == element.id)
        } catch {
            Issue.record("expected ApprovedElementError, got \(error)")
        }
    }
}
