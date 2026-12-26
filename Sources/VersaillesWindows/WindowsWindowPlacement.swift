import Foundation
import WinSDK
import VersaillesCore

/// Minimize, maximize, hide and half the screen: asked of the window, never typed, and only by the name of the command (`WindowsCommand`). Ctrl+H
/// opens a browser's history, Ctrl+M is not minimize, and F11 is full screen, which is not the same as a maximized window: a key that is
/// asked for stays that key.
enum WindowsWindowPlacement {
    /// Hide is minimize every window of that app: Windows has no other way to put an app aside. False when one of them stays.
    static func minimize(_ windows: [HWND]) async -> Bool {
        let open = windows.filter { !IsIconic($0) }
        for window in open { _ = ShowWindowAsync(window, SW_MINIMIZE) }
        return await settles { open.allSatisfy { IsIconic($0) } }
    }

    /// A window of one size has no such button, and it would only move to a corner.
    static func maximize(_ window: HWND) async -> Bool {
        guard GetWindowLongPtrW(window, GWL_STYLE) & LONG_PTR(WS_MAXIMIZEBOX) != 0 else { return false }
        _ = ShowWindowAsync(window, SW_MAXIMIZE)
        return await settles { IsZoomed(window) }
    }

    /// On one half of the screen it is in, without the taskbar.
    static func place(_ window: HWND, onTheRight: Bool) async -> Bool {
        guard GetWindowLongPtrW(window, GWL_STYLE) & LONG_PTR(WS_THICKFRAME) != 0 else { return false }
        var frame = frames(of: window)
        if IsIconic(window) || IsZoomed(window) {
            _ = ShowWindowAsync(window, SW_RESTORE)
            guard let restored = await restoredFrame(of: window) else { return false }
            frame = restored
        }
        var monitor = MONITORINFO()
        monitor.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
        guard GetMonitorInfoW(MonitorFromWindow(window, DWORD(MONITOR_DEFAULTTONEAREST)), &monitor) else { return false }
        let target = half(of: monitor.rcWork, onTheRight: onTheRight, frame: frame.whole, seen: frame.seen)
        guard SetWindowPos(window, nil, target.left, target.top, target.right - target.left, target.bottom - target.top,
                           UINT(SWP_NOZORDER | SWP_NOACTIVATE | SWP_ASYNCWINDOWPOS)) else { return false }
        // One that does not get as narrow as that stays wider: it is on that side all the same.
        return await settles {
            let now = frames(of: window).whole
            return abs(now.left - target.left) <= 2 && abs(now.top - target.top) <= 2
        }
    }

    private static func restoredFrame(of window: HWND) async -> (whole: RECT, seen: RECT)? {
        var previous: (whole: RECT, seen: RECT)?
        for _ in 0..<50 {
            if !IsIconic(window), !IsZoomed(window) {
                let now = frames(of: window), w = now.whole, s = now.seen
                let steady = previous.map {
                    $0.whole.left == w.left && $0.whole.top == w.top && $0.whole.right == w.right && $0.whole.bottom == w.bottom
                        && $0.seen.left == s.left && $0.seen.top == s.top && $0.seen.right == s.right && $0.seen.bottom == s.bottom
                } ?? false
                if steady, w.left > -30_000, w.top > -30_000, w.right > w.left, w.bottom > w.top,
                   (0...32).contains(s.left - w.left), (0...32).contains(s.top - w.top),
                   (0...32).contains(w.right - s.right), (0...32).contains(w.bottom - s.bottom) {
                    return now
                }
                previous = now
            } else {
                previous = nil
            }
            guard (try? await Task.sleep(for: .milliseconds(20))) != nil else { return nil }
        }
        return nil
    }

    /// Where the frame goes for what is seen of it to fill the half: there is a border around it that nobody sees.
    static func half(of area: RECT, onTheRight: Bool, frame: RECT, seen: RECT) -> RECT {
        let middle = area.left + (area.right - area.left) / 2
        return RECT(left: (onTheRight ? middle : area.left) - (seen.left - frame.left), top: area.top - (seen.top - frame.top),
                    right: (onTheRight ? area.right : middle) + (frame.right - seen.right), bottom: area.bottom + (frame.bottom - seen.bottom))
    }

    private static func frames(of window: HWND) -> (whole: RECT, seen: RECT) {
        var whole = RECT(), seen = RECT()
        _ = GetWindowRect(window, &whole)
        let known = DwmGetWindowAttribute(window, DWORD(DWMWA_EXTENDED_FRAME_BOUNDS.rawValue), &seen, DWORD(MemoryLayout<RECT>.size)) >= 0
        return (whole, known && seen.right > seen.left ? seen : whole)
    }

    /// The program gets to it when it can: up to a second.
    private static func settles(_ isDone: () -> Bool) async -> Bool {
        for _ in 0..<50 {
            if isDone() { return true }
            guard (try? await Task.sleep(for: .milliseconds(20))) != nil else { return false }
        }
        return isDone()
    }
}
