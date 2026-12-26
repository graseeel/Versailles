import Foundation
import WinSDK
import VersaillesCore
import CWinNative

@_silgen_name("IsWow64Process2")
public func isWow64Process2(_ process: HANDLE, _ processMachine: UnsafeMutablePointer<USHORT>?, _ nativeMachine: UnsafeMutablePointer<USHORT>?) -> WindowsBool

/// One top-level window as Win32 reports it.
struct WindowInfo {
    var handle: HWND
    var pid: Int32
    var title: String
    var frame: Rect
    var isVisible: Bool
    var isForeground: Bool

    var appRef: AppRef { processAppRef(pid: pid, fallbackName: title) }

    /// One of another desktop, or a Store app put to sleep, is as visible as the others.
    var isOnTheScreen: Bool {
        var cloaked: DWORD = 0
        _ = DwmGetWindowAttribute(handle, DWORD(DWMWA_CLOAKED.rawValue), &cloaked, DWORD(MemoryLayout<DWORD>.size))
        return isVisible && cloaked == 0 && !IsIconic(handle)
    }

    /// The name the taskbar groups it by. Nil for the windows of most programs, which go by their file.
    var appID: String? { nativeString(versailles_win_window_app_id(handle)) }

    /// Whether the person would say that it is a window of an application: the ones in the taskbar, and not the desktop, a tip,
    /// a question that a window opened, nor the frame of an app of the Store that sleeps.
    var isOfAnApplication: Bool {
        guard isVisible else { return false }
        let style = DWORD(truncatingIfNeeded: GetWindowLongPtrW(handle, GWL_EXSTYLE))
        let hasOwner = GetWindow(handle, UINT(GW_OWNER)) != nil
        guard style & DWORD(WS_EX_APPWINDOW) != 0 || (!hasOwner && style & DWORD(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE) == 0),
              !["Progman", "WorkerW", "Shell_TrayWnd", "Shell_SecondaryTrayWnd"].contains(windowClass(handle)) else { return false }
        var cloaked: DWORD = 0
        _ = DwmGetWindowAttribute(handle, DWORD(DWMWA_CLOAKED.rawValue), &cloaked, DWORD(MemoryLayout<DWORD>.size))
        return cloaked == 0 || versailles_win_window_is_in_another_desktop(handle) != 0
    }
}

/// One connected display as Win32 reports it.
struct DisplayMonitors: Sendable {
    var left: Int32
    var top: Int32
    var width: Int32
    var height: Int32
    var isPrimary: Bool
}

private final class MonitorCollector: @unchecked Sendable {
    var monitors: [DisplayMonitors] = []
}

private func monitorEnumProc(_ monitor: HMONITOR!, _ deviceContext: HDC!, _ rect: UnsafeMutablePointer<RECT>!, _ parameter: LPARAM) -> WindowsBool {
    guard let monitor else { return true }
    var info = MONITORINFO()
    info.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
    guard GetMonitorInfoW(monitor, &info) else { return true }
    let collector = Unmanaged<MonitorCollector>
        .fromOpaque(UnsafeRawPointer(bitPattern: UInt(parameter))!)
        .takeUnretainedValue()
    let rect = info.rcMonitor
    collector.monitors.append(DisplayMonitors(
        left: rect.left,
        top: rect.top,
        width: rect.right - rect.left,
        height: rect.bottom - rect.top,
        isPrimary: (info.dwFlags & 1) != 0
    ))
    return true
}

private final class WindowCollector: @unchecked Sendable {
    var windows: [WindowInfo] = []
    var foreground: HWND?
}

private func windowEnumProc(_ window: HWND!, _ parameter: LPARAM) -> WindowsBool {
    guard let window else { return true }
    let collector = Unmanaged<WindowCollector>
        .fromOpaque(UnsafeRawPointer(bitPattern: UInt(parameter))!)
        .takeUnretainedValue()
    collector.windows.append(makeWindowInfo(window, foreground: collector.foreground))
    return true
}

private func makeWindowInfo(_ window: HWND, foreground: HWND?) -> WindowInfo {
    let pid = applicationPID(of: window)
    var rect = RECT()
    _ = GetWindowRect(window, &rect)
    let isForeground = foreground != nil && Int(bitPattern: UnsafeRawPointer(window)) == Int(bitPattern: UnsafeRawPointer(foreground!))
    return WindowInfo(
        handle: window,
        pid: pid,
        title: windowTitle(window),
        frame: Rect(x: Double(rect.left), y: Double(rect.top), width: Double(rect.right - rect.left), height: Double(rect.bottom - rect.top)),
        isVisible: IsWindowVisible(window),
        isForeground: isForeground
    )
}

