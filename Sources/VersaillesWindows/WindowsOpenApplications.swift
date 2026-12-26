import VersaillesCore
import VersaillesRuntime

/// The applications that are open, for a new item that the one in front does not make. By the order of their windows on the screen, which
/// Windows keeps from front to back; no title and nothing inside a window is read.
struct WindowsOpenApplications: OpenApplicationsListing {
    func openApplications() async -> [AppRef] {
        let windows = collectWindows().filter { $0.isVisible && $0.pid > 0 }
        var seen: Set<Int32> = []
        let running = windows.filter { seen.insert($0.pid).inserted }.map { processAppRef(pid: $0.pid) }
        return OpenApplicationsOrder.lastUsedFirst(running, windowOwners: windows.filter(\.isOnTheScreen).map(\.pid))
    }
}
