import AppKit
import SwiftUI
import VersaillesCore
import VersaillesPlatform

/// A nonactivating Dobra HUD. Pass AudioInput.level to drive the listening meter.
@MainActor
public final class NotchOverlay: Overlay {
    /// How long an action's text stays on screen after it is fully readable, when the action ends first.
    /// The hold only exists so a very fast action does not flash; it is not a dwell time. It was 2.5 s,
    /// which kept "Agindo" up about 2.5 s after the work had finished and the app was already open.
    static let actionMinimumReadableDuration: Duration = .milliseconds(250)

    private enum PendingAfterAction: Equatable {
        case idle(String?)
        case hide
    }

    private let pill = OverlayPanel()
    private let buttons = OverlayPanel(interactive: true)
    private let target = OverlayPanel()
    private let pointer = OverlayPanel()
    private let gate = ConfirmationGate()
    private let signals = PillSignals()
    private let targetWindow: @MainActor (CGRect, CGFloat) -> CGRect?
    private let reduceMotion: @MainActor () -> Bool
    private let actionHoldDuration: Duration
    private let onStop: (@MainActor () -> Void)?
    private let onRetry: (@MainActor () -> Void)?
    private var audio: Task<Void, Never>?
    private var transition: Task<Void, Never>?
    private var errorExpiry: Task<Void, Never>?
    private var actionHoldTask: Task<Void, Never>?
    private var actionHoldDeadline: ContinuousClock.Instant?
    private var pendingAfterAction: PendingAfterAction?
    private var finishingSession = false
    private var flight: Task<Void, Never>?
    private var motion: DobraMotion? {
        didSet { if oldValue != nil, motion == nil { dismissed() } }
    }
    /// Whether the pill is on screen, and what runs once it left.
    public var isPresenting: Bool { motion != nil }
    public var dismissed: () -> Void = {}
    private var lastAnchor: CGPoint?
    private var state = AgentState.idle
    private var detail: String?
    private var controls = PillControls.none
    private var presentedToken: UUID?
    private var observers: [Task<Void, Never>] = []

    public convenience init(audioLevels: AsyncStream<Float>? = nil,
                            onStop: (@MainActor () -> Void)? = nil, onRetry: (@MainActor () -> Void)? = nil) {
        self.init(audioLevels: audioLevels, onStop: onStop, onRetry: onRetry,
                  reduceMotion: { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion })
    }

