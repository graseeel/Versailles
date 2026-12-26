// VersaillesWinApp - native Windows desktop shell for Versailles.
//
// Runs the Win32 UI engine (status pill, tray, hotkey, invocation bar,
// settings window) plus the full session pipeline from
// `WindowsSessionAssembly`. A second launch only makes the first one show
// its Settings, as on the Mac.
import CWinNative
import Dispatch
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesWindows

adoptWindowsLanguages()
adoptWindowsTimeZone()
enablePerMonitorV2DPIAwareness()
if let code = WindowsUpdateHandoff.runIfRequested() { exit(code) }

// A test run (`VERSAILLES_AGENT_TEST=1`, see `AgentTestOptions`): its log goes to the report, so it comes before anything logs.
let agentTest = WindowsAgentTest.asked()
let launch = WindowsLaunch()
if let code = launch.errand() { exit(code) }

// Held until the process ends: a second launch only makes the first one show itself.
let place = launch.takePlace()
if place == nil {
    agentTest?.endAsItIsOpenAlready()
    exit(0)
}

fileprivate final class SessionFreedom: @unchecked Sendable {
    private let lock = NSLock()
    private var state = AgentState.idle

    func change(to next: AgentState) { lock.withLock { state = next } }
    var isFree: Bool { lock.withLock { [.idle, .interrupted, .error].contains(state) } }
}

let host = WindowsUIHost(enableShell: true)
let assembly = agentTest?.assembly(host) ?? WindowsSessionAssembly(uiHost: host, includeConsoleHostsAsOwn: false)
let settings = WindowsSettings(assembly: assembly, host: host)
let tray = WindowsTray(host: host)
/// The shortcut held to talk and tapped to type, the bar, and what closes when nobody uses it.
let invocation = WindowsInvocation(host, assembly, isTaken: { settings.takesTheShortcut })

let updates = UpdateModel.live()
fileprivate let freedom = SessionFreedom()

@MainActor
func showUpdate() {
    let text = UpdateText()
    let status: String
    if let refusal = updates.lastRefusal { status = text.refusal(refusal) }
    else { status = text.status(updates.phase, restartsWhenFree: updates.restartsWhenFree, lastCheck: updates.lastCheck) }
    let title: String
    switch updates.phase {
    case let .ready(version): title = updates.restartsWhenFree ? text.restartsSoon : text.restart(version)
    case let .available(version): title = text.available(version)
    default: title = text.look
    }
    tray.show(update: title, updated: updates.updatedTo.map(text.updated))
    let action: (String, String)
    switch updates.phase {
    case .checking, .downloading: action = ("", "")
    case .ready: action = (updates.restartsWhenFree ? text.cancel : text.restartNow, "general.updates.restart")
    case .available: action = (text.openPage, "general.updates.page")
    default: action = (text.lookNow, "general.updates.look")
    }
    settings.showUpdates(status: status, action: action.0, actionId: action.1, automatic: updates.automatic, canReplace: updates.canReplace)
}

MainActor.assumeIsolated {
    updates.isFree = { freedom.isFree }
    updates.announce = { detail in
        guard versailles_win_seconds_since_input() > 5 else { return false }
        return assembly.uiOverlay?.showNotice(UpdateText().noticeTitle, detail) ?? false
    }
    updates.changed = { Task { @MainActor in showUpdate() } }
    updates.leave = {
        Task { await leaveByPerson() }
    }
}

let observers: [Any] = [
    NotificationCenter.default.addObserver(forName: Notification.Name("Versailles.updates.leave"), object: nil, queue: .main) { _ in
        Task { await leaveByPerson() }
    },
    NotificationCenter.default.addObserver(forName: .versaillesUpdateAutomatic, object: nil, queue: .main) { note in
        let on = note.object as? Bool ?? true
        Task { @MainActor in updates.setAutomatic(on) }
    },
    NotificationCenter.default.addObserver(forName: .versaillesUpdateLook, object: nil, queue: .main) { _ in
        Task { @MainActor in updates.check() }
    },
    NotificationCenter.default.addObserver(forName: .versaillesUpdateRestart, object: nil, queue: .main) { _ in
        Task { @MainActor in updates.restart() }
    },
    NotificationCenter.default.addObserver(forName: .versaillesUpdatePage, object: nil, queue: .main) { _ in
        Task { @MainActor in
            if case let .available(version) = updates.phase { updates.openChanges(of: version) }
        }
    },
]
_ = observers

