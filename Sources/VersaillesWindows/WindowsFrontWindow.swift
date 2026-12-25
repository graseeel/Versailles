import VersaillesCore
import VersaillesPlatform
import WinSDK

/// A top-level window, with what tells the one a person works in from what only goes with it.
struct TopLevelWindow: Sendable {
    var handle: UInt
    var pid: Int32
    var title = ""
    var frame: Rect
    var className: String
    var owner: UInt? = nil
    var isVisible = true
    /// There, but not drawn: a window of another virtual desktop, or of a Store app put to sleep.
    var isCloaked = false
    /// The taskbar, a palette, a menu: Windows never lists it among what a person switches to.
    var isAccessory = false
    /// Without a title bar.
    var isBare = false
    /// Kept over all the others, such as a floating video.
    var isOnTop = false
    var isEnabled = true

    fileprivate var isShown: Bool { isVisible && !isCloaked && frame.size.width > 0 && frame.size.height > 0 }
}

/// Which windows of a program are read. All the lists go from front to back, as Windows gives them.
enum WindowChoice {
    /// The window of `pid` the person sees in front: the active one, or else the first behind it that someone works in.
    /// The largest one, which would be the window behind a dialog, only when nothing else says.
    static func front(of pid: Int32, in windows: [TopLevelWindow], foreground: UInt?) -> TopLevelWindow? {
        let own = windows.filter { $0.pid == pid && $0.isVisible }
        if let active = own.first(where: { $0.handle == foreground }) { return active }
        let worked = own.filter { $0.isShown && !$0.isAccessory && !isPopup($0) }
        // A window that answers to nothing is behind its dialog, wherever that one is.
        if let window = worked.first(where: { $0.isEnabled && !$0.isOnTop }) ?? worked.first(where: \.isEnabled) ?? worked.first { return window }
        return own.max { area($0) < area($1) }
    }

    /// What `window`'s program shows over it in windows apart: an open menu, the choices of a box, a bubble. The front one first.
    static func popups(over window: TopLevelWindow, in windows: [TopLevelWindow]) -> [TopLevelWindow] {
        windows.prefix { $0.handle != window.handle }.filter { $0.pid == window.pid && $0.isShown && isPopup($0) }
    }

    /// The windows over `home` that take the mouse, the front one first. `mouseTarget`: the window a click at a point would reach; what
    /// lets it through covers nothing. `app`: who a window belongs to, nil for one of our own.
    static func cover(
        over home: TopLevelWindow, in windows: [TopLevelWindow], mouseTarget: (Point) -> UInt?, app: (TopLevelWindow) -> AppRef?
    ) -> WindowCover {
        let front = windows.prefix { $0.handle != home.handle }.filter(\.isShown), behind = windows.drop { $0.handle != home.handle }
        let over = front.enumerated().filter { index, window in
            guard let part = window.frame.intersection(home.frame), part.size.width > 0, part.size.height > 0 else { return false }
            guard let hit = mouseTarget(part.center), hit != window.handle else { return true }
            // Something behind it gets the click there.
            return !(front[(index + 1)...] + behind).contains { $0.handle == hit }
        }
        return WindowCover(home: home.frame, windows: over.map(\.element).map { window in
            // Over its own page a program shows palettes and also dialogs, which leave the window they belong to out of reach.
            let asks = window.pid == home.pid && (window.className == "#32770" || window.owner == home.handle && !home.isEnabled)
            return WindowCover.Window(frame: window.frame, app: app(window), asksForAnAnswer: asks || Self.asking.contains(window.className))
        })
    }

    /// The questions of Windows itself: a permission, a password.
    private static let asking: Set<String> = ["$$$Secure UAP Background Window", "Credential Dialog Xaml Host"]

    private static func isPopup(_ window: TopLevelWindow) -> Bool {
        if menus.contains(window.className) { return true }
        return window.isBare && window.isAccessory && !scenery.contains(window.className)
    }

    /// The menu of any program, and the list that opens under a box.
    private static let menus: Set<String> = ["#32768", "ComboLBox"]
    /// Always there, or only a hint about what is under the mouse.
    private static let scenery: Set<String> = [
        "Shell_TrayWnd", "Shell_SecondaryTrayWnd", "Progman", "WorkerW", "tooltips_class32", "IME", "MSCTFIME UI",
    ]

    private static func area(_ window: TopLevelWindow) -> Double {
        max(0, window.frame.size.width) * max(0, window.frame.size.height)
    }
}

extension WindowInfo {
    var topLevel: TopLevelWindow {
        let style = DWORD(bitPattern: GetWindowLongW(handle, GWL_STYLE))
        let extended = DWORD(bitPattern: GetWindowLongW(handle, GWL_EXSTYLE))
        var cloaked: DWORD = 0
        _ = DwmGetWindowAttribute(handle, DWORD(DWMWA_CLOAKED.rawValue), &cloaked, DWORD(MemoryLayout<DWORD>.size))
        return TopLevelWindow(
            handle: windowNumber(handle), pid: pid, title: title, frame: frame, className: windowClass(handle),
            owner: GetWindow(handle, UINT(GW_OWNER)).map(windowNumber), isVisible: isVisible, isCloaked: cloaked != 0,
            isAccessory: extended & DWORD(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE) != 0,
            isBare: style & DWORD(WS_CAPTION) != DWORD(WS_CAPTION), isOnTop: extended & DWORD(WS_EX_TOPMOST) != 0,
            isEnabled: IsWindowEnabled(handle))
    }
}

private func windowNumber(_ handle: HWND) -> UInt { UInt(bitPattern: handleValue(handle)) }

/// The windows on the screen now, and the one in front.
struct WindowsOnScreen {
    let all: [TopLevelWindow]
    let foreground: UInt?

    init() {
        // Asked of the visible ones alone: a computer has hundreds that never show.
        all = collectWindows().filter(\.isVisible).map(\.topLevel)
        foreground = GetForegroundWindow().map(windowNumber)
    }

    func front(of pid: Int32) -> TopLevelWindow? { WindowChoice.front(of: pid, in: all, foreground: foreground) }
    func popups(over window: TopLevelWindow) -> [TopLevelWindow] { WindowChoice.popups(over: window, in: all) }
}
