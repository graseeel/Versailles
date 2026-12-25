import Foundation
import Glibc
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// What the app shows, through the extension: the pill, the questions, the answer, the bar and the icon by the clock. And the
/// Settings window, a program of its own (`Resources/linux/settings.js`), there only while it is open.
///
/// The names are the ones of `WindowsOverlay.swift`, which the two systems share. Nothing here waits, and what is asked is done
/// in the order it was asked.
public final class LinuxUIHost: @unchecked Sendable {
    private let lock = NSLock()
    private let shell = GnomeShell()
    private let shown: Attached
    private var subscriptions: [SessionBus.Subscription] = []
    private var shortcut: Keys?, theme = PillTheme.liquidGlass
    private var settings: LinuxSettingsWindow?
    /// Called for everything the person does, out of any actor.
    public var onAction: (@Sendable (WindowsUIAction) -> Void)?

    private struct Attached: Encodable, Sendable { var portuguese: Bool, icon: Bool }
    private struct Keys: Encodable, Sendable { var accelerator: String, name: String }
    private struct Pill: Encodable, Sendable { var state: Int, title: String?, detail: String? }
    private struct Level: Encodable, Sendable { var level: Float }
    private struct Place: Encodable, Sendable { var x: Double, y: Double, width = 0.0, height = 0.0, mode = 0 }
    private struct Question: Encodable, Sendable { var id: String, summary: String, seconds: Int }
    private struct Words: Encodable, Sendable { var text: String?, complete = false, brief = false }
    private struct Bar: Encodable, Sendable { var voice: Bool }
    private struct Theme: Encodable, Sendable { var theme: String }

    /// - Parameter enableShell: with the icon by the clock. Everything else exists either way.
    public init(enableShell: Bool = false, languages: [String] = Locale.preferredLanguages) {
        // Settings may close while it is being told something: that must not end the app.
        signal(SIGPIPE, SIG_IGN)
        shown = Attached(portuguese: appText("pt", "en", preferredLanguages: languages) == "pt", icon: enableShell)
        subscriptions = [
            shell.events { [weak self] kind, details in self?.heard(kind, details) },
            // The extension leaves when the screen locks and comes back after: it knows nothing of us then.
            SessionBus.session.listen(from: "org.freedesktop.DBus", interface: "org.freedesktop.DBus", member: "NameOwnerChanged") { [weak self] signal in
                if signal.values[0]?.text == GnomeShell.name, signal.values[2]?.text?.isEmpty == false {
                    self?.attach()
                    self?.act(.personReturned)
                }
            },
        ]
        attach()
    }

    deinit { stop() }

    private func attach() {
        shell.send("Attach", shown)
        let (keys, theme) = lock.withLock { (shortcut, self.theme) }
        setTheme(theme)
        if let keys { shell.send("Shortcut", keys) }
        LinuxInputDriver.watchAgain()
    }

    private struct Details: Decodable { var id: String?, text: String? }

    private func heard(_ kind: String, _ data: Data) {
        let details = try? JSONDecoder().decode(Details.self, from: data)
        let action: WindowsUIAction
        switch kind {
        case "stop": action = .stopRequested
        case "approved": action = .confirmationResolved(requestID: details?.id ?? "", approved: true)
        case "denied": action = .confirmationResolved(requestID: details?.id ?? "", approved: false)
        case "shortcut": action = .hotkeyPressed
        case "text": action = .invocationTextSubmitted(details?.text ?? "")
        case "voice": action = .invocationVoiceToggle
        case "settings": action = .openSettings
        case "welcome": action = .openOnboarding
        case "quit": action = .quitRequested
        case "cancelled": action = .invocationCancelled
        case "quiet": action = .invocationListeningStopped
        case "opened": action = .invocationOpened
        case "left": action = .personLeft
        default: return
        }
        act(action)
    }

    private func act(_ action: WindowsUIAction) { lock.withLock { onAction }?(action) }

    public var isRunning: Bool { lock.withLock { !subscriptions.isEmpty } }

    public func stop() {
        let (subscriptions, settings) = lock.withLock {
            defer { (self.subscriptions, self.settings) = ([], nil) }
            return (self.subscriptions, self.settings)
        }
        settings?.close()
        // The extension takes everything away as soon as this program leaves the bus.
        withExtendedLifetime(subscriptions) {}
    }

    // MARK: - Overlay

    public func overlayShow(stateCode: Int, title: String? = nil, detail: String? = nil) {
        shell.send("Pill", Pill(state: stateCode, title: title, detail: detail))
    }

    public func setAudioLevel(_ level: Float) { if level.isFinite { shell.send("Level", Level(level: level)) } }

    public func overlayHighlight(x: Double, y: Double, width: Double, height: Double, style: Int) {
        shell.send("Highlight", Place(x: x, y: y, width: width, height: height))
    }

    public func overlayPointerIntent(x: Double, y: Double) { pointerUpdate(x: x, y: y, mode: 1) }
    public func pointerUpdate(x: Double, y: Double, mode: Int) { shell.send("Point", Place(x: x, y: y, mode: mode)) }

    public func overlayConfirm(requestID: String, summary: String, risk: String, timeoutSeconds: Int) {
        shell.send("Ask", Question(id: requestID, summary: summary, seconds: timeoutSeconds))
    }

    public func overlayConfirmHint(_ text: String) { shell.send("Hint", Words(text: text)) }
    public func overlayConfirmInvitation(_ text: String?) { shell.send("Invite", Words(text: text)) }
    public func overlayAnswer(_ text: String, isComplete: Bool, isBrief: Bool = false) {
        shell.send("Answer", Words(text: text, complete: isComplete, brief: isBrief))
    }
    public func overlayHide() { shell.send("Hide") }

