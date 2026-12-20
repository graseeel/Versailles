import AppKit
import Foundation
import Observation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// Rules for a recorded shortcut. Pure, so tests can drive them without a window.
@MainActor
enum ShortcutRules {
    /// The modifiers a shortcut can carry. Caps Lock, Fn and the numeric-pad flag are ignored on purpose:
    /// arrow keys and F keys set Fn/numericPad on their own.
    static let relevant: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
    private static let trigger: NSEvent.ModifierFlags = [.control, .option, .command]

    enum Refusal: Equatable {
        case needsModifier, reserved, unsupportedKey, invalid, inUse, saveFailed, previousLost

        var message: String {
            switch self {
            case .needsModifier: "Use Command, Option ou Control com uma tecla. Só F1 a F20 servem sozinhas."
            case .reserved: "Esse atalho é reservado pelo macOS. Escolha outro."
            case .unsupportedKey: "Essa tecla não funciona em atalhos. Tente outra."
            case .invalid: "Esse atalho não é válido. Tente outro."
            case .inUse: "Esse atalho já está em uso por outro app"
            case .saveFailed: "Não foi possível salvar o atalho. Tente de novo."
            case .previousLost: "Outro app tomou o atalho anterior. Grave um novo."
            }
        }
    }

    enum Verdict: Equatable {
        case accepted(String)
        case cancelled
        case refused(Refusal)
    }

    static let escapeCode: UInt16 = 0x35
    static let deleteCodes: Set<UInt16> = [0x33, 0x75]

    /// `kVK_*` virtual key codes mapped to the key names the flow's grammar accepts.
    /// Built from `CGInputMapping` and filtered through the same parser that registers the hot key,
    /// so a recorded key can never be one `GlobalShortcut` would reject.
    static let keys: [UInt16: String] = {
        var table: [UInt16: String] = [:]
        for name in KeyName.allCases {
            let token = display(name.rawValue)
            guard (try? GlobalShortcut.Combination("Option+" + token)) != nil else { continue }
            table[UInt16(CGInputMapping.keyCode(for: name))] = token
        }
        for (name, code) in GlobalShortcut.Combination.functionKeyCodes { table[UInt16(code)] = name.uppercased() }
        return table
    }()

    private static func display(_ raw: String) -> String {
        raw.count == 1 ? raw.uppercased() : raw.prefix(1).uppercased() + raw.dropFirst()
    }

    static func isFunctionKey(_ token: String) -> Bool {
        GlobalShortcut.Combination.functionKeyCodes[token.lowercased()] != nil
    }

    /// Exact modifier sets only: ⌘⇧Espaço is not Spotlight, so it stays available.
    private static let reserved: [String: [NSEvent.ModifierFlags]] = [
        "Space": [[.command], [.control]],
        "Tab": [[.command]],
        "Q": [[.command], [.control, .command]],
        "W": [[.command]], "H": [[.command]], "M": [[.command]],
        "3": [[.command, .shift]], "4": [[.command, .shift]], "5": [[.command, .shift]],
    ]

    static func evaluate(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Verdict {
        let mods = flags.intersection(relevant)
        if keyCode == escapeCode { return .cancelled }
        if deleteCodes.contains(keyCode), mods.isEmpty { return .cancelled }
        guard let token = keys[keyCode] else { return .refused(.unsupportedKey) }
        if !isFunctionKey(token) {
            guard !mods.isDisjoint(with: trigger) else { return .refused(.needsModifier) }
            if reserved[token]?.contains(mods) == true { return .refused(.reserved) }
        }
        return .accepted(spelling(mods, token))
    }

    /// `Control+Option+Shift+Command+Key`, the order the system draws ⌃⌥⇧⌘.
    static func spelling(_ mods: NSEvent.ModifierFlags, _ token: String) -> String {
        var parts: [String] = []
        if mods.contains(.control) { parts.append("Control") }
        if mods.contains(.option) { parts.append("Option") }
        if mods.contains(.shift) { parts.append("Shift") }
        if mods.contains(.command) { parts.append("Command") }
        return (parts + [token]).joined(separator: "+")
    }

    static func symbols(_ mods: NSEvent.ModifierFlags) -> [String] {
        var out: [String] = []
        if mods.contains(.control) { out.append("⌃") }
        if mods.contains(.option) { out.append("⌥") }
        if mods.contains(.shift) { out.append("⇧") }
        if mods.contains(.command) { out.append("⌘") }
        return out
    }

    /// What VoiceOver should say for a stored value such as `Option+Space`.
    static func spoken(_ value: String) -> String {
        value.split(separator: "+", omittingEmptySubsequences: true).map { part in
            switch part.lowercased() {
            case "option", "opt", "alt": "Option"
            case "command", "cmd": "Command"
            case "control", "ctrl": "Control"
            case "shift": "Shift"
            case "space": "Espaço"
            case "up": "Seta para cima"
            case "down": "Seta para baixo"
            case "left": "Seta para a esquerda"
            case "right": "Seta para a direita"
            default: part.count == 1 || isFunctionKey(String(part)) ? part.uppercased() : display(String(part))
            }
        }.joined(separator: " ")
    }
}

/// Texts the recorder button shows and VoiceOver reads. VoiceOver adds "botão" between label and hint.
@MainActor
enum ShortcutStrings {
    static let idleTitle = "Clique e pressione o novo atalho"
    static let recordingTitle = "Pressione as teclas…"
    static let recordingLabel = "Gravando atalho"
    static let recordingHint = "Pressione as teclas. Esc cancela."
    static let idleHint = "Clique para gravar um novo"
    static func idleLabel(current value: String) -> String { "Atalho atual: " + ShortcutRules.spoken(value) }
}

/// Records a shortcut from the keys the person presses.
///
/// Capture uses a local event monitor, which only sees events sent to this app, so it needs neither
/// Accessibility nor Input Monitoring. While recording, the global hot key is released so pressing
/// ⌥Espaço does not start a listening session. It returns on every way out: accept, cancel, window close.
@MainActor @Observable
final class ShortcutRecorder {
    enum Phase: Equatable { case idle, recording, captured(String), applying(String) }