// Microphone level drives the pill's listening animation.
Task {
    for await level in assembly.microphone.level {
        host.setAudioLevel(level)
    }
}

Task {
    for await event in await assembly.eventBus.subscribe() {
        if case let .stateChanged(state) = event {
            tray.show(state)
            freedom.change(to: state)
            if [.idle, .interrupted, .error].contains(state) {
                await MainActor.run {
                    updates.settled()
                    Task { @MainActor in await updates.checkIfDue() }
                }
            }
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

// The spoken test of the setup hears its own presses.
let holdShortcut = host.onShortcut
host.onShortcut = { phase, moment in
    if settings.takeShortcutIfSpokenTest(phase, at: moment) { return }
    holdShortcut?(phase, moment)
}

@MainActor
func leaveByPerson() async {
    if updates.installsOnLeaving {
        let leaves = await updates.install()
        if !leaves { return }
    }
    await shutdown()
}

host.onAction = { action in
    // Confirmations resolve inside the overlay; stop reaches onStop there
    // (nil) so the switch below owns the session interrupt.
    assembly.uiOverlay?.handleAction(action)
    invocation.heard(action)
    switch action {
    case .listenRequested where !assembly.hearsSpeech:
        settings.open(section: .voice)
    case .listenRequested:
        // "Ativar escuta" opens a conversation: the microphone stays on between requests, as on the Mac.
        Task { await assembly.startListening() }
    case .hotkeyPressed, .retryRequested:
        invocation.open()
    case .typeRequested:
        Task { await WindowsLaunch.type(host, settings, assembly) }
    case .invocationOpened:
        assembly.personCalled()
        Task { host.applyTalkHint(shortcut: assembly.hearsSpeech ? await settings.talkShortcut : nil) }
    case .invocationListeningStopped:
        Task { await assembly.endListening() }
    case .invocationTextSubmitted(let text):
        let tagged = host.mentions(in: text)
        Task { await assembly.submitText(text, mentioning: tagged) }
    case .invocationVoiceToggle:
        Task { await assembly.toggleListening() }
    case .stopRequested:
        Task { await assembly.interrupt() }
    case .openSettings, .showRequested:
        host.hideInvocation()
        settings.open()
    case .openOnboarding:
        settings.open(welcome: true)
    case .openReport:
        settings.openReport()
    case .settingsChanged(let change):
        settings.heard(change)
    case .personLeft:
        Task { await assembly.handlePersonLeft() }
    case .personReturned:
        Task { @MainActor in await updates.checkIfDue() }
    case .updateRequested:
        Task { @MainActor in
            switch updates.phase {
            case .ready: updates.restart()
            case let .available(version): updates.openChanges(of: version)
            default:
                settings.open(section: .general)
                updates.check()
            }
        }
    case .updateSeen:
        Task { @MainActor in
            if let version = updates.updatedTo { updates.openChanges(of: version) }
            updates.updateWasSeen()
        }
    case .systemTimeChanged:
        adoptWindowsTimeZone()
    case .openWindowClosed:
        Task { await assembly.endOpenWindow() }
    case .quitRequested:
        Task { await leaveByPerson() }
    case .closedFromOutside:
        Task { @MainActor in
            updates.closedFromOutside()
            await shutdown()
        }
    case .invocationCancelled, .confirmationResolved, .answer:
        break
    }
}

Task {
    await settings.start()
    if let agentTest { return await agentTest.run(assembly, on: host) }
    // Before the session, which takes longer when there is a voice to load: a request made meanwhile waits for it.
    await launch.show(host, settings, assembly)
    await assembly.start()
    await MainActor.run {
        updates.start()
        showUpdate()
        // A local list is a try before publishing: look now, not in three minutes.
        #if DEBUG
        if CommandLine.arguments.contains("--update-feed") {
            Task {
                await updates.look(asked: true)
                guard case .ready = updates.phase else { return }
                if CommandLine.arguments.contains("--update-quit-when-ready") { await leaveByPerson() }
                if CommandLine.arguments.contains("--update-restart-when-ready") { updates.restart() }
            }
        }
        #endif
    }
}

// The native UI thread owns its own message loop; park the main thread so
// the process (and the cooperative pool running the Tasks above) stays up.
dispatchMain()
