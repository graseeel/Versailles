import Foundation
import VersaillesRuntime

/// The pill as soon as the name is heard, while the person still speaks: the one of an open listening, with the words of
/// the request as they come.
///
/// - **Only to be seen.** It opens no microphone, loads no recognizer and runs nothing. The final text decides.
/// - **The same pill.** What opens next, the call itself or the shortcut, takes it (``take()``) and goes on from it.
/// - **Never in the way.** It shows only where nothing else is (`mayShow`).
/// - **Never left behind.** No news for ``patience`` and it goes away by itself. While nobody speaks nothing of it runs.
@MainActor
public final class EarlyCallPill {
    /// Longer than the listening takes to end an utterance after its last word.
    static let patience: Duration = .seconds(5)
    /// What an opening may take before the pill is considered left behind, the same as `InvocationGate`.
    static let openingPatience: Duration = .seconds(10)
    nonisolated static let leaving: TimeInterval = 0.24

    /// `held`: with the words of a call that was none, until the other recognizer says whether to ask for them again.
    private enum State { case away, shown, held, leaving, taken }

    private let model: InvocationPanelModel
    private let mayShow: () -> Bool
    private let present: () -> Void
    private let dismiss: () -> Void
    private let sleep: @Sendable (Duration) async throws -> Void
    private var state = State.away
    private var timer: Task<Void, Never>?
    /// The person closed it with the words still being said: the call is refused.
    public private(set) var wasClosed = false
    /// The same, once the words that called were rewritten: what is left of them may still come as a request.
    private var closedTheLast = false

    public init(
        model: InvocationPanelModel, mayShow: @escaping () -> Bool, present: @escaping () -> Void,
        dismiss: @escaping () -> Void,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.model = model
        self.mayShow = mayShow
        self.present = present
        self.dismiss = dismiss
        self.sleep = sleep
    }

    /// In the app: over `window`, where nothing else shows. `mayOpen`: a call by voice would open now. `left`: it went away
    /// by itself, and nothing opened.
    public convenience init(
        model: InvocationPanelModel, window: InvocationPanelWindow, overlay: NotchOverlay,
        openMicrophone: OpenMicrophoneIndicator, mayOpen: @escaping () -> Bool, left: @escaping () -> Void = {}
    ) {
        self.init(
            model: model, mayShow: { mayOpen() && !overlay.isPresenting && model.phase == .hidden },
            present: {
                openMicrophone.stepAside()
                // The person works while they speak: a click elsewhere says nothing about the call.
                window.show(focus: false, onKey: {}, onCancel: {})
            },
            dismiss: {
                window.hide()
                openMicrophone.pillDismissed()
                left()
            })
        overlay.appeared = { [weak self, weak overlay] in
            guard let self, let overlay, yields() else { return }
            window.hide()
            openMicrophone.pillAppeared(height: overlay.presentedHeight)
        }
    }

    /// The app has something to say in the same place: gone at once, with nothing left to dismiss later. False when
    /// it was not there, or already belongs to what opens.
    func yields() -> Bool {
        guard [.shown, .held, .leaving].contains(state), model.isEarlyCall else { return false }
        forget()
        model.earlyCallLeft()
        return true
    }

    /// Whether it waits for something: a timer runs (tests).
    var isIdle: Bool { timer == nil }

    /// Whether the person already said no to this call, or it only asks for its request again and the pill is no longer there:
    /// nothing opens for that.
    public func refuses(_ call: WakeActivation) -> Bool {
        defer { closedTheLast = false }
        return wasClosed || (closedTheLast && call.wasTakenBack) || (call.isNotUnderstood && ![.shown, .held, .leaving].contains(state))
    }

    /// The name was heard, or the request after it grew.
    public func hear(_ request: String?) {
        guard !wasClosed else { return }
        closedTheLast = false
        switch state {
        case .taken: return
        case .away:
            guard mayShow() else { return }
            model.configure(draftChanged: { _ in }, submit: {}, cancel: { [weak self] in self?.close() })
            model.showEarlyCall(request)
            present()
        case .shown, .held, .leaving:
            guard model.isEarlyCall else { return forget() }
            // Another call, before the one that was none had left.
            if state != .shown { model.forgetHeard() }
            model.showEarlyCall(request)
        }
        state = .shown
        after(Self.patience) { $0.leave() }
    }

    public func level(_ level: Float) {
        if state == .shown { model.showEarlyLevel(level) }
    }

    /// It was no call.
    public func end() {
        closedTheLast = wasClosed
        wasClosed = false
        if state == .shown || state == .held { leave() }
    }

    /// It may have to ask for the request again: it does not go away to come back. Not once the person closed it.
    public func hold() {
        guard state == .leaving, !closedTheLast, model.isEarlyCall else { return }
        model.showEarlyCall(nil)
        state = .held
        after(Self.patience) { $0.leave() }
    }

    /// Something opens now, and the pill on screen is its own from here on.
    public func take() {
        wasClosed = false
        closedTheLast = false
        guard [.shown, .held, .leaving].contains(state), model.isEarlyCall else { return forget() }
        // Asked for again while it was going away.
        model.showEarlyCall(nil)
        state = .taken
        after(Self.openingPatience) { $0.leave() }
    }

    /// The opening is over: it has the pill, or it failed and the pill goes away.
    public func openingEnded() {
        wasClosed = false
        guard state == .taken else { return }
        if model.isEarlyCall { leave() } else { forget() }
    }

    private func close() {
        guard [.shown, .held, .taken].contains(state) else { return }
        wasClosed = true
        leave()
    }

    private func leave() {
        guard model.isEarlyCall else { return forget() }
        state = .leaving
        model.earlyCallLeaves()
        after(.seconds(Self.leaving)) { pill in
            let isStillThere = pill.model.isEarlyCall
            pill.forget()
            guard isStillThere else { return }
            pill.model.earlyCallLeft()
            pill.dismiss()
        }
    }

    private func forget() {
        timer?.cancel()
        timer = nil
        state = .away
    }

    private func after(_ duration: Duration, _ work: @escaping @MainActor (EarlyCallPill) -> Void) {
        timer?.cancel()
        timer = Task { [weak self, sleep] in
            do { try await sleep(duration) } catch { return }
            guard !Task.isCancelled, let self else { return }
            work(self)
        }
    }
}
