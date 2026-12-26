/// What Windows does by itself, named by what it does: a step says it as it says a key (`press all-windows`), and on a Mac it is no key at all.
///
/// Most go with the Windows key, which cannot be written: Win+R runs a command, and what a letter does with it changes from one Windows to the
/// next. The others have no key that every program obeys (Ctrl+H is the history of a browser, Ctrl+M another thing in each one), so nothing is
/// pressed: `ApplicationController.perform` does it to the window itself.
public enum WindowsCommand: String, CaseIterable, Hashable, Sendable {
    /// The whole screen saved to a file, the desktop, the Start menu.
    case printScreen = "print-screen"
    case showDesktop = "show-desktop"
    case startMenu = "start-menu"
    /// All the windows at once, and the desktops beside this one.
    case allWindows = "all-windows"
    case desktopLeft = "desktop-left"
    case desktopRight = "desktop-right"
    /// The search of Windows, the picture of a part of the screen, the panel of emoji.
    case searchWindows = "search-windows"
    case captureArea = "capture-area"
    case emojiPanel = "emoji-panel"

    /// Every window of the application in front out of the way, and only the one in front.
    case hideApp = "hide-app"
    case minimizeWindow = "minimize-window"
    case maximizeWindow = "maximize-window"
    /// The window in front on one half of its screen.
    case windowLeft = "window-left"
    case windowRight = "window-right"
    /// Nobody uses the computer until the person signs in again.
    case lockScreen = "lock-screen"

    /// What goes down with the Windows key, or that key alone; nil for what no key does.
    package var pressedWithTheWindowsKey: (key: String, modifiers: Set<Modifier>)? {
        switch self {
        case .printScreen: ("print-screen", [])
        case .showDesktop: ("d", [])
        case .startMenu: ("start-menu", [])
        case .allWindows: ("tab", [])
        case .desktopLeft: ("left", [.control])
        case .desktopRight: ("right", [.control])
        case .searchWindows: ("s", [])
        case .captureArea: ("s", [.shift])
        case .emojiPanel: ("period", [])
        case .hideApp, .minimizeWindow, .maximizeWindow, .windowLeft, .windowRight, .lockScreen: nil
        }
    }

    /// Whether a step may name it there. The shell of Linux has the first three, where the Start menu is the overview.
    package func isKnown(on system: HostSystem) -> Bool {
        system == .windows || system == .linux && [.printScreen, .showDesktop, .startMenu].contains(self)
    }

    /// It is done to a window or to the session, and no key goes out.
    public var isDoneWithoutKeys: Bool { pressedWithTheWindowsKey == nil }

    /// What has no key is told by what it does: "minimizar a janela".
    package func told(english: Bool) -> String {
        switch self {
        case .hideApp: english ? "hide the app" : "esconder o app"
        case .minimizeWindow: english ? "minimize the window" : "minimizar a janela"
        case .maximizeWindow: english ? "maximize the window" : "maximizar a janela"
        case .windowLeft: english ? "put the window on the left half of the screen" : "pôr a janela na metade esquerda da tela"
        case .windowRight: english ? "put the window on the right half of the screen" : "pôr a janela na metade direita da tela"
        case .lockScreen: english ? "lock the computer" : "bloquear o computador"
        case .printScreen, .showDesktop, .startMenu, .allWindows, .desktopLeft, .desktopRight, .searchWindows, .captureArea, .emojiPanel:
            KeyCombo(self).written(on: .windows, english: english)
        }
    }
}
