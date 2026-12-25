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
/// What the session does, read on the thread of the keys: nothing there may wait.
let sessionState = Locked<AgentState>(.idle)
/// Filled as soon as the keys are followed: `act` runs later, on a press.
let hold = Locked<WindowsHoldToTalk?>(nil)

// Microphone level drives the pill's listening animation.
Task {
    for await level in assembly.microphone.level {
        host.setAudioLevel(level)
    }
}

Task {
    for await event in await assembly.eventBus.subscribe() {
        if case let .stateChanged(state) = event {
            sessionState.withLock { $0 = state }
            tray.show(state)
        }
    }
}

func shutdown() async {
    // "Sair" always ends it, whatever a request under way is waiting for.
    DispatchQueue.global().asyncAfter(deadline: .now() + 3) { exit(0) }
    await assembly.stop()
    host.stop()
    exit(0)
}

// Hold to talk, tap to type: the same rule as the Mac.
let followed = host.followShortcut(for: assembly, situation: {
    let isResting = [.idle, .interrupted, .error].contains(sessionState.withLock { $0 })
    return .init(canHold: assembly.hearsSpeech && isResting, isTaken: settings.takesTheShortcut)
}, act: { action in
    switch action {
    case .open:
        host.showInvocation(focusVoice: true)
        Task {
            let listens = await assembly.listenForTheBar(held: true)
            let hold = hold.withLock { $0 }
            if listens { hold?.opened() } else { hold?.closed() }
        }
    case .end(.talk):
        Task { await assembly.finishHeldUtterance() }
    case .end(.tap):
        Task { await assembly.endListening() }
        host.showInvocation(focusVoice: false)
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
hold.withLock { $0 = followed }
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
        followed.closed()
        Task { await assembly.endListening() }
    case .invocationTextSubmitted(let text):
        followed.closed()
        Task { await assembly.submitText(text) }
    case .invocationVoiceToggle:
        Task { await assembly.toggleListening() }
    case .stopRequested:
        followed.closed()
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
        followed.closed()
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

/// A value one thread writes and the thread of the keys reads, under a lock that never waits on work.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
