import Foundation
import VersaillesCore
import VersaillesPlatform
import WinSDK

/// What Windows has no key for, done to the windows themselves, as by the buttons of their frame and never by the mouse.
extension WindowsApplicationController {
    public func perform(_ command: WindowsCommand, in application: AppRef) async throws {
        try Task.checkCancellation()
        if command == .lockScreen {
            guard LockWorkStation() else { throw VersaillesError.system(operation: "LockWorkStation", code: lastWin32Error()) }
            return
        }
        // Nothing is moved behind a question about a password or a permission, nor what was opened as administrator.
        try WindowsInputDriver.refuseIfOutOfReach()
        let own = Self.windows(of: application)
        // The one in use: windows come from the front to the back.
        guard let window = own.first(where: { !IsIconic($0.handle) })?.handle ?? own.first?.handle else {
            throw VersaillesError.invalidInput("Application has no window: \(application.name)")
        }
        let isDone = switch command {
        case .hideApp: await WindowsWindowPlacement.minimize(own.map(\.handle))
        case .minimizeWindow: await WindowsWindowPlacement.minimize([window])
        case .maximizeWindow: await WindowsWindowPlacement.maximize(window)
        case .windowLeft: await WindowsWindowPlacement.place(window, onTheRight: false)
        case .windowRight: await WindowsWindowPlacement.place(window, onTheRight: true)
        case .lockScreen, .printScreen, .showDesktop, .startMenu, .allWindows, .desktopLeft, .desktopRight, .searchWindows, .captureArea, .emojiPanel:
            false
        }
        guard isDone else { throw VersaillesError.providerUnavailable("The window of \(application.name) did not do it: \(command.rawValue)") }
    }

    /// From the front to the back. By the process, and by the program when that process shows none.
    static func windows(of application: AppRef) -> [WindowInfo] {
        let all = applicationWindows()
        let own = all.filter { $0.pid == application.pid }
        return own.isEmpty ? all.filter { application.bundleID != nil && $0.appRef.bundleID?.lowercased() == application.bundleID?.lowercased() } : own
    }
}