/// All connected monitors, primary first result order is enumeration order.
func collectDisplays() -> [DisplayMonitors] {
    let collector = MonitorCollector()
    let parameter = LPARAM(Int64(Int(bitPattern: Unmanaged.passUnretained(collector).toOpaque())))
    let proc: MONITORENUMPROC = monitorEnumProc
    _ = EnumDisplayMonitors(nil, nil, proc, parameter)
    return collector.monitors
}

/// All top-level windows in z-order (front to back), visible or not.
func collectWindows() -> [WindowInfo] {
    let collector = WindowCollector()
    collector.foreground = GetForegroundWindow()
    let parameter = LPARAM(Int64(Int(bitPattern: Unmanaged.passUnretained(collector).toOpaque())))
    _ = EnumWindows(windowEnumProc, parameter)
    return collector.windows
}

/// The windows of the applications that are open, the one used last first. A minimized one too.
func applicationWindows() -> [WindowInfo] { collectWindows().filter(\.isOfAnApplication) }

func foregroundWindow() -> WindowInfo? {
    guard let window = GetForegroundWindow() else { return nil }
    return makeWindowInfo(window, foreground: window)
}

/// Public summary of the foreground window, for diagnostics (`probe`).
public struct ForegroundWindowSummary: Sendable {
    public var pid: Int32
    public var title: String
    public var frame: Rect

    public init(pid: Int32, title: String, frame: Rect) {
        self.pid = pid
        self.title = title
        self.frame = frame
    }
}

public func foregroundWindowSummary() -> ForegroundWindowSummary? {
    guard let window = foregroundWindow() else { return nil }
    return ForegroundWindowSummary(pid: window.pid, title: window.title, frame: window.frame)
}

/// The window of a pid that is in front, or else its largest visible top-level one. Console-hosted GUI processes
/// also own internal top-level windows ("Internal Console Management
/// Window") that enumerate first and must not be mistaken for the app window.
func largestVisibleWindow(pid: Int32) -> WindowInfo? {
    let shown = collectWindows().filter { $0.pid == pid && $0.isVisible }
    // The desktop is a window of the program that shows the folders, larger than any of them.
    func isDesktop(_ window: WindowInfo) -> Bool { ["Progman", "WorkerW"].contains(windowClass(window.handle)) }
    return shown.first { $0.isForeground && ($0.isOfAnApplication || isDesktop($0)) }
        ?? shown.filter { !isDesktop($0) }.max(by: { area($0) < area($1) })
        ?? shown.first
}

private func area(_ window: WindowInfo) -> Double {
    max(0, window.frame.size.width) * max(0, window.frame.size.height)
}

/// As Windows keeps it, without asking the window. `GetWindowText` sends a message to a window of this process and waits, with no
/// limit, for its thread to answer: a single one that was stuck held every reading of the screen, which goes through all of them.
/// What an EDIT holds is not its title, and does not come here.
func windowTitle(_ window: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 512)
    while true {
        let copied = Int(InternalGetWindowText(window, &buffer, Int32(buffer.count)))
        guard copied > 0 else { return "" }
        // One that fills it was cut short.
        if copied < buffer.count - 1 || buffer.count > 65_536 { return String(decoding: buffer[..<copied], as: UTF16.self) }
        buffer = [WCHAR](repeating: 0, count: buffer.count * 8)
    }
}

func wideString(_ string: String) -> [WCHAR] {
    var result = [WCHAR](string.utf16)
    result.append(0)
    return result
}

/// Per-monitor V2 DPI awareness for the process.
///
/// Must run before any window/DC is created. Without it, a display scaled
/// above 100% virtualizes coordinates: GDI capture and SendInput would use
/// different spaces and clicks would land in the wrong place.
public func enablePerMonitorV2DPIAwareness() {
    _ = SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)
}

func lastWin32Error() -> Int32 {
    Int32(GetLastError())
}

func handleValue(_ handle: HWND) -> Int {
    Int(bitPattern: UnsafeRawPointer(handle))
}

/// Pid owning this process's console window (Windows Terminal, conhost, ...).
public func consoleHostPID() -> Int32? {
    guard let window = GetConsoleWindow() else { return nil }
    var pid: DWORD = 0
    _ = GetWindowThreadProcessId(window, &pid)
    return pid > 0 ? Int32(pid) : nil
}

