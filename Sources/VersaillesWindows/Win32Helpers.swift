import Foundation
import WinSDK
import VersaillesCore

/// One top-level window as Win32 reports it.
struct WindowInfo {
    var handle: HWND
    var pid: Int32
    var title: String
    var frame: Rect
    var isVisible: Bool
    var isForeground: Bool

    var appRef: AppRef {
        // AppRef.name is the executable stem everywhere (gate classifiers
        // key off it); the window title belongs in windowTitle only.
        AppRef(bundleID: nil, name: processExecutableName(pid: pid) ?? (title.isEmpty ? "pid-\(pid)" : title), pid: pid)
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
    var pid: DWORD = 0
    _ = GetWindowThreadProcessId(window, &pid)
    var rect = RECT()
    _ = GetWindowRect(window, &rect)
    let isForeground = foreground != nil && Int(bitPattern: UnsafeRawPointer(window)) == Int(bitPattern: UnsafeRawPointer(foreground!))
    return WindowInfo(
        handle: window,
        pid: Int32(pid),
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

/// Largest visible top-level window of a pid. Console-hosted GUI processes
/// also own internal top-level windows ("Internal Console Management
/// Window") that enumerate first and must not be mistaken for the app window.
func largestVisibleWindow(pid: Int32) -> WindowInfo? {
    collectWindows()
        .filter { $0.pid == pid && $0.isVisible }
        .max(by: { area($0) < area($1) })
}

private func area(_ window: WindowInfo) -> Double {
    max(0, window.frame.size.width) * max(0, window.frame.size.height)
}

func windowTitle(_ window: HWND) -> String {
    let length = GetWindowTextLengthW(window)
    guard length > 0 else { return "" }
    var buffer = [WCHAR](repeating: 0, count: Int(length) + 1)
    let copied = GetWindowTextW(window, &buffer, Int32(buffer.count))
    guard copied > 0 else { return "" }
    return String(decoding: buffer[..<Int(copied)], as: UTF16.self)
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

/// Executable base name (no `.exe`) for a pid, or nil when it cannot be read.
func processExecutableName(pid: Int32) -> String? {
    guard pid > 0, let handle = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(bitPattern: pid)) else {
        return nil
    }
    defer { _ = CloseHandle(handle) }
    var buffer = [WCHAR](repeating: 0, count: 1024)
    var size = DWORD(buffer.count)
    guard QueryFullProcessImageNameW(handle, 0, &buffer, &size) else { return nil }
    let path = String(decoding: buffer[..<Int(size)], as: UTF16.self)
    let lastComponent = path.split(separator: "\\").last.map(String.init) ?? path
    return lastComponent.hasSuffix(".exe") ? String(lastComponent.dropLast(4)) : lastComponent
}
