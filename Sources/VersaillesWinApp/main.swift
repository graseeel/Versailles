// VersaillesWinApp - native Windows desktop shell for Versailles.
//
// Runs the Win32 UI engine (status pill, tray, hotkey, invocation bar,
// settings window) plus the full session pipeline from
// `WindowsSessionAssembly`. A second launch only makes the first one show
// its Settings, as on the Mac.
import CWinNative
import Dispatch
import Foundation
import WinSDK
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesWindows

// A test run (`VERSAILLES_AGENT_TEST=1`, see `AgentTestOptions`): its log goes to the report, so it comes before anything logs.
let agentTest = WindowsAgentTest.asked()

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
    agentTest?.endAsItIsOpenAlready()
    versailles_win_ui_open_running()
    exit(0)
}

let host = WindowsUIHost(enableShell: true)
let assembly = agentTest?.assembly(host) ?? WindowsSessionAssembly(uiHost: host, includeConsoleHostsAsOwn: false)
let settings = WindowsSettings(assembly: assembly, host: host)
let tray = WindowsTray(host: host)

// Microphone level drives the pill's listening animation.
Task {
    for await level in assembly.microphone.level {
        host.setAudioLevel(level)
    }
}

Task {
    for await event in await assembly.eventBus.subscribe() {
        if case let .stateChanged(state) = event { tray.show(state) }
    }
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
    case .listenRequested where !assembly.hearsSpeech:
        settings.open(section: .voice)
    case .hotkeyPressed, .listenRequested:
        let listens = assembly.hearsSpeech
        host.showInvocation(focusVoice: listens)
        if listens { Task { await assembly.listenForTheBar() } }
    case .typeRequested:
        host.showInvocation(focusVoice: false)
    case .invocationOpened:
        assembly.personCalled()
    case .invocationListeningStopped:
        Task { await assembly.endListening() }
    case .invocationTextSubmitted(let text):
        Task { await assembly.submitText(text) }
    case .invocationVoiceToggle:
        Task { await assembly.toggleListening() }
    case .stopRequested:
        Task { await assembly.interrupt() }
    case .openSettings:
        settings.open()
    case .openOnboarding:
        settings.open(welcome: true)
    case .settingsChanged(let change):
        settings.heard(change)
    case .personLeft:
        assembly.recentRequest.conversation.forget()
    case .quitRequested:
        Task { await shutdown() }
    case .invocationCancelled, .confirmationResolved:
        break
    }
}

Task {
    await settings.start()
    if let agentTest { return await agentTest.run(assembly, on: host) }
    await assembly.start()
    if await !assembly.hasEnabledProviders() { settings.open(welcome: true) }
}

// The native UI thread owns its own message loop; park the main thread so
// the process (and the cooperative pool running the Tasks above) stays up.
dispatchMain()