    init(audioLevels: AsyncStream<Float>? = nil,
         onStop: (@MainActor () -> Void)? = nil, onRetry: (@MainActor () -> Void)? = nil,
         actionHoldDuration: Duration = NotchOverlay.actionMinimumReadableDuration,
         targetWindow: @escaping @MainActor (CGRect, CGFloat) -> CGRect? = TargetClip.frontWindow,
         reduceMotion: @escaping @MainActor () -> Bool) {
        self.targetWindow = targetWindow
        self.reduceMotion = reduceMotion
        self.actionHoldDuration = actionHoldDuration
        self.onStop = onStop
        self.onRetry = onRetry
        if let audioLevels {
            audio = Task { [weak self] in
                for await level in audioLevels { self?.updateAudioLevel(level) }
            }
        }
        observe(.default, NSApplication.didChangeScreenParametersNotification)
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didActivateApplicationNotification)
    }

    deinit {
        errorExpiry?.cancel()
        actionHoldTask?.cancel()
        audio?.cancel()
        transition?.cancel()
        flight?.cancel()
        for task in observers { task.cancel() }
        Task { @MainActor [pill, buttons, target, pointer] in
            for panel in [pill, buttons, target, pointer] { panel.dismiss() }
        }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        let changes = center.notifications(named: name).map { _ in () }
        observers.append(Task { [weak self] in
            for await _ in changes {
                guard let self else { return }
                if name == NSWorkspace.didActivateApplicationNotification {
                    if self.lastAnchor == DobraLayout.current?.anchor { continue }
                } else {
                    self.clearMarks()
                }
                if let motion = self.motion, !motion.closing {
                    self.render()
                }
            }
        })
    }

    /// Accepts an individual normalized RMS sample, including from a simulated source.
    public func updateAudioLevel(_ level: Float) {
        guard state == .listening, motion?.closing == false else { return }
        let normalized = VoiceMeter.normalized(level)
        if signals.level != normalized { signals.level = normalized }
    }

    /// Ignores .awaitingConfirmation. Only requestConfirmation(_:) can present a prompt.
    public func show(state: AgentState, detail: String?) async {
        // SessionCoordinator.stop sends idle followed by hide immediately after a failure.
        if state == .idle, errorExpiry != nil {
            finishingSession = true
            return
        }
        // Keep an action's text readable for at least `actionHoldDuration` before transitioning
        // to idle or retracting.
        if state == .idle, isHoldingAction, let deadline = actionHoldDeadline {
            clearMarks()
            if pendingAfterAction != .hide {
                pendingAfterAction = .idle(detail.map(Redactor.redact))
            }
            scheduleActionRelease(until: deadline)
            return
        }
        let controls: PillControls
        switch state {
        case .listening, .thinking, .acting: controls = .stop
        case .error: controls = onRetry == nil ? .dismiss : .retry
        case .interrupted: controls = .dismiss
        case .idle: controls = .none
        case .awaitingConfirmation: return
        }
        let detail = detail.map(Redactor.redact)
        if state != .acting { clearMarks() }
        if state != .error, presentedToken == nil, pendingAfterAction == nil,
           motion?.closing == false, self.state == state, self.detail == detail { return }
        gate.cancel()
        presentedToken = nil
        cancelActionHold()
        let alreadyListening = self.state == .listening && motion?.closing == false
        if state == .listening && !alreadyListening { signals.level = 0 }
        self.state = state
        self.detail = detail
        self.controls = controls
        cancelErrorExpiry()
        render()
        if state == .acting,
           let detail, !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let currentMotion = motion {
            actionHoldDeadline = ContinuousClock.now
                + .seconds(currentMotion.readableDelay)
                + actionHoldDuration
        }
        if let detail, let hold = Self.readableHold(for: state, detail: detail) {
            AccessibilityNotification.Announcement(detail).post()
            errorExpiry = Task { [weak self] in
                do { try await Task.sleep(for: hold) } catch { return }
                guard !Task.isCancelled else { return }
                self?.dismiss()
            }
        }
    }

    /// How long an interruption that explains itself (a safety refusal, "Não posso digitar em campos de senha")
    /// stays readable. While it shows, the end of the session ("Pronto", then hiding) waits, as for an error:
    /// the text turn used to end 0.2 s after the refusal and the pill went to "Pronto" (tests 1.5 and 7.1).
    nonisolated static let explanationReadableDuration: Duration = .seconds(3)
    nonisolated static let errorReadableDuration: Duration = .seconds(6)

    /// The readable hold of a state, nil when it has none: an error, or an interruption with words.
    nonisolated static func readableHold(for state: AgentState, detail: String?) -> Duration? {
        guard let detail, !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        switch state {
        case .error: return errorReadableDuration
        case .interrupted: return isQuestion(state, detail) ? errorReadableDuration : explanationReadableDuration
        default: return nil
        }
    }

    /// The assistant asked something back: read whole, for as long as an error, but with the neutral icon and nothing
    /// to try again.
    nonisolated static func isQuestion(_ state: AgentState, _ detail: String?) -> Bool {
        state == .interrupted && detail?.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") == true
    }

    /// What the pill shows now (tests).
    var presentedState: AgentState { state }
    var presentedDetail: String? { detail }

    /// The point is the original mouseDown in Quartz global points. A missing point
    /// cannot establish that the click was inside the confirmation panel.
    public func shouldInterrupt(for event: UserInputEvent, mouseDown: Point? = nil) -> Bool {
        guard presentedToken != nil else { return true }
        switch event {
        case .mouseMoved: return false
        case .mouseClicked:
            guard buttons.isVisible, let top = NSScreen.screens.first?.frame.maxY else { return true }
            return Self.clickInterrupts(mouseDown, panel: buttons.frame, primaryTop: top)
        default: return true
        }
    }

    static func clickInterrupts(_ mouseDown: Point?, panel: CGRect, primaryTop: CGFloat) -> Bool {
        guard let mouseDown, mouseDown.x.isFinite, mouseDown.y.isFinite else { return true }
        return !panel.contains(CGPoint(x: mouseDown.x, y: primaryTop - mouseDown.y))
    }

    public func requestConfirmation(_ request: ConfirmationRequest) async -> Bool {
        cancelActionHold()
        cancelErrorExpiry()
        var presentation: UUID?
        let result = await gate.ask(request) { token in
            presentation = token
            presentedToken = token
            clearMarks()
            state = .awaitingConfirmation
            detail = nil
            controls = .confirmation(Redactor.redact(request.summary))
            render()
        }
        if let presentation, presentation == presentedToken {
            presentedToken = nil
            dismiss()
        }
        return result
    }

    private func cancelErrorExpiry() {
        errorExpiry?.cancel()
        errorExpiry = nil
        finishingSession = false
    }

    private var isHoldingAction: Bool {
        guard state == .acting, motion?.closing == false, let deadline = actionHoldDeadline else {
            return false
        }
        return ContinuousClock.now < deadline
    }

    private func cancelActionHold() {
        actionHoldTask?.cancel()
        actionHoldTask = nil
        actionHoldDeadline = nil
        pendingAfterAction = nil
    }

    private func scheduleActionRelease(until deadline: ContinuousClock.Instant) {
        actionHoldTask?.cancel()
        actionHoldTask = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.finishActionHold()
        }
    }

    private func finishActionHold() {
        let pending = pendingAfterAction
        actionHoldTask = nil
        actionHoldDeadline = nil
        pendingAfterAction = nil
        switch pending {
        case .hide:
            dismiss()
        case .idle(let idleDetail):
            clearMarks()
            state = .idle
            detail = idleDetail
            controls = .none
            render()
        case nil:
            break
        }
    }

    public func hide() async {
        // After the session's end (its idle) came during the hold, every hide waits for the words to be readable: a
        // second stop of the same session finds it already idle and sends only a hide, which dropped the refusal
        // (field test 7.1, 21/12/2026). A hide with no idle before it still closes at once (the menu's `--demo`).
        if finishingSession { return }
        if isHoldingAction, let deadline = actionHoldDeadline {
            clearMarks()
            pendingAfterAction = .hide
            scheduleActionRelease(until: deadline)
            return
        }
        gate.cancel()
        presentedToken = nil
        dismiss()
    }

    /// The typing field took over the words on screen (a question waiting for its answer): the pill steps aside at
    /// once instead of holding them, so the two are never drawn one over the other. A confirmation is never taken.
    public func yieldToTypingField() {
        guard presentedToken == nil else { return }
        dismiss()
    }

    private func dismiss() {
        cancelActionHold()
        cancelErrorExpiry()
        clearMarks()
        guard let motion, !motion.closing else { return }
        render(closing: true)
    }

    private func render(closing: Bool = false) {
        transition?.cancel()
        buttons.dismiss()
        signals.confirmationControlsInstalled = false
        guard let layout = DobraLayout.current, layout.availableWidth >= 320 else {
            gate.cancel()
            pill.dismiss()
            motion = nil
            return
        }
        let now = CACurrentMediaTime()
        lastAnchor = layout.anchor
        var desired = detail == nil ? state.pillWidth : max(state.pillWidth, 350)
        if state == .error || Self.isQuestion(state, detail) { desired = 396 + controls.width }
        if case .confirmation(let summary) = controls {
            let font = NSFont.systemFont(ofSize: 15, weight: .semibold)
            let labelWidth = (summary as NSString).size(withAttributes: [.font: font]).width
            desired = min(640, max(desired, ceil(labelWidth) + 288))
        }
        let width = min(layout.availableWidth, desired)
        let next = DobraMotion.transition(from: motion, at: now, width: width, closing: closing,
                                          reduced: reduceMotion())
        motion = next
        signals.settled = false
        let view = DobraPill(state: state, detail: detail, controls: controls, motion: next, signals: signals)
        let extra = NSScreen.main?.safeAreaInsets.top == 0 ? NSStatusBar.system.thickness : 0
        signals.topExtension = extra
        var bounds = layout.panelFrame(width: max(width, next.fromWidth) + 96, height: 148)
        bounds.size.height += extra
        pill.display(view, in: bounds)
        // Protect against an accidental click even on a short morph or a reduced-motion fade.
        let safeToClick = ContinuousClock.now + .milliseconds(850)
        transition = Task { [weak self] in
            let remaining = next.start + next.duration - CACurrentMediaTime()
            do { try await Task.sleep(for: .seconds(max(0, remaining))) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.signals.settled = true
            if closing {
                self.pill.dismiss()
                self.motion = nil
                self.controls = .none
                self.detail = nil
            } else {
                if let token = self.presentedToken {
                    do { try await Task.sleep(until: safeToClick, clock: .continuous) } catch { return }
                    guard !Task.isCancelled, self.gate.token == token else { return }
                }
                self.installButtons(layout: layout, width: width)
            }
        }
    }

    private func installButtons(layout: DobraLayout, width: CGFloat) {
        guard controls.width > 0 else { return }
        let token = presentedToken
        let frame = layout.controlsFrame(pillWidth: width, controlsWidth: token == nil ? controls.width : width - 68,
                                         centerY: 64)
        let view = DobraButtons(controls: controls) { [weak self] accepted in
            guard let self else { return }
            if let token {
                self.gate.answer(accepted, token: token)
            } else if self.state == .error {
                self.dismiss()
                if accepted { self.onRetry?() }
            } else if self.pendingAfterAction != nil {
                self.dismiss()
            } else if let stop = self.onStop {
                stop()
            } else {
                self.dismiss()
            }
        }
        buttons.display(view, in: frame)
        if case .confirmation = controls {
            signals.confirmationControlsInstalled = true
        }
    }

    public func highlight(_ rect: Rect, style: HighlightStyle) async {
        target.dismiss()
        guard let top = NSScreen.screens.first?.frame.maxY,
              let frame = DobraLayout.convert(rect, primaryTop: top) else { return }
        guard let window = targetWindow(frame, top),
              let panel = TargetClip.panel(frame, window: window, screens: NSScreen.screens.map(\.frame))
        else { return }
        target.display(TargetMark(style: style, reduced: reduceMotion()), in: panel)
    }

    public func showPointerIntent(at point: Point) async {
        flight?.cancel()
        pointer.dismiss()
        signals.pointing = false
        guard let top = NSScreen.screens.first?.frame.maxY else { return }
        let end = CGPoint(x: point.x, y: top - point.y)
        guard point.x.isFinite, point.y.isFinite, NSScreen.screens.contains(where: { $0.frame.contains(end) })
        else { return }
        var start = end
        if state == .acting, pill.isVisible, !reduceMotion() {
            start = CGPoint(x: pill.frame.midX - (motion?.toWidth ?? 0) / 2 + 18, y: pill.frame.maxY - 52)
        }
        signals.pointing = true
        let frame = CGRect(x: start.x - 10, y: start.y - 44, width: 48, height: 54)
        pointer.display(DobraPointer(), in: frame)
        guard start != end else { return }
        flight = Task { [weak self] in
            let began = CACurrentMediaTime()
            while !Task.isCancelled {
                let t = DobraMotion.ease((CACurrentMediaTime() - began) / 1.13)
                let arc = sin(.pi * t)
                self?.pointer.setFrameOrigin(CGPoint(x: frame.minX + (end.x - start.x) * t + 55 * arc,
                                                     y: frame.minY + (end.y - start.y) * t + 25 * arc))
                if t >= 1 { break }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func clearMarks() {
        flight?.cancel()
        signals.pointing = false
        target.dismiss()
        pointer.dismiss()
    }
}

enum TargetClip {
    // Highlight receives only geometry. Use the first overlapping normal window
    // of the active app, never a larger window behind it from another app.
    @MainActor static func frontWindow(_ frame: CGRect, top: CGFloat) -> CGRect? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let windows = OwnProcessAccessibility.onScreenWindowsFrontToBack() else { return nil }
        for window in windows where window.ownerPID == pid && window.layer == 0 && window.alpha > 0 {
            if let bounds = DobraLayout.convert(window.frame, primaryTop: top), bounds.intersects(frame) {
                return bounds
            }
        }
        return nil
    }

    static func panel(_ frame: CGRect, window: CGRect, screens: [CGRect]) -> CGRect? {
        func area(_ rect: CGRect) -> CGFloat { rect.isEmpty ? 0 : rect.width * rect.height }
        let regions = screens.map { window.intersection($0) }
        guard let region = regions.max(by: { area(frame.intersection($0)) < area(frame.intersection($1)) }),
              region.width > 20, region.height > 20,
              area(frame.intersection(region)) >= area(frame) * 0.1 else { return nil }
        // Reserve eight points for the existing shadows and two for the outer gap.
        let stroke = frame.intersection(region.insetBy(dx: 10, dy: 10))
        guard stroke.width >= 4, stroke.height >= 4 else { return nil }
        return stroke.insetBy(dx: -8, dy: -8)
    }
}