/// Parent pid of a process, via the Toolhelp snapshot.
public func parentPID(of pid: Int32) -> Int32? {
    guard let snapshot = CreateToolhelp32Snapshot(DWORD(0x0000_0002), 0) else { return nil }
    defer { _ = CloseHandle(snapshot) }
    var entry = PROCESSENTRY32W()
    entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
    guard Process32FirstW(snapshot, &entry) else { return nil }
    while true {
        if Int32(entry.th32ProcessID) == pid {
            return entry.th32ParentProcessID > 0 ? Int32(entry.th32ParentProcessID) : nil
        }
        guard Process32NextW(snapshot, &entry) else { return nil }
    }
}

/// The process whose content a top-level window shows. Store apps draw inside a frame that belongs to
/// ApplicationFrameHost, the same process for all of them: the app is the owner of the window inside.
private func applicationPID(of window: HWND) -> Int32 {
    var pid: DWORD = 0
    _ = GetWindowThreadProcessId(window, &pid)
    var inner: DWORD = 0
    if windowClass(window) == "ApplicationFrameWindow",
       let core = FindWindowExW(window, nil, wideString("Windows.UI.Core.CoreWindow"), nil) ?? contentOutside(of: window) {
        _ = GetWindowThreadProcessId(core, &inner)
    }
    return Int32(bitPattern: inner > 0 ? inner : pid)
}

/// The window inside leaves the frame of a Store app while it is minimized: it is the one with the same name in the taskbar.
private func contentOutside(of frame: HWND) -> HWND? {
    guard let app = nativeString(versailles_win_window_app_id(frame)) else { return nil }
    var core = FindWindowExW(nil, nil, wideString("Windows.UI.Core.CoreWindow"), nil)
    while let window = core, nativeString(versailles_win_window_app_id(window)) != app {
        core = FindWindowExW(nil, window, wideString("Windows.UI.Core.CoreWindow"), nil)
    }
    return core
}

func windowClass(_ window: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 256)
    return String(decoding: buffer[..<Int(max(0, GetClassNameW(window, &buffer, Int32(buffer.count))))], as: UTF16.self)
}

/// How a process is named to the rest of the app. The name is the executable stem everywhere (gate classifiers key off
/// it) and the identifier is `applicationIdentity` of its path, the same one the installed-app catalog uses.
func processAppRef(pid: Int32, fallbackName: String = "") -> AppRef {
    let path = processExecutablePath(pid: pid)
    return AppRef(bundleID: path.map(applicationIdentity(ofPath:)),
                  name: path.map(executableStem(ofPath:)) ?? (fallbackName.isEmpty ? "pid-\(pid)" : fallbackName), pid: pid)
}

private let userProfile = (ProcessInfo.processInfo.environment["USERPROFILE"] ?? "").lowercased()

/// The path of an executable (or shortcut) as an application identifier. Identifiers go into the planner's prompt, so
/// the person's own folder, which has their name, is written as `%userprofile%`; lowercase, because Windows compares
/// paths that way and the registry and the system spell them differently.
func applicationIdentity(ofPath path: String) -> String {
    let lowered = path.lowercased()
    guard !userProfile.isEmpty, lowered.hasPrefix(userProfile + "\\") else { return lowered }
    return "%userprofile%" + lowered.dropFirst(userProfile.count)
}

/// The path an application identifier stands for.
func applicationPath(ofIdentity identity: String) -> String {
    let prefix = "%userprofile%"
    guard identity.lowercased().hasPrefix(prefix + "\\") else { return identity }
    return userProfile + identity.dropFirst(prefix.count)
}

/// File name without the folder and without `.exe` or `.lnk`.
func executableStem(ofPath path: String) -> String {
    let last = path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? path
    return [".exe", ".lnk"].contains { last.lowercased().hasSuffix($0) } ? String(last.dropLast(4)) : last
}

/// Executable base name (no `.exe`) for a pid, or nil when it cannot be read.
func processExecutableName(pid: Int32) -> String? {
    processExecutablePath(pid: pid).map(executableStem(ofPath:))
}

func processExecutablePath(pid: Int32) -> String? {
    guard pid > 0, let handle = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(bitPattern: pid)) else {
        return nil
    }
    defer { _ = CloseHandle(handle) }
    var buffer = [WCHAR](repeating: 0, count: 1024)
    var size = DWORD(buffer.count)
    guard QueryFullProcessImageNameW(handle, 0, &buffer, &size) else { return nil }
    return String(decoding: buffer[..<Int(size)], as: UTF16.self)
}

/// Takes a malloc'd UTF-8 string from `CWinNative`.
func nativeString(_ text: UnsafeMutablePointer<CChar>?) -> String? {
    guard let text else { return nil }
    defer { versailles_win_free(text) }
    return String(cString: text)
}
