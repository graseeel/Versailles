import Foundation
import WinSDK
import VersaillesCore
import VersaillesPlatform

/// Minimize, maximize, hide and half the screen: asked of the window, never typed. Ctrl+H opens a browser's history,
/// Ctrl+M is not minimize, and F11 is full screen, which is not the same as a maximized window.
enum WindowsWindowPlacement {
    /// True when `combo` was a window request and the window took it.
    static func take(_ combo: KeyCombo) throws -> Bool {
        guard let front = foregroundWindow() else { return false }
        if combo.key == "h", combo.modifiers == [.command] {
            hide(front)
            return true
        }
        if combo.key == "m", combo.modifiers == [.command] {
            _ = ShowWindow(front.handle, SW_MINIMIZE)
            return true
        }
        if combo.key == "f", combo.modifiers == [.command, .control] {
            _ = ShowWindow(front.handle, SW_MAXIMIZE)
            return true
        }
        if combo.modifiers == [.control, .function], combo.key == "left" || combo.key == "right" {
            try place(front.handle, onTheLeft: combo.key == "left")
            return true
        }
        return false
    }

    /// Hide is minimize every window of that app: Windows has no other way to put an app aside.
    private static func hide(_ front: WindowInfo) {
        let wanted = front.appRef.bundleID
        for window in applicationWindows() where window.pid == front.pid
            || (wanted != nil && window.appRef.bundleID?.caseInsensitiveCompare(wanted!) == .orderedSame) {
            _ = ShowWindow(window.handle, SW_MINIMIZE)
        }
    }

    private static func place(_ window: HWND, onTheLeft: Bool) throws {
        var info = MONITORINFO()
        info.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
        guard let monitor = MonitorFromWindow(window, DWORD(MONITOR_DEFAULTTONEAREST)), GetMonitorInfoW(monitor, &info) else {
            throw VersaillesError.system(operation: "window.place", code: lastWin32Error())
        }
        let work = info.rcWork
        let width = (work.right - work.left) / 2
        let x = onTheLeft ? work.left : work.left + width
        _ = ShowWindow(window, SW_RESTORE)
        guard SetWindowPos(window, nil, x, work.top, width, work.bottom - work.top, UINT(SWP_NOZORDER | SWP_NOACTIVATE)) else {
            throw VersaillesError.system(operation: "window.place", code: lastWin32Error())
        }
    }
}
