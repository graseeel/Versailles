// VersaillesLinuxApp - Versailles on the GNOME desktop: the pill, the bar, the icon by the clock and Settings, over the session of
// `WindowsSessionAssembly`. A second launch only makes the first one show its Settings, as on the Mac.
import Dispatch
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesLinux

// Only the program the extension starts sees the screen and acts on it. Opened from the icon, this one asks for that one and leaves;
// without an extension to ask, it stays, once, to say in Settings what is missing.
if ShellChannel.isRefused { exit(1) }
if !ShellChannel.isOpen, ShellChannel.openTheOther() { exit(0) }
let instance = ShellChannel.isOpen ? nil : SingleInstance()
if !ShellChannel.isOpen, instance == nil { exit(0) }

let host = LinuxUIHost(enableShell: true)
let assembly = WindowsSessionAssembly(uiHost: host, includeConsoleHostsAsOwn: false)
let settings = WindowsSettings(assembly: assembly, host: host)

// The level of the microphone moves the bars of the pill.
Task {
    for await level in assembly.microphone.level { host.setAudioLevel(level) }
}

// The keys and the clicks of the person are listened to only while there is something to stop.
LinuxInputDriver.setWorking(false)
Task {
    for await event in await assembly.eventBus.subscribe() {
        if case let .stateChanged(state) = event { LinuxInputDriver.setWorking(state != .idle) }
    }
}

@Sendable func shutdown() async {
    // "Quit" always ends it, whatever a request under way is waiting for.
    DispatchQueue.global().asyncAfter(deadline: .now() + 3) { leave(0) }
    await assembly.stop()
    host.stop()
    leave(0)
}

host.onAction = { action in
    // The questions are answered inside the overlay.
    assembly.uiOverlay?.handleAction(action)
    assembly.heard(action)
    switch action {
    case .openSettings: settings.open()
    case .openOnboarding: settings.open(welcome: true)
    case .settingsChanged(let change): settings.heard(change)
    case .quitRequested: Task { await shutdown() }
    default: break
    }
}
instance?.onSecondLaunch { settings.open() }
ShellChannel.onClose { Task { await shutdown() } }
let turnedOn = ShellChannel.isOpen ? nil : ShellChannel.onExtension {
    if ShellChannel.openTheOther() { Task { await shutdown() } }
}

// The session ends, or the package is being updated.
signal(SIGTERM, SIG_IGN)
let ending = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
ending.setEventHandler { Task { await shutdown() } }
ending.resume()

Task {
    await settings.start()
    await assembly.start()
    let isReady = turnOnExtension()
    // Nothing listens before there is where to show it.
    if isReady { host.tellPresence() }
    if await !assembly.hasEnabledProviders() { settings.open(welcome: true) } else if !isReady { settings.open() }
}

dispatchMain()
