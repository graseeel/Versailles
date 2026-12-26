import Foundation
import Testing
import VersaillesPlatform
import WinSDK
@testable import VersaillesWindows

/// A hidden window of this process whose thread answers nothing until `letGo`, or until nobody waits for it any more.
private final class StuckWindow: @unchecked Sendable {
    private(set) var window: HWND?
    private let end = DispatchSemaphore(value: 0)
    private let gaveUp = OSAllocatedUnfairLock(initialState: false)
    /// Whether it answered by itself: whoever was held by it is free only since then.
    var isOver: Bool { gaveUp.withLock { $0 } }

    static func open(_ title: String) async -> StuckWindow {
        let stuck = StuckWindow()
        await withCheckedContinuation { opened in
            Thread.detachNewThread {
                stuck.window = title.withWide { title in
                    "STATIC".withWide { CreateWindowExW(DWORD(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE), $0, title, DWORD(WS_POPUP), -9000, -9000, 40, 40, nil, nil, GetModuleHandleW(nil), nil) }
                }
                opened.resume()
                if stuck.end.wait(timeout: .now() + 10) == .timedOut { stuck.gaveUp.withLock { $0 = true } }
                DestroyWindow(stuck.window)
            }
        }
        return stuck
    }

    func letGo() { end.signal() }
}

@Suite("A window of Versailles that does not answer")
struct WindowsStuckWindowTests {
    /// The list of windows is made for every reading and every picture of the screen.
    @Test(.timeLimit(.minutes(1)), arguments: ["Janela parada", String(repeating: "título comprido ", count: 80)])
    func holdsNoReadingOfTheScreen(title: String) async throws {
        let stuck = await StuckWindow.open(title)
        defer { stuck.letGo() }
        try #require(stuck.window != nil)
        // On a thread of its own: held, it would keep one that the other tests need.
        let (listed, wasHeld) = await withCheckedContinuation { done in
            Thread.detachNewThread {
                let listed = collectWindows().first { $0.handle == stuck.window }?.title
                done.resume(returning: (listed, stuck.isOver))
            }
        }
        #expect(!wasHeld, "the list of windows waited for the one that does not answer")
        #expect(listed == title)
    }
}
