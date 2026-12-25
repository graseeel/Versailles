// VersaillesWinApp - native Windows desktop shell for Versailles.
//
// Runs the Win32 UI engine (status pill, tray, hotkey, invocation bar,
// settings window) plus the full session pipeline from
// `WindowsSessionAssembly`. A second launch only makes the first one show
// its Settings, as on the Mac.
import Dispatch
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesWindows

// A test run (`VERSAILLES_AGENT_TEST=1`, see `AgentTestOptions`): its log goes to the report, so it comes before anything logs.
let agentTest = WindowsAgentTest.asked()
let launch = WindowsLaunch()
if let code = launch.errand() { exit(code) }

adoptWindowsLanguages()
enablePerMonitorV2DPIAwareness()

// Held until the process ends: a second launch only makes the first one show itself.
let place = launch.takePlace()
if place == nil {
    agentTest?.endAsItIsOpenAlready()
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

final class HoldRef: @unchecked Sendable {
    var value: WindowsHoldToTalk?
}
let holdRef = HoldRef()
let hold = host.followShortcut(for: assembly, situation: {
    WindowsHoldToTalk.Situation(canHold: assembly.hearsSpeech, isTaken: settings.takesTheShortcut)
}, act: { action in
    switch action {
    case .open:
        host.showInvocation(focusVoice: true)
        Task {
            await assembly.listenForTheBar(held: true)
            if await assembly.isListening { holdRef.value?.opened() }
            else { holdRef.value?.closed() }
        }
    case .end(.talk):
        Task { await assembly.finishHeldUtterance() }
    case .end(.tap):
        Task { await assembly.endListening() }
    case .cancel:
        Task { await assembly.endListening() }
        host.hideInvocation()
    case .passThrough:
        let listens = assembly.hearsSpeech
        host.showInvocation(focusVoice: listens)
        if listens { Task { await assembly.listenForTheBar() } }
    case .none, .answer, .endAnswer, .dropAnswer:
        break
    }
})
holdRef.value = hold
let holdShortcut = host.onShortcut
host.onShortcut = { phase, moment in
    if settings.takeShortcutIfSpokenTest(phase, at: moment) { return }
    holdShortcut?(phase, moment)
}

host.onAction = { action in
    // Confirmations resolve inside the overlay; stop reaches onStop there
    // (nil) so the switch below owns the session interrupt.
    assembly.uiOverlay?.handleAction(action)
    switch action {
    case .listenRequested where !assembly.hearsSpeech:
        settings.open(section: .voice)
    case .hotkeyPressed, .listenRequested, .retryRequested:
        let listens = assembly.hearsSpeech
        host.showInvocation(focusVoice: listens)
        if listens { Task { await assembly.listenForTheBar() } }
    case .typeRequested:
        Task { await WindowsLaunch.type(host, settings, assembly) }
    case .invocationOpened:
        assembly.personCalled()
    case .invocationListeningStopped:
        hold.closed()
        Task { await assembly.endListening() }
    case .invocationTextSubmitted(let text):
        hold.closed()
        Task { await assembly.submitText(text) }
    case .invocationVoiceToggle:
        Task { await assembly.toggleListening() }
    case .stopRequested:
        hold.closed()
        Task { await assembly.interrupt() }
    case .openSettings:
        settings.open()
    case .openOnboarding:
        settings.open(welcome: true)
    case .settingsChanged(let change):
        settings.heard(change)
    case .personLeft:
        Task { await assembly.handlePersonLeft() }
    case .quitRequested:
        Task { await shutdown() }
    case .invocationCancelled:
        hold.closed()
    case .confirmationResolved, .answer:
        break
    }
}

Task {
    await settings.start()
    if let agentTest { return await agentTest.run(assembly, on: host) }
    // Before the session, which takes longer when there is a voice to load: a request made meanwhile waits for it.
    await launch.show(host, settings, assembly)
    await assembly.start()
}

// The native UI thread owns its own message loop; park the main thread so
// the process (and the cooperative pool running the Tasks above) stays up.
dispatchMain()