    /// The extension says nothing of the clicks on what it draws.
    public func isOwnPoint(x: Double, y: Double) -> Bool { false }

    // MARK: - Bar

    public func showInvocation(focusVoice: Bool) { shell.send("Bar", Bar(voice: focusVoice)) }

    /// Words were heard: the bar leaves, so the request finds the person's app in front. False when the person is typing.
    func invocationGivesWay() -> Bool { shell.callNow("GiveWay", as: Bool.self) ?? true }

    public func hideInvocation() { shell.send("CloseBar") }
    public func invocationSetStatus(_ status: String) { shell.send("BarStatus", Words(text: status)) }

    /// The theme of the bar, the pill and the answer.
    public func setTheme(_ theme: PillTheme) {
        lock.withLock { self.theme = theme }
        shell.send("Theme", Theme(theme: theme == .liquidGlass ? "system" : theme == .dark ? "dark" : "light"))
    }

    /// The keys that open the bar. False when another program has them: the ones before stay. `name`: what the menu shows.
    func setShortcut(_ shortcut: LinuxShortcut, name: String) -> Bool {
        guard let accelerator = shortcut.accelerator else { return false }
        let keys = Keys(accelerator: accelerator, name: name)
        // Without the extension there is nobody to ask, and it is asked for once there is.
        guard shell.callNow("Shortcut", keys, as: Bool.self) != false else { return false }
        lock.withLock { self.shortcut = keys }
        return true
    }

    // MARK: - Settings

    /// Opens Settings, or brings it to the front with what was typed in it. `section`: nil keeps the one it shows.
    func openSettings(_ description: String, section: SettingsSection?, hidden: Bool = false) {
        let window = lock.withLock { () -> LinuxSettingsWindow? in
            if settings?.isOpen != true { settings = LinuxSettingsWindow { [weak self] in self?.act(.settingsChanged($0)) } }
            return settings
        }
        // Without the extension nothing works yet, and that page says what to do.
        window?.tell(.init(open: description, section: (shell.answersNow() ? section : .permissions)?.rawValue))
    }

    /// Does nothing while Settings is closed.
    func updateSettings(_ description: String) { lock.withLock { settings }?.tell(.init(update: description)) }

    /// A question that needs more words than the pill has room for. No when Settings is closed meanwhile.
    func ask(_ title: String, _ body: String, yes: String) async -> Bool {
        guard let window = lock.withLock({ settings }), window.isOpen else { return false }
        return await window.ask(title, body, yes: yes)
    }
}

/// The program that draws Settings, and the lines the two exchange through its pipes.
final class LinuxSettingsWindow: @unchecked Sendable {
    struct Message: Encodable {
        struct Question: Encodable { var title: String, body: String, yes: String }
        var open: String?, section: String?, update: String?, ask: Question?
    }

    private let program = Process()
    private let input = Pipe(), output = Pipe()
    private let lock = NSLock()
    private let changed: @Sendable (String) -> Void
    private var heard = Data()
    private var question: CheckedContinuation<Bool, Never>?

    /// Beside the program, or where whoever builds it says.
    private static var script: String {
        if let folder = ProcessInfo.processInfo.environment["VERSAILLES_RESOURCES"] { return folder + "/settings.js" }
        return (processExecutablePath(pid: getpid()) ?? "").split(separator: "/").dropLast().reduce("") { $0 + "/" + $1 } + "/settings.js"
    }

    /// Nil when it did not start. `changed`: one thing done in the window, `"id\tvalue"`.
    init?(changed: @escaping @Sendable (String) -> Void) {
        self.changed = changed
        program.executableURL = URL(fileURLWithPath: "/usr/bin/gjs")
        program.arguments = ["-m", Self.script]
        (program.standardInput, program.standardOutput) = (input, output)
        output.fileHandleForReading.readabilityHandler = { [weak self] in self?.read($0.availableData) }
        program.terminationHandler = { [weak self] _ in self?.answer(false) }
        do { try program.run() } catch {
            WindowsTrace.log("settings: the window did not open")
            return nil
        }
    }

    var isOpen: Bool { program.isRunning }

    func tell(_ message: Message) {
        guard var line = try? JSONEncoder().encode(message) else { return }
        line.append(0x0A)
        try? input.fileHandleForWriting.write(contentsOf: line)
    }

    func ask(_ title: String, _ body: String, yes: String) async -> Bool {
        answer(false)
        return await withCheckedContinuation { continuation in
            lock.withLock { question = continuation }
            tell(.init(ask: .init(title: title, body: body, yes: yes)))
            if !isOpen { answer(false) }
        }
    }

    private func answer(_ yes: Bool) {
        lock.withLock { defer { question = nil }; return question }?.resume(returning: yes)
    }

    private func read(_ data: Data) {
        guard !data.isEmpty else { return output.fileHandleForReading.readabilityHandler = nil }
        let lines = lock.withLock { () -> [Data] in
            heard += data
            let lines = heard.split(separator: 0x0A, omittingEmptySubsequences: false)
            heard = Data(lines.last ?? Data())
            return lines.dropLast().map { Data($0) }
        }
        for line in lines {
            guard let text = try? JSONDecoder().decode(String.self, from: line) else { continue }
            if text.hasPrefix("ask\t") { answer(text == "ask\tyes") } else { changed(text) }
        }
    }

    func close() { try? input.fileHandleForWriting.close() }
}
