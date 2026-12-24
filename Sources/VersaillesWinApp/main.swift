// VersaillesWinApp - native Windows desktop shell for Versailles.
//
// Runs the Win32 UI engine (status pill, tray, hotkey, invocation bar,
// settings window) plus the full session pipeline from
// `WindowsSessionAssembly`. A second launch exits quietly via the
// single-instance mutex.
import CWinNative
import Dispatch
import Foundation
import WinSDK
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesWindows

adoptWindowsLanguages()
enablePerMonitorV2DPIAwareness()

// Single instance: the mutex stays alive for the process lifetime, so a
// second launch sees ERROR_ALREADY_EXISTS and exits.
var mutexName = [WCHAR]("Local\\VersaillesWinAppSingleInstance".utf16)
mutexName.append(0)
let singleInstanceMutex = mutexName.withUnsafeBufferPointer { buffer in
    CreateMutexW(nil, false, buffer.baseAddress)
}
_ = singleInstanceMutex
if GetLastError() == ERROR_ALREADY_EXISTS {
    exit(0)
}

let host = WindowsUIHost(enableShell: true)
let assembly = WindowsSessionAssembly(uiHost: host, includeConsoleHostsAsOwn: false)

// Microphone level drives the pill's listening animation.
Task {
    for await level in assembly.microphone.level {
        host.setAudioLevel(level)
    }
}

func showSettings(onboarding: Bool) async {
    let stateJSON = await assembly.settingsStateJSON()
    host.showSettings(initialStateJSON: stateJSON, onboarding: onboarding)
}

func shutdown() async {
    // "Sair" always ends it, whatever a request under way is waiting for.
    DispatchQueue.global().asyncAfter(deadline: .now() + 3) { exit(0) }
    await assembly.stop()
    host.stop()
    exit(0)
}

host.onAction = { action in
    // Confirmations resolve inside the overlay; stop reaches onStop there
    // (nil) so the switch below owns the session interrupt.
    assembly.uiOverlay?.handleAction(action)
    switch action {
    case .hotkeyPressed:
        let listens = assembly.hearsSpeech
        host.showInvocation(focusVoice: listens)
        if listens { Task { await assembly.listenForTheBar() } }
    case .invocationListeningStopped:
        Task { await assembly.endListening() }
    case .invocationTextSubmitted(let text):
        Task { await assembly.submitText(text) }
    case .invocationVoiceToggle:
        Task { await assembly.toggleListening() }
    case .stopRequested:
        Task { await assembly.interrupt() }
    case .openSettings:
        Task { await showSettings(onboarding: false) }
    case .openOnboarding:
        Task { await showSettings(onboarding: true) }
    case .settingsSaved(let json):
        Task { await assembly.applySettings(json: json) }
    case .settingsTestConnection(let json):
        Task { await assembly.testConnection(json: json) }
    case .voiceMenu(let command):
        Task { await assembly.performVoiceMenu(command) }
    case .personLeft:
        assembly.recentRequest.conversation.forget()
    case .quitRequested:
        Task { await shutdown() }
    case .invocationCancelled, .confirmationResolved, .settingsChanged:
        break
    }
}

Task {
    await assembly.start()
    let hasProviders = await assembly.hasEnabledProviders()
    if !hasProviders {
        await showSettings(onboarding: true)
    }
}

// The native UI thread owns its own message loop; park the main thread so
// the process (and the cooperative pool running the Tasks above) stays up.
dispatchMain()
