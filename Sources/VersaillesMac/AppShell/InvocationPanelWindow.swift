import AppKit
import SwiftUI
import VersaillesCore

@MainActor
public final class InvocationPanelWindow {
    private static let panelWidth: CGFloat = 510
    private static let compactHeight: CGFloat = 290
    private static let expandedHeight: CGFloat = 540

    private let model: InvocationPanelModel
    private let panel: InvocationKeyPanel
    private(set) var previousApp: NSRunningApplication?
    var frontmost: () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }
    /// Whether this showing of the pill took the keyboard, and with it the front, from `previousApp`.
    private(set) var tookKeyboard = false
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var onKey: (() -> Void)?
    var onCancel: (() -> Void)?
    /// How long the typing-focus line waits for the pill to become key before it says what kept it from that.
    static let typingFocusWait: Duration = .milliseconds(500)
    private var typingFocusObserver: (any NSObjectProtocol)?
    private var typingFocusDeadline: Task<Void, Never>?
    /// The last typing-focus line, for the tests.
    private(set) var typingFocusReportForTesting: String?
    /// How long after losing the keyboard the pill says where it went, if it is still showing.
    static let keyboardLossWait: Duration = .milliseconds(150)
    /// Since when this showing of the pill has had the keyboard; nil while it has not taken it.
    private var keyboardTakenAt: ContinuousClock.Instant?
    private var keyboardLossObserver: (any NSObjectProtocol)?
    private var keyboardLossReport: Task<Void, Never>?

    public init(model: InvocationPanelModel) {
        self.model = model
        panel = InvocationKeyPanel(contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: Self.compactHeight),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let host = NSHostingView(rootView: InvocationPanel(model: model))
        host.sizingOptions = []
        panel.contentView = host
        panel.keyboardMoved = { [weak self] in self?.keyboardMoved() }
        model.mentionPickerChanged = { [weak self] open in
            self?.updatePanelHeight(expanded: open)
        }
    }

    /// `focus`: take the keyboard (typing, or a pill that may be typed into). Without it the pill only shows: the
    /// app in front keeps the keyboard while the person holds the shortcut and talks.
    /// An open conversation (`InvocationPanelController.isConversing`): the pill has no keyboard, so Escape is
    /// watched everywhere, and a click elsewhere is the person working, not dismissing it.
    public var isConversing: @MainActor () -> Bool = { false }
    /// The words said with the shortcut become text: the pill has no keyboard then either, and says that Escape cancels.
    public var isWaitingForWords: @MainActor () -> Bool = { false }
    /// The pill got the keyboard or lost it (`hasKeyboard`).
    public var keyboardMoved: @MainActor () -> Void = {}
    public var hasKeyboard: Bool { panel.hasKeyboard }
    private var globalKeyMonitor: Any?

    /// Already on screen, the pill stays as it is and answers to whoever shows it now.
    public func show(focus: Bool = true, onKey: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.onKey = onKey
        self.onCancel = onCancel
        guard !panel.isVisible else {
            if focus, !tookKeyboard { takeKeyboard() }
            return
        }
        tookKeyboard = false
        let height = model.isMentionPickerOpen ? Self.expandedHeight : Self.compactHeight
        if let layout = DobraLayout.current {
            panel.setFrame(layout.panelFrame(width: Self.panelWidth, height: height), display: false)
        }
        if focus {
            takeKeyboard()
        } else {
            panel.orderFrontRegardless()
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event) == true ? nil : event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                if self?.isConversing() != true { self?.onCancel?() }
            }
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // The agent's own Escape ("fechar") is not the person's.
            guard event.keyCode == 53,
                  event.cgEvent?.getIntegerValueField(.eventSourceUserData) != CGInputMapping.defaultAgentEventTag
            else { return }
            Task { @MainActor in self?.escapePressedElsewhere() }
        }
    }

    /// Escape in another app, while the pill has no keyboard of its own.
    func escapePressedElsewhere() {
        if isConversing() || isWaitingForWords() { onCancel?() }
    }

    /// Why no request could be opened, on the pill. Called by voice, the hands are on another app: it keeps its keys.
    public func showFailure(_ message: String, calledByVoice: Bool, close: @escaping () -> Void) {
        model.configure(draftChanged: { _ in }, submit: {}, cancel: close)
        model.showFailure(message)
        show(focus: !calledByVoice, onKey: {}, onCancel: close)
    }

    public var showsFailure: Bool { panel.isVisible && model.phase == .failed }

    /// The pill turned into the typing field (a tap on the shortcut): it becomes the key window with the caret in
    /// the field, so typing needs no click.
    public func focusForTyping() {
        guard panel.isVisible else { return }
        takeKeyboard()
        reportTypingFocus(since: .now)
    }

    /// Logs where the keys go once that is known. Activating the app and making the pill key land a moment after
    /// they are asked for, so the state read right away said `focused=false` while the field was already getting
    /// the keys (log of 21/12/2026). The line comes when the pill becomes key, or after ``typingFocusWait`` with
    /// what kept it from becoming key.
    private func reportTypingFocus(since requested: ContinuousClock.Instant) {
        endTypingFocusReport()
        guard !panel.isKeyWindow else {
            logTypingFocus(since: requested)
            return
        }
        typingFocusObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.endTypingFocusReport()
                self?.logTypingFocus(since: requested)
            }
        }
        typingFocusDeadline = Task { [weak self] in
            do { try await Task.sleep(for: Self.typingFocusWait) } catch { return }
            self?.endTypingFocusReport()
            self?.logTypingFocus(since: requested)
        }
    }

    /// Logs when the typing pill stops being the key window and still shows a moment later, with the app in front
    /// then and whether the pill got the keyboard back. Field test 1.6, 21/12/2026: after an @ chip the pill
    /// no longer got the keys. Closing it (a click elsewhere, Esc, a submission) says nothing.
    private func watchKeyboardLoss() {
        guard keyboardLossObserver == nil else { return }
        keyboardLossObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.keyboardLost(at: .now) }
        }
    }

    private func keyboardLost(at moment: ContinuousClock.Instant) {
        guard panel.isVisible, keyboardLossReport == nil else { return }
        let held = keyboardTakenAt.map { $0.duration(to: moment) } ?? .zero
        keyboardLossReport = Task { [weak self] in
            do { try await Task.sleep(for: Self.keyboardLossWait) } catch { return }
            guard let self else { return }
            self.keyboardLossReport = nil
            guard self.panel.isVisible else { return }
            let line = Self.keyboardLossLine(
                heldMilliseconds: held.components.seconds * 1000 + held.components.attoseconds / 1_000_000_000_000_000,
                keyAgain: self.panel.isKeyWindow, appActive: NSApp.isActive,
                anotherWindowIsKey: NSApp.keyWindow.map { $0 !== self.panel } ?? false,
                front: NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            )
            ShortcutTrace.log(line, level: .warning)
        }
    }

    private func endKeyboardLossWatch() {
        if let keyboardLossObserver { NotificationCenter.default.removeObserver(keyboardLossObserver) }
        keyboardLossObserver = nil
        keyboardLossReport?.cancel()
        keyboardLossReport = nil
        keyboardTakenAt = nil
    }

    /// Where the keys went when the typing pill lost them, `keyboardLossWait` later.
    static func keyboardLossLine(
        heldMilliseconds: Int64, keyAgain: Bool, appActive: Bool, anotherWindowIsKey: Bool, front: String?
    ) -> String {
        "typing focus lost: after=\(heldMilliseconds) ms keyAgain=\(keyAgain) appActive=\(appActive) "
            + "anotherVersaillesWindowIsKey=\(anotherWindowIsKey) front=\(front ?? "?")"
    }

    private func endTypingFocusReport() {
        if let typingFocusObserver { NotificationCenter.default.removeObserver(typingFocusObserver) }
        typingFocusObserver = nil
        typingFocusDeadline?.cancel()
        typingFocusDeadline = nil
    }

    private func logTypingFocus(since requested: ContinuousClock.Instant) {
        let waited = (ContinuousClock.now - requested).components
        let line = Self.typingFocusLine(
            isKey: panel.isKeyWindow, visible: panel.isVisible, field: fieldIsFirstResponder,
            appActive: NSApp.isActive, anotherWindowIsKey: NSApp.keyWindow.map { $0 !== panel } ?? false,
            front: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            milliseconds: waited.seconds * 1000 + waited.attoseconds / 1_000_000_000_000_000
        )
        typingFocusReportForTesting = line.text
        ShortcutTrace.log(line.text, level: line.level)
    }

    /// Where the keys go and how long that took to be known; when the pill is not key, why.
    static func typingFocusLine(
        isKey: Bool, visible: Bool, field: Bool, appActive: Bool, anotherWindowIsKey: Bool, front: String?,
        milliseconds: Int64
    ) -> (text: String, level: LogLevel) {
        if isKey {
            return ("typing focus: focused=true field=\(field) after=\(milliseconds) ms appActive=\(appActive)",
                    field ? .info : .warning)
        }
        let reason: String
        if !visible {
            reason = "hidden"
        } else if anotherWindowIsKey {
            reason = "anotherVersaillesWindowIsKey"
        } else if !appActive {
            reason = "appNotActive front=\(front ?? "?")"
        } else {
            reason = "notKey"
        }
        return ("typing focus: focused=false field=\(field) after=\(milliseconds) ms reason=\(reason)", .warning)
    }

    private func takeKeyboard() {
        // The person may have changed apps while the pill only showed.
        if !tookKeyboard { previousApp = frontmost() }
        tookKeyboard = true
        if keyboardTakenAt == nil { keyboardTakenAt = .now }
        watchKeyboardLoss()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        // The panel and its field live for the whole run: the field's own first-show focus happens once, so every
        // show puts the caret back in it.
        panel.contentView?.layoutSubtreeIfNeeded()
        if let field = Self.textView(in: panel.contentView), panel.firstResponder !== field {
            panel.makeFirstResponder(field)
        }
    }

    private static func textView(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        if let text = view as? NSTextView, text.isEditable { return text }
        for subview in view.subviews {
            if let found = textView(in: subview) { return found }
        }
        return nil
    }

    var fieldIsFirstResponder: Bool {
        guard let responder = panel.firstResponder as? NSTextView else { return false }
        return responder === Self.textView(in: panel.contentView)
    }

    private func updatePanelHeight(expanded: Bool) {
        guard panel.isVisible else { return }
        let height = expanded ? Self.expandedHeight : Self.compactHeight
        if let layout = DobraLayout.current {
            panel.setFrame(layout.panelFrame(width: Self.panelWidth, height: height), display: true)
        } else {
            var frame = panel.frame
            let delta = height - frame.size.height
            frame.origin.y -= delta
            frame.size.height = height
            panel.setFrame(frame, display: true)
        }
    }

    public func hide() {
        _ = close()
    }

    /// Hides the pill; returns the app it gave the front back to, if it did.
    private func close() -> NSRunningApplication? {
        endTypingFocusReport()
        endKeyboardLossWatch()
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
        if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
        globalKeyMonitor = nil
        panel.orderOut(nil)
        let own = ProcessInfo.processInfo.processIdentifier
        let previous = previousApp
        let handsBack = previous.map {
            Self.handsFrontBack(
                tookKeyboard: tookKeyboard,
                versaillesInFront: NSApp.isActive || NSWorkspace.shared.frontmostApplication?.processIdentifier == own,
                own: own, previous: $0.processIdentifier
            )
        } ?? false
        if let previous, handsBack { previous.activate(options: []) }
        previousApp = nil
        tookKeyboard = false
        onKey = nil
        onCancel = nil
        return handsBack ? previous : nil
    }

    /// Closing the pill gives the front back to the app that had it before only when the pill took it (the typing
    /// field takes the keyboard) and Versailles still has it. A pill held to talk never took it, and an app an
    /// action brought forward keeps it: the request happened there. (Manual test, 20/12/2026 22h20: at the
    /// release the pill brought back the app that was in front before the request, over the note just created.)
    nonisolated static func handsFrontBack(tookKeyboard: Bool, versaillesInFront: Bool, own: pid_t, previous: pid_t) -> Bool {
        tookKeyboard && versaillesInFront && previous != own
    }

    /// Gives the screen back to the app that was in front before the panel opened, when the panel took it (see
    /// `handsFrontBack`), and returns once it is.
    ///
    /// The turn reads the screen when it starts. With the panel still open Versailles is the front app, so the
    /// session would look at its own window (and the safety gate would refuse to act on it). Closing the panel also
    /// ends its mouse monitor: the agent's own clicks must never read as the person dismissing the panel.
    public func releaseFocus(timeout: Duration = .milliseconds(600)) async {
        // Nothing given back (a held pill, or an action already brought its app forward): nothing to wait for.
        guard let target = close(), !target.isTerminated else { return }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while NSWorkspace.shared.frontmostApplication?.processIdentifier != target.processIdentifier,
              clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    var isKeyForTesting: Bool { panel.isKeyWindow }
    var panelForTesting: NSPanel { panel }
    var hasMonitorsForTesting: Bool { localMonitor != nil || globalMonitor != nil }

    private func handle(_ event: NSEvent) -> Bool {
        guard panel.isKeyWindow else { return false }
        if event.keyCode == 53 {
            if model.handleEscape() {
                onKey?()
                return true
            }
            onCancel?()
            return true
        }
        onKey?()
        return false
    }
}

private final class InvocationKeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    private(set) var hasKeyboard = false
    var keyboardMoved: () -> Void = {}

    override func becomeKey() {
        super.becomeKey()
        hasKeyboard = true
        keyboardMoved()
    }

    override func resignKey() {
        super.resignKey()
        hasKeyboard = false
        keyboardMoved()
    }
}