    private(set) var phase = Phase.idle
    private(set) var heldModifiers: NSEvent.ModifierFlags = []
    /// The final key, once pressed. Modifiers alone never complete a shortcut.
    private(set) var pressedKey: String?
    private(set) var warning: String?

    var isRecording: Bool { phase != .idle }
    /// Shown by the large keys while a recording is on screen.
    var liveKeys: [String] { ShortcutRules.symbols(heldModifiers) + (pressedKey.map { [$0 == "Space" ? "Espaço" : $0] } ?? []) }

    @ObservationIgnored private let suspend: @MainActor () -> Void
    @ObservationIgnored private let resume: @MainActor () throws -> Void
    @ObservationIgnored private let apply: @MainActor (String) async throws -> Void
    @ObservationIgnored private let announce: @MainActor (String) -> Void
    @ObservationIgnored private let commitDelay: Duration
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var pending: Task<Void, Never>?

    init(commitDelay: Duration = .milliseconds(340),
         suspend: @escaping @MainActor () -> Void, resume: @escaping @MainActor () throws -> Void,
         apply: @escaping @MainActor (String) async throws -> Void,
         announce: @escaping @MainActor (String) -> Void = ShortcutRecorder.speak) {
        self.commitDelay = commitDelay
        self.suspend = suspend
        self.resume = resume
        self.apply = apply
        self.announce = announce
    }

    isolated deinit {
        teardown()
        if isRecording { try? resume() }
    }

    static func speak(_ text: String) {
        guard let app = NSApp else { return }
        NSAccessibility.post(element: app, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    func start(window: NSWindow? = NSApp?.keyWindow) {
        guard phase == .idle else { return }
        phase = .recording
        heldModifiers = []
        pressedKey = nil
        warning = nil
        suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            MainActor.assumeIsolated { self?.consume(event) == true } ? nil : event
        }
        if let window {
            let center = NotificationCenter.default
            for name in [NSWindow.willCloseNotification, NSWindow.didResignKeyNotification] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.cancel() }
                })
            }
        }
        announce(ShortcutStrings.recordingLabel)
    }

    /// Ends a recording that has not been applied yet and keeps the previous shortcut.
    func cancel() {
        switch phase {
        case .idle, .applying: return
        case .recording, .captured: break
        }
        pending?.cancel()
        pending = nil
        // While recording, the only warnings are refused chords, which belong to this attempt and are
        // hidden once it ends (`editorWarning`); dropping them keeps VoiceOver from hearing them again.
        // A warning set by `finishCapture` (the previous shortcut was lost) outlives the attempt.
        warning = nil
        finishCapture()
        heldModifiers = []
        pressedKey = nil
        phase = .idle
        if let warning { announce(warning) }
    }

    /// The monitor's handler. True means swallow the event, so nothing else in the window reacts to it.
    func consume(_ event: NSEvent) -> Bool {
        guard phase == .recording else { return phase != .idle }
        switch event.type {
        case .flagsChanged:
            heldModifiers = event.modifierFlags.intersection(ShortcutRules.relevant)
            pressedKey = nil
            if !heldModifiers.isEmpty { warning = nil }
        case .keyDown:
            // The key that opened the recorder (Space on the focused button) may still be repeating.
            guard !event.isARepeat else { return true }
            let flags = event.modifierFlags.intersection(ShortcutRules.relevant)
            switch ShortcutRules.evaluate(keyCode: event.keyCode, flags: flags) {
            case .cancelled:
                cancel()
            case let .refused(reason):
                heldModifiers = flags
                pressedKey = nil
                warning = reason.message
                announce(reason.message)
            case let .accepted(value):
                heldModifiers = flags
                pressedKey = ShortcutRules.keys[event.keyCode]
                warning = nil
                phase = .captured(value)
                pending = Task { [weak self, commitDelay] in
                    // Let the pressed keys be seen before the recorder closes.
                    try? await Task.sleep(for: commitDelay)
                    guard !Task.isCancelled else { return }
                    await self?.commit(value)
                }
            }
        default:
            return false
        }
        return true
    }

    /// Resolves when a captured shortcut has been applied or refused. Tests use it instead of sleeping.
    func settle() async { await pending?.value }

    private func commit(_ value: String) async {
        guard phase == .captured(value) else { return }
        phase = .applying(value)
        let lost = finishCapture()
        do {
            try await apply(value)
            warning = nil
        } catch GlobalShortcut.ShortcutError.unavailable {
            warning = lost ? ShortcutRules.Refusal.previousLost.message : ShortcutRules.Refusal.inUse.message
        } catch GlobalShortcut.ShortcutError.invalid {
            warning = ShortcutRules.Refusal.invalid.message
        } catch {
            warning = ShortcutRules.Refusal.saveFailed.message
        }
        heldModifiers = []
        pressedKey = nil
        phase = .idle
        if let warning { announce(warning) }
    }

    /// Stops listening and gives the global hot key back. Returns true when the key could not be restored.
    @discardableResult
    private func finishCapture() -> Bool {
        teardown()
        do { try resume() } catch {
            warning = ShortcutRules.Refusal.previousLost.message
            return true
        }
        return false
    }

    private func teardown() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll()
    }
}
