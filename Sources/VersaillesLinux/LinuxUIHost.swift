import Foundation
import Glibc
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// What the app shows, through the extension: the pill, the questions, the answer, the bar and the icon by the clock. And the
/// Settings window, a program of its own (`Resources/linux/settings.js`), there only while it is open.
///
/// The names are the ones of `FromWindows/WindowsOverlay.swift`. Nothing here waits, and what is asked is done
/// in the order it was asked.
public final class LinuxUIHost: @unchecked Sendable {
    private let lock = NSLock()
    private let shell: GnomeShell
    private let shown: Attached
    private var subscriptions: [SessionBus.Subscription] = []
    private var shortcut: Keys?, theme = PillTheme.liquidGlass
    private var settings: LinuxSettingsWindow?
    private var action: (@Sendable (WindowsUIAction) -> Void)?
    /// What was told before there was who hears it.
    private var early: [ShellMessage] = []
    /// What the extension said last. Nil until it says something.
    private var here: Bool?
    /// When the last question was asked, in the time of `ShellMessage.at`.
    private var asked: UInt64 = 0
    /// Called for everything the person does, out of any actor.
    public var onAction: (@Sendable (WindowsUIAction) -> Void)? {
        get { lock.withLock { action } }
        set {
            let early = lock.withLock {
                action = newValue
                defer { if newValue != nil { self.early = [] } }
                return newValue == nil ? [] : self.early
            }
            for message in early where message.isCurrent() { answer(message) }
        }
    }
    /// Nobody is while the screen is locked or the extension is off.
    private var isPersonHere: Bool { lock.withLock { here } ?? shell.answersNow() }
    private let telling = NSLock()

    /// Says whether the person is there, as it is now: what is said last is always what holds, whoever asks and whenever the news came.
    public func tellPresence() { telling.withLock { act(isPersonHere ? .personReturned : .personLeft) } }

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
    public convenience init(enableShell: Bool = false, languages: [String] = Locale.preferredLanguages) {
        self.init(enableShell: enableShell, languages: languages, shell: GnomeShell())
    }

    init(enableShell: Bool = false, languages: [String] = Locale.preferredLanguages, shell: GnomeShell) {
        self.shell = shell
        // Settings may close while it is being told something: that must not end the app.
        signal(SIGPIPE, SIG_IGN)
        shown = Attached(portuguese: appText("pt", "en", preferredLanguages: languages) == "pt", icon: enableShell)
        subscriptions = [shell.events { [weak self] in self?.heard($0) }]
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

    private func heard(_ message: ShellMessage) {
        let hasWho = lock.withLock {
            switch message.event {
            case .window, .focus, .input, .takenBack: return false
            case let .presence(absence): here = absence == nil
            case .action, .gesture: break
            }
            if action == nil { early.append(message) }
            return action != nil
        }
        if hasWho { answer(message) }
    }

    private func answer(_ message: ShellMessage) {
        switch message.event {
        // Written before the question was there to be read, it is no answer to it.
        case .action(.invocationTextSubmitted) where message.at < lock.withLock({ asked }): break
        case let .action(action): act(action)
        case let .gesture(gesture): if let phase = gesture.phase { act(.shortcut(phase, at: message.at)) }
        case let .presence(absence):
            // The extension took everything away meanwhile.
            if absence == nil { attach() }
            tellPresence()
        case .window, .focus, .input, .takenBack: break
        }
    }

    private func act(_ action: WindowsUIAction) { onAction?(action) }

    public var isRunning: Bool { lock.withLock { !subscriptions.isEmpty } }

    public func stop() {
        let (subscriptions, settings) = lock.withLock {
            defer { (self.subscriptions, self.settings) = ([], nil) }
            return (self.subscriptions, self.settings)
        }
        settings?.close()
        // The extension takes everything away as soon as this program leaves.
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
        lock.withLock { asked = DispatchTime.now().uptimeNanoseconds }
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

/// The program that draws Settings, and the lines the two exchange, by a socket that nothing else can open.
final class LinuxSettingsWindow: @unchecked Sendable {
    struct Message: Encodable {
        struct Question: Encodable { var title: String, body: String, yes: String }
        var open: String?, section: String?, update: String?, ask: Question?
    }

    private let program = Process()
    private let way: FileHandle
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
        var ends: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue), 0, &ends) == 0 else { return nil }
        way = FileHandle(fileDescriptor: ends[0], closeOnDealloc: true)
        self.changed = changed
        program.executableURL = URL(fileURLWithPath: "/usr/bin/gjs")
        program.arguments = ["-m", Self.script]
        let end = FileHandle(fileDescriptor: ends[1], closeOnDealloc: true)
        (program.standardInput, program.standardOutput) = (end, end)
        way.readabilityHandler = { [weak self] in self?.read(Self.data(from: $0.fileDescriptor)) }
        program.terminationHandler = { [weak self] _ in self?.answer(false) }
        do { try program.run() } catch {
            WindowsTrace.log("settings: the window did not open")
            return nil
        }
        // Only the window keeps it: while it is ours too, nothing tells that the window is gone, and what is said to it piles up.
        try? end.close()
    }

    var isOpen: Bool { program.isRunning }

    func tell(_ message: Message) {
        guard var line = try? JSONEncoder().encode(message) else { return }
        line.append(0x0A)
        try? way.write(contentsOf: line)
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

    /// What has arrived, or nothing once the other end is gone. `availableData` ends the app instead when that end left with something
    /// of ours still unread, which is how a closed window leaves.
    static func data(from end: Int32) -> Data {
        var bytes = [UInt8](repeating: 0, count: 65_536)
        var count = Glibc.read(end, &bytes, bytes.count)
        while count < 0, errno == EINTR { count = Glibc.read(end, &bytes, bytes.count) }
        return Data(bytes.prefix(max(0, count)))
    }

    private func read(_ data: Data) {
        guard !data.isEmpty else { return way.readabilityHandler = nil }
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

    func close() { shutdown(way.fileDescriptor, Int32(SHUT_WR)) }
}
