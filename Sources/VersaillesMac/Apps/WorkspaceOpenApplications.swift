import AppKit
import VersaillesCore
import VersaillesRuntime

/// The applications that are open, for a new item that the one in front does not make. By the order of their windows on the screen, which
/// the window server keeps from front to back; no title and nothing inside a window is read.
struct WorkspaceOpenApplications: OpenApplicationsListing {
    func openApplications() async -> [AppRef] {
        let running = await MainActor.run {
            NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }.map { AppRef(runningApplication: $0) }
        }
        let windows = OwnProcessAccessibility.onScreenWindowsFrontToBack() ?? []
        return OpenApplicationsOrder.lastUsedFirst(running, windowOwners: windows.filter { $0.layer == 0 }.map(\.ownerPID))
    }
}
